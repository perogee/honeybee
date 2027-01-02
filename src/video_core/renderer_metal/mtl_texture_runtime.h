// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#pragma once

#include <algorithm>
#include <memory>
#include <unordered_map>
#include <unordered_set>
#include <vector>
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

/// How far draws have reached in a framebuffer, from its top left
struct DrawnArea {
    u32 width = 0;
    u32 height = 0;
};

/**
 * Keeps the render encoder of the framebuffer being drawn to open until something else needs the
 * GPU (a copy, another framebuffer, the end of the frame).
 */
class RenderManager {
public:
    explicit RenderManager(Scheduler& scheduler);

    /**
     * Opens a render encoder for the framebuffer, or keeps the one that's open for it. The draw
     * reaches to right and bottom: a pass only covers what's drawn to its framebuffer (so far, or
     * by this draw), so the rest isn't loaded and stored each time. marks: BlitHelper::MarksFor's
     * texture, in place of the depth buffer that the framebuffer doesn't have.
     */
    void BeginRendering(const Framebuffer* framebuffer, u32 right, u32 bottom,
                        id<MTLTexture> marks = nil);

    /**
     * Swarm merge: a draw to a depth buffer alone, when the open pass draws to that depth buffer
     * and a color target of the same size, stays in the open pass with color writes off (its
     * pipeline is made for the pass's color format), instead of a pass of its own. Each switch
     * between the two otherwise stores and loads both targets in full. Decide before choosing the
     * pipeline; then BeginRendering with merged.
     */
    bool MergesDepthOnly(const Framebuffer* framebuffer) const;
    void BeginRendering(const Framebuffer* framebuffer, u32 right, u32 bottom, bool merged);
    /// The format of the color target a merged draw keeps (that of the last pass with color).
    VideoCore::PixelFormat MergedColorFormat() const {
        return open_color_format;
    }

    /// Ends the render encoder if one is open.
    void EndRendering();

    /// Counts render encoders, so the pipeline cache knows when to bind everything again.
    u64 PassNumber() const {
        return pass_number;
    }

    /// Whether the open pass draws to this level of the texture.
    bool Attached(id<MTLTexture> texture, u32 level, bool is_depth) const;

    /// The open pass's color and depth textures, as keys; null without a pass that has both.
    std::array<void*, 2> OpenTargets() const {
        if (!open || !scheduler.RenderEncoder() || current.shadow || !current.color ||
            !current.depth) {
            return {};
        }
        return {current.color, current.depth};
    }

    /// The open pass's attachment formats (Invalid where it has none), and its stencil.
    MTLPixelFormat ColorFormat() const;
    MTLPixelFormat DepthFormat() const;
    bool HasStencil() const {
        return current.stencil;
    }
    /// What it covers of them, from the top left
    u32 Width() const {
        return area_width;
    }
    u32 Height() const {
        return area_height;
    }
    /// Something will reach that far: the framebuffer's next passes cover it from their start.
    void Reaches(u32 right, u32 bottom);

    /// Something else drew in the open pass: the next draw binds everything again.
    void Touched() {
        ++pass_number;
    }

    id<MTLRenderCommandEncoder> Encoder() const {
        return scheduler.RenderEncoder();
    }

    /// Runs as a new pass is about to begin (Swarm's delayed copies go out then).
    std::function<void()> before_new_pass;

    /// Runs with each pass for a game's draws before it begins.
    std::function<void(MTLRenderPassDescriptor*)> before_draw_pass;

    /// Whether the pass that is about to begin is for a game's draws
    bool BeginsDraws() const {
        return begins_draws;
    }

private:
    struct Targets {
        void* color = nullptr; ///< The textures, as keys
        void* depth = nullptr;
        u32 color_level = 0;
        u32 depth_level = 0;
        bool shadow = false;
        bool stencil = false;
        bool operator==(const Targets&) const = default;
    };

