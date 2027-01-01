// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#pragma once

#include <atomic>
#include <chrono>
#include <condition_variable>
#include <memory>
#include <mutex>
#include <thread>
#include "video_core/renderer_metal/mtl_common.h"

namespace Metal {

/**
 * Queen's alarm clock for the GPU. It slows down when there's little to do, and a scene that begins
 * all at once is then drawn several times slower than the pictures after it. iOS can't be asked for
 * a faster GPU, but it gets faster with work: so while the game reads a lot from its files, as
 * before new scenes, and the GPU has nothing else to do, it gets small jobs that draw nothing.
 */
class GpuAwake {
public:
    GpuAwake(Device& device, const Scheduler& scheduler);
    ~GpuAwake();

    /// A picture is done. The jobs end by themselves when this isn't called anymore.
    void NextFrame();

private:
    enum class Mode { Off, Scenes, Always };

    bool ExpectsScene();
    void Loop();
    /// One job, waited for. Returns false if the GPU didn't do it.
    bool Work(id<MTLCommandQueue> queue, id<MTLComputePipelineState> state, id<MTLBuffer> result);

    Device& device;
    const Scheduler& scheduler;
    Mode mode = Mode::Scenes;

    u64 last_bytes = 0;
    double recent_bytes = 0.0; ///< Older ones count less.
    u32 frames_left = 0;
    u32 frame = 0;
    bool is_cool = true;

    std::mutex mutex;
    std::condition_variable changed;
    std::chrono::steady_clock::time_point until{}; ///< Works up to then
    bool stop = false;
    u32 rounds = 2000; ///< Of a job, so that it takes about JobTime
    std::thread thread;
};

} // namespace Metal
