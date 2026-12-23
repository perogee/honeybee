// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#pragma once

#include <unordered_map>
#include <unordered_set>
#include <fmt/format.h>
#include "video_core/rasterizer_cache/framebuffer_base.h"
#include "video_core/rasterizer_cache/rasterizer_cache_base.h"
#include "video_core/rasterizer_cache/surface_base.h"
#include "video_core/renderer_metal/mtl_common.h"

namespace VideoCore {
struct Material;
}

namespace Metal {

class Surface;
class Framebuffer;

/**
 * Keeps the render encoder of the framebuffer being drawn to open until something else needs the
 * GPU (a copy, another framebuffer, the end of the frame).
 */
class RenderManager {
public:
    explicit RenderManager(Scheduler& scheduler);

    /// Opens a render encoder for the framebuffer, or keeps the one that's open for it.
    void BeginRendering(const Framebuffer* framebuffer,
                        Scheduler::Where where = Scheduler::Where::current());

    /**
     * Swarm merge (HONEYBEE_METAL_SWARM_MERGE=0 turns it off): a draw to a depth buffer alone,
     * when the open pass draws to that depth buffer and a color target of the same size, stays in
     * the open pass with color writes off (its pipeline is made for the pass's color format),
     * instead of a pass of its own. Each switch between the two otherwise stores and loads both
     * targets in full.
     * Decide before choosing the pipeline; then BeginRendering(framebuffer, true).
     */
    bool MergesDepthOnly(const Framebuffer* framebuffer) const;
    void BeginRendering(const Framebuffer* framebuffer, bool merged,
                        Scheduler::Where where = Scheduler::Where::current());
    /// The format of the color target a merged draw keeps (that of the last pass with color).
    VideoCore::PixelFormat MergedColorFormat() const {
        return open_color_format;
    }
    bool merge_depth = false;

    /// Ends the render encoder if one is open.
    void EndRendering(Scheduler::Where where = Scheduler::Where::current());

    /// Counts render encoders, so the pipeline cache knows when to bind everything again.
    u64 PassNumber() const {
        return pass_number;
    }

    /// Whether the open pass draws to this level of the texture.
    bool Attached(id<MTLTexture> texture, u32 level, bool is_depth) const;

    /// The open pass's attachment formats (Invalid where it has none), and its stencil.
    MTLPixelFormat ColorFormat() const;
    MTLPixelFormat DepthFormat() const;
    bool HasStencil() const {
        return current.stencil;
    }
    u32 Width() const {
        return width;
    }
    u32 Height() const {
        return height;
    }

    /// Something else drew in the open pass: the next draw binds everything again.
    void Touched() {
        ++pass_number;
    }

    id<MTLRenderCommandEncoder> Encoder() const {
        return scheduler.RenderEncoder();
    }

    /// Whether a pass is open, and its color target (nil if none) and level.
    bool Open() const {
        return open && scheduler.RenderEncoder() && !current.shadow;
    }
    id<MTLTexture> ColorTarget() const {
        return (__bridge id<MTLTexture>)current.color;
    }
    u32 ColorLevel() const {
        return current.color_level;
    }
    /// Counts passes begun (not Touched).
    u64 Begins() const {
        return begins;
    }

    /// Runs as a new pass is about to begin (Swarm's delayed copies go out then).
    std::function<void()> before_new_pass;

    /// The command buffer (tick) that last drew to the texture, 0 if none (for the slow log).
    u64 LastDrawTick(id<MTLTexture> texture) const {
        const auto it = draw_ticks.find((__bridge const void*)texture);
        return it != draw_ticks.end() ? it->second : 0;
    }

private:
    std::unordered_map<const void*, u64> draw_ticks;

    struct Targets {
        void* color = nullptr; ///< The textures, as keys
        void* depth = nullptr;
        u32 color_level = 0;
        u32 depth_level = 0;
        bool shadow = false;
        bool stencil = false;
        bool operator==(const Targets&) const = default;
    };

    Scheduler& scheduler;
    Targets current{};
    u32 width = 0; ///< Of the open pass
    u32 height = 0;
    bool open = false;
    u64 pass_number = 0;
    u64 begins = 0;
    id<MTLTexture> open_color = nil; ///< Kept for a merged draw whose pass something ended
    VideoCore::PixelFormat open_color_format = VideoCore::PixelFormat::Invalid;
};

/// Draws and computes for the texture runtime: scaled copies, clears, format conversions.
class BlitHelper {
public:
    BlitHelper(Device& device, Scheduler& scheduler, RenderManager& render_manager);
    ~BlitHelper();