    /// Sets how much of the framebuffer the pass about to begin covers.
    void SetArea(MTLRenderPassDescriptor* pass, const Framebuffer* framebuffer, u32 right,
                 u32 bottom);

    void BeginPass(MTLRenderPassDescriptor* pass);

    Scheduler& scheduler;
    bool begins_draws = false;
    Targets current{};
    u32 width = 0; ///< Of the open pass's framebuffer
    u32 height = 0;
    u32 area_width = 0; ///< What the pass covers of it
    u32 area_height = 0;
    std::shared_ptr<DrawnArea> drawn; ///< Of the framebuffer
    bool open = false;
    u64 pass_number = 0;
    id<MTLTexture> open_color = nil; ///< Kept for a merged draw whose pass something ended
    VideoCore::PixelFormat open_color_format = VideoCore::PixelFormat::Invalid;
};

/**
 * The pipelines BlitHelper draws with, for every format a game can draw to. They stay for as long
 * as the app runs. Only one thread at a time uses them.
 */
class BlitPipelines {
public:
    static BlitPipelines& Get();

    id<MTLRenderPipelineState> ColorBlitPipeline(MTLPixelFormat format);
    id<MTLRenderPipelineState> DepthBlitPipeline(MTLPixelFormat format);
    id<MTLRenderPipelineState> ConvertPipeline(MTLPixelFormat format);
    id<MTLRenderPipelineState> ClearPipeline(MTLPixelFormat format, bool is_depth);
    /// For a clear drawn in the open pass: its attachments, writing only the one cleared.
    id<MTLRenderPipelineState> InPassClearPipeline(MTLPixelFormat color, MTLPixelFormat depth,
                                                   bool stencil, bool is_depth);
    id<MTLRenderPipelineState> MarkPipeline(MTLPixelFormat color, MTLPixelFormat depth);
    /// For filling in what was left out: BlitHelper::Fill's steps
    enum class FillStep : u32 { Checkerboard, Gather, Wide };
    id<MTLRenderPipelineState> FillPipeline(MTLPixelFormat format, FillStep step);

private:
    BlitPipelines();

    Device device;
    id<MTLLibrary> library;
    std::unordered_map<u64, id<MTLRenderPipelineState>> pipelines;
};

/// Draws and computes for the texture runtime: scaled copies, clears, format conversions.
class BlitHelper {
public:
    BlitHelper(Device& device, Scheduler& scheduler, RenderManager& render_manager);
    ~BlitHelper();

    /// Copies a rectangle of one texture to a rectangle of another of any size, filtered.
    void Blit(id<MTLTexture> source, u32 src_level, u32 src_slice,
              const Common::Rectangle<u32>& src_rect, id<MTLTexture> dest, u32 dst_level,
              u32 dst_slice, const Common::Rectangle<u32>& dst_rect, bool linear);

    /**
     * Swarm, for the copies above, so they break the open pass as seldom as they can: they wait
     * until something uses their textures, or a new pass begins anyway, and then go out in order.
     * After a copy into a texture that was read back to the CPU before, the work so far goes to
     * the GPU at once, so a readback that follows waits less.
     */
    void FlushPending();
    /// Sends the waiting copies first if they read or write either texture.
    void FlushIfTouches(id<MTLTexture> a, id<MTLTexture> b = nil);
    bool HasPending() const {
        return !pending.empty();
    }
    /// Early submit: a texture read back to the CPU, and a copy just written into one.
    void MarkReadBack(id<MTLTexture> texture);
    void AfterCopyInto(id<MTLTexture> texture);

    /// Fills a rectangle of a texture with a color, or a depth and stencil value.
    void Clear(id<MTLTexture> texture, u32 level, u32 slice, const Common::Rectangle<u32>& rect,
               const VideoCore::ClearValue& value, bool is_depth, bool has_stencil);

