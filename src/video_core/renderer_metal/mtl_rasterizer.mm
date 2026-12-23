// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include <algorithm>
#include <bit>
#include <cstdlib>
#include <cstring>
#include <unordered_map>
#include <string_view>
#include "common/alignment.h"
#include "common/literals.h"
#include "common/logging/log.h"
#include "common/math_util.h"
#include "core/core.h"
#include "core/loader/loader.h"
#include "core/memory.h"
#include "video_core/perf_counters.h"
#include "video_core/pica/pica_core.h"
#include "video_core/pica_thread.h"
#include "video_core/renderer_metal/mtl_rasterizer.h"
#include "video_core/shader/generator/glsl_shader_gen.h"
#include "video_core/shader/generator/msl_shader_gen.h"
#include "video_core/texture/texture_decode.h"

namespace Metal {

namespace {

using namespace Common::Literals;
using VideoCore::PixelFormat;
using VideoCore::SurfaceType;
namespace Binding = Pica::Shader::Generator::MSL::Binding;

/// One light for the ubershader, in slot order: UberLight in msl_shader_defs.h.
struct UberLight {
    std::array<f32, 4> position;
    std::array<f32, 4> spot_direction;
    std::array<f32, 4> specular_0;
    std::array<f32, 4> specular_1;
    std::array<f32, 4> diffuse;
    std::array<f32, 4> ambient;
    std::array<f32, 4> atten;
    std::array<s32, 4> info;
};
static_assert(sizeof(UberLight) == 128);

/// The draw's lights as the ubershader's light loop reads them: slot i holds the light the
/// configuration puts in slot i, with its two table places and the tables' two-sided flag (taken,
/// as the shaders do, from the slot numbered like the light).
std::array<UberLight, 8> SlotLights(const Pica::Shader::Generator::FSUniformData& fs,
                                    const Pica::Shader::Generator::GLSL::UberFSConfigData& uber) {
    std::array<UberLight, 8> out{};
    const auto vec = [](const Common::Vec3f& v) { return std::array<f32, 4>{v.x, v.y, v.z, 0.0f}; };
    const auto place = [&](u32 sampler) { return fs.lighting_lut_offset[sampler / 4][sampler % 4]; };
    for (u32 slot = 0; slot < out.size(); ++slot) {
        const u32 num = static_cast<u32>(uber.lights[slot][0]) & 7;
        const auto& src = fs.light_src[num];
        out[slot] = {vec(src.position), vec(src.spot_direction), vec(src.specular_0),
                     vec(src.specular_1), vec(src.diffuse), vec(src.ambient),
                     {src.dist_atten_bias, src.dist_atten_scale, 0.0f, 0.0f},
                     {place(8 + num), place(16 + num), uber.lights[num][2], 0}};
    }
    return out;
}

constexpr u32 VertexBufferSize = 64_MiB;
constexpr u32 TextureBufferSize = 16_MiB;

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
    if (pipeline_cache.LutFiltered() || pipeline_cache.LutTexel() || pipeline_cache.LutPacked()) {
        lut_texel = pipeline_cache.LutTexel();
        lut_packed = pipeline_cache.LutPacked();
        @autoreleasepool {
            const MTLPixelFormat format = lut_texel    ? MTLPixelFormatRG32Float
                                          : lut_packed ? MTLPixelFormatR32Uint
                                                       : MTLPixelFormatR16Unorm;
            MTLTextureDescriptor* desc = [MTLTextureDescriptor
                texture2DDescriptorWithPixelFormat:format
                                             width:256
                                            height:Pica::LightingRegs::NumLightingSampler *
                                                   (lut_texel || lut_packed ? 1 : 2)
                                         mipmapped:NO];
            desc.storageMode = MTLStorageModePrivate;
            desc.usage = MTLTextureUsageShaderRead;
            lut_texture = [device.Get() newTextureWithDescriptor:desc];
            lut_texture.label = lut_texel ? @"Lighting tables" : @"Lighting tables (filtered)";
        }
    }
}

RasterizerMetal::~RasterizerMetal() {
    scheduler.Finish();
}

void RasterizerMetal::FlushSwarm() {
    runtime.Blits().FlushPending();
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
    VideoCore::ScopedPerfTimerNs whole_call{VideoCore::g_perf_counters.metal_draw_calls_ns};
    if (vertex_batch.empty()) {
        return;
    }
    pipeline_cache.UseTrivialVertexShader();
    Draw(false);
    vertex_batch.clear();
}

namespace {
/// Logs the first few times each reason turns a draw to the CPU.
void LogCpuVertices(const char* reason, u32 a = 0, u32 b = 0) {
    static std::unordered_map<std::string_view, u32> counts;
    if (++counts[reason] <= 5) {
        LOG_WARNING(Render, "Metal: vertices on the CPU: {} ({}, {})", reason, a, b);
    }
}
} // Anonymous namespace

bool RasterizerMetal::AccelerateDrawBatch(bool is_indexed) {
    VideoCore::CheckGpuOwner("AccelerateDrawBatch");
    VideoCore::ScopedPerfTimerNs whole_call{VideoCore::g_perf_counters.metal_draw_calls_ns};
    using TriangleTopology = Pica::PipelineRegs::TriangleTopology;
    static const bool cpu_vertices = [] {
        const char* value = std::getenv("HONEYBEE_METAL_CPU_VERTICES");
        return value && *value == '1';
    }();
    // Without a geometry shader, the shader topology draws lists (as on Vulkan).
    if (cpu_vertices || regs.pipeline.use_gs != Pica::PipelineRegs::UseGS::No) {
        LogCpuVertices("geometry shader");
        return false;
    }
    const VertexArrayInfo info = AnalyzeVertexArray(is_indexed, 4);
    if (info.Invalid()) {
        LogCpuVertices("nothing to draw", info.vs_input_index_min, info.vs_input_index_max);
        return true; // Nothing to draw
    }
    VideoCore::PerfLap lap;
    VertexLayout layout{};
    if (!SetupVertexArray(info, layout)) {
        lap.Lap(VideoCore::g_perf_counters.metal_vertex_ns);
        return false;
    }
    const bool own_shader = pipeline_cache.UseProgrammableVertexShader(regs, pica.vs_setup, layout);
    accelerated.interpreter = false;
    // While its own shader (or pipeline) is being made, the interpreter runs the program.
    if (!own_shader && !UseVertexInterpreter(layout)) {
        LogCpuVertices("vertex shader and interpreter not ready");
        VideoCore::Bump(VideoCore::g_perf_counters.sw_fallback_draws);
        pipeline_cache.UseTrivialVertexShader();
        return false;
    }
    SetupIndices(info, is_indexed);
    lap.Lap(VideoCore::g_perf_counters.metal_vertex_ns);
    accelerated.strip = regs.pipeline.triangle_topology == TriangleTopology::Strip;
    vs_pica_data.SetFromRegs(pica.vs_setup);
    bool drawn = Draw(true);
    if (!drawn && own_shader && UseVertexInterpreter(layout)) {
        drawn = Draw(true);
    }
    if (drawn && accelerated.interpreter) {
        VideoCore::Bump(VideoCore::g_perf_counters.vs_interp_draws);
    }
    if (!drawn) {
        LogCpuVertices("pipelines not ready");
        VideoCore::Bump(VideoCore::g_perf_counters.sw_fallback_draws);
    }
    pipeline_cache.UseTrivialVertexShader();
    return drawn;
}

bool RasterizerMetal::UseVertexInterpreter(const VertexLayout& layout) {
    using namespace Pica::Shader::Generator;
    const PicaVSConfig* config = pipeline_cache.UseVertexInterpreter();
    if (!config) {
        return false;
    }
    std::array<GLSL::VSInterpreterAttribute, 16> attributes{};
    for (u32 reg = 0; reg < 16; ++reg) {
        const auto& attribute = layout.attributes[reg];
        attributes[reg] = {
            .offset = accelerated.binding_offsets[attribute.binding] + attribute.offset,
            .stride = layout.strides[attribute.binding],
            .type = attribute.type,
            .size = attribute.size,
        };
    }
    std::span<const u32> jelly;
    u32 jelly_inputs = 0xFFFF;
    if (pipeline_cache.Jelly()) {
        // Decoded once per program (and length).
        const u32 code_length = GLSL::InterpreterCodeLength(pica.vs_setup, *config);
        const u64 key = config->Hash() ^ (u64{code_length} << 48);
        auto it = jelly_programs.find(key);
        if (it == jelly_programs.end()) {
            JellyProgram program;
            program.code = GLSL::DecodeJellyProgram(pica.vs_setup, code_length);
            program.inputs = GLSL::JellyInputMask(program.code);
            if (SlowScope::Enabled()) {
                LOG_INFO(Render, "Metal: Jelly program {:016x}: {} instructions, {} inputs read",
                         key, code_length, std::popcount(program.inputs));
            }
            it = jelly_programs.emplace(key, std::move(program)).first;
        }
        jelly = it->second.code;
        jelly_inputs = it->second.inputs;
    }
    const u32 max_words =
        jelly.empty() ? GLSL::VSInterpreterData::MaxWords
                      : GLSL::VSInterpreterData::CodeBase + static_cast<u32>(jelly.size()) +
                            GLSL::VSInterpreterData::AttributeWords;
    // Jelly reads an instruction as one uint4.
    const auto mapping = vertex_buffer.Map(max_words * sizeof(u32), jelly.empty() ? 4 : 16);
    const u32 words = GLSL::PackVertexInterpreterData(
        pica.vs_setup, *config, 0, pipeline_cache.AccurateMul(),
        std::span<u32>(reinterpret_cast<u32*>(mapping.data), max_words), attributes, jelly);
    if (pipeline_cache.JellyInputs()) {
        reinterpret_cast<u32*>(mapping.data)[GLSL::JellyInputMaskWord] = jelly_inputs;
    }
    vertex_buffer.Commit(words * sizeof(u32));
    accelerated.interp_offset = mapping.offset;
    accelerated.interpreter = true;
    return true;
}

bool RasterizerMetal::SetupVertexArray(const VertexArrayInfo& info, VertexLayout& layout) {
    const auto& vertex_attributes = regs.pipeline.vertex_attributes;
    const PAddr base_address = vertex_attributes.GetPhysicalBaseAddress();
    const u32 vertex_num = info.vs_input_index_max - info.vs_input_index_min + 1;
    std::array<bool, 16> enabled{};
    u32 binding = 0;

    for (const auto& loader : vertex_attributes.attribute_loaders) {
        if (loader.component_count == 0 || loader.byte_count == 0) {
            continue;
        }
        // Where each attribute is in the PICA's data, and where Metal wants it: at a multiple
        // of 4 bytes.
        struct Part {
            u32 from;
            u32 to;
            u32 bytes;
        };
        std::array<Part, 12> parts{};
        u32 num_parts = 0;
        u32 offset = 0;
        u32 packed = 0;
        bool moved = false;
        for (u32 comp = 0; comp < loader.component_count && comp < 12; ++comp) {
            const u32 attribute_index = loader.GetComponent(comp);
            if (attribute_index >= 12) {
                // Ids 12 to 15 are 4, 8, 12 and 16 bytes of padding.
                offset = Common::AlignUp(offset, 4u) + (attribute_index - 11) * 4;
                packed = Common::AlignUp(packed, 4u) + (attribute_index - 11) * 4;
                continue;
            }
            const u32 size = vertex_attributes.GetNumElements(attribute_index);
            if (size == 0) {
                continue;
            }
            offset = Common::AlignUp(offset,
                                     vertex_attributes.GetElementSizeInBytes(attribute_index));
            packed = Common::AlignUp(packed, 4u);
            const u32 bytes = vertex_attributes.GetStride(attribute_index);
            const u32 reg = regs.vs.GetRegisterForAttribute(attribute_index);
            if (reg >= 16) {
                LogCpuVertices("attribute register", attribute_index, reg);
                return false;
            }
            layout.attributes[reg] = {
                .binding = static_cast<u8>(binding),
                .type = static_cast<u8>(vertex_attributes.GetFormat(attribute_index)),
                .size = static_cast<u8>(size),
                .offset = packed,
            };
            enabled[reg] = true;
            parts[num_parts++] = {offset, packed, bytes};
            moved |= offset != packed;
            offset += bytes;
            packed += bytes;
        }
        const u32 stride = Common::AlignUp(std::max<u32>(packed, loader.byte_count), 4u);

        const PAddr data_addr =
            base_address + loader.data_offset + info.vs_input_index_min * loader.byte_count;
        const u32 data_size = loader.byte_count * vertex_num;
        res_cache.FlushRegion(data_addr, data_size);
        // Through GetPhysicalPointer: on the PICA thread it gives the copy made with the draw.
        const u8* src = memory.GetPhysicalPointer(data_addr);
        if (!src) {
            LogCpuVertices("vertex data address", data_addr, data_size);
            return false;
        }
        const auto mapping = vertex_buffer.Map(stride * vertex_num, 4);
        u8* dst = mapping.data;
        if (!moved && stride == loader.byte_count) {
            std::memcpy(dst, src, data_size);
        } else if (!moved) {
            for (u32 vertex = 0; vertex < vertex_num; ++vertex) {
                std::memcpy(dst + vertex * stride, src + vertex * loader.byte_count,
                            loader.byte_count);
            }
        } else {
            for (u32 vertex = 0; vertex < vertex_num; ++vertex) {
                for (u32 part = 0; part < num_parts; ++part) {
                    std::memcpy(dst + vertex * stride + parts[part].to,
                                src + vertex * loader.byte_count + parts[part].from,
                                parts[part].bytes);
                }
            }
        }
        vertex_buffer.Commit(stride * vertex_num);
        layout.strides[binding] = stride;
        accelerated.binding_offsets[binding] = mapping.offset;
        ++binding;
    }

    // The last binding holds the fixed attributes and the default one, the same for every vertex.
    const auto mapping = vertex_buffer.Map(17 * sizeof(Common::Vec4f), 4);
    static const Common::Vec4f default_attribute{0.f, 0.f, 0.f, 1.f};
    std::memcpy(mapping.data, default_attribute.AsArray(), sizeof(Common::Vec4f));
    u32 fixed_offset = sizeof(Common::Vec4f);
    for (u32 i = 0; i < 16; ++i) {
        if (!vertex_attributes.IsDefaultAttribute(i)) {
            continue;
        }
        const u32 reg = regs.vs.GetRegisterForAttribute(i);
        if (reg >= 16 || enabled[reg]) {
            continue;
        }
        const auto& attr = pica.input_default_attributes[i];
        const std::array<float, 4> data = {attr.x.ToFloat32(), attr.y.ToFloat32(),
                                           attr.z.ToFloat32(), attr.w.ToFloat32()};
        std::memcpy(mapping.data + fixed_offset, data.data(), sizeof(data));
        layout.attributes[reg] = {
            .binding = static_cast<u8>(binding),
            .type = static_cast<u8>(Pica::PipelineRegs::VertexAttributeFormat::FLOAT),
            .size = 4,
            .offset = fixed_offset,
        };
        enabled[reg] = true;
        fixed_offset += sizeof(data);
    }
    for (u32 i = 0; i < 16; ++i) {
        if (!enabled[i]) {
            layout.attributes[i] = {
                .binding = static_cast<u8>(binding),
                .type = static_cast<u8>(Pica::PipelineRegs::VertexAttributeFormat::FLOAT),
                .size = 4,
                .offset = 0,
            };
        }
    }
    vertex_buffer.Commit(fixed_offset);
    layout.strides[binding] = 0;
    accelerated.binding_offsets[binding] = mapping.offset;
    layout.binding_count = binding + 1;
    accelerated.binding_count = binding + 1;
    return true;
}

void RasterizerMetal::SetupIndices(const VertexArrayInfo& info, bool is_indexed) {
    const u32 count = regs.pipeline.num_vertices;
    const bool fan =
        regs.pipeline.triangle_topology == Pica::PipelineRegs::TriangleTopology::Fan;
    accelerated.indexed = is_indexed || fan;
    accelerated.count = count;
    if (!accelerated.indexed) {
        return;
    }
    // Every index as the place of its vertex in the copied data.
    const auto index_at = [&, data = is_indexed ? memory.GetPhysicalPointer(
                                                      regs.pipeline.vertex_attributes
                                                          .GetPhysicalBaseAddress() +
                                                      regs.pipeline.index_array.offset)
                                                : nullptr,
                           u8_indices = regs.pipeline.index_array.format == 0](u32 i) -> u16 {
        if (!data) {
            return static_cast<u16>(i);
        }
        const u32 index = u8_indices ? data[i] : reinterpret_cast<const u16*>(data)[i];
        return static_cast<u16>(index - info.vs_input_index_min);
    };
    // Metal has no triangle fans: each triangle of one becomes three indices.
    const u32 out_count = fan ? (count >= 3 ? (count - 2) * 3 : 0) : count;
    const auto mapping = vertex_buffer.Map(std::max(out_count, 1u) * sizeof(u16), 4);
    u16* out = reinterpret_cast<u16*>(mapping.data);
    if (fan) {
        for (u32 i = 2; i < count; ++i) {
            *out++ = index_at(0);
            *out++ = index_at(i - 1);
            *out++ = index_at(i);
        }
    } else {
        for (u32 i = 0; i < count; ++i) {
            out[i] = index_at(i);
        }
    }
    vertex_buffer.Commit(std::max(out_count, 1u) * sizeof(u16));
    accelerated.index_offset = mapping.offset;
    accelerated.count = out_count;
}

bool RasterizerMetal::Draw(bool accelerate) {
    SlowScope slow{"Draw"};
    VideoCore::Bump(VideoCore::g_perf_counters.draws);
    auto& counters = VideoCore::g_perf_counters;
    VideoCore::PerfLap lap;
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
    lap.Lap(counters.metal_setup_ns);

    Pica::Shader::FSConfig fs_config{regs};
    if (!framebuffer->Attachment(VideoCore::SurfaceType::DepthStencil)) {
        fs_config.framebuffer.no_depth_output.Assign(1);
    }
    pipeline_cache.UseFragmentShader(fs_config);
    static const bool light_stats = [] {
        const char* value = std::getenv("HONEYBEE_METAL_LIGHT_STATS");
        return value && *value == '1';
    }();
    if (light_stats && fs_config.lighting.enable) {
        const auto& lighting = regs.lighting;
        const auto zero = [](const Pica::LightingRegs::LightColor& color) {
            return color.r == 0 && color.g == 0 && color.b == 0;
        };
        for (u32 i = 0; i <= lighting.max_light_index; ++i) {
            const auto& light = lighting.light[lighting.light_enable.GetNum(i)];
            const bool no_specular = zero(light.specular_0) && zero(light.specular_1);
            VideoCore::Bump(counters.lit_lights);
            if (no_specular) {
                VideoCore::Bump(counters.lit_lights_no_specular);
                if (zero(light.diffuse) && zero(light.ambient)) {
                    VideoCore::Bump(counters.lit_lights_dark);
                }
            }
        }
    }

    SyncAndUploadLUTs();
    SyncAndUploadLUTsLF();

    PipelineKey pipeline_key = key;
    pipeline_key.color = framebuffer->Format(SurfaceType::Color);
    pipeline_key.depth = framebuffer->Format(SurfaceType::DepthStencil);
    pipeline_key.shadow = shadow_rendering;
    // With blending on, the PICA ignores the logic op, even when the blend is a plain copy (and
    // the key says no blending).
    const auto& merger = regs.framebuffer.output_merger;
    pipeline_cache.SetBlendState(pipeline_key, merger.alphablend_enable
                                                   ? Pica::FramebufferRegs::LogicOp::Copy
                                                   : merger.logic_op.Value());
    // A depth-only draw kept in the open color and depth pass: color writes off.
    const bool merged = render_manager.merge_depth && !shadow_rendering &&
                        !pipeline_cache.CurrentReadsDestination() &&
                        render_manager.MergesDepthOnly(framebuffer);
    if (merged) {
        pipeline_key.color = render_manager.MergedColorFormat();
        pipeline_key.write_mask = 0;
        pipeline_key.blend_enable = 0;
        pipeline_key.color_eq = {};
        pipeline_key.alpha_eq = {};
        pipeline_key.src_color = {};
        pipeline_key.dst_color = {};
        pipeline_key.src_alpha = {};
        pipeline_key.dst_alpha = {};
    }
    id<MTLRenderPipelineState> pipeline = pipeline_cache.GetPipeline(pipeline_key);
    if (!pipeline) {
        lap.Lap(counters.metal_shader_ns);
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
    lap.Lap(counters.metal_shader_ns);
    struct EncodeLap {
        VideoCore::PerfLap& lap;
        ~EncodeLap() {
            lap.Lap(VideoCore::g_perf_counters.metal_encode_ns);
        }
    } encode_lap{lap};

    u32 vertex_count = 0;
    u32 vertex_offset = 0;
    if (!accelerate) {
        vertex_count = static_cast<u32>(vertex_batch.size());
        const u32 vertex_size = vertex_count * sizeof(HardwareVertex);
        const auto mapping = vertex_buffer.Map(vertex_size, 4);
        std::memcpy(mapping.data, vertex_batch.data(), vertex_size);
        vertex_buffer.Commit(vertex_size);
        vertex_offset = mapping.offset;
    }

    if (scheduler.TimingDraws()) {
        render_manager.EndRendering(); // Each draw in a pass of its own, to time it
    }
    if (scheduler.TimingPasses()) {
        scheduler.SetPassTag(pipeline_cache.DrawTag());
    }
    // Swarm: copies waiting on this draw's targets or textures go out first, and a texture a copy
    // inside the open pass wrote is read only once that pass has ended.
    BlitHelper& swarm = runtime.Blits();
    if (swarm.HasPending()) {
        swarm.FlushIfTouches(framebuffer->Attachment(SurfaceType::Color),
                             framebuffer->Attachment(SurfaceType::DepthStencil));
        for (id<MTLTexture> texture : textures) {
            swarm.FlushIfTouches(texture);
        }
    }
    for (id<MTLTexture> texture : textures) {
        if (swarm.TileWritten(texture)) {
            render_manager.EndRendering();
            break;
        }
    }
    // A clear waits for the next pass that draws to its texture; one this draw reads must be done
    // first, so the open pass ends and the next one starts after it.
    for (id<MTLTexture> texture : textures) {
        if (scheduler.ClearPending(texture)) {
            render_manager.EndRendering();
            break;
        }
    }
    render_manager.BeginRendering(framebuffer, merged);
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
    if (accelerate) {
        for (u32 i = 0; i < accelerated.binding_count; ++i) {
            [encoder setVertexBuffer:vertex_buffer.Handle()
                              offset:accelerated.binding_offsets[i]
                             atIndex:Binding::VertexBuffers + i];
        }
        [encoder setVertexBytes:&vs_pica_data
                         length:sizeof(vs_pica_data)
                        atIndex:Binding::VSPicaUniforms];
        if (accelerated.interpreter) {
            [encoder setVertexBuffer:vertex_buffer.Handle()
                              offset:accelerated.interp_offset
                             atIndex:Binding::VSInterpData];
            [encoder setVertexBuffer:vertex_buffer.Handle()
                              offset:0
                             atIndex:Binding::VertexData];
        }
    } else {
        [encoder setVertexBuffer:vertex_buffer.Handle()
                          offset:vertex_offset
                         atIndex:Binding::VertexBuffers];
    }
    [encoder setFragmentBytes:&fs_data length:sizeof(fs_data) atIndex:Binding::FSUniforms];
    [encoder setFragmentBuffer:texture_lf_buffer.Handle() offset:0 atIndex:Binding::LutLF];
    if (lut_texture) {
        [encoder setFragmentTexture:lut_texture atIndex:Binding::LutTexture];
    }
    [encoder setFragmentBuffer:texture_buffer.Handle() offset:0 atIndex:Binding::LutRG];
    [encoder setFragmentBuffer:texture_buffer.Handle() offset:0 atIndex:Binding::LutRGBA];
    if (pipeline_cache.UsingUbershader()) {
        const auto& uber = pipeline_cache.UberConfig();
        auto& counters = VideoCore::g_perf_counters;
        VideoCore::Bump(counters.uber_draws);
        if (uber.light[0][0] != 0) {
            VideoCore::Bump(counters.uber_lit_draws);
        }
        if (uber.tex[3] != 0) {
            VideoCore::Bump(counters.uber_fog_draws);
        }
        if ((uber.tex2[3] & 8) != 0 && uber.tex2[2] != 0) {
            VideoCore::Bump(counters.uber_proctex_draws);
        }
        [encoder setFragmentBytes:&uber length:sizeof(uber) atIndex:Binding::UberConfig];
        const auto lights = SlotLights(fs_data, uber);
        [encoder setFragmentBytes:lights.data() length:sizeof(lights) atIndex:Binding::UberLights];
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

    if (!accelerate) {
        [encoder drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:vertex_count];
        return true;
    }
    const MTLPrimitiveType type =
        accelerated.strip ? MTLPrimitiveTypeTriangleStrip : MTLPrimitiveTypeTriangle;
    if (accelerated.count == 0) {
        return true;
    }
    if (accelerated.indexed) {
        [encoder drawIndexedPrimitives:type
                            indexCount:accelerated.count
                             indexType:MTLIndexTypeUInt16
                           indexBuffer:vertex_buffer.Handle()
                     indexBufferOffset:accelerated.index_offset];
    } else {
        [encoder drawPrimitives:type vertexStart:0 vertexCount:accelerated.count];
    }
    return true;
}

void RasterizerMetal::FinishStartupWork(const std::atomic_bool& stop_loading) {
    u64 program_id = 0;
    if (Core::System::GetInstance().GetAppLoader().ReadProgramId(program_id) !=
        Loader::ResultStatus::Success) {
        program_id = 0;
    }
    pipeline_cache.OpenGameList(program_id);
    pipeline_cache.FinishStartupWork(stop_loading);
}

void RasterizerMetal::SyncTextureUnits(const Framebuffer* framebuffer) {
    SlowScope slow{"SyncTextureUnits"};
    using TextureType = Pica::TexturingRegs::TextureConfig::TextureType;
    textures.fill(nil);

    // Not a reference to the surface: getting a texture's surface can add surfaces, which moves
    // them all.
    id<MTLTexture> null_texture = res_cache.GetSurface(VideoCore::NULL_SURFACE_ID).Texture();
    id<MTLSamplerState> null_sampler = res_cache.GetSampler(VideoCore::NULL_SAMPLER_ID).Handle();
    id<MTLTexture> color_attachment = framebuffer->Attachment(SurfaceType::Color);

    const auto pica_textures = regs.texturing.GetTextures();
    for (u32 index = 0; index < pica_textures.size(); ++index) {
        const auto& texture = pica_textures[index];
        textures[index] = null_texture;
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
        scheduler.MarkWritten(textures[Binding::ShadowBuffer]); // Shadow rendering writes it
    }
}

void RasterizerMetal::SyncAndUploadLUTsLF() {
    constexpr std::size_t max_size =
        sizeof(Common::Vec2f) * 256 * Pica::LightingRegs::NumLightingSampler +
        sizeof(Common::Vec2f) * 128 + // fog
        sizeof(u16) * 512 * Pica::LightingRegs::NumLightingSampler; // filtered or packed rows
    std::array<std::pair<u32, u32>, Pica::LightingRegs::NumLightingSampler> rows; // offset, table
    u32 row_count = 0;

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
        if (lut_texel) {
            // The entries as they are: one texture row.
            rows[row_count++] = {static_cast<u32>(offset + bytes_used), index};
        }
        bytes_used += source_lut.size() * sizeof(Common::Vec2f);

        if (lut_packed) {
            u32* row = reinterpret_cast<u32*>(buffer + bytes_used);
            for (u32 i = 0; i < 256; i++) {
                row[i] = source_lut[i].raw & 0xFFFFFF;
            }
            rows[row_count++] = {static_cast<u32>(offset + bytes_used), index};
            bytes_used += 256 * sizeof(u32);
        } else if (lut_texture && !lut_texel) {
            u16* row = reinterpret_cast<u16*>(buffer + bytes_used);
            const auto unorm = [](float value) {
                return static_cast<u16>(std::clamp(value, 0.0f, 1.0f) * 65535.0f + 0.5f);
            };
            for (u32 i = 0; i < 256; i++) {
                row[i] = unorm(source_lut[i].ToFloat());
                row[256 + i] = unorm(source_lut[(i + 128) & 255].ToFloat()); // From -128
            }
            rows[row_count++] = {static_cast<u32>(offset + bytes_used), index};
            bytes_used += 512 * sizeof(u16);
        }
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

    if (row_count != 0) {
        id<MTLBlitCommandEncoder> blit = scheduler.BlitEncoder();
        const u32 row_bytes = lut_texel    ? 256 * sizeof(Common::Vec2f)
                              : lut_packed ? 256 * sizeof(u32)
                                           : 256 * sizeof(u16);
        const u32 height = lut_texel || lut_packed ? 1 : 2;
        for (u32 i = 0; i < row_count; ++i) {
            [blit copyFromBuffer:texture_lf_buffer.Handle()
                       sourceOffset:rows[i].first
                  sourceBytesPerRow:row_bytes
                sourceBytesPerImage:row_bytes * height
                         sourceSize:MTLSizeMake(256, height, 1)
                          toTexture:lut_texture
                   destinationSlice:0
                   destinationLevel:0
                  destinationOrigin:MTLOriginMake(0, rows[i].second * height, 0)];
        }
    }
}

void RasterizerMetal::SyncAndUploadLUTs() {
    SlowScope slow{"SyncAndUploadLUTs"};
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
    VideoCore::ScopedPerfTimerNs whole_call{VideoCore::g_perf_counters.metal_cache_calls_ns};
    res_cache.FlushAll();
}

void RasterizerMetal::FlushRegion(PAddr addr, u32 size) {
    VideoCore::CheckGpuOwner("FlushRegion");
    VideoCore::ScopedPerfTimerNs whole_call{VideoCore::g_perf_counters.metal_cache_calls_ns};
    res_cache.FlushRegion(addr, size);
}

void RasterizerMetal::InvalidateRegion(PAddr addr, u32 size) {
    VideoCore::CheckGpuOwner("InvalidateRegion");
    VideoCore::ScopedPerfTimerNs whole_call{VideoCore::g_perf_counters.metal_cache_calls_ns};
    res_cache.InvalidateRegion(addr, size);
}

void RasterizerMetal::FlushAndInvalidateRegion(PAddr addr, u32 size) {
    VideoCore::CheckGpuOwner("FlushAndInvalidateRegion");
    VideoCore::ScopedPerfTimerNs whole_call{VideoCore::g_perf_counters.metal_cache_calls_ns};
    res_cache.FlushRegion(addr, size);
    res_cache.InvalidateRegion(addr, size);
}

void RasterizerMetal::ClearAll(bool flush) {
    VideoCore::CheckGpuOwner("ClearAll");
    VideoCore::ScopedPerfTimerNs whole_call{VideoCore::g_perf_counters.metal_cache_calls_ns};
    res_cache.ClearAll(flush);
}

bool RasterizerMetal::AccelerateDisplayTransfer(const Pica::DisplayTransferConfig& config) {
    SlowScope slow{"AccelerateDisplayTransfer"};
    VideoCore::CheckGpuOwner("AccelerateDisplayTransfer");
    VideoCore::ScopedPerfTimerNs whole_call{VideoCore::g_perf_counters.metal_transfer_calls_ns};
    return res_cache.AccelerateDisplayTransfer(config);
}

bool RasterizerMetal::AccelerateTextureCopy(const Pica::DisplayTransferConfig& config) {
    SlowScope slow{"AccelerateTextureCopy"};
    VideoCore::CheckGpuOwner("AccelerateTextureCopy");
    VideoCore::ScopedPerfTimerNs whole_call{VideoCore::g_perf_counters.metal_transfer_calls_ns};
    return res_cache.AccelerateTextureCopy(config);
}

bool RasterizerMetal::AccelerateFill(const Pica::MemoryFillConfig& config) {
    SlowScope slow{"AccelerateFill"};
    VideoCore::CheckGpuOwner("AccelerateFill");
    VideoCore::ScopedPerfTimerNs whole_call{VideoCore::g_perf_counters.metal_transfer_calls_ns};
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
