// Copyright 2026 Honeybee Emulator Project
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#pragma once

#include <atomic>
#include <condition_variable>
#include <mutex>
#include <thread>
#include <vector>
#include "common/common_types.h"

namespace Pica {

/**
 * Small persistent fork-join pool. ParallelFor splits [0, count) into chunks that are processed
 * by the worker threads and the calling thread, and returns once every chunk is done.
 * Only one ParallelFor may run at a time (it is called from the emulation thread).
 */
class ParallelWorkers {
public:
    explicit ParallelWorkers(u32 num_workers);
    ~ParallelWorkers();

    ParallelWorkers(const ParallelWorkers&) = delete;
    ParallelWorkers& operator=(const ParallelWorkers&) = delete;

    /// Number of threads (including the caller) that take part in ParallelFor.
    u32 Concurrency() const {
        return static_cast<u32>(threads.size()) + 1;
    }

    template <typename Func>
    void ParallelFor(u32 count, u32 chunk_size, Func&& func) {
        const auto thunk = [](void* ctx, u32 begin, u32 end) {
            (*static_cast<std::remove_reference_t<Func>*>(ctx))(begin, end);
        };
        Run(count, chunk_size, thunk, &func);
    }

private:
    using Thunk = void (*)(void*, u32, u32);

    struct Job {
        Thunk thunk;
        void* ctx;
        u32 count;
        u32 chunk_size;
        u32 num_chunks;
        std::atomic<u32> next_chunk;
    };

    void Run(u32 count, u32 chunk_size, Thunk thunk, void* ctx);
    static void Work(Job& job);
    void WorkerLoop(std::stop_token stop_token);

    std::vector<std::jthread> threads;
    std::mutex mutex;
    std::condition_variable_any work_cv;
    std::condition_variable done_cv;
    Job* current_job{};
    u64 generation{};
    u32 active_workers{};
};

} // namespace Pica