    /**
     * While the ubershaders and Pollen have too much to draw, their draws leave out blocks of 2x2
     * pixels: every other one (a checkerboard), or up to 63 of 64. The stencil buffer's top bits
     * mark those, so the GPU drops them before it shades anything. That doesn't work for shaders
     * that write depth or may drop pixels: they run before the test. Those leave out blocks by
     * themselves, of 8x8 pixels: smaller ones would cost as much as drawn. All draws of a picture
     * have the same blocks. Whatever else is drawn may be wrong there too (what was left
     * out has no depth either), so all of them are filled in from the blocks around them, right
     * before anything reads the picture. The rasterizer says which pictures its draws read
     * (FillIfRead); anything else but an upload may read all of them.
     */
    static constexpr u32 MostHalvings = 6;
    /// The mark of the blocks left out when the pixels are halved this many times (1 to 6)
    static constexpr u8 LeftOutBit(u32 halvings) {
        return static_cast<u8>(0x100 >> halvings);
    }
    /// Those for up to this many
    static constexpr u8 MarkBits(u32 halvings) {
        return static_cast<u8>(0xFF00 >> halvings);
    }
    static constexpr u32 SmallBlocks = 2;
    static constexpr u32 LargeBlocks = 8;
    /// Has the blocks this wide from now on, unless some that were left out aren't filled in yet.
    /// Returns whether they are.
    bool UseBlocks(u32 width);
    u32 BlockWidth() const {
        return block_width;
    }
    /// Marks the blocks to leave out in the open pass, if they aren't yet, with these bits of the
    /// stencil buffer (MarkBits).
    void MarkBlocks(id<MTLTexture> depth, u8 bits);
    /// The bits that mark blocks in this one
    u8 MarkedBits(id<MTLTexture> depth) const {
        return depth && marked_depth == depth ? marked_bits : 0;
    }
    /// For draws without a depth buffer: a stencil buffer for the marks, that only exists within a
    /// pass.
    id<MTLTexture> MarksFor(id<MTLTexture> color);
    /// A pass with that one began.
    void ForgetMarks() {
        marked_depth = nil;
    }
    /// The same after that, as long as they're still there
    u8 KeptMarks(id<MTLTexture> depth) const {
        return depth && kept_marks.depth == (__bridge const void*)depth ? kept_marks.bits : 0;
    }
    /// Another texture has all of a depth buffer's contents from now on.
    void MovedDepth(id<MTLTexture> from, id<MTLTexture> to);
    /// A draw overwrites them.
    void OverwroteMarks() {
        marked_depth = nil;
        kept_marks = {};
    }
    /// Takes the marks away again, for a game's own use of the stencil buffer.
    void UnmarkBlocks(id<MTLTexture> depth);
    /// A draw left blocks out, or used the depth of one that did. It reaches to right and bottom.
    void LeftGaps(id<MTLTexture> color, u32 right, u32 bottom, u32 halvings);
    bool HasGaps() const {
        return !gaps.empty();
    }
    /// Whether this texture is to be filled in anyway
    bool HasGaps(id<MTLTexture> color) const {
        return color && std::ranges::find(gaps, color, &Gaps::color) != gaps.end();
    }
    /// A draw reads this one: if it has gaps, they're filled in (which ends the open pass).
    void FillIfRead(id<MTLTexture> texture);
    /// A draw that left blocks out wrote this depth.
    void LeftDepthGaps(id<MTLTexture> depth, u32 right, u32 bottom, u32 halvings) {
        if (gap_depth != depth) {
            gap_depth = depth;
            gap_depth_right = gap_depth_bottom = gap_depth_halvings = 0;
        }
        gap_depth_right = std::max(gap_depth_right, right);
        gap_depth_bottom = std::max(gap_depth_bottom, bottom);
        gap_depth_halvings = std::max(gap_depth_halvings, halvings);
        gap_depth_frames = 0;
    }
    /// How often the pixels in this depth were halved
    u32 DepthGaps(id<MTLTexture> depth) const {
        return depth && gap_depth == depth ? gap_depth_halvings : 0;
    }
    /// The frame is over: forgets textures that no draw needs anymore.
    void TickFrame();

