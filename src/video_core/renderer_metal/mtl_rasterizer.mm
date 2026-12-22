// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include <bit>
#include <cstring>
#include "common/alignment.h"
#include "common/literals.h"
#include "common/logging/log.h"
#include "common/math_util.h"
#include "core/memory.h"
#include "video_core/perf_counters.h"
#include "video_core/pica/pica_core.h"
#include "video_core/pica_thread.h"
#include "video_core/renderer_metal/mtl_rasterizer.h"
#include "video_core/shader/generator/msl_shader_gen.h"
#include "video_core/texture/texture_decode.h"

namespace Metal {

namespace {

using namespace Common::Literals;
using VideoCore::PixelFormat;
using VideoCore::SurfaceType;
namespace Binding = Pica::Shader::Generator::MSL::Binding;

constexpr u32 VertexBufferSize = 32_MiB;
constexpr u32 TextureBufferSize = 2_MiB;

static_assert(sizeof(Pica::Shader::Generator::FSUniformData) == 0x530,
              "FSUniformData must match FSData in msl_shader_gen.cpp");
static_assert(sizeof(Pica::Shader::Generator::VSUniformData) == 32,
              "VSUniformData must match VSData in msl_shader_gen.cpp");

/// Games draw opaque surfaces with blending that keeps the new color and nothing of the old one.
bool IsPlainCopy(const PipelineKey& key) {
    using Equation = Pica::FramebufferRegs::BlendEquation;
    using Factor = Pica::FramebufferRegs::BlendFactor;
    const auto is_copy = [](Equation equation, Factor source, Factor dest) {
        return (equation == Equation::Add || equation == Equation::Subtract) &&
               source == Factor::One && dest == Factor::Zero;
    };
    return key.blend_enable && is_copy(key.color_eq, key.src_color, key.dst_color) &&
           is_copy(key.alpha_eq, key.src_alpha, key.dst_alpha);
}

} // Anonymous namespace

RasterizerMetal::RasterizerMetal(Memory::MemorySystem& memory, Pica::PicaCore& pica,
                                 VideoCore::CustomTexManager& custom_tex_manager,
                                 VideoCore::RendererBase& renderer, Device& device_,
                                 Scheduler& scheduler_, RenderManager& render_manager_)
    : RasterizerAccelerated{memory, pica}, device{device_}, scheduler{scheduler_},
      render_manager{render_manager_}, pipeline_cache{device_},
      runtime{device_, scheduler_, render_manager_},
      res_cache{memory, custom_tex_manager, runtime, regs, renderer},
      vertex_buffer{device_, scheduler_, VertexBufferSize, "Vertices"},
      texture_buffer{device_, scheduler_, TextureBufferSize, "Proctex tables"},
      texture_lf_buffer{device_, scheduler_, TextureBufferSize, "Lighting tables"} {
    vertex_depth_range = pipeline_cache.GetProfile().has_vertex_depth_range;
    scheduler.AddOnSubmit([this](id<MTLCommandBuffer>) { bound_pass = ~0ULL; });
}

RasterizerMetal::~RasterizerMetal() {
    scheduler.Finish();
}

void RasterizerMetal::TickFrame() {
    res_cache.TickFrame();
}

void RasterizerMetal::SyncDrawState() {
    SyncDrawUniforms();

    const auto& output_merger = regs.framebuffer.output_merger;
    const auto& framebuffer = regs.framebuffer.framebuffer;
    state.cull_mode = regs.rasterizer.cull_mode;
    state.flip_viewport = framebuffer.IsFlipped();

    PipelineKey& key = state.pipeline;
    key.blend_enable = output_merger.alphablend_enable;
    key.color_eq = output_merger.alpha_blending.blend_equation_rgb;
    key.alpha_eq = output_merger.alpha_blending.blend_equation_a;
    key.src_color = output_merger.alpha_blending.factor_source_rgb;
    key.dst_color = output_merger.alpha_blending.factor_dest_rgb;
    key.src_alpha = output_merger.alpha_blending.factor_source_a;
    key.dst_alpha = output_merger.alpha_blending.factor_dest_a;
    state.blend_color = output_merger.blend_const.raw;
    const bool plain_copy = IsPlainCopy(key);
    if (!key.blend_enable || plain_copy) {
        key.blend_enable = 0;
        key.color_eq = key.alpha_eq = {};
        key.src_color = key.dst_color = key.src_alpha = key.dst_alpha = {};
    }

    u8 color_mask = framebuffer.allow_color_write != 0
                        ? static_cast<u8>((output_merger.depth_color_mask >> 8) & 0xF)
                        : 0;
    // Logic operations are done by the shader; this one keeps the color as it is.
    if (!output_merger.alphablend_enable &&
        output_merger.logic_op == Pica::FramebufferRegs::LogicOp::NoOp) {
        color_mask = 0;
    }
    key.write_mask = color_mask;

    // Like the depth test, a disabled stencil test still runs its operations as if it always
    // passed (Fire Emblem Warriors stamps its characters' outline IDs that way).
    const auto& stencil_test = output_merger.stencil_test;
    using StencilAction = Pica::FramebufferRegs::StencilAction;
    const bool has_stencil_buffer =
        framebuffer.depth_format == Pica::FramebufferRegs::DepthFormat::D24S8;
    const bool changes_stencil =
        framebuffer.allow_depth_stencil_write != 0 && stencil_test.write_mask != 0 &&
        (stencil_test.action_stencil_fail != StencilAction::Keep ||
         stencil_test.action_depth_fail != StencilAction::Keep ||
         stencil_test.action_depth_pass != StencilAction::Keep);
    DepthStencilKey& ds = state.depth_stencil;
    ds.stencil_test = has_stencil_buffer && (stencil_test.enable || changes_stencil);
    ds.stencil_fail = stencil_test.action_stencil_fail;
    ds.depth_pass = stencil_test.action_depth_pass;
    ds.depth_fail = stencil_test.action_depth_fail;
    ds.stencil_func = stencil_test.enable ? stencil_test.func.Value()
                                          : Pica::FramebufferRegs::CompareFunc::Always;
    ds.read_mask = stencil_test.input_mask;
    ds.write_mask =
        framebuffer.allow_depth_stencil_write != 0 ? static_cast<u8>(stencil_test.write_mask) : 0;
    state.stencil_reference = stencil_test.reference_value;

    ds.depth_test = output_merger.depth_test_enable == 1 || output_merger.depth_write_enable == 1;
    ds.depth_func = output_merger.depth_test_enable == 1
                        ? output_merger.depth_test_func.Value()
                        : Pica::FramebufferRegs::CompareFunc::Always;
    ds.depth_write = framebuffer.allow_depth_stencil_write != 0 && output_merger.depth_write_enable;
}

void RasterizerMetal::DrawTriangles() {
    VideoCore::CheckGpuOwner("DrawTriangles");
    if (vertex_batch.empty()) {
        return;
    }
    Draw();
    vertex_batch.clear();
}

bool RasterizerMetal::Draw() {
    VideoCore::Bump(VideoCore::g_perf_counters.draws);
    SyncDrawState();

    const bool shadow_rendering = regs.framebuffer.IsShadowRendering();
    const bool has_stencil = regs.framebuffer.HasStencil();
    const PipelineKey& key = state.pipeline;
    const DepthStencilKey& ds = state.depth_stencil;

    const bool write_color_fb = shadow_rendering || key.write_mask != 0;
    const bool write_depth_fb = (ds.depth_test && ds.depth_write) ||
                                (has_stencil && ds.stencil_test && ds.write_mask != 0);
    const bool using_color_fb =
        regs.framebuffer.framebuffer.GetColorBufferPhysicalAddress() != 0 && write_color_fb;
    const bool using_depth_fb =
        !shadow_rendering && regs.framebuffer.framebuffer.GetDepthBufferPhysicalAddress() != 0 &&
        (write_depth_fb || regs.framebuffer.output_merger.depth_test_enable != 0 ||
         (has_stencil && ds.stencil_test));

    const auto fb_helper = res_cache.GetFramebufferSurfaces(using_color_fb, using_depth_fb);
    const Framebuffer* framebuffer = fb_helper.Framebuffer();
    if (!framebuffer->IsValid()) {
        return true;
    }

    const auto draw_rect = fb_helper.DrawRect();
    if (draw_rect.GetArea() == 0) {
        return true;
    }
    Common::Rectangle<u32> scissor_rect = draw_rect;
    if (regs.rasterizer.scissor_test.mode == Pica::RasterizerRegs::ScissorMode::Include) {
        const Common::Rectangle<s32> draw = draw_rect;
        const Common::Rectangle<s32> box = fb_helper.Scissor();
        const Common::Rectangle<s32> both{
            std::max(draw.left, box.left), std::min(draw.top, box.top),
            std::min(draw.right, box.right), std::max(draw.bottom, box.bottom)};
        if (both.left >= both.right || both.bottom >= both.top) {
            return true; // Nothing is inside of it.
        }
        scissor_rect = both;
    }

    const auto [scissor_x1, scissor_y2, scissor_x2, scissor_y1] = fb_helper.Scissor();
    if (fs_data.scissor_x1 != scissor_x1 || fs_data.scissor_x2 != scissor_x2 ||
        fs_data.scissor_y1 != scissor_y1 || fs_data.scissor_y2 != scissor_y2) {
        fs_data.scissor_x1 = scissor_x1;
        fs_data.scissor_x2 = scissor_x2;
        fs_data.scissor_y1 = scissor_y1;
        fs_data.scissor_y2 = scissor_y2;
    }

    SyncTextureUnits(framebuffer);

    const Pica::Shader::FSConfig fs_config{regs};
    pipeline_cache.UseFragmentShader(fs_config);

    SyncAndUploadLUTs();
    SyncAndUploadLUTsLF();

    PipelineKey pipeline_key = key;
    pipeline_key.color = framebuffer->Format(SurfaceType::Color);
    pipeline_key.depth = framebuffer->Format(SurfaceType::DepthStencil);
    pipeline_key.shadow = shadow_rendering;
    pipeline_cache.SetBlendState(pipeline_key, regs.framebuffer.output_merger.logic_op);
    id<MTLRenderPipelineState> pipeline = pipeline_cache.GetPipeline(pipeline_key);
    if (!pipeline) {
        return false;
    }
    DepthStencilKey ds_key = ds;
    if (pipeline_key.depth == PixelFormat::Invalid || shadow_rendering) {
        ds_key = {};
    } else if (pipeline_key.depth != PixelFormat::D24S8) {
        ds_key.stencil_test = 0;
    }
    if (!ds_key.depth_test) {
        ds_key.depth_write = 0;
        ds_key.depth_func = {};
    }
    if (!ds_key.stencil_test) {
        ds_key.read_mask = ds_key.write_mask = 0;
        ds_key.stencil_func = {};
        ds_key.stencil_fail = ds_key.depth_fail = ds_key.depth_pass = {};
    }
    id<MTLDepthStencilState> depth_stencil = pipeline_cache.GetDepthStencil(ds_key);

    const u32 vertex_count = static_cast<u32>(vertex_batch.size());
    const u32 vertex_size = vertex_count * sizeof(HardwareVertex);
    const auto mapping = vertex_buffer.Map(vertex_size, 4);
    std::memcpy(mapping.data, vertex_batch.data(), vertex_size);
    vertex_buffer.Commit(vertex_size);

    render_manager.BeginRendering(framebuffer);
    id<MTLRenderCommandEncoder> encoder = render_manager.Encoder();
    const bool new_pass = bound_pass != render_manager.PassNumber();
    if (new_pass) {
        bound_pass = render_manager.PassNumber();
        bound_pipeline = nil;
        bound_depth_stencil = nil;
        [encoder setDepthClipMode:MTLDepthClipModeClamp];
    }
    if (pipeline != bound_pipeline) {
        [encoder setRenderPipelineState:pipeline];
        bound_pipeline = pipeline;
    }
    if (depth_stencil != bound_depth_stencil) {
        [encoder setDepthStencilState:depth_stencil];
        bound_depth_stencil = depth_stencil;
    }

    // As MoltenVK does for the Vulkan backend: the same viewport, and Vulkan's winding.
    const auto viewport = fb_helper.Viewport();
    [encoder setViewport:MTLViewport{static_cast<double>(viewport.x),
                                     static_cast<double>(viewport.y),
                                     static_cast<double>(viewport.width),
                                     static_cast<double>(viewport.height), 0.0, 1.0}];
    const u32 fb_width = framebuffer->Width();
    const u32 fb_height = framebuffer->Height();
    const u32 scissor_left = std::min(scissor_rect.left, fb_width);
    const u32 scissor_top = std::min(scissor_rect.bottom, fb_height);
    const u32 scissor_right = std::min(scissor_rect.right, fb_width);
    const u32 scissor_bottom = std::min(scissor_rect.top, fb_height);
    if (scissor_right <= scissor_left || scissor_bottom <= scissor_top) {
        return true;
    }
    [encoder setScissorRect:MTLScissorRect{scissor_left, scissor_top, scissor_right - scissor_left,
                                           scissor_bottom - scissor_top}];

    using CullMode = Pica::RasterizerRegs::CullMode;
    switch (state.cull_mode) {
    case CullMode::KeepClockWise:
    case CullMode::KeepCounterClockWise:
        [encoder setCullMode:state.flip_viewport ? MTLCullModeFront : MTLCullModeBack];
        break;
    default:
        [encoder setCullMode:MTLCullModeNone];
        break;
    }
    [encoder setFrontFacingWinding:state.cull_mode == CullMode::KeepCounterClockWise
                                       ? MTLWindingClockwise
                                       : MTLWindingCounterClockwise];
    const Common::Vec4f blend{static_cast<float>(state.blend_color & 0xFF) / 255.0f,
                              static_cast<float>((state.blend_color >> 8) & 0xFF) / 255.0f,
                              static_cast<float>((state.blend_color >> 16) & 0xFF) / 255.0f,
                              static_cast<float>((state.blend_color >> 24) & 0xFF) / 255.0f};
    [encoder setBlendColorRed:blend.r() green:blend.g() blue:blend.b() alpha:blend.a()];
    [encoder setStencilReferenceValue:state.stencil_reference];

    [encoder setVertexBytes:&vs_data length:sizeof(vs_data) atIndex:Binding::VSUniforms];
    [encoder setVertexBuffer:vertex_buffer.Handle()
                      offset:mapping.offset
                     atIndex:Binding::VertexBuffers];
    [encoder setFragmentBytes:&fs_data length:sizeof(fs_data) atIndex:Binding::FSUniforms];
    [encoder setFragmentBuffer:texture_lf_buffer.Handle() offset:0 atIndex:Binding::LutLF];
    [encoder setFragmentBuffer:texture_buffer.Handle() offset:0 atIndex:Binding::LutRG];
    [encoder setFragmentBuffer:texture_buffer.Handle() offset:0 atIndex:Binding::LutRGBA];
    if (pipeline_cache.UsingUbershader()) {
        VideoCore::Bump(VideoCore::g_perf_counters.uber_draws);
        const auto& uber = pipeline_cache.UberConfig();
        [encoder setFragmentBytes:&uber length:sizeof(uber) atIndex:Binding::UberConfig];
    }
    for (u32 i = 0; i < textures.size(); ++i) {
        if (textures[i]) {
            [encoder setFragmentTexture:textures[i] atIndex:i];
        }
    }
    for (u32 i = 0; i < samplers.size(); ++i) {
        [encoder setFragmentSamplerState:samplers[i] atIndex:i];
    }
    vs_data_dirty = false;
    fs_data_dirty = false;

    [encoder drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:vertex_count];
    return true;
}

void RasterizerMetal::SyncTextureUnits(const Framebuffer* framebuffer) {
    using TextureType = Pica::TexturingRegs::TextureConfig::TextureType;
    textures.fill(nil);

    Surface& null_surface = res_cache.GetSurface(VideoCore::NULL_SURFACE_ID);
    id<MTLSamplerState> null_sampler = res_cache.GetSampler(VideoCore::NULL_SAMPLER_ID).Handle();
    id<MTLTexture> color_attachment = framebuffer->Attachment(SurfaceType::Color);

    const auto pica_textures = regs.texturing.GetTextures();
    for (u32 index = 0; index < pica_textures.size(); ++index) {
        const auto& texture = pica_textures[index];
        textures[index] = null_surface.Texture();
        samplers[index] = null_sampler;
        if (!texture.enabled) {
            continue;
        }
        if (index == 0) {
            switch (texture.config.type.Value()) {
            case TextureType::Shadow2D: {
                Surface& surface = res_cache.GetTextureSurface(texture);
                surface.flags |= VideoCore::SurfaceFlagBits::ShadowSource;
                textures[Binding::ShadowTexture] = surface.StorageView();
                continue;
            }
            case TextureType::ShadowCube: {
                using CubeFace = Pica::TexturingRegs::CubeFace;
                auto info = Pica::Texture::TextureInfo::FromPicaRegister(texture.config,
                                                                         texture.format);
                constexpr std::array faces = {
                    CubeFace::PositiveX, CubeFace::NegativeX, CubeFace::PositiveY,
                    CubeFace::NegativeY, CubeFace::PositiveZ, CubeFace::NegativeZ,
                };
                for (CubeFace face : faces) {
                    info.physical_address = regs.texturing.GetCubePhysicalAddress(face);
                    const VideoCore::SurfaceId id = res_cache.GetTextureSurface(info);
                    Surface& surface = res_cache.GetSurface(id);
                    surface.flags |= VideoCore::SurfaceFlagBits::ShadowSource;
                    textures[Binding::ShadowCubeFaces + static_cast<u32>(face)] =
                        surface.StorageView();
                }
                continue;
            }
            case TextureType::TextureCube: {
                using CubeFace = Pica::TexturingRegs::CubeFace;
                const VideoCore::TextureCubeConfig config = {
                    .px = regs.texturing.GetCubePhysicalAddress(CubeFace::PositiveX),
                    .nx = regs.texturing.GetCubePhysicalAddress(CubeFace::NegativeX),
                    .py = regs.texturing.GetCubePhysicalAddress(CubeFace::PositiveY),
                    .ny = regs.texturing.GetCubePhysicalAddress(CubeFace::NegativeY),
                    .pz = regs.texturing.GetCubePhysicalAddress(CubeFace::PositiveZ),
                    .nz = regs.texturing.GetCubePhysicalAddress(CubeFace::NegativeZ),
                    .width = texture.config.width,
                    .levels = texture.config.lod.max_level + 1,
                    .format = texture.format,
                };
                Surface& surface = res_cache.GetTextureCube(config);
                textures[Binding::TextureCube] = surface.Texture();
                samplers[0] = res_cache.GetSampler(texture.config).Handle();
                continue;
            }
            default:
                break;
            }
        }
        Surface& surface = res_cache.GetTextureSurface(texture);
        Sampler& sampler = res_cache.GetSampler(texture.config);
        id<MTLTexture> view = surface.Texture();
        if (view && view == color_attachment) {
            // Drawing reads what it draws to: a copy of it as it is before the draw.
            view = surface.CopyTexture();
        }
        textures[index] = view;
        samplers[index] = sampler.Handle();
    }
    if (framebuffer->shadow_rendering) {
        textures[Binding::ShadowBuffer] = framebuffer->ShadowTexture();
    }
}

void RasterizerMetal::SyncAndUploadLUTsLF() {
    constexpr std::size_t max_size =
        sizeof(Common::Vec2f) * 256 * Pica::LightingRegs::NumLightingSampler +
        sizeof(Common::Vec2f) * 128; // fog

    if (!pica.lighting.lut_dirty && !pica.fog.lut_dirty) {
        return;
    }

    std::size_t bytes_used = 0;
    auto [buffer, offset, invalidate] = texture_lf_buffer.Map(max_size, sizeof(Common::Vec4f));
    if (invalidate) {
        pica.lighting.lut_dirty = pica.lighting.LutAllDirty;
        pica.fog.lut_dirty = true;
    }

    while (pica.lighting.lut_dirty) {
        const u32 index = std::countr_zero(pica.lighting.lut_dirty);
        pica.lighting.lut_dirty &= ~(1 << index);

        Common::Vec2f* new_data = reinterpret_cast<Common::Vec2f*>(buffer + bytes_used);
        const auto& source_lut = pica.lighting.luts[index];
        for (u32 i = 0; i < source_lut.size(); i++) {
            new_data[i] = {source_lut[i].ToFloat(), source_lut[i].DiffToFloat()};
        }
        fs_data.lighting_lut_offset[index / 4][index % 4] =
            static_cast<int>((offset + bytes_used) / sizeof(Common::Vec2f));
        bytes_used += source_lut.size() * sizeof(Common::Vec2f);
    }

    if (pica.fog.lut_dirty) {
        Common::Vec2f* new_data = reinterpret_cast<Common::Vec2f*>(buffer + bytes_used);
        for (u32 i = 0; i < pica.fog.lut.size(); i++) {
            new_data[i] = {pica.fog.lut[i].ToFloat(), pica.fog.lut[i].DiffToFloat()};
        }
        fs_data.fog_lut_offset = static_cast<int>((offset + bytes_used) / sizeof(Common::Vec2f));
        bytes_used += pica.fog.lut.size() * sizeof(Common::Vec2f);
        pica.fog.lut_dirty = false;
    }

    texture_lf_buffer.Commit(static_cast<u32>(bytes_used));
}

void RasterizerMetal::SyncAndUploadLUTs() {
    const auto& proctex = pica.proctex;
    constexpr std::size_t max_size = sizeof(Common::Vec2f) * 128 * 3 + // noise, color, alpha
                                     sizeof(Common::Vec4f) * 256 +     // proctex
                                     sizeof(Common::Vec4f) * 256;      // proctex diff

    if (!pica.proctex.lut_dirty) {
        return;
    }

    std::size_t bytes_used = 0;
    auto [buffer, offset, invalidate] = texture_buffer.Map(max_size, sizeof(Common::Vec4f));
    if (invalidate) {
        pica.proctex.table_dirty = pica.proctex.TableAllDirty;
    }

    const auto sync_proctex_value_lut =
        [&](const std::array<Pica::PicaCore::ProcTex::ValueEntry, 128>& lut, int& lut_offset) {
            Common::Vec2f* new_data = reinterpret_cast<Common::Vec2f*>(buffer + bytes_used);
            for (u32 i = 0; i < lut.size(); i++) {
                new_data[i] = {lut[i].ToFloat(), lut[i].DiffToFloat()};
            }
            lut_offset = static_cast<int>((offset + bytes_used) / sizeof(Common::Vec2f));
            bytes_used += lut.size() * sizeof(Common::Vec2f);
        };

    if (pica.proctex.noise_lut_dirty) {
        sync_proctex_value_lut(proctex.noise_table, fs_data.proctex_noise_lut_offset);
    }
    if (pica.proctex.color_map_dirty) {
        sync_proctex_value_lut(proctex.color_map_table, fs_data.proctex_color_map_offset);
    }
    if (pica.proctex.alpha_map_dirty) {
        sync_proctex_value_lut(proctex.alpha_map_table, fs_data.proctex_alpha_map_offset);
    }
    if (pica.proctex.lut_dirty) {
        Common::Vec4f* new_data = reinterpret_cast<Common::Vec4f*>(buffer + bytes_used);
        for (u32 i = 0; i < proctex.color_table.size(); i++) {
            new_data[i] = proctex.color_table[i].ToVector() / 255.0f;
        }
        fs_data.proctex_lut_offset =
            static_cast<int>((offset + bytes_used) / sizeof(Common::Vec4f));
        bytes_used += proctex.color_table.size() * sizeof(Common::Vec4f);
    }
    if (pica.proctex.diff_lut_dirty) {
        Common::Vec4f* new_data = reinterpret_cast<Common::Vec4f*>(buffer + bytes_used);
        for (u32 i = 0; i < proctex.color_diff_table.size(); i++) {
            new_data[i] = proctex.color_diff_table[i].ToVector() / 255.0f;
        }
        fs_data.proctex_diff_lut_offset =
            static_cast<int>((offset + bytes_used) / sizeof(Common::Vec4f));
        bytes_used += proctex.color_diff_table.size() * sizeof(Common::Vec4f);
    }

    pica.proctex.table_dirty = 0;
    texture_buffer.Commit(static_cast<u32>(bytes_used));
}

void RasterizerMetal::FlushAll() {
    res_cache.FlushAll();
}

void RasterizerMetal::FlushRegion(PAddr addr, u32 size) {
    VideoCore::CheckGpuOwner("FlushRegion");
    res_cache.FlushRegion(addr, size);
}

void RasterizerMetal::InvalidateRegion(PAddr addr, u32 size) {
    VideoCore::CheckGpuOwner("InvalidateRegion");
    res_cache.InvalidateRegion(addr, size);
}

void RasterizerMetal::FlushAndInvalidateRegion(PAddr addr, u32 size) {
    VideoCore::CheckGpuOwner("FlushAndInvalidateRegion");
    res_cache.FlushRegion(addr, size);
    res_cache.InvalidateRegion(addr, size);
}

void RasterizerMetal::ClearAll(bool flush) {
    VideoCore::CheckGpuOwner("ClearAll");
    res_cache.ClearAll(flush);
}

bool RasterizerMetal::AccelerateDisplayTransfer(const Pica::DisplayTransferConfig& config) {
    VideoCore::CheckGpuOwner("AccelerateDisplayTransfer");
    return res_cache.AccelerateDisplayTransfer(config);
}

bool RasterizerMetal::AccelerateTextureCopy(const Pica::DisplayTransferConfig& config) {
    VideoCore::CheckGpuOwner("AccelerateTextureCopy");
    return res_cache.AccelerateTextureCopy(config);
}

bool RasterizerMetal::AccelerateFill(const Pica::MemoryFillConfig& config) {
    VideoCore::CheckGpuOwner("AccelerateFill");
    return res_cache.AccelerateFill(config);
}

bool RasterizerMetal::AccelerateDisplay(const Pica::FramebufferConfig& config,
                                        PAddr framebuffer_addr, u32 pixel_stride,
                                        ScreenTexture& screen) {
    if (framebuffer_addr == 0) [[unlikely]] {
        return false;
    }
    VideoCore::SurfaceParams src_params;
    src_params.addr = framebuffer_addr;
    src_params.width = std::min(config.width.Value(), pixel_stride);
    src_params.height = config.height;
    src_params.stride = pixel_stride;
    src_params.is_tiled = false;
    src_params.pixel_format = VideoCore::PixelFormatFromGPUPixelFormat(config.color_format);
    src_params.UpdateParams();

    const auto [src_surface_id, src_rect] =
        res_cache.GetSurfaceSubRect(src_params, VideoCore::ScaleMatch::Ignore, true);
    if (!src_surface_id) {
        return false;
    }
    Surface& src_surface = res_cache.GetSurface(src_surface_id);
    const u32 scaled_width = src_surface.GetScaledWidth();
    const u32 scaled_height = src_surface.GetScaledHeight();
    screen.texcoords = Common::Rectangle<f32>(
        (float)src_rect.bottom / (float)scaled_height, (float)src_rect.left / (float)scaled_width,
        (float)src_rect.top / (float)scaled_height, (float)src_rect.right / (float)scaled_width);
    screen.texture = src_surface.Texture();
    screen.rect = src_rect;
    screen.res_scale = src_surface.GetResScale();
    screen.format = src_surface.pixel_format;
    return screen.texture != nil;
}

} // namespace Metal
