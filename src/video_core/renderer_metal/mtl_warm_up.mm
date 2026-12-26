// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include <atomic>
#include <chrono>
#include "common/fast_cores.h"
#include "common/logging/log.h"
#include "video_core/perf_counters.h"
#include "video_core/renderer_metal/mtl_warm_up.h"

namespace Metal {

namespace {

/// Always the same work, so the time it takes shows the GPU's speed.
constexpr const char* Source = R"(
#include <metal_stdlib>
using namespace metal;
kernel void warm_up(device float* out [[buffer(0)]], uint id [[thread_position_in_grid]]) {
    float x = float(id) * 0.001f;
    for (uint i = 0; i < 16000; ++i) {
        x = fma(x, 0.999f, 0.5f);
    }
    out[id] = x;
}
)";
constexpr u32 Threads = 32768;
/// Pieces handed over at a time, so the GPU doesn't idle between them
constexpr u32 PiecesAhead = 2;
/// Frames in a row it goes on for: a game that draws little for longer isn't changing scenes.
constexpr u32 MaxFrames = 6;
/// The longest without the game's work
constexpr std::chrono::milliseconds Limit{20};
/// Games that draw fewer than this in a frame don't need it.
constexpr float MinUsualDraws = 64.0f;

} // namespace

struct WarmUp::Shared {
    id<MTLCommandQueue> queue;
    id<MTLComputePipelineState> pipeline;
    id<MTLBuffer> result;
    std::atomic<bool> on{false};
    std::atomic<u32> pieces{0}; ///< Under way
    std::atomic<s64> end{0}; ///< steady_clock's count
};

WarmUp::WarmUp(Device& device, Scheduler& scheduler) {
    if (!Common::FastCores::WarmsUpGraphics()) {
        return;
    }
    @autoreleasepool {
        id<MTLDevice> dev = device.Get();
        NSError* error = nil;
        id<MTLLibrary> library = [dev newLibraryWithSource:@(Source) options:nil error:&error];
        id<MTLFunction> function = [library newFunctionWithName:@"warm_up"];
        id<MTLComputePipelineState> pipeline =
            function ? [dev newComputePipelineStateWithFunction:function error:&error] : nil;
        if (!pipeline) {
            LOG_ERROR(Render, "Metal: no warm-up: {}",
                      error ? error.localizedDescription.UTF8String : "");
            return;
        }
        shared = std::make_shared<Shared>();
        shared->queue = [dev newCommandQueue];
        shared->pipeline = pipeline;
        shared->result = [dev newBufferWithLength:Threads * sizeof(float)
                                          options:MTLResourceStorageModePrivate];
    }
    scheduler.AddOnSubmit([state = shared](id<MTLCommandBuffer>) { state->on = false; });
}

WarmUp::~WarmUp() {
    if (shared) {
        shared->on = false;
    }
}

void WarmUp::Next(const std::shared_ptr<Shared>& shared) {
    if (!shared->on.load(std::memory_order_relaxed) ||
        std::chrono::steady_clock::now().time_since_epoch().count() >= shared->end) {
        return;
    }
    ++shared->pieces;
    @autoreleasepool {
        id<MTLCommandBuffer> buffer = [shared->queue commandBuffer];
        id<MTLComputeCommandEncoder> encoder = [buffer computeCommandEncoder];
        [encoder setComputePipelineState:shared->pipeline];
        [encoder setBuffer:shared->result offset:0 atIndex:0];
        [encoder dispatchThreads:MTLSizeMake(Threads, 1, 1)
            threadsPerThreadgroup:MTLSizeMake(shared->pipeline.threadExecutionWidth, 1, 1)];
        [encoder endEncoding];
        const std::shared_ptr<Shared> state = shared;
        [buffer addCompletedHandler:^(id<MTLCommandBuffer> done) {
          auto& counters = VideoCore::g_perf_counters;
          VideoCore::Bump(counters.gpu_warmups);
          VideoCore::Bump(counters.gpu_warmup_us,
                          static_cast<u64>((done.GPUEndTime - done.GPUStartTime) * 1e6));
          --state->pieces;
          Next(state);
        }];
        [buffer commit];
    }
}

void WarmUp::OnFrame() {
    if (!shared) {
        return;
    }
    const u64 all = VideoCore::g_perf_counters.draws.load(std::memory_order_relaxed);
    const float draws = static_cast<float>(all - last_draws);
    last_draws = all;
    if (usual_draws < MinUsualDraws || draws * 4.0f >= usual_draws) {
        usual_draws += (draws - usual_draws) * 0.1f;
        frames = 0;
        return;
    }
    if (++frames > MaxFrames) {
        usual_draws = draws; // Little is the usual now.
        return;
    }
    if (!Common::FastCores::MayWarmUpGraphics()) {
        return;
    }
    shared->end =
        (std::chrono::steady_clock::now().time_since_epoch() +
         std::chrono::duration_cast<std::chrono::steady_clock::duration>(Limit))
            .count();
    shared->on = true;
    // Pieces still under way are followed by others on their own.
    for (u32 i = shared->pieces; i < PiecesAhead; ++i) {
        Next(shared);
    }
}

} // namespace Metal
