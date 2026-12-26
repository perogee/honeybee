// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#pragma once

#include <memory>
#include <string>
#include "video_core/renderer_metal/mtl_common.h"

namespace Metal {

/**
 * Testing aid: with HONEYBEE_RECORD=<path without extension>, records every picture.
 *
 * <path>.mov is a video in which each picture stands alone. A picture's time in it is its number in
 * the frame log over 60, also when it came late. <path>.csv has a hash of each picture from before
 * the video compressed it, to tell whether two runs drew exactly the same.
 *
 * The drawing thread never waits for the video encoder, which leaves out pictures when it falls too
 * far behind (they're missing from both files). With HONEYBEE_METAL_SYNC=1 it does wait.
 */
class Recorder {
public:
    /// Null without HONEYBEE_RECORD, or when the video can't be made.
    static std::unique_ptr<Recorder> Create(Device& device, Scheduler& scheduler, u32 width,
                                            u32 height);
    ~Recorder();

    /// The texture to draw the next picture into, or nil when it's left out.
    id<MTLTexture> Begin();

    /// The picture is drawn: it goes to the video once the GPU has made it.
    void End(u64 frame);

private:
    struct Output;

    Recorder(Device& device, Scheduler& scheduler);

    Device& device;
    Scheduler& scheduler;
    std::shared_ptr<Output> output;
    id<MTLComputePipelineState> hash_pipeline;
    id<MTLTexture> texture;
    void* pixels = nullptr;        ///< The CVPixelBuffer of `texture`
    void* cache_texture = nullptr; ///< And its CVMetalTexture
};

} // namespace Metal
