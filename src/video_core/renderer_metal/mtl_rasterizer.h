// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#pragma once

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

    /// HONEYBEE_METAL_LUT_FILTERED=1: the lighting tables also in a texture, for the ubershaders
    /// and Bloom to read with the GPU's filtering. Two rows a table: unsigned, then signed order.
    id<MTLTexture> lut_texture;
    bool lut_texel = false;  ///< lut_texture holds the exact entries (HONEYBEE_METAL_LUT_TEXEL=1)
    bool lut_packed = false; ///< ... or the 3DS's own (HONEYBEE_METAL_LUT_PACKED=1)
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
        u32 count = 0;          ///< Vertices or indices
        u32 index_offset = 0;   ///< In vertex_buffer
        bool indexed = false;   ///< 16-bit indices at index_offset
        bool strip = false;
        bool interpreter = false; ///< The vertex interpreter runs the program
        u32 interp_offset = 0;    ///< Its data, in vertex_buffer
    };
    AcceleratedDraw accelerated{};
    Pica::Shader::Generator::VSPicaUniformData vs_pica_data{};

    /// What a draw binds to the fragment stage (see MSL::Binding).
    std::array<id<MTLTexture>, 12> textures{};
    std::array<id<MTLSamplerState>, 3> samplers{};

    /// What is bound to the render encoder, so a new one gets everything bound again.
    u64 bound_pass = ~0ULL;
    id<MTLRenderPipelineState> bound_pipeline;
    id<MTLDepthStencilState> bound_depth_stencil;
};

} // namespace Metal
