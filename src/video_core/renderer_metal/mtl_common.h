// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#pragma once

// The Metal backend's own headers are only for Objective-C++ (.mm) files.
#ifndef __OBJC__
#error "Metal backend headers need Objective-C++"
#endif

#import <Metal/Metal.h>
#import <QuartzCore/CAMetalLayer.h>

#include <array>
#include <atomic>
#include <chrono>
#include <cstdlib>
#include <functional>
#include <memory>
#include <source_location>
#include <span>
#include <string>
#include <unordered_map>
#include <vector>
#include "common/common_types.h"
#include "common/logging/log.h"
#include "video_core/custom_textures/custom_format.h"
#include "video_core/rasterizer_cache/pixel_format.h"

namespace Metal {

/// How a 3DS pixel format is kept in a Metal texture.
struct FormatTraits {
    MTLPixelFormat native = MTLPixelFormatInvalid;
    bool needs_conversion = false; ///< The texture codec converts it (see Vulkan's traits).
    bool is_depth = false;
    bool has_stencil = false;
    u32 bytes_per_pixel = 0; ///< In the texture (staging data for depth-stencil uses 5).
};

/// The Metal device and its queue, and how the 3DS's formats map to Metal's.
class Device {
public:
    Device();
    ~Device();

    id<MTLDevice> Get() const {
        return device;
    }

    id<MTLCommandQueue> Queue() const {
        return queue;
    }

    const FormatTraits& GetTraits(VideoCore::PixelFormat format) const;
    const FormatTraits& GetTraits(VideoCore::CustomPixelFormat format) const;

    /// Most anisotropy the samplers use (what MoltenVK reported to the Vulkan backend).
    u32 MaxAnisotropy() const {
        return 16;
    }

private:
    id<MTLDevice> device;
    id<MTLCommandQueue> queue;
    std::array<FormatTraits, VideoCore::PIXEL_FORMAT_COUNT> format_table{};
    std::array<FormatTraits, 10> custom_table{};
    FormatTraits null_traits{};
};

/**
 * HONEYBEE_METAL_SLOW_LOG=1: logs any of these scopes that keeps the CPU 10 ms or more, to find
 * what a stall is. Nested ones each log. Off, it's one check.
 */
class SlowScope {
public:
    explicit SlowScope(const char* what_) : what{what_} {
        if (Enabled()) {
            start = std::chrono::steady_clock::now();
        }
    }
    ~SlowScope() {
        if (!Enabled()) {
            return;
        }
        const double ms = std::chrono::duration<double, std::milli>(
                              std::chrono::steady_clock::now() - start)
                              .count();
        if (ms >= 10.0) {
            LOG_INFO(Render, "Metal slow: {} took {:.1f} ms", what, ms);
        }
    }
    SlowScope(const SlowScope&) = delete;
    SlowScope& operator=(const SlowScope&) = delete;

    static bool Enabled() {
        static const bool on = [] {
            const char* value = std::getenv("HONEYBEE_METAL_SLOW_LOG");
            return value && *value == '1';
        }();
        return on;
    }

private:
    const char* what;
    std::chrono::steady_clock::time_point start{};
};

/**
 * Hands work to the GPU: one command buffer at a time, with one encoder open in it. Each command
 * buffer gets a tick when it starts; the GPU's tick says which of them it has finished.
 */
class Scheduler {
public:
    explicit Scheduler(Device& device);
    ~Scheduler();

    /// The command buffer being recorded, started if there's none.
    id<MTLCommandBuffer> CommandBuffer();

    /// Where a call came from: with HONEYBEE_METAL_PASS_LOG=1, what ended each render pass.
    using Where = std::source_location;

    /// A blit encoder in the current command buffer (ends a render or compute encoder).
    id<MTLBlitCommandEncoder> BlitEncoder(Where where = Where::current());

    /// A compute encoder in the current command buffer.
    id<MTLComputeCommandEncoder> ComputeEncoder(Where where = Where::current());

    /// Starts a render encoder (ending whatever encoder was open).
    id<MTLRenderCommandEncoder> BeginRender(MTLRenderPassDescriptor* pass,
                                            Where where = Where::current());

    /// The render encoder that is open, if one is.
    id<MTLRenderCommandEncoder> RenderEncoder() const {
        return render_encoder;
    }

    /// Ends whichever encoder is open. Called before every encoder change.
    void EndEncoding(Where where = Where::current());

