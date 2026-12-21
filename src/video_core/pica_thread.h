// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#pragma once

#include <atomic>
#include <condition_variable>
#include <deque>
#include <functional>
#include <mutex>
#include <thread>
#include <vector>
#include "common/common_types.h"

namespace VideoCore {

/// CPU time the calling thread has used, in microseconds. Waiting and sleeping don't count.
u64 ThreadCpuMicroseconds();

/// With HONEYBEE_PICA_CHECK: logs a renderer call made off the PICA thread while it works.
void CheckGpuOwner(const char* where);

enum class JobKind : u8 {
    Normal,   ///< Wakes the PICA thread
    Small,    ///< Waits, without waking it, for the next normal job or a wait (register writes)
    FrameEnd, ///< The swap that ends a frame
};

/**
 * Runs the GPU's work (draws, fills, copies, swaps) in order, on its own thread or, when off,
 * right away on the caller's. The caller is the emulation thread; it alone pushes work.
 *
 * Late mode is for testing: the thread holds back each frame's work until the next frame ends,
 * so anything that reads the GPU's results without waiting for them shows up every time.
 */
class PicaThread {
public:
    PicaThread(bool on, bool late);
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
    void Push(std::function<void()> work, JobKind kind = JobKind::Normal);

    /// Waits until everything pushed so far has run.
    void WaitIdle();

    /// True when everything pushed so far has run. Doesn't wait.
    bool IsIdle();

    /// Waits until at most `frames` frames are still pushed but not finished.
    void WaitFrames(u64 frames);

    /// For the thread log: jobs pushed, waits for the thread, and its CPU time at the end of its
    /// last frame
    struct Stats {
        u64 jobs;
        u64 waits;
        u64 cpu_us;
    };
    Stats GetStats() const;

private:
    struct Work {
        std::function<void()> run;
        u64 frame;
        bool frame_end;
    };

    void Loop();
    bool CanRun() const;
    void TakePending(); ///< With the lock held

    const bool on;
    const bool late;
    std::mutex mutex;
    std::condition_variable work_ready;
    std::condition_variable work_done;
    std::deque<Work> queue;
    std::vector<Work> pending; ///< Small jobs, only for the pushing thread, until the next push
    bool busy = false;
    bool sleeping = false; ///< The PICA thread waits for work
    bool stop = false;
    u32 waiting = 0;
    u64 frames_pushed = 0;
    u64 frames_done = 0;
    u64 jobs = 0; ///< Only for the pushing thread
    std::atomic<u64> waits{};
    std::atomic<u64> cpu_us{};
    std::thread thread;
};

} // namespace VideoCore
