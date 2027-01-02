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

#include <algorithm>
#include <array>
#include <atomic>
#include <functional>
#include <memory>
#include <source_location>
#include <span>
#include <string>
#include <unordered_map>
#include <unordered_set>
#include <vector>
#include "common/common_types.h"
#include "video_core/custom_textures/custom_format.h"
#include "video_core/rasterizer_cache/pixel_format.h"
#include "video_core/renderer_metal/mtl_deadline.h"

namespace Metal {

class PassTimer;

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

    /// Most anisotropy the samplers use.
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

/// For the log: the memory iOS counts against the app, and how much of it is for graphics and how
/// much the app's own
std::string DescribeMemory();

/// By their place in Libraries::FinishedGroups
using Archives = std::array<id<MTL4Archive>, 8>;

/// The pipelines the build finished for this GPU (tools/metal-libraries), unpacked into the caches
/// folder the first time. nil where there are none for it.
Archives FinishedPipelines(id<MTLDevice> device);

/// Whether the app has them for this GPU.
bool HasFinishedPipelines(id<MTLDevice> device);

/// Changes with the shaders they're made of.
NSString* FinishedKey();

/// Where those that this device made itself are kept.
NSString* OwnPipelinesPath();

/// One of the libraries the build made ahead of time, if it's there and made from this source.
id<MTLLibrary> PrebuiltLibrary(id<MTLDevice> device, const std::string& name,
                               const std::string& source);
/// The same, or else made now, with the default options.
id<MTLLibrary> MakeLibrary(id<MTLDevice> device, const std::string& name,
                           const std::string& source);

/**
 * Hands work to the GPU: one command buffer at a time, with one encoder open in it. Each command
 * buffer gets a tick when it starts; the GPU's tick says which of them it has finished.
 */
class Scheduler {
public:
    using Where = std::source_location; ///< Who begins a pass (for the pass times)

    explicit Scheduler(Device& device);
    ~Scheduler();

    /// The command buffer being recorded, started if there's none.
    id<MTLCommandBuffer> CommandBuffer();

    /// A blit encoder in the current command buffer (ends a render or compute encoder).
    id<MTLBlitCommandEncoder> BlitEncoder(const Where& where = Where::current());

    /// The same for copies from buffers: no picture is read, so none has to be complete.
    id<MTLBlitCommandEncoder> UploadEncoder(const Where& where = Where::current());

    /**
     * Swarm: one for copies into textures that nothing in the current command buffer has used yet
     * (Surface::MayGoAhead). They go to the GPU right before it, so the open pass goes on.
     */
    id<MTLBlitCommandEncoder> EarlyEncoder(const Where& where = Where::current());

    /// A draw in the current command buffer reads this texture (a view counts for the texture it is
    /// of), whenever it was asked for.
    void MarkUsed(id<MTLTexture> texture) {
        used.insert((__bridge const void*)BaseOf(texture));
    }
    bool IsUsed(id<MTLTexture> texture) const {
        return used.contains((__bridge const void*)BaseOf(texture));
    }

    /// A compute encoder in the current command buffer.
    id<MTLComputeCommandEncoder> ComputeEncoder(const Where& where = Where::current());

    /// Starts a render encoder (ending whatever encoder was open).
    id<MTLRenderCommandEncoder> BeginRender(MTLRenderPassDescriptor* pass,
                                            const Where& where = Where::current());

    /// How many render encoders there were.
    u64 NumPasses() const {
        return num_passes;
    }

    /// The render encoder that is open, if one is.
    id<MTLRenderCommandEncoder> RenderEncoder() const {
        return render_encoder;
    }

    /// Ends whichever encoder is open. Called before every encoder change.
    void EndEncoding();

    /// Called right before a render encoder ends (the render manager forgets its pass).
    void SetOnEndRender(std::function<void()> callback) {
        on_end_render = std::move(callback);
    }

    /// Called right before an encoder begins, with its pass if it draws, and before one that may
    /// read pictures goes on.
    void SetBeforeEncoder(std::function<void(MTLRenderPassDescriptor*)> callback) {
        before_encoder = std::move(callback);
    }

    /// Hands the current command buffer to the GPU.
    void Flush();

    /// Hands it over and waits until the GPU has done everything so far.
    void Finish();

    /// Waits until the GPU is past a tick (handing it over first if it's the current one).
    void Wait(u64 tick);
    /// The same, running meanwhile every half millisecond or so.
    void WaitWhile(u64 tick, const std::function<void()>& meanwhile);

    /// The tick of the command buffer being recorded.
    u64 CurrentTick() const {
        return current_tick;
    }

    /// The newest tick handed over. From any thread.
    u64 LastSent() const {
        return last_sent.load(std::memory_order_relaxed);
    }

    /// The newest tick the GPU has finished.
    u64 GpuTick() const {
        return gpu_tick.load(std::memory_order_acquire);
    }

    bool IsFree(u64 tick) const {
        return GpuTick() >= tick;
    }

    /// How long the GPU worked on a finished tick, in milliseconds (kept for the last KeptTimes).
    double GpuTime(u64 tick) const {
        return gpu_times[tick % KeptTimes].load(std::memory_order_relaxed);
    }

    /// When the next picture is due. Those that tell it hear from the display later.
    const std::shared_ptr<DisplayClock>& Display() const {
        return display_clock;
    }