    /// Packs depth and stencil into RGBA8, as the 3DS sees that memory as color.
    void ConvertD24S8ToRGBA8(id<MTLTexture> depth_stencil, id<MTLTexture> stencil_view,
                             id<MTLTexture> color, const VideoCore::TextureCopy& copy);

private:
    /// Draws a clear of part of a texture level (width x height) in a pass that draws to it, with
    /// these attachment formats and size; leaves the whole pass in the viewport and scissor.
    void DrawClear(id<MTLRenderCommandEncoder> encoder, MTLPixelFormat color_format,
                   MTLPixelFormat depth_format, bool pass_stencil, u32 pass_width, u32 pass_height,
                   u32 width, u32 height, const Scheduler::Clear& clear);

    void DrawMarks(bool marks, u8 bits);
    /// Where draws left blocks out: from the top left up to right and bottom
    struct Gaps {
        id<MTLTexture> color;
        u32 right = 0;
        u32 bottom = 0;
        u32 halvings = 0;
        u32 block_width = SmallBlocks;
    };
    std::vector<Gaps> gaps; ///< To be filled in
    std::vector<const void*> filled; ///< Textures that had some in this frame
    u32 block_width = SmallBlocks;
    bool filling = false;
    /// Fills in all but those of one texture.
    void FillAllBut(id<MTLTexture> color);
    void Fill(const Gaps& gap);
    /// A texture to read the picture from while it's drawn to, at least this large
    void MakeGapSource(__strong id<MTLTexture>& texture, MTLPixelFormat format, u32 width,
                       u32 height, MTLTextureUsage usage);
    /// Something else is written to all or part of a texture.
    void Overwritten(id<MTLTexture> texture);
    id<MTLTexture> marked_depth = nil; ///< Its blocks are marked,
    u32 marked_width = 0;              ///< from the top left up to here.
    u32 marked_height = 0;
    u8 marked_bits = 0;
    /// In a game's own stencil buffer
    struct {
        const void* depth = nullptr;
        u8 bits = 0;
        u8 under = 0; ///< What the last clear left there
    } kept_marks;
    const void* cleared_depth = nullptr;
    u8 cleared_stencil = 0;
    id<MTLTexture> gap_depth = nil;
    u32 gap_depth_right = 0;
    u32 gap_depth_bottom = 0;
    u32 gap_depth_halvings = 0;
    u32 gap_depth_frames = 0; ///< Since a draw left some
    id<MTLTexture> pass_marks = nil; ///< MarksFor
    id<MTLTexture> gap_source = nil; ///< The picture with its gaps, to fill them from
    id<MTLTexture> gap_blocks = nil; ///< Only the blocks that were drawn, a pixel each
    u32 frames_without_gaps = 0;
    std::array<id<MTLDepthStencilState>, MostHalvings> write_marks; ///< By how many bits they have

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
    bool Touches(id<MTLTexture> texture) const;
    friend class TextureRuntime;
    friend class Surface;
    std::vector<PendingBlit> pending;
    std::unordered_set<const void*> read_back; ///< Textures read back to the CPU before

    Device& device;
    Scheduler& scheduler;
    RenderManager& render_manager;
    BlitPipelines& made = BlitPipelines::Get();
    id<MTLSamplerState> linear_sampler;
    id<MTLSamplerState> nearest_sampler;
    id<MTLDepthStencilState> write_depth_stencil;
    id<MTLDepthStencilState> write_depth; ///< Depth only, the stencil kept
    id<MTLDepthStencilState> no_depth;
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

