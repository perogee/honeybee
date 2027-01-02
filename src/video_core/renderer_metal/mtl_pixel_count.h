// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#pragma once

#include <deque>
#include <utility>
#include <vector>
#import <Metal/Metal.h>
#include "common/common_types.h"
#include "video_core/renderer_metal/mtl_common.h"

namespace Metal {

/// Has the GPU count how many pixels of a draw pass the depth and stencil tests.
class PixelCounter {
public:
    PixelCounter(Device& device_, Scheduler& scheduler_) : device{device_}, scheduler{scheduler_} {}

    /// Before a pass whose draws may be counted begins
    void Attach(MTLRenderPassDescriptor* pass) {
        const u64 tick = scheduler.CurrentTick();
        if (ticks.empty() || ticks.back().tick != tick) {
            id<MTLBuffer> buffer = nil;
            if (free.empty()) {
                buffer = [device.Get() newBufferWithLength:MostDraws * sizeof(u64)
                                                   options:MTLResourceStorageModeShared];
            } else {
                buffer = free.back();
                free.pop_back();
            }
            ticks.push_back({tick, buffer, {}});
        }
        pass.visibilityResultBuffer = ticks.back().counts;
    }

    /// The next draws are counted together, until End.
    /// @param config What they're known by
    /// @param pixels Those they could cover
    void Begin(id<MTLRenderCommandEncoder> encoder, u64 config, double pixels) {
        if (ticks.empty() || ticks.back().tick != scheduler.CurrentTick() ||
            ticks.back().draws.size() >= MostDraws) {
            return;
        }
        auto& draws = ticks.back().draws;
        [encoder setVisibilityResultMode:MTLVisibilityResultModeCounting
                                  offset:draws.size() * sizeof(u64)];
        draws.push_back({config, pixels});
        counting = true;
    }

    void End(id<MTLRenderCommandEncoder> encoder) {
        if (std::exchange(counting, false)) {
            [encoder setVisibilityResultMode:MTLVisibilityResultModeDisabled offset:0];
        }
    }

    /// Gives the counts the GPU is done with: take(config, pixels they could cover, pixels).
    template <typename Take>
    void Collect(Take&& take) {
        while (!ticks.empty() && scheduler.IsFree(ticks.front().tick)) {
            const Tick& tick = ticks.front();
            const auto* const counts = static_cast<const u64*>(tick.counts.contents);
            for (std::size_t i = 0; i < tick.draws.size(); ++i) {
                take(tick.draws[i].config, tick.draws[i].pixels, static_cast<double>(counts[i]));
            }
            free.push_back(tick.counts);
            ticks.pop_front();
        }
    }

private:
    static constexpr std::size_t MostDraws = 8191; ///< As far as Metal can write into a buffer

    struct Draw {
        u64 config;
        double pixels;
    };
    struct Tick {
        u64 tick;
        id<MTLBuffer> counts;
        std::vector<Draw> draws;
    };

    Device& device;
    Scheduler& scheduler;
    std::deque<Tick> ticks; ///< Not known to be finished
    std::vector<id<MTLBuffer>> free;
    bool counting = false;
};

} // namespace Metal
