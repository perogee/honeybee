// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#pragma once

#include <algorithm>
#include <array>
#include <atomic>
#include <bit>
#include <chrono>
#include <deque>
#include <memory>
#include <mutex>
#include <optional>
#include <string>
#include <unordered_map>
#include <unordered_set>
#include <vector>
#include "video_core/rasterizer_accelerated.h"
#include "video_core/renderer_metal/mtl_costs.h"
#include "video_core/renderer_metal/mtl_pipeline_cache.h"
#include "video_core/renderer_metal/mtl_pixel_count.h"
#include "video_core/renderer_metal/mtl_texture_runtime.h"
#include "video_core/shader/stage_search.h"

namespace VideoCore {
class CustomTexManager;
class RendererBase;
} // namespace VideoCore

namespace Pica {
struct DisplayTransferConfig;
struct MemoryFillConfig;
struct FramebufferConfig;
} // namespace Pica

namespace Metal {

/// A screen's picture for the renderer to show.
struct ScreenTexture {
    id<MTLTexture> texture;
    /// The part of it, as Vulkan's ScreenInfo::texcoords (the texture is on its side).
    Common::Rectangle<f32> texcoords;
    Common::Rectangle<u32> rect; ///< In the texture, scaled
    u32 res_scale = 1;
    VideoCore::PixelFormat format = VideoCore::PixelFormat::Invalid;
};

class RasterizerMetal : public VideoCore::RasterizerAccelerated {
public:
    RasterizerMetal(Memory::MemorySystem& memory, Pica::PicaCore& pica,
                    VideoCore::CustomTexManager& custom_tex_manager,
                    VideoCore::RendererBase& renderer, Device& device, Scheduler& scheduler,
                    RenderManager& render_manager);
    ~RasterizerMetal() override;

    void TickFrame();

    void DrawTriangles() override;
    void LimitRows(u32 first, u32 last) override {
        if (res_cache.LimitRows(first, last)) {
            repeat.valid = false;
        }
    }
    void StretchTextureRow(u32 unit, u32 row, u32 to) override {
        repeat.valid = false;
        res_cache.StretchTextureRow(unit, row, to);
    }
    void ReadsInPlace(bool in_place) override {
        reads_in_place = in_place;
    }
    bool SeeSent(const Pica::RegsInternal& from, bool arrays) override;
    void PrepareSent() override {
        PrepareSent(~std::size_t{0});
    }
    bool AccelerateDrawBatch(bool is_indexed) override;
    void FinishStartupWork(const std::atomic_bool& stop_loading,
                           const VideoCore::DiskResourceLoadCallback& callback) override;
    void StartShaderList() override;
    void SaveShaderList(const std::string& path, const std::atomic_bool& stop) override;
    void LoadShaderList(const std::string& path) override;
    /// Sends Swarm's waiting copies (before the frame is shown).
    void FlushSwarm();
    void FlushAll() override;
    void FlushRegion(PAddr addr, u32 size) override;
    bool IsRegionDirty(PAddr addr, u32 size) const override {
        return res_cache.IsRegionDirty(addr, size);
    }
    void InvalidateRegion(PAddr addr, u32 size) override;
    void FlushAndInvalidateRegion(PAddr addr, u32 size) override;
    void ClearAll(bool flush) override;
    bool AccelerateDisplayTransfer(const Pica::DisplayTransferConfig& config) override;
    bool AccelerateTextureCopy(const Pica::DisplayTransferConfig& config) override;
    bool AccelerateFill(const Pica::MemoryFillConfig& config) override;

    /// The cached picture of a screen's framebuffer, if there is one (or can be made).
    bool AccelerateDisplay(const Pica::FramebufferConfig& config, PAddr framebuffer_addr,
                           u32 pixel_stride, ScreenTexture& screen);

    /// For tests: how many times each buffer that draws fill in turn was filled
    std::string DescribeLaps();

    PipelineCache& GetPipelineCache() {
        return pipeline_cache;
    }

private:
    /// The PICA's state for drawing, in Metal's terms.
    struct DrawState {
        PipelineKey pipeline{};
        DepthStencilKey depth_stencil{};
        Pica::RasterizerRegs::CullMode cull_mode{};
        bool flip_viewport = false;
        u32 blend_color = 0;
        u8 stencil_reference = 0;
    };

    void SyncDrawState();
    /// How a draw writes its color, for its pipeline
    static void SetOutput(PipelineKey& key, const Pica::RegsInternal& from);