    /// A clear of a whole texture (level 0, slice 0).
    struct Clear {
        id<MTLTexture> texture;
        bool depth = false;   ///< Else color
        bool stencil = false; ///< With the depth
        MTLClearColor color{};
        double depth_value = 0.0;
        u32 stencil_value = 0;
        bool whole = true;         ///< Else only the rectangle
        std::array<u32, 4> rect{}; ///< Left, top, right, bottom (Common::Rectangle's order)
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
     * quiet_marks is on (a download's own downscale changes nothing the game sees).
     */
    void MarkWritten(id<MTLTexture> texture) {
        if (!texture || quiet_marks) {
            return;
        }
        while (texture.parentTexture) {
            texture = texture.parentTexture;
        }
        write_counts[(__bridge const void*)texture] = ++write_serial;
    }
    u64 WriteCount(id<MTLTexture> texture) const {
        if (!texture) {
            return 0;
        }
        while (texture.parentTexture) {
            texture = texture.parentTexture;
        }
        const auto it = write_counts.find((__bridge const void*)texture);
        return it != write_counts.end() ? it->second : 0;
    }
    bool quiet_marks = false;

    /// Before a copy from or to these: their waiting clears come first, also when the encoder for
    /// copies is still open from before the clear.
    void FinishClears(id<MTLTexture> a, id<MTLTexture> b = nil) {
        if (ClearPending(a) || ClearPending(b)) {
            EndEncoding();
        }
    }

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

    /// How far the clears waiting for a texture reach, from its top left: width and height.
    std::array<u32, 2> ClearReach(id<MTLTexture> texture) const {
        std::array<u32, 2> reach{};
        for (const Clear& clear : pending_clears) {
            if (!texture || clear.texture != texture) {
                continue;
            }
            const auto& [left, top, right, bottom] = clear.rect;
            const u32 width = clear.whole ? static_cast<u32>(texture.width) : std::max(left, right);
            const u32 height =
                clear.whole ? static_cast<u32>(texture.height) : std::max(top, bottom);
            reach = {std::max(reach[0], width), std::max(reach[1], height)};
        }
        return reach;
    }

    /// Runs right before a command buffer is committed (e.g. to present).
    void AddOnSubmit(std::function<void(id<MTLCommandBuffer>)> callback) {
        on_submit.push_back(std::move(callback));
    }

private:
    Device& device;
    id<MTLCommandBuffer> command_buffer;
    id<MTLCommandBuffer> last_committed;
    id<MTLCommandBuffer> early_buffer; ///< Handed over before command_buffer
    id<MTLBlitCommandEncoder> early_encoder;
    std::unordered_set<const void*> used; ///< Textures that draws in the current one read
    static id<MTLTexture> BaseOf(id<MTLTexture> texture) {
        while (texture.parentTexture) {
            texture = texture.parentTexture;
        }
        return texture;
    }
    id<MTLRenderCommandEncoder> render_encoder;
    id<MTLBlitCommandEncoder> blit_encoder;
    id<MTLComputeCommandEncoder> compute_encoder;
    std::function<void()> on_end_render;
    std::function<void(MTLRenderPassDescriptor*)> before_encoder;
    u64 num_passes = 0;
    std::vector<std::function<void(id<MTLCommandBuffer>)>> on_submit;
    std::vector<Clear> pending_clears;
    std::unique_ptr<PassTimer> timer;

    /// Encodes the pending clears, but for the textures a pass is about to clear itself: those it
    /// clears as its load action, or returns for drawing as it begins.
    std::vector<Clear> EncodePendingClears(MTLRenderPassDescriptor* except = nil);
    ClearDrawer clear_drawer;

    u64 current_tick = 1;
    std::unordered_map<const void*, u64> write_counts;
    u64 write_serial = 0;
    std::atomic<u64> gpu_tick{0};
    std::atomic<u64> last_sent{0};
    static constexpr std::size_t KeptTimes = 256;
    std::array<std::atomic<double>, KeptTimes> gpu_times{};
    std::shared_ptr<DisplayClock> display_clock = std::make_shared<DisplayClock>();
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

    /// @param grows It becomes larger when something doesn't fit, or would have to wait for the
    /// GPU. Handle() can then be another one after each Map, and Reuse finds nothing from before.
    StreamBuffer(Device& device, Scheduler& scheduler, u32 size, std::string_view label,
                 bool grows = false);
    ~StreamBuffer();

    Mapping Map(u32 size, u32 alignment);
    void Commit(u32 size);

    /// The lap that is being written.
    u64 Lap() const {
        return lap;
    }
    /// Keeps something written in an earlier or this lap for what the GPU does next. False if it
    /// isn't there anymore, or its place is needed again soon.
    bool Reuse(u32 offset, u32 size, u64 written_lap);

    id<MTLBuffer> Handle() const {
        return buffer;
    }

    u8* Data() const {
        return data;
    }

private:
    static constexpr u32 NumRegions = 64;

    void Allocate(u32 size);
    /// Whether the GPU may still read what was there before this lap.
    bool IsInUse(u32 offset, u32 size, u64 for_lap) const;

    Device& device;
    Scheduler& scheduler;
    std::string label;
    bool grows;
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