    /// For tests: of uploads and downloads, see RasterizerMetal::DescribeLaps
    std::pair<u64, u64> Laps() const {
        return {upload_buffer.Lap(), download_buffer.Lap()};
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
    bool uploads_ahead = true;
    StreamBuffer upload_buffer;
    StreamBuffer download_buffer;
};

enum class TextureKind : u32 {
    Base = 0,
    Scaled,
    Custom,
    Copy,
    Num,
};

/// A surface's textures, shared with the framebuffers that draw to it: they follow when it makes
/// one of them anew.
using SurfaceTextures = std::array<id<MTLTexture>, static_cast<u32>(TextureKind::Num)>;

class Surface : public VideoCore::SurfaceBase {
    friend class TextureRuntime;
    friend class Framebuffer;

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
        return Texture(current);
    }

    id<MTLTexture> Texture(TextureKind kind) const {
        MarkUsed();
        return (*textures)[static_cast<u32>(kind)];
    }

    /// Whoever asks for a texture may use it in the command buffer being recorded. A draw that
    /// keeps one from before says so itself.
    void MarkUsed() const {
        used_tick = runtime->GetScheduler().CurrentTick();
    }

    /**
     * Textures are made without the usages that views in other formats need, as the GPU doesn't
     * compress those that have them. This makes one anew with them, contents and all, the first
     * time it needs a view.
     */
    void AllowViews(TextureKind kind);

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
                               const char* name, bool views = false) const;
    id<MTLTexture> __strong& TextureOf(TextureKind kind) {
        return (*textures)[static_cast<u32>(kind)];
    }
    void BlitScale(const VideoCore::TextureBlit& blit, bool up_scale);

    /// Swarm: whether an upload can go to the GPU before everything in the current command
    /// buffer. Nothing in there has used the texture, and it's none that is drawn to.
    bool MayGoAhead() const;

    TextureRuntime* runtime;
    mutable u64 used_tick = 0; ///< The command buffer that may use it
    FormatTraits traits;
    std::shared_ptr<SurfaceTextures> textures = std::make_shared<SurfaceTextures>();
    id<MTLTexture> storage_view;
    id<MTLTexture> stencil_view;
    /// The last download, given again while nothing has written to the surface since: its bytes,
    /// where they came from, and the textures' write counts then (Scheduler::WriteCount).
    std::vector<u8> download_cache;
    std::array<u32, 6> download_key{};
    u64 download_count = 0;
    bool download_cached = false;
    TextureKind current = TextureKind::Base;
};

class Framebuffer : public VideoCore::FramebufferParams {
public:
    Framebuffer(TextureRuntime& runtime, const VideoCore::FramebufferParams& params, Surface* color,
                Surface* depth_stencil);
    ~Framebuffer();

    Framebuffer(const Framebuffer&) = delete;
    Framebuffer& operator=(const Framebuffer&) = delete;
    Framebuffer(Framebuffer&&) noexcept = default;
    Framebuffer& operator=(Framebuffer&&) noexcept = default;

    VideoCore::PixelFormat Format(VideoCore::SurfaceType type) const noexcept {
        return formats[Index(type)];
    }

    id<MTLTexture> Attachment(VideoCore::SurfaceType type) const noexcept {
        const auto& [textures, kind] = attachments[Index(type)];
        return textures ? (*textures)[static_cast<u32>(kind)] : nil;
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

    const std::shared_ptr<DrawnArea>& Drawn() const noexcept {
        return drawn;
    }

    u32 Width() const noexcept {
        return width;
    }

    u32 Height() const noexcept {
        return height;
    }

    /// Whether there's anything to draw to.
    bool IsValid() const noexcept {
        return Attachment(VideoCore::SurfaceType::Color) ||
               Attachment(VideoCore::SurfaceType::DepthStencil) || shadow_texture;
    }

private:
    struct AttachedTexture {
        std::shared_ptr<const SurfaceTextures> textures;
        TextureKind kind = TextureKind::Base;
    };
    std::array<AttachedTexture, 2> attachments{};
    std::array<VideoCore::PixelFormat, 2> formats{VideoCore::PixelFormat::Invalid,
                                                  VideoCore::PixelFormat::Invalid};
    id<MTLTexture> shadow_texture;
    std::shared_ptr<DrawnArea> drawn = std::make_shared<DrawnArea>();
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