    /// Draws that were sent with a configuration that none had before
    struct Sent {
        std::unique_ptr<Pica::RegsInternal> regs;
        bool arrays;
        std::chrono::steady_clock::time_point time;
    };
    static constexpr std::size_t MostSentAtOnce = 4; ///< Before a draw
    /// Prepares that many of them at most.
    void PrepareSent(std::size_t most);
    std::unordered_set<u64> sent_known; ///< Only for the thread that sends, as the next
    u64 sent_last = 0;
    bool use_sent = true;
    std::mutex sent_mutex;
    std::deque<Sent> sent;
    std::atomic_bool any_sent = false;

    /// @param in_place Unit 0 is what's drawn to, and the shader reads it there.
    void SyncTextureUnits(const Framebuffer* framebuffer, bool in_place);
    void SyncAndUploadLUTs();
    void SyncAndUploadLUTsLF();
    /// Copies the vertex data of a GPU-path draw and describes it; false if it can't be done.
    bool SetupVertexArray(const VertexArrayInfo& info, VertexLayout& layout);
    /// Selects the vertex interpreter for the draw and writes its data; false if it isn't there.
    bool UseVertexInterpreter(const VertexLayout& layout);
    /// Copies the indices as 16 bits, from the first vertex used, and makes fans lists.
    void SetupIndices(const VertexArrayInfo& info, bool is_indexed);
    /// Puts data a draw reads into vertex_buffer, or finds it there from an earlier draw, and
    /// returns where. `how` is everything else that decides what `write` makes of it.
    template <typename Write>
    u32 PlaceDrawData(PAddr addr, u32 read_size, u32 size, const std::array<u64, 2>& how,
                      Write&& write);
    /// Brings vs_pica_data up to date for the draw.
    void SyncProgramUniforms();
    bool ProgramUniformsChanged() const; ///< Whether they aren't what is bound

    void CountUbershader(bool uses_uber) const;

    /// Swarm: whether a draw needs the same setup as the one before, all but its vertices and its
    /// program's uniforms; and draws it that way.
    bool RepeatsLast();
    void RepeatDraw();
    /// Keeps what the draw just done was made from, for RepeatsLast.
    void KeepForRepeats(u64 arrivals);

    void BindVertices(id<MTLRenderCommandEncoder> encoder);
    void BindVertexBuffer(id<MTLRenderCommandEncoder> encoder, u32 index, u32 offset);
    void BindProgramUniforms(id<MTLRenderCommandEncoder> encoder);
    /// The draw itself, with everything bound.
    void EncodeDraw(id<MTLRenderCommandEncoder> encoder);

    bool Draw(bool accelerate);

    Device& device;
    Scheduler& scheduler;
    RenderManager& render_manager;
    std::unique_ptr<PipelineCache> own_pipeline_cache;
    PipelineCache& pipeline_cache;
    TextureRuntime runtime;
    RasterizerCache res_cache;

    StreamBuffer vertex_buffer;
    StreamBuffer texture_buffer;    ///< Proctex tables
    StreamBuffer texture_lf_buffer; ///< Lighting and fog tables

    /// Jelly's decoded vertex programs, by configuration and length
    struct JellyProgram {
        std::vector<u32> code;
        u32 inputs = 0xFFFF; ///< Input registers it reads
    };
    std::unordered_map<u64, JellyProgram> jelly_programs;

    DrawState state{};

    /// The GPU path's draw: where its vertex data is, and how to draw it.
    struct AcceleratedDraw {
        std::array<u32, 16> binding_offsets{};
        u32 binding_count = 0;
        u32 count = 0;        ///< Vertices or indices
        u32 index_offset = 0; ///< In vertex_buffer
        bool indexed = false; ///< 16-bit indices at index_offset
        bool strip = false;
        bool interpreter = false; ///< The vertex interpreter runs the program
        u32 interp_offset = 0;    ///< Its data, in vertex_buffer
    };
    AcceleratedDraw accelerated{};

    /// The fixed attributes written last, used again while nothing changes
    struct FixedAttributes {
        std::array<float, 17 * 4> data{};
        u32 size = 0;
        u32 offset = 0;
        u64 tick = 0; ///< The ring keeps them until the GPU is done with this
    };
    FixedAttributes fixed_attributes{};

    /// Where in vertex_buffer something is, and the lap it was written in
    struct Placed {
        u32 offset = 0;
        u64 lap = 0; ///< 0: nowhere
    };
    Placed program_uniforms{}; ///< vs_pica_data as it is now