    /// Called right before a render encoder ends (the render manager forgets its pass).
    void SetOnEndRender(std::function<void()> callback) {
        on_end_render = std::move(callback);
    }

    /// Hands the current command buffer to the GPU.
    void Flush(Where where = Where::current());

    /// Hands it over and waits until the GPU has done everything so far.
    void Finish(Where where = Where::current());

    /// Waits until the GPU is past a tick (handing it over first if it's the current one).
    void Wait(u64 tick, Where where = Where::current());
    /// The same, running meanwhile every half millisecond or so.
    void WaitWhile(u64 tick, const std::function<void()>& meanwhile,
                   Where where = Where::current());

    /// Once per frame shown: HONEYBEE_METAL_PASS_LOG=1 logs the render passes per frame and what
    /// ended them, every few hundred frames.
    void FrameDone();

    /// The tick of the command buffer being recorded.
    u64 CurrentTick() const {
        return current_tick;
    }

    /// The newest tick the GPU has finished.
    u64 GpuTick() const {
        return gpu_tick.load(std::memory_order_acquire);
    }

    bool IsFree(u64 tick) const {
        return GpuTick() >= tick;
    }

    /// A clear of a whole texture (level 0, slice 0).
    struct Clear {
        id<MTLTexture> texture;
        bool depth = false;   ///< Else color
        bool stencil = false; ///< With the depth
        MTLClearColor color{};
        double depth_value = 0.0;
        u32 stencil_value = 0;
        bool whole = true;          ///< Else only the rectangle
        std::array<u32, 4> rect{};  ///< Left, top, right, bottom (Common::Rectangle's order)
    };

    /// Draws a clear of part of a texture in a pass that draws to it (BlitHelper::DrawClear).
    using ClearDrawer =
        std::function<void(id<MTLRenderCommandEncoder>, MTLRenderPassDescriptor*, const Clear&)>;
    void SetClearDrawer(ClearDrawer drawer) {
        clear_drawer = std::move(drawer);
    }

    /**
     * Clears a texture (level 0, slice 0) in the next render pass that draws to it: all of it as
     * the pass's load action, part of it drawn as the pass begins. So the GPU doesn't write the
     * texture out and read it back in, and the open pass goes on. Anything else that uses the GPU
     * first gets it cleared in a pass of its own; a draw that reads it must end the open pass
     * first (ClearPending).
     */
    void ClearLater(const Clear& clear);

    /**
     * Counts what writes to textures (a view counts for the texture it is of): render passes,
     * clears, copies, uploads, conversions, shadow rendering. A texture's count unchanged since a
     * download means its contents are too (Surface::Download's cache). Marks are dropped while
     * Quiet is on (a download's own downscale changes nothing the game sees).
     */
    void MarkWritten(id<MTLTexture> texture, Where where = Where::current()) {
        if (!texture || quiet_marks) {
            return;
        }
        while (texture.parentTexture) {
            texture = texture.parentTexture;
        }
        auto& entry = write_counts[(__bridge const void*)texture];
        entry.count = ++write_serial;
        entry.where = where;
        ++entry.writes;
    }
    /// What wrote the texture last, and how many writes it has had (for the slow log).
    Where LastWriter(id<MTLTexture> texture) const {
        while (texture && texture.parentTexture) {
            texture = texture.parentTexture;
        }
        const auto it = write_counts.find((__bridge const void*)texture);
        return it != write_counts.end() ? it->second.where : Where{};
    }
    u64 Writes(id<MTLTexture> texture) const {
        while (texture && texture.parentTexture) {
            texture = texture.parentTexture;
        }
        const auto it = write_counts.find((__bridge const void*)texture);
        return it != write_counts.end() ? it->second.writes : 0;
    }
    u64 WriteCount(id<MTLTexture> texture) const {
        if (!texture) {
            return 0;
        }
        while (texture.parentTexture) {
            texture = texture.parentTexture;
        }
        const auto it = write_counts.find((__bridge const void*)texture);
        return it != write_counts.end() ? it->second.count : 0;
    }
    bool quiet_marks = false;

    /// With HONEYBEE_METAL_PASS_LOG=1: counts a blit (what it copies, and from where it's called).
    bool PassLogOn() const {
        return pass_log != nullptr;
    }
    void NoteBlit(id<MTLTexture> source, id<MTLTexture> dest, u32 src_w, u32 src_h, u32 dst_w,
                  u32 dst_h, Where where);

