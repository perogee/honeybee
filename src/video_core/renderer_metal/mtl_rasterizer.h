// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#pragma once

#include <optional>
#include <unordered_map>
#include <vector>
#include "video_core/rasterizer_accelerated.h"
#include "video_core/renderer_metal/mtl_pipeline_cache.h"
#include "video_core/renderer_metal/mtl_texture_runtime.h"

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
    bool AccelerateDrawBatch(bool is_indexed) override;
    void FinishStartupWork(const std::atomic_bool& stop_loading) override;
    /// Sends Swarm's waiting copies (before the frame is shown).
    void FlushSwarm();
    void FlushAll() override;
    void FlushRegion(PAddr addr, u32 size) override;
    void InvalidateRegion(PAddr addr, u32 size) override;
    void FlushAndInvalidateRegion(PAddr addr, u32 size) override;
    void ClearAll(bool flush) override;
    bool AccelerateDisplayTransfer(const Pica::DisplayTransferConfig& config) override;
    bool AccelerateTextureCopy(const Pica::DisplayTransferConfig& config) override;
    bool AccelerateFill(const Pica::MemoryFillConfig& config) override;

    /// The cached picture of a screen's framebuffer, if there is one (or can be made).
    bool AccelerateDisplay(const Pica::FramebufferConfig& config, PAddr framebuffer_addr,
                           u32 pixel_stride, ScreenTexture& screen);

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
    void SyncTextureUnits(const Framebuffer* framebuffer);
    void SyncAndUploadLUTs();
    void SyncAndUploadLUTsLF();
    /// Copies the vertex data of a GPU-path draw and describes it; false if it can't be done.
    bool SetupVertexArray(const VertexArrayInfo& info, VertexLayout& layout);
    /// Selects the vertex interpreter for the draw and writes its data; false if it isn't there.
    bool UseVertexInterpreter(const VertexLayout& layout);
    /// Copies the indices as 16 bits, from the first vertex used, and makes fans lists.
    void SetupIndices(const VertexArrayInfo& info, bool is_indexed);
    /// Writes them (or the vertices' order, without indices), each plus an offset. Returns how
    /// many: IndexCount.
    u32 WriteIndices(const VertexArrayInfo& info, bool is_indexed, u16* out, u32 add) const;
    u32 IndexCount() const;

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
    void EncodeDraw(id<MTLRenderCommandEncoder> encoder, bool joinable);

    /// Swarm: draws what waits to be joined, while its encoder is open.
    void DrawJoined();
    /// Joins the draw to the one that waits, if only its vertices are other ones.
    bool JoinDraw();
    /// Makes the draw the one that waits.
    void StartJoined();
    bool Draw(bool accelerate);

    Device& device;
    Scheduler& scheduler;
    RenderManager& render_manager;
    PipelineCache pipeline_cache;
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
        bool joins = false;   ///< Its indices are among those of joined draws
        u32 index_offset = 0; ///< In vertex_buffer
        bool indexed = false; ///< 16-bit indices at index_offset
        bool strip = false;
        bool interpreter = false; ///< The vertex interpreter runs the program
        u32 interp_offset = 0;    ///< Its data, in vertex_buffer
        std::array<u32, 16> strides{};
        VertexArrayInfo info{}; ///< For the indices, when they're written last
        bool is_indexed = false;
        StreamBuffer::Mapping indices{}; ///< Room for them in join_indices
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
    Pica::Shader::Generator::VSPicaUniformData vs_pica_data{};

    /// What a draw binds to the fragment stage (see MSL::Binding).
    std::array<id<MTLTexture>, 12> textures{};
    std::array<id<MTLSamplerState>, 3> samplers{};
    bool reads_target = false; ///< One of the textures is what it draws to

    /// What is bound to the render encoder, so a new one gets everything bound again.
    u64 bound_pass = ~0ULL;
    id<MTLRenderPipelineState> bound_pipeline;
    id<MTLDepthStencilState> bound_depth_stencil;

    /// Swarm: the rest of it, so a draw sends only what changed.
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
        bool luts = false;
        bool vertex_data = false; ///< The interpreter's
        bool interp = false;
        u32 interp_offset = 0;
        u32 vertex_buffers = 0; ///< One bit for each that is bound
        std::array<u32, 16> vertex_offsets{};
        Pica::Shader::Generator::VSUniformData vs_data{};
        Pica::Shader::Generator::VSPicaUniformData vs_pica_data{};
        Pica::Shader::Generator::FSUniformData fs_data{};
        Pica::Shader::Generator::GLSL::UberFSConfigData uber_data{};
        std::array<id<MTLTexture>, 12> textures{};
        std::array<id<MTLSamplerState>, 3> samplers{};
    };
    BoundState bound{};
    bool send_changes_only = false;

    struct Repeat {
        bool valid = false;
        bool possible = false; ///< The draw being done can be repeated
        bool shadow = false;   ///< It draws a shadow map, whose draws are never joined
        std::array<u32, Pica::RegsInternal::NUM_REGS> regs{};
        u64 program_hash = 0;
        u64 swizzle_hash = 0;
        u64 arrivals = 0;
        u64 pass = 0;
        id<MTLRenderCommandEncoder> encoder;
    };
    Repeat repeat{};

    /// Swarm: a draw that waits, so the ones after it with the same state can join it. Its state
    /// is bound to the open encoder already.
    struct Joined {
        u32 count = 0; ///< Indices so far, 0 when none waits
        u32 index_offset = 0;
        bool strip = false;
        u32 binding_count = 0;
        std::array<u32, 16> offsets{};
        std::array<u32, 16> strides{};
    };
    Joined joined{};
    bool join_draws = false;
    std::optional<StreamBuffer> join_indices; ///< Only indices, so joined draws' are in a row
};

} // namespace Metal