    /// Vertices and indices in vertex_buffer, by the memory they come from and their layout
    struct KeptData : Placed {
        u64 version = 0;
        u64 frame = 0; ///< Used last
    };
    std::unordered_map<u64, KeptData> kept_data;
    u64 frame_number = 0;
    Pica::Shader::Generator::VSPicaUniformData vs_pica_data{};

    /// Bloom: makes shaders for color stages found in the game's memory.
    void PrepareFoundStages();
    void AddFoundStages(const Pica::Shader::StageSearch::Stages& stages,
                        const Pica::Shader::LightConfig& lighting);
    std::optional<Pica::Shader::StageSearch> stage_search;
    /// The lighting settings the game drew with, for stages that use the light
    std::vector<Pica::Shader::LightConfig> known_lighting;
    std::vector<Pica::Shader::StageSearch::Stages> lit_stages; ///< Found, for those yet to come
    std::deque<Pica::Shader::FSConfig> found_configs;          ///< To be prepared
    bool uses_w_buffer = false; ///< The game does, so what's found may be drawn with it.

    /**
     * While ubershaders draw more than the GPU keeps up with, a picture's work goes to it in
     * pieces, and the next piece is only drawn once little is left ahead of it. So each piece gets
     * the shaders that are ready by then, even within a picture.
     */
    void CountWork();     ///< A draw was encoded.
    void HandOverPiece(); ///< After a draw: hands over what there is and waits, if it's worth it.
    void LearnPieces();   ///< Learns the ubershaders' speed from the pieces the GPU finished.
    /// Learns how much longer the ubershaders make a frame, for HalvingsFor.
    void MeasureFrames();
    double TimeForFrame() const; ///< That the GPU has for this frame's picture (milliseconds)
    /// What's left of it at the frame's first stand-in, if the display needs a picture earlier
    double TimeForStandIns();
    double TimeAhead() const; ///< Of the ubershader work the GPU still has (milliseconds)

    /**
     * How often a stand-in's draw halves its pixels (see BlitHelper): as often as it takes for the
     * GPU to be done in time, with what the frame's stand-ins still to come may need.
     * @param pixels Millions of pixels the draw may cover
     */
    u32 HalvingsFor(const Framebuffer& framebuffer, double pixels, u32 most_marks);
    /// Picks the blocks that suit most of the picture's work, as long as none were left out yet.
    void ChooseBlocks(double pixels, u32 scale);
    /// The shaders' configuration for registers, without what the depth buffer decides
    Pica::Shader::FSConfig MakeConfig(const Pica::RegsInternal& from, bool no_depth_output) const;

    /// What stand-ins have to draw in the rest of a picture's command lists, as far as they're
    /// there, read before it's drawn
    struct Ahead {
        /// Milliseconds with all pixels
        struct Work {
            double divisible = 0.0; ///< By leaving out blocks
            double by_itself = 0.0; ///< If those are OwnBlocks (PipelineCache::LeavesOutItself)
            double fixed = 0.0;
            double passes = 0.0;
        };
        u64 list = 0;          ///< PicaCore::ListNumber where it was read,
        u64 last = 0;          ///< and of the last one that was.
        bool complete = false; ///< No others follow in the same picture.
        u64 first = 0;         ///< PicaCore::DrawNumber of the first one
        std::vector<Work> rest;                 ///< From each draw to the last
        std::unordered_map<PAddr, double> into; ///< Millions of wide pixels for each color target
        bool use = true;                        ///< For tests
    };
    Ahead ahead;
    /// How wide the blocks are that stand-ins leave out by themselves. A block should stay about as
    /// small as the console's pixels, but small ones save less.
    static constexpr u32 OwnBlocks(u32 scale) {
        return std::clamp(std::bit_floor(scale * 4 / 3), BlitHelper::SmallBlocks,
                          BlitHelper::LargeBlocks);
    }
    double usual_share = 0.3; ///< PipelineCache::UbershaderShare, of the last stand-ins
    /// Whether it's large enough to be (a good part of) what a screen shows
    static bool IsPicture(const Framebuffer& framebuffer);
    /// Reads the current list to its end, and those after it, if that hasn't happened yet.
    void LookAhead(u32 scale);
    /// Whether the current draw is one of those that were read.
    bool KnowsAhead() const;
    /// From the current draw on
    Ahead::Work WorkAhead() const;

