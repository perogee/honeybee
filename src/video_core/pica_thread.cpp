// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include <utility>
#include "common/fast_cores.h"
#include "common/thread.h"
#include "video_core/perf_counters.h"
#include "video_core/pica_thread.h"

#ifdef __APPLE__
#include <time.h>
#endif

namespace VideoCore {

namespace {
/// Adds the CPU time this thread used since the last call.
void CountCpuTime() {
#ifdef __APPLE__
    if (!PerfLogEnabled()) {
        return;
    }
    thread_local u64 counted = 0;
    const u64 now = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) / 1000;
    Bump(g_perf_counters.pica_thread_cpu_us, now - counted);
    counted = now;
#endif
}
} // namespace

PicaThread::PicaThread(bool on_) : on{on_} {
    if (on) {
        thread = std::thread([this] { Loop(); });
        Common::FastCores::SetDrawingWarmUp([this] {
            {
                std::scoped_lock lock{mutex};
                warm_up = true;
            }
            work_ready.notify_one();
        });
    }
}

PicaThread::~PicaThread() {
    if (!on) {
        return;
    }
    Common::FastCores::SetDrawingWarmUp({});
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
    const bool frame_end = kind == JobKind::FrameEnd;
    if (parked && !frame_end && kind != JobKind::Ahead) {
        parked_work.push_back({std::move(work), false});
        return;
    }
    if (kind == JobKind::Small || kind == JobKind::Ahead) {
        pending.push_back({std::move(work), false});
        return;
    }
    bool wake;
    {
        std::scoped_lock lock{mutex};
        TakePending();
        queue.push_back({std::move(work), frame_end});
        if (frame_end) {
            ++frames_pushed;
        }
        wake = sleeping;
    }
    if (wake) {
        work_ready.notify_one();
    }
}

void PicaThread::Park() {
    parked = on;
}

void PicaThread::Unpark() {
    parked = false;
    if (parked_work.empty()) {
        return;
    }
    bool wake;
    {
        std::scoped_lock lock{mutex};
        TakePending();
        for (Work& work : parked_work) {
            queue.push_back(std::move(work));
        }
        wake = sleeping;
    }
    parked_work.clear();
    if (wake) {
        work_ready.notify_one();
    }
}

void PicaThread::Loop() {
    Common::SetCurrentThreadName("PICA");
    Common::SetCurrentThreadPriority(Common::ThreadPriority::High); // Every frame waits for it.
    Common::FastCores::AskFor();
    std::unique_lock lock{mutex};
    while (true) {
        if (!stop && queue.empty()) {
            lock.unlock();
            Common::FastCores::ExerciseUntil([this] {
                std::scoped_lock inner{mutex};
                return stop || !queue.empty();
            });
            lock.lock();
            sleeping = queue.empty();
            work_ready.wait(lock, [this] { return stop || !queue.empty() || warm_up; });
            sleeping = false;
            if (std::exchange(warm_up, false) && !stop && queue.empty()) {
                lock.unlock();
                Common::FastCores::WarmUpUntil([this] {
                    std::scoped_lock inner{mutex};
                    return stop || !queue.empty();
                });
                lock.lock();
                continue;
            }
        }
        if (stop) {
            return;
        }
        Work work = std::move(queue.front());
        queue.pop_front();
        busy = true;
        lock.unlock();
        work.run();
        work.run = nullptr; // What it holds goes away outside the lock.
        if (work.frame_end) {
            CountCpuTime();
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
    work_ready.notify_one();
    work_done.wait(lock, [this] { return queue.empty() && !busy; });
}

bool PicaThread::IsIdle() {
    if (!on) {
        return true;
    }
    if (!pending.empty() || !parked_work.empty()) {
        return false;
    }
    std::scoped_lock lock{mutex};
    return queue.empty() && !busy;
}

void PicaThread::WaitFrames(u64 frames) {
    if (!on) {
        return;
    }
    Common::FastCores::ExerciseUntil([this, frames] {
        std::scoped_lock lock{mutex};
        return frames_done + frames >= frames_pushed;
    });
    std::unique_lock lock{mutex};
    const auto done = [this, frames] { return frames_done + frames >= frames_pushed; };
    if (Common::FastCores::ByQueen()) {
        WarmUpBefore(lock, done);
    }
    work_done.wait(lock, done);
}

template <typename Done>
void PicaThread::WarmUpBefore(std::unique_lock<std::mutex>& lock, const Done& done) {
    using namespace std::chrono_literals;
    using Clock = std::chrono::steady_clock;
    // The display sets the pace, so this wait should end a refresh after the last one did. The
    // longer a sleep, the later it can end, so the last ones are short.
    const auto start = last_wait_end + 16667us - Common::FastCores::Left();
    while (!done()) {
        const auto left = start - Clock::now();
        if (left <= 200us) {
            break;
        }
        work_done.wait_for(lock, left * 2 / 3, done);
    }
    if (!done()) {
        lock.unlock();
        Common::FastCores::WarmUpUntil([this, &done] {
            std::scoped_lock inner{mutex};
            return done();
        });
        lock.lock();
        work_done.wait(lock, done);
    }
    last_wait_end = Clock::now();
}

} // namespace VideoCore