    /// Whether a texture (or the texture a view is of) has a clear waiting.
    bool ClearPending(id<MTLTexture> texture) const {
        if (pending_clears.empty() || !texture) {
            return false;
        }
        id<MTLTexture> base = texture.parentTexture ? texture.parentTexture : texture;
        for (const Clear& clear : pending_clears) {
            if (clear.texture == base || clear.texture == texture) {
                return true;
            }
        }
        return false;
    }

    /// HONEYBEE_METAL_DRAW_TIMING=1: times every render pass on the GPU (vertex and fragment
    /// stages), added up by the tag set before the pass began, and logged now and then.
    /// =3: passes stay as they are, blits and compute are timed too, and every command buffer
    /// that takes HONEYBEE_METAL_HITCH_MS (20) or longer on the GPU lists its longest parts.
    bool TimingPasses() const {
        return timer != nullptr;
    }
    /// Each draw in a pass of its own, so its time is its own (DRAW_TIMING=1 and 2).
    bool TimingDraws() const {
        return timer != nullptr && !timing_hitches;
    }
    void SetPassTag(u32 tag) {
        pass_tag = tag;
    }

    /// Runs right before a command buffer is committed (e.g. to present).
    void AddOnSubmit(std::function<void(id<MTLCommandBuffer>)> callback) {
        on_submit.push_back(std::move(callback));
    }

private:
    Device& device;
    id<MTLCommandBuffer> command_buffer;
    id<MTLCommandBuffer> last_committed;
    id<MTLRenderCommandEncoder> render_encoder;
    id<MTLBlitCommandEncoder> blit_encoder;
    id<MTLComputeCommandEncoder> compute_encoder;
    std::function<void()> on_end_render;
    std::vector<std::function<void(id<MTLCommandBuffer>)>> on_submit;
    std::vector<Clear> pending_clears;

    /// Encodes the pending clears, but for the textures a pass is about to clear itself: those it
    /// clears as its load action, or returns for drawing as it begins.
    std::vector<Clear> EncodePendingClears(MTLRenderPassDescriptor* except = nil);
    ClearDrawer clear_drawer;

    /// Ends whichever encoder is open, noting why a render pass ended.
    void End(const char* why, const Where& where);

    struct PassLog;
    std::unique_ptr<PassLog> pass_log;

    struct PassTimer;
    std::shared_ptr<PassTimer> timer;
    bool timing_hitches = false;
    u32 pass_tag = 999; ///< 999: not a game draw
    id<MTLCounterSampleBuffer> samples; ///< Of the command buffer being recorded
    /// One per timed pass (4 samples each), or blit or compute encoder (its first 2 of 4).
    struct TimedPass {
        u32 tag;    ///< A render pass's draw tag, 990 for blits, 991 for compute
        u32 width;  ///< Of a render pass's targets
        u32 height;
        Where where; ///< Who began a blit or compute encoder
    };
    std::vector<TimedPass> sample_tags;
    /// The next 4 samples for a timed pass or encoder, or ~0u when the buffer is full.
    u32 TakeSamples(const TimedPass& timed);

    u64 current_tick = 1;
    struct WriteEntry {
        u64 count = 0;
        u64 writes = 0;
        Where where{};
    };
    std::unordered_map<const void*, WriteEntry> write_counts;
    u64 write_serial = 0;
    std::atomic<u64> gpu_tick{0};
};

/**
 * A ring of GPU-visible memory for data the CPU writes once per use (vertices, tables, uploads),
 * or for the GPU to write into (downloads). Waits for the GPU before reusing a part.
 */
class StreamBuffer {
public:
    struct Mapping {
        u8* data;
        u32 offset;
        bool invalidate; ///< It started over from the beginning.
    };

    StreamBuffer(Device& device, Scheduler& scheduler, u32 size, std::string_view label);
    u32 slow_waits_logged = 0;
    ~StreamBuffer();

    Mapping Map(u32 size, u32 alignment);
    void Commit(u32 size);

    id<MTLBuffer> Handle() const {
        return buffer;
    }

    u8* Data() const {
        return data;
    }

private:
    static constexpr u32 NumRegions = 64;

    Scheduler& scheduler;
    id<MTLBuffer> buffer;
    u8* data{};
    u32 total_size{};
    u32 region_size{};
    u32 cursor{};
    u32 mapped_offset{};
    std::array<u64, NumRegions> region_ticks{};
    std::array<u64, NumRegions> region_laps{};
    u64 lap = 1;
};

} // namespace Metal