    /// Whether the last pipeline is one whose draws may be drawn with fewer pixels: never one with
    /// the game's own shader.
    bool CanLeaveOut() const;
    /// Millions of pixels a rectangle has
    static double Pixels(double width, double height) {
        return width * height / 1e6;
    }

    /// The color and depth targets of the last draw that used both, and its pass's textures.
    struct DepthTarget {
        std::array<void*, 2> textures{};
        u32 color_address{};
        u32 depth_address{};
        u32 color_format{};
        u32 depth_format{};
        u32 width{};
        u32 height{};

        bool operator==(const DepthTarget&) const = default;
    };
    DepthTarget depth_target{};

    struct Piece {
        u64 tick;
        double uber_pixels; ///< Millions of pixels the ubershader draws may cover
        double other_pixels;
        bool lowered; ///< Some of their pixels were left out.
    };
    std::deque<Piece> pieces; ///< Handed over, not known to be finished
    double uber_pixels = 0.0; ///< Not handed over yet
    double other_pixels = 0.0;
    bool has_lowered = false;
    double uber_time = 0.0; ///< Milliseconds per million pixels, as measured (0: not yet)
    /// The same before any picture showed it, from the test when the app or the game starts
    double FirstUberTime() const;
    /// The same for draws of a scene that no picture was measured with yet
    double NewUberTime() const;
    /// Takes a measured time for some of their pixels into account. That covers how much draws
    /// cover and how fast the GPU is now: a hot one slows down gradually, up to half its speed,
    /// and the system's thermal state doesn't say by how much.
    /// @param lowered Some were left out, so much of the time may be that of other things.
    void Learn(double time, double pixels, bool lowered);
    /// After pictures without any, the last ones say little about these.
    void BeginStandIns();
    bool learns_from_frames = true; ///< For tests
    double learned_time = 0.0;
    double learned_pixels = 0.0;
    std::chrono::steady_clock::time_point front_since{}; ///< When the GPU could begin the first one
    bool use_pieces = true;
    bool use_one_size = true;
    bool use_in_place = true;
    bool use_leave_out = true;
    bool use_clean_up = true;
    bool use_corner_check = true;
    double frame_uber_pixels = 0.0;       ///< Of this frame, with what was left out
    double frame_drawn_pixels = 0.0; ///< The same without that
    double frame_uber_time = 0.0; ///< What this frame's take by draw_time, without what's left out
    double frame_new_time = 0.0;  ///< Of new configurations, with what was left out
    double draw_time = 0.0;       ///< uber_time for the current draw

    /// What the GPU takes for each kind of work, learned from whole pictures
    PictureCosts costs;
    bool use_costs = true;
    PictureWork WorkSoFar() const;
    /// With what's still to come, as far as that's known, but without the stand-ins' pixels
    PictureWork ExpectedWork() const;
    /// Milliseconds for this picture without the stand-ins' pixels
    double RestTime() const;
    u32 frame_num_draws = 0;
    u64 frame_first_pass = 0;
    double frame_fill_time = 0.0; ///< For what was left out
    PictureWork last_work;        ///< The last picture's that had draws

    /// How much draws cover of their rectangles, nothing without counting
    std::optional<PixelCounter> pixel_counter;
    struct Covered {
        double counted;
        double pixels; ///< Of the rectangles

