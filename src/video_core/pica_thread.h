// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#pragma once

#include <atomic>
#include <chrono>
#include <condition_variable>
#include <deque>
#include <functional>
#include <memory>
#include <mutex>
#include <thread>
#include <vector>
#include "common/common_types.h"
#include "video_core/pica/waiting_list.h"

namespace VideoCore {

enum class JobKind : u8 {
    Normal,   ///< Wakes the PICA thread
    Small,    ///< Waits, without waking it, for the next normal job or a wait (register writes)
    FrameEnd, ///< The swap that ends a frame; never held back
    Ahead,    ///< Small, but never held back: what the next swap shows
    First,    ///< Runs before all others and is never held back: it only prepares something.
};

/**
 * Runs the GPU's work (draws, fills, copies, swaps) in order, on its own thread or, when off,
 * right away on the caller's. The caller is the emulation thread; it alone pushes work.
 */
class PicaThread {
public:
    explicit PicaThread(bool on);
    ~PicaThread();

    bool IsOn() const {
        return on;
    }

    std::thread::id Id() const {
        return thread.get_id();
    }

    /// True on the PICA thread itself
    bool InThread() const {
        return on && std::this_thread::get_id() == thread.get_id();
    }

    /// Queues work, to run in order. Only the emulation thread pushes.
    /// @param list The command list it runs, if it does
    void Push(std::function<void()> work, JobKind kind = JobKind::Normal,
              std::shared_ptr<const Pica::WaitingList> list = {});

    /// Lets the small jobs pushed so far run now.
    void StartSmall();

    /// The lists that wait to run before the end of the current frame. Returns whether that has
    /// been pushed, too.
    bool GetWaitingLists(Pica::WaitingLists& out);

    /// Keeps back everything pushed from now on, but for the swaps, until Unpark.
    void Park();
    void Unpark();
    /// Whether the calling thread keeps work back.
    bool ParkedHere() const {
        return parker.load(std::memory_order_relaxed) == std::this_thread::get_id();
    }

    /// Waits until everything pushed so far has run (with nothing kept back).
    void WaitIdle();

    /// The number the next work pushed gets. They're in order, and none is 0.
    u64 NextNumber() const {
        return last_number + 1;
    }
    /// Like WaitIdle. Returns how many microseconds it still waited after the work with that
    /// number was done.
    u64 WaitIdleAfter(u64 number);

    /// True when everything pushed so far has run. Doesn't wait.
    bool IsIdle();

    /// Waits until at most `frames` frames are still pushed but not finished.
    void WaitFrames(u64 frames);

private:
    struct Work {
        std::function<void()> run;
        bool frame_end;
        std::shared_ptr<const Pica::WaitingList> list{};
        u64 number = 0;
    };

    void Loop();
    void TakePending(); ///< With the lock held

    const bool on;
    std::mutex mutex;
    std::condition_variable work_ready;
    std::condition_variable work_done;
    std::deque<Work> queue;
    std::vector<Work> pending; ///< Small jobs, only for the pushing thread, until the next push
    bool parked = false; ///< Only for the pushing thread, as its work
    std::atomic<std::thread::id> parker{}; ///< That thread, while it's parked
    std::vector<Work> parked_work;
    u64 last_number = 0;          ///< Only for the pushing thread
    u64 running = 0;              ///< The number of the work that runs now
    u64 watched = 0;              ///< WaitIdleAfter's
    std::chrono::steady_clock::time_point watched_done{};
    bool busy = false;
    bool sleeping = false; ///< The PICA thread waits for work
    bool warm_up = false;  ///< It should warm up while it does (Common::WarmUp)
    std::chrono::steady_clock::time_point last_wait_end{}; ///< Of WaitFrames, on its thread

    /// Waits like WaitFrames, with a warm-up right before the wait should end.
    template <typename Done>
    void WarmUpBefore(std::unique_lock<std::mutex>& lock, const Done& done);
    bool stop = false;
    u64 frames_pushed = 0;
    u64 frames_done = 0;
    std::thread thread;
};

} // namespace VideoCore
