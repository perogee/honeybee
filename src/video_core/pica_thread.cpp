// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include <algorithm>
#include <utility>
#include "common/thread.h"
#include "common/warm_up.h"
#include "video_core/pica_thread.h"

namespace VideoCore {

PicaThread::PicaThread(bool on_) : on{on_} {
    if (on) {
        thread = std::thread([this] { Loop(); });
        Common::WarmUp::SetDrawingStart([this] {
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
    Common::WarmUp::SetDrawingStart({});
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

void PicaThread::Push(std::function<void()> work, JobKind kind,
                      std::shared_ptr<const Pica::WaitingList> list) {
    if (!on) {
        work();
        return;
    }
    if (kind == JobKind::First) {
        bool wake_first;
        {
            std::scoped_lock lock{mutex};
            queue.push_front({std::move(work), false});
            wake_first = sleeping;
        }
        if (wake_first) {
            work_ready.notify_one();
        }
        return;
    }
    const u64 number = ++last_number;
    const bool frame_end = kind == JobKind::FrameEnd;
    if (parked && !frame_end && kind != JobKind::Ahead) {
        parked_work.push_back({std::move(work), false, std::move(list), number});
        return;
    }
    if (kind == JobKind::Small || kind == JobKind::Ahead) {
        pending.push_back({std::move(work), false, {}, number});
        return;
    }
    bool wake;
    {
        std::scoped_lock lock{mutex};
        TakePending();
        queue.push_back({std::move(work), frame_end, std::move(list), number});
        if (frame_end) {
            ++frames_pushed;
        }
        wake = sleeping;
    }
    if (wake) {
        work_ready.notify_one();
    }
}

void PicaThread::StartSmall() {
    if (pending.empty()) {
        return;
    }
    bool wake;
    {
        std::scoped_lock lock{mutex};
        TakePending();
        wake = sleeping;
    }
    if (wake) {
        work_ready.notify_one();
    }
}

bool PicaThread::GetWaitingLists(Pica::WaitingLists& out) {
    std::scoped_lock lock{mutex};
    for (const Work& work : queue) {
        if (work.frame_end) {
            return true;
        }
        if (work.list) {
            out.push_back(work.list);
        }
    }
    return false;
}

void PicaThread::Park() {
    if (on && !parked) {
        parked = true;
        parker.store(std::this_thread::get_id(), std::memory_order_relaxed);
    }
}

void PicaThread::Unpark() {
    parked = false;
    parker.store({}, std::memory_order_relaxed);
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
    std::unique_lock lock{mutex};
    while (true) {
        if (!stop && queue.empty()) {
            sleeping = true;
            work_ready.wait(lock, [this] { return stop || !queue.empty() || warm_up; });
            sleeping = false;
            if (std::exchange(warm_up, false) && !stop && queue.empty()) {
                lock.unlock();
                Common::WarmUp::RunUntil([this] {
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
        running = work.number;
        lock.unlock();
        work.run();
        work.run = nullptr; // What it holds goes away outside the lock.
        work.list = nullptr;
        lock.lock();
        busy = false;
        running = 0;
        if (watched != 0 && work.number == watched) {
            watched_done = std::chrono::steady_clock::now();
        }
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

u64 PicaThread::WaitIdleAfter(u64 number) {
    if (!on || InThread()) {
        return 0;
    }
    using Clock = std::chrono::steady_clock;
    const auto start = Clock::now();
    {
        std::scoped_lock lock{mutex};
        TakePending();
        const bool waits = number != 0 && (running == number ||
                                           std::ranges::any_of(queue, [number](const Work& work) {
                                               return work.number == number;
                                           }));
        watched = waits ? number : 0;
        watched_done = start;
    }
    WaitIdle();
    std::scoped_lock lock{mutex};
    watched = 0;
    return static_cast<u64>(
        std::chrono::duration_cast<std::chrono::microseconds>(Clock::now() - watched_done).count());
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
    std::unique_lock lock{mutex};
    const auto done = [this, frames] { return frames_done + frames >= frames_pushed; };
    if (Common::WarmUp::IsOn()) {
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
    const auto start = last_wait_end + 16667us - Common::WarmUp::Left();
    while (!done()) {
        const auto left = start - Clock::now();
        if (left <= 200us) {
            break;
        }
        work_done.wait_for(lock, left * 2 / 3, done);
    }
    if (!done()) {
        lock.unlock();
        Common::WarmUp::RunUntil([this, &done] {
            std::scoped_lock inner{mutex};
            return done();
        });
        lock.lock();
        work_done.wait(lock, done);
    }
    last_wait_end = Clock::now();
}

} // namespace VideoCore