        void Add(double new_counted, double new_pixels, double kept) {
            counted = counted * kept + new_counted;
            pixels = pixels * kept + new_pixels;
        }
        double Part() const {
            return counted / pixels;
        }
    };
    std::unordered_map<u64, Covered> covered; ///< By PipelineCache::ConfigHash
    Covered usually_covered;                  ///< By all of them
    double CoveredBy(u64 config) const;
    /// What a pixel of the current draw's rectangle costs, as a share of a wide shader's
    double DrawShare() const;
    /// Around a draw
    void BeginCount(id<MTLRenderCommandEncoder> encoder);
    void EndCount(id<MTLRenderCommandEncoder> encoder);
    void LearnCovered();
    bool draw_is_new = false;     ///< See PipelineCache::IsNew
    double frame_itself_time = 0.0; ///< Of draws that leave out pixels by themselves, with those
    double last_itself_time = 0.0;  ///< In the last frame that drew something
    double last_uber_pixels = 0.0;        ///< Of the last frame that drew something
    bool begins_stand_ins = true;         ///< It had none.
    /// What the ubershaders have to draw into a texture, in millions of the wide ones' pixels
    struct TargetWork {
        u64 frame = 0;       ///< The last one that drew into it
        double now = 0.0;    ///< In that frame, so far
        double before = 0.0; ///< In the one before it that did
        double ahead = 0.0;  ///< With what the command list still has, once that's known
        u32 fills = 0;       ///< How often left out blocks have to be filled in
        u32 fills_before = 0;
    };
    std::unordered_map<const void*, TargetWork> target_works;
    TargetWork* target_work = nullptr;    ///< The last draw's
    bool use_shape_detail = true;
    bool use_pollen_detail = true;
    bool use_large_blocks = true;
    StencilUse stencil_use;
    struct FrameTime {
        u64 begin; ///< Its first tick
        u64 end;
        double available; ///< TimeForFrame, or more if the display leaves it
        bool ubershaders; ///< Or materials' shaders
        u32 halvings;     ///< The most a draw had
        bool could_halve; ///< Ubershaders had a good part in it.
        double uber_pixels; ///< Of those, without what was left out
        PictureWork work;
        double fill_time;
        u64 number;
    };
    void LearnCosts(const FrameTime& frame, double time);
    std::deque<FrameTime> frame_times; ///< Frames with draws the GPU isn't known to have finished
    u64 frame_tick = 0;                ///< This frame's first
    u64 due_frame = ~0ULL;             ///< The one that due_time is for
    double due_time = 0.0;             ///< See TimeForStandIns
    bool use_deadline = true;          ///< For tests
    u64 last_drawn_frame = 0;
    bool frame_draws = false;
    bool frame_ubershaders = false;
    double plain_time = 0.0; ///< Of the last frame with only its own shaders, in milliseconds
    MeasuredDetail measured_detail;
    u64 scene_tick = 0;     ///< The first of the last frame with many new configurations
    u32 frame_halvings = 0; ///< The most so far: the blocks left out later are left out before too.
    u32 most_halvings = BlitHelper::MostHalvings;
    u32 halvings = 0;                ///< The last draw's
    std::optional<u32> halvings_set; ///< For tests: always this often

    /// What a draw binds to the fragment stage (see MSL::Binding).
    std::array<id<MTLTexture>, 12> textures{};
    std::array<id<MTLSamplerState>, 3> samplers{};
    bool reads_target = false;   ///< One of the textures is what it draws to
    bool reads_in_place = false; ///< That's unit 0, and each pixel reads its own place

    /// What is bound to the render encoder, so a new one gets everything bound again.
    u64 bound_pass = ~0ULL;
    id<MTLRenderPipelineState> bound_pipeline;
    id<MTLDepthStencilState> bound_depth_stencil;

    /// The rest of it, so a draw sends only what changed.
    struct BoundState {
        bool output = false; ///< Whether the next six are set
        MTLViewport viewport{};
        MTLScissorRect scissor{};
        MTLCullMode cull = MTLCullModeNone;
        MTLWinding winding = MTLWindingClockwise;
        u32 blend_color = 0;
        u8 stencil_reference = 0;

        bool vs = false;
        bool vs_pica = false;
        bool fs = false;
        bool uber = false;
        std::optional<u32> uber_shape; ///< The shape of layers its numbers are for
        u64 uber_pollen = 0;           ///< Or the mini shader
        std::array<f32, 2> uber_blocks{}; ///< For a shader that leaves out pixels by itself
        const void* blocks = nullptr;  ///< Its table of blocks
        bool luts = false;
        bool vertex_data = false; ///< The interpreter's
        u32 vertex_buffers = 0; ///< One bit for each that is bound
        std::array<u32, 16> vertex_offsets{};
        Pica::Shader::Generator::VSUniformData vs_data{};
        u32 vs_pica_offset = 0; ///< Of vs_pica_data in vertex_buffer
        Pica::Shader::Generator::FSUniformData fs_data{};
        Pica::Shader::Generator::GLSL::UberFSConfigData uber_data{};
        std::array<id<MTLTexture>, 12> textures{};
        std::array<id<MTLSamplerState>, 3> samplers{};
    };
    BoundState bound{};

    struct Repeat {
        bool valid = false;
        bool possible = false; ///< The draw being done can be repeated
        std::array<u32, Pica::RegsInternal::NUM_REGS> regs{};
        u64 program_hash = 0;
        u64 swizzle_hash = 0;
        u64 arrivals = 0;
        u64 pass = 0;
        id<MTLRenderCommandEncoder> encoder;
    };
    Repeat repeat{};
};

} // namespace Metal
