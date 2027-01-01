// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include <algorithm>
#include <cstdlib>
#include "common/apple_utils.h"
#include "common/logging/log.h"
#include "common/thread.h"
#include "video_core/perf_counters.h"
#include "video_core/renderer_metal/mtl_awake.h"

namespace Metal {

namespace {

constexpr double JobTime = 0.5; // Milliseconds: what the game draws waits for one at the most.

constexpr const char* Source = R"(
#include <metal_stdlib>
using namespace metal;
kernel void awake(constant uint& rounds [[buffer(0)]], device float* result [[buffer(1)]],
                  uint id [[thread_position_in_grid]]) {
    float4 value = float4(id) * 0.001f + float4(0.1f, 0.2f, 0.3f, 0.4f);
    for (uint i = 0; i < rounds; ++i) {
        value = fma(value, value.yzwx, float4(0.11f)) * 0.5f;
    }
    if (value.x + value.y == 12345.0f) { // Never, but the GPU can't know.
        result[0] = value.z;
    }
}
)";

} // Anonymous namespace

GpuAwake::GpuAwake(Device& device_, const Scheduler& scheduler_)
    : device{device_}, scheduler{scheduler_} {
    // For tests: HONEYBEE_GPU_AWAKE=1 does it before scenes, 2 whenever the GPU has little to do,
    // with longer jobs. Off without it: short jobs didn't make the GPU faster.
    mode = Mode::Off;
    if (const char* value = std::getenv("HONEYBEE_GPU_AWAKE")) {
        mode = *value == '1' ? Mode::Scenes : *value == '2' ? Mode::Always : Mode::Off;
    }
    last_bytes = VideoCore::g_perf_counters.file_bytes.load(std::memory_order_relaxed);
    if (mode != Mode::Off) {
        thread = std::thread{[this] { Loop(); }};
    }
}

GpuAwake::~GpuAwake() {
    if (!thread.joinable()) {
        return;
    }
    {
        std::scoped_lock lock{mutex};
        stop = true;
    }
    changed.notify_one();
    thread.join();
}

bool GpuAwake::ExpectsScene() {
    constexpr double Kept = 0.95;             // Each picture: a second ago counts for little.
    constexpr double ALot = 1024.0 * 1024.0; // Music and voices read less.
    constexpr u32 After = 45;                 // Scenes begin a while after the last of it.
    const u64 bytes = VideoCore::g_perf_counters.file_bytes.load(std::memory_order_relaxed);
    recent_bytes = recent_bytes * Kept + static_cast<double>(bytes - last_bytes);
    last_bytes = bytes;
    if (recent_bytes > ALot) {
        frames_left = After;
    } else if (frames_left > 0) {
        --frames_left;
    }
    return frames_left > 0;
}

void GpuAwake::NextFrame() {
    if (mode == Mode::Off) {
        return;
    }
    if (constexpr u32 HeatCheck = 30; frame++ % HeatCheck == 0) {
        is_cool = AppleUtils::HeatLevel() == 0;
    }
    const bool expects = ExpectsScene();
    if (!is_cool || (!expects && mode != Mode::Always)) {
        return;
    }
    {
        // A little longer than a picture takes
        std::scoped_lock lock{mutex};
        until = std::chrono::steady_clock::now() + std::chrono::milliseconds{50};
    }
    changed.notify_one();
}

bool GpuAwake::Work(id<MTLCommandQueue> queue, id<MTLComputePipelineState> state,
                    id<MTLBuffer> result) {
    @autoreleasepool {
        id<MTLCommandBuffer> commands = [queue commandBuffer];
        id<MTLComputeCommandEncoder> encoder = [commands computeCommandEncoder];
        [encoder setComputePipelineState:state];
        [encoder setBytes:&rounds length:sizeof(rounds) atIndex:0];
        [encoder setBuffer:result offset:0 atIndex:1];
        [encoder dispatchThreads:MTLSizeMake(4096, 1, 1)
            threadsPerThreadgroup:MTLSizeMake(64, 1, 1)];
        [encoder endEncoding];
        [commands commit];
        [commands waitUntilCompleted];
        if (commands.status != MTLCommandBufferStatusCompleted) {
            return false;
        }
        const double time = (commands.GPUEndTime - commands.GPUStartTime) * 1e3;
        VideoCore::Bump(VideoCore::g_perf_counters.awake_us, static_cast<u64>(time * 1e3));
        if (time > 0.0) {
            const double job_time = mode == Mode::Always ? 3.0 : JobTime;
            const double wanted = rounds * std::clamp(job_time / time, 0.5, 2.0);
            rounds = static_cast<u32>(std::clamp(wanted, 100.0, 1000000.0));
        }
        return true;
    }
}

void GpuAwake::Loop() {
    Common::SetCurrentThreadName("GpuAwake");
    id<MTLCommandQueue> queue = nil;
    id<MTLComputePipelineState> state = nil;
    id<MTLBuffer> result = nil;
    @autoreleasepool {
        id<MTLLibrary> library = MakeLibrary(device.Get(), "awake", Source);
        id<MTLFunction> function = [library newFunctionWithName:@"awake"];
        if (function) {
            state = [device.Get() newComputePipelineStateWithFunction:function error:nil];
        }
        // Its own queue: the game's work doesn't wait for a turn behind it.
        queue = [device.Get() newCommandQueue];
        result = [device.Get() newBufferWithLength:16 options:MTLResourceStorageModePrivate];
    }
    if (!state || !queue || !result) {
        LOG_ERROR(Render, "Metal: nothing to keep the GPU awake with");
        return;
    }
    std::unique_lock lock{mutex};
    while (true) {
        changed.wait(lock, [this] { return stop || std::chrono::steady_clock::now() < until; });
        if (stop) {
            return;
        }
        lock.unlock();
        // While it has the game's work, it's awake anyway.
        const bool is_busy = !scheduler.IsFree(scheduler.LastSent());
        if (is_busy || !Work(queue, state, result)) {
            std::this_thread::sleep_for(std::chrono::microseconds{300});
        }
        lock.lock();
    }
}

} // namespace Metal