    /// Copies a rectangle of one texture to a rectangle of another of any size, filtered.
    void Blit(id<MTLTexture> source, u32 src_level, u32 src_slice,
              const Common::Rectangle<u32>& src_rect, id<MTLTexture> dest, u32 dst_level,
              u32 dst_slice, const Common::Rectangle<u32>& dst_rect, bool linear,
              Scheduler::Where where = Scheduler::Where::current());

    /**
     * Swarm, for the copies above, so they break the open pass as seldom as they can. All on by
     * default; =0 turns one off:
     * HONEYBEE_METAL_SWARM_SKIP: a copy whose source and destination nothing wrote to since it
     *   last ran is left out (the destination holds its result already).
     * HONEYBEE_METAL_SWARM_DEFER: copies wait until something uses their textures, or a new pass
     *   begins anyway, and then go out in order.
     * HONEYBEE_METAL_SWARM_TILE: a same-size copy out of the open pass's color target is done
     *   inside the pass, by a tile shader, without ending it.
     * HONEYBEE_METAL_SWARM_MERGE: depth-only draws stay in the open pass (RenderManager).
     * HONEYBEE_METAL_SWARM_EARLY: after a copy into a texture that was read back to the CPU
     *   before, the work so far goes to the GPU at once, so a readback that follows waits less.
     * HONEYBEE_METAL_SWARM_SNAPSHOT: any other copy out of the open pass's color target: a tile
     *   shader copies its pixels as they are into a scratch texture, inside the pass, and the copy
     *   itself (any size, filtered) is made from that later, like a waiting one.
     */
    void FlushPending();
    /// Sends the waiting copies first if they read or write either texture.
    void FlushIfTouches(id<MTLTexture> a, id<MTLTexture> b = nil);
    bool HasPending() const {
        return !pending.empty();
    }
    /// Whether a copy inside the open pass wrote the texture (a draw reading it ends the pass).
    bool TileWritten(id<MTLTexture> texture) const;
    /// Early submit: a texture read back to the CPU, and a copy just written into one.
    void MarkReadBack(id<MTLTexture> texture);
    void AfterCopyInto(id<MTLTexture> texture);

    /// Fills a rectangle of a texture with a color, or a depth and stencil value.
    void Clear(id<MTLTexture> texture, u32 level, u32 slice, const Common::Rectangle<u32>& rect,
               const VideoCore::ClearValue& value, bool is_depth, bool has_stencil);

    /// Packs depth and stencil into RGBA8, as the 3DS sees that memory as color.
    void ConvertD24S8ToRGBA8(id<MTLTexture> depth_stencil, id<MTLTexture> stencil_view,
                             id<MTLTexture> color, const VideoCore::TextureCopy& copy);

private:
    /// The pipelines below for every format a game can draw to.
    void PrebuildPipelines();
    id<MTLRenderPipelineState> ColorBlitPipeline(MTLPixelFormat format);
    id<MTLRenderPipelineState> DepthBlitPipeline(MTLPixelFormat format);
    id<MTLRenderPipelineState> ClearPipeline(MTLPixelFormat format, bool is_depth);
    /// For a clear drawn in the open pass: its attachments, writing only the one cleared.
    id<MTLRenderPipelineState> InPassClearPipeline(MTLPixelFormat color, MTLPixelFormat depth,
                                                   bool stencil, bool is_depth);
    /// Draws a clear of part of a texture level (width x height) in a pass that draws to it, with
    /// these attachment formats and size; leaves the whole pass in the viewport and scissor.
    void DrawClear(id<MTLRenderCommandEncoder> encoder, MTLPixelFormat color_format,
                   MTLPixelFormat depth_format, bool pass_stencil, u32 pass_width,
                   u32 pass_height, u32 width, u32 height, const Scheduler::Clear& clear);

