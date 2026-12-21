// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include <chrono>
#include <cstdlib>
#include "common/logging/log.h"
#include "common/thread.h"
#include "video_core/pica_thread.h"

#ifdef _WIN32
#include <intrin.h>
#include <windows.h>
#else
#include <time.h>
#endif

namespace VideoCore {

u64 ThreadCpuMicroseconds() {
#ifdef _WIN32
    // Cycles at the timestamp counter's rate, which is measured against the steady clock.
    ULONG64 cycles = 0;
    QueryThreadCycleTime(GetCurrentThread(), &cycles);
    using Clock = std::chrono::steady_clock;
    static const auto start = std::pair{__rdtsc(), Clock::now()};
    const double us =
        std::chrono::duration<double, std::micro>(Clock::now() - start.second).count();
    const double per_us = us > 0 ? static_cast<double>(__rdtsc() - start.first) / us : 0.0;
    return per_us > 0 ? static_cast<u64>(cycles / per_us) : 0;
#else
    timespec time{};
    clock_gettime(CLOCK_THREAD_CPUTIME_ID, &time);
    return static_cast<u64>(time.tv_sec) * 1000000 + static_cast<u64>(time.tv_nsec) / 1000;
#endif
}

namespace {
std::atomic<PicaThread*> g_current{};
const bool g_check = std::getenv("HONEYBEE_PICA_CHECK") != nullptr;
} // namespace

void CheckGpuOwner(const char* where) {
    if (!g_check) {
        return;
    }
    PicaThread* thread = g_current.load();
    if (thread && thread->IsOn() && !thread->InThread() && !thread->IsIdle()) {
        static int logged = 0;
        if (logged++ < 50) {
            LOG_CRITICAL(HW_GPU, "PICA check: {} called off the PICA thread while it works", where);
        }
    }
}

PicaThread::PicaThread(bool on_, bool late_) : on{on_}, late{on_ && late_} {
    if (on) {
        thread = std::thread([this] { Loop(); });
    }
    g_current = this;
}

PicaThread::~PicaThread() {
    PicaThread* self = this;
    g_current.compare_exchange_strong(self, nullptr);
    if (!on) {
        return;
    }
    {
        std::scoped_lock lock{mutex};
        stop = true;
    }
    work_ready.notify_one();
    thread.join();
}

void PicaThread::TakePending() {
    for (Work& work : pending) {
        queue.push_back(std::move(work));
    }
    pending.clear();
}

void PicaThread::Push(std::function<void()> work, JobKind kind) {
    if (!on) {
        work();
        return;
    }
    ++jobs;
    const bool frame_end = kind == JobKind::FrameEnd;
    if (kind == JobKind::Small) {
        // frames_pushed only changes on this thread.
        pending.push_back({std::move(work), frames_pushed, false});
        return;
    }
    bool wake;
    {
        std::scoped_lock lock{mutex};
        TakePending();
        queue.push_back({std::move(work), frames_pushed, frame_end});
        if (frame_end) {
            ++frames_pushed;
        }
        wake = sleeping;
    }
    if (wake) {
        work_ready.notify_one();
    }
}

bool PicaThread::CanRun() const {
    if (queue.empty()) {
        return false;
    }
    // Late mode runs a frame's work only once the next frame has ended too, unless waited for.
    return !late || waiting > 0 || queue.front().frame + 1 < frames_pushed;
}

void PicaThread::Loop() {
    Common::SetCurrentThreadName("PICA");
    Common::SetCurrentThreadPriority(Common::ThreadPriority::High); // Every frame waits for it.
    std::unique_lock lock{mutex};
    while (true) {
        if (!stop && !CanRun()) {
            sleeping = true;
            work_ready.wait(lock, [this] { return stop || CanRun(); });
            sleeping = false;
        }
        if (stop) {
            return;
        }
        Work work = std::move(queue.front());
        queue.pop_front();
        busy = true;
        lock.unlock();
        work.run();
        work.run = nullptr; // what it holds goes away outside the lock
        if (work.frame_end) {
            cpu_us.store(ThreadCpuMicroseconds(), std::memory_order_relaxed);
        }
        lock.lock();
        busy = false;
        if (work.frame_end) {
            ++frames_done;
        }
        if (queue.empty() || work.frame_end) {
            work_done.notify_all();
        }
    }
}

void PicaThread::WaitIdle() {
    if (!on || InThread()) {
        return;
    }
    std::unique_lock lock{mutex};
    TakePending();
    if (queue.empty() && !busy) {
        return;
    }
    ++waiting;
    waits.fetch_add(1, std::memory_order_relaxed);
    work_ready.notify_one();
    work_done.wait(lock, [this] { return queue.empty() && !busy; });
    --waiting;
}

bool PicaThread::IsIdle() {
    if (!on) {
        return true;
    }
    if (!pending.empty()) {
        return false;
    }
    std::scoped_lock lock{mutex};
    return queue.empty() && !busy;
}

void PicaThread::WaitFrames(u64 frames) {
    if (!on) {
        return;
    }
    std::unique_lock lock{mutex};
    work_done.wait(lock, [this, frames] { return frames_done + frames >= frames_pushed; });
}

PicaThread::Stats PicaThread::GetStats() const {
    return {jobs, waits.load(std::memory_order_relaxed), cpu_us.load(std::memory_order_relaxed)};
}

} // namespace VideoCore
