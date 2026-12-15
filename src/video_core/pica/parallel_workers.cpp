// Copyright 2026 Honeybee Emulator Project
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include <algorithm>
#include <fmt/format.h>
#include "common/thread.h"
#include "video_core/pica/parallel_workers.h"

namespace Pica {

ParallelWorkers::ParallelWorkers(u32 num_workers) {
    threads.reserve(num_workers);
    for (u32 i = 0; i < num_workers; ++i) {
        threads.emplace_back([this, i](std::stop_token stop_token) {
            Common::SetCurrentThreadName(fmt::format("PicaVS{}", i).c_str());
            WorkerLoop(stop_token);
        });
    }
}

ParallelWorkers::~ParallelWorkers() {
    for (auto& thread : threads) {
        thread.request_stop();
    }
    work_cv.notify_all();
    threads.clear(); // Joins them while what they wait on still exists.
}

void ParallelWorkers::Work(Job& job) {
    for (;;) {
        const u32 chunk = job.next_chunk.fetch_add(1, std::memory_order_relaxed);
        if (chunk >= job.num_chunks) {
            return;
        }
        const u32 begin = chunk * job.chunk_size;
        const u32 end = std::min(begin + job.chunk_size, job.count);
        job.thunk(job.ctx, begin, end);
    }
}

void ParallelWorkers::Run(u32 count, u32 chunk_size, Thunk thunk, void* ctx) {
    if (count == 0) {
        return;
    }
    Job job{
        .thunk = thunk,
        .ctx = ctx,
        .count = count,
        .chunk_size = chunk_size,
        .num_chunks = (count + chunk_size - 1) / chunk_size,
        .next_chunk = 0,
    };
    {
        std::scoped_lock lock{mutex};
        current_job = &job;
        generation++;
    }
    work_cv.notify_all();

    Work(job);

    // Wait for workers still processing a chunk, then retract the job so that late wakers
    // never touch it after it goes out of scope.
    std::unique_lock lock{mutex};
    done_cv.wait(lock, [this] { return active_workers == 0; });
    current_job = nullptr;
}

void ParallelWorkers::WorkerLoop(std::stop_token stop_token) {
    u64 seen_generation = 0;
    while (true) {
        Job* job;
        {
            std::unique_lock lock{mutex};
            work_cv.wait(lock, stop_token,
                         [&] { return current_job != nullptr && generation != seen_generation; });
            if (stop_token.stop_requested()) {
                return;
            }
            seen_generation = generation;
            job = current_job;
            active_workers++;
        }

        Work(*job);

        {
            std::scoped_lock lock{mutex};
            active_workers--;
        }
        done_cv.notify_one();
    }
}

} // namespace Pica