    struct PendingBlit {
        id<MTLTexture> source;
        u32 src_level;
        u32 src_slice;
        Common::Rectangle<u32> src_rect;
        id<MTLTexture> dest;
        u32 dst_level;
        u32 dst_slice;
        Common::Rectangle<u32> dst_rect;
        bool linear;
    };
    void Execute(const PendingBlit& blit);
    bool TileCopy(const PendingBlit& blit);
    bool Snapshot(const PendingBlit& blit);
    int swarm_snapshot = 0;
    int swarm_early = 0;
    std::unordered_set<const void*> read_back; ///< Textures read back to the CPU before
    std::vector<id<MTLTexture>> scratch_free;     ///< Snapshot textures not in use
    std::unordered_set<const void*> scratch_all; ///< Every snapshot texture
    bool Touches(id<MTLTexture> texture) const;
    int swarm_skip = 0;
    int swarm_defer = 0;
    int swarm_tile = 0;
    std::vector<PendingBlit> pending;
    struct BlitDone {
        u64 source_count;
        u64 dest_count;
    };
    std::unordered_map<u64, BlitDone> blits_done;
    std::vector<id<MTLTexture>> tile_dests; ///< Written by tile copies in the pass begun at:
    u64 tile_pass = ~0ULL;
    id<MTLRenderPipelineState> tile_copy = nil;
    bool tile_failed = false;

    Device& device;
    Scheduler& scheduler;
    RenderManager& render_manager;
    id<MTLLibrary> library;
    id<MTLSamplerState> linear_sampler;
    id<MTLSamplerState> nearest_sampler;
    id<MTLDepthStencilState> write_depth_stencil;
    id<MTLDepthStencilState> write_depth; ///< Depth only, the stencil kept
    id<MTLDepthStencilState> no_depth;
    id<MTLComputePipelineState> d24s8_to_rgba8;
    std::unordered_map<u64, id<MTLRenderPipelineState>> pipelines;
};

/**
 * Provides texture manipulation functions to the rasterizer cache.
 */
class TextureRuntime {
    friend class Surface;

public:
    TextureRuntime(Device& device, Scheduler& scheduler, RenderManager& render_manager);
    ~TextureRuntime();

    Device& GetDevice() const {
        return device;
    }

    Scheduler& GetScheduler() const {
        return scheduler;
    }

    RenderManager& GetRenderManager() const {
        return render_manager;
    }

    BlitHelper& GetBlitHelper() {
        return blit_helper;
    }

    u64 GetResourceTick();
    u64 GetResourceFreeTick();
    void Finish();

    VideoCore::StagingData FindStaging(u32 size, bool upload);

    bool Reinterpret(Surface& source, Surface& dest, const VideoCore::TextureCopy& copy);
    bool ClearTexture(Surface& surface, const VideoCore::TextureClear& clear);
    bool CopyTextures(Surface& source, Surface& dest,
                      std::span<const VideoCore::TextureCopy> copies);
    bool CopyTextures(Surface& source, Surface& dest, const VideoCore::TextureCopy& copy) {
        return CopyTextures(source, dest, std::array{copy});
    }
    bool BlitTextures(Surface& source, Surface& dest, const VideoCore::TextureBlit& blit);
    void GenerateMipmaps(Surface& surface);
    bool NeedsConversion(const Surface& surface) const;

private:
    Device& device;
    Scheduler& scheduler;
    RenderManager& render_manager;
    BlitHelper blit_helper;
    StreamBuffer upload_buffer;

public:
    BlitHelper& Blits() {
        return blit_helper;
    }

private:
    StreamBuffer download_buffer;
};

enum class TextureKind : u32 {
    Base = 0,
    Scaled,
    Custom,
    Copy,
    Num,
};

class Surface : public VideoCore::SurfaceBase {
    friend class TextureRuntime;

public:
    Surface(TextureRuntime& runtime, const VideoCore::SurfaceParams& params,
            const VideoCore::SurfaceFlagBits& initial_flag_bits = {});
    Surface(TextureRuntime& runtime, const VideoCore::SurfaceBase& surface,
            const VideoCore::Material* material);
    ~Surface();

    Surface(const Surface&) = delete;
    Surface& operator=(const Surface&) = delete;
    Surface(Surface&& o) noexcept = default;
    Surface& operator=(Surface&& o) noexcept = default;

    /// The texture drawing uses (scaled if the surface is).
    id<MTLTexture> Texture() const {
        return textures[static_cast<u32>(current)];
    }

    id<MTLTexture> Texture(TextureKind kind) const {
        return textures[static_cast<u32>(kind)];
    }

    /// The texture viewed as 32-bit integers, for shadow maps.
    id<MTLTexture> StorageView();

    /// The stencil of a depth-stencil texture, for reading.
    id<MTLTexture> StencilView();

    /// A copy of the texture as it is now, to sample while drawing to it.
    id<MTLTexture> CopyTexture();

    const FormatTraits& Traits() const {
        return traits;
    }

    u32 GetResScale() const noexcept {
        return res_scale;
    }

    void Upload(const VideoCore::BufferTextureCopy& upload, const VideoCore::StagingData& staging);
    void UploadCustom(const VideoCore::Material* material, u32 level);
    void Download(const VideoCore::BufferTextureCopy& download,
                  const VideoCore::StagingData& staging);
    void ScaleUp(u32 new_scale);
    u32 GetInternalBytesPerPixel() const;

private:
    id<MTLTexture> MakeTexture(u32 width, u32 height, MTLPixelFormat format,
                               const char* name) const;
    void BlitScale(const VideoCore::TextureBlit& blit, bool up_scale);

    TextureRuntime* runtime;
    FormatTraits traits;
    std::array<id<MTLTexture>, static_cast<u32>(TextureKind::Num)> textures{};
    id<MTLTexture> storage_view;
    id<MTLTexture> stencil_view;
    /// The last download (HONEYBEE_METAL_DOWNLOAD_CACHE): its bytes, where they came from, and the
    /// textures' write counts then (Scheduler::WriteCount).
    std::vector<u8> download_cache;
    std::array<u32, 6> download_key{};
    u64 download_count = 0;
    bool download_cached = false;
    TextureKind current = TextureKind::Base;
};

class Framebuffer : public VideoCore::FramebufferParams {
public:
    Framebuffer(TextureRuntime& runtime, const VideoCore::FramebufferParams& params,
                Surface* color, Surface* depth_stencil);
    ~Framebuffer();

    Framebuffer(const Framebuffer&) = delete;
    Framebuffer& operator=(const Framebuffer&) = delete;
    Framebuffer(Framebuffer&&) noexcept = default;
    Framebuffer& operator=(Framebuffer&&) noexcept = default;

    VideoCore::PixelFormat Format(VideoCore::SurfaceType type) const noexcept {
        return formats[Index(type)];
    }

    id<MTLTexture> Attachment(VideoCore::SurfaceType type) const noexcept {
        return attachments[Index(type)];
    }

    /// For shadow rendering: the color surface as 32-bit integers.
    id<MTLTexture> ShadowTexture() const noexcept {
        return shadow_texture;
    }

    bool HasStencil() const noexcept {
        return has_stencil;
    }

    u32 Scale() const noexcept {
        return res_scale;
    }

    u32 Width() const noexcept {
        return width;
    }

    u32 Height() const noexcept {
        return height;
    }

    /// Whether there's anything to draw to.
    bool IsValid() const noexcept {
        return attachments[0] || attachments[1] || shadow_texture;
    }

private:
    std::array<id<MTLTexture>, 2> attachments{};
    std::array<VideoCore::PixelFormat, 2> formats{VideoCore::PixelFormat::Invalid,
                                                  VideoCore::PixelFormat::Invalid};
    id<MTLTexture> shadow_texture;
    bool has_stencil = false;
    u32 width = 0;
    u32 height = 0;
    u32 res_scale = 1;
};

class Sampler {
public:
    Sampler(TextureRuntime& runtime, const VideoCore::SamplerParams& params);
    ~Sampler();

    Sampler(const Sampler&) = delete;
    Sampler& operator=(const Sampler&) = delete;
    Sampler(Sampler&&) noexcept = default;
    Sampler& operator=(Sampler&&) noexcept = default;

    id<MTLSamplerState> Handle() const noexcept {
        return sampler;
    }

private:
    id<MTLSamplerState> sampler;
};

class DebugScope {
public:
    template <typename... T>
    explicit DebugScope(TextureRuntime& runtime, Common::Vec4f color,
                        fmt::format_string<T...> format, T... args)
        : DebugScope{runtime, color, fmt::format(format, std::forward<T>(args)...)} {}
    explicit DebugScope(TextureRuntime&, Common::Vec4f, std::string_view) {}
};

struct Traits {
    using Runtime = Metal::TextureRuntime;
    using Surface = Metal::Surface;
    using Sampler = Metal::Sampler;
    using Framebuffer = Metal::Framebuffer;
    using DebugScope = Metal::DebugScope;
};

using RasterizerCache = VideoCore::RasterizerCache<Traits>;

} // namespace Metal
