// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include <algorithm>
#include <bit>
#include <cstdlib>
#include <cstring>
#include "common/alignment.h"
#include "common/literals.h"
#include "common/logging/log.h"
#include "common/math_util.h"
#include "core/memory.h"
#include "video_core/perf_counters.h"
#include "video_core/pica/pica_core.h"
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
    const auto place = [&](u32 sampler) {
        return fs.lighting_lut_offset[sampler / 4][sampler % 4];
    };
    for (u32 slot = 0; slot < out.size(); ++slot) {
        const u32 num = static_cast<u32>(uber.lights[slot][0]) & 7;
        const auto& src = fs.light_src[num];
        out[slot] = {vec(src.position),
                     vec(src.spot_direction),
                     vec(src.specular_0),
                     vec(src.specular_1),
                     vec(src.diffuse),
                     vec(src.ambient),
                     {src.dist_atten_bias, src.dist_atten_scale, 0.0f, 0.0f},
                     {place(8 + num), place(16 + num), uber.lights[num][2], 0}};
    }
    return out;
}

constexpr u32 VertexBufferSize = 64_MiB;
constexpr u32 TextureBufferSize = 16_MiB;
constexpr u32 JoinIndexBufferSize = 16_MiB;

/// Ends a strip (Metal: always, for 16-bit indices); so no vertex can have this index.
constexpr u16 RestartIndex = 0xFFFF;

/// Registers that only choose vertices, start something, or load data that is compared by itself:
/// the rest is a draw's setup.
constexpr std::array<u64, Pica::RegsInternal::NUM_REGS / 64> SetupRegisters = [] {
    std::array<u64, Pica::RegsInternal::NUM_REGS / 64> masks{};
    masks.fill(~0ULL);
    const auto leave_out = [&masks](u32 first, u32 last) {
        for (u32 reg = first; reg <= last; ++reg) {
            masks[reg / 64] &= ~(1ULL << (reg % 64));
        }
    };
    leave_out(0x010, 0x010); // Interrupt request
    leave_out(0x0AF, 0x0B7); // Proctex table data
    leave_out(0x0E6, 0x0EF); // Fog table data
    leave_out(0x110, 0x111); // Framebuffer cache commands
    leave_out(0x1C5, 0x1C5); // Lighting table data
    leave_out(0x1C8, 0x1CF);
    leave_out(0x200, 0x200); // Vertex data's base address
    for (u32 loader = 0; loader < 12; ++loader) {
        leave_out(0x203 + loader * 3, 0x203 + loader * 3); // And each buffer's place
    }
    leave_out(0x227, 0x228); // Indices, number of vertices
    leave_out(0x22A, 0x22A); // First vertex
    leave_out(0x22E, 0x22F); // Draw
    leave_out(0x231, 0x23D); // Fixed attributes, command lists
    leave_out(0x245, 0x245); // Drawing or configuring
    leave_out(0x25F, 0x25F); // Restarts the primitive
    leave_out(0x2B0, 0x2B4); // The vertex program's uniforms
    leave_out(0x2BF, 0x2DD); // And its code
    return masks;
}();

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
    // For tests: Swarm sends only what changed between draws, and joins those where nothing did.
    const auto is_on = [](const char* name) {
        const char* const value = std::getenv(name);
        return value && *value == '1';
    };
    send_changes_only = is_on("HONEYBEE_METAL_SWARM_STATE");
    join_draws = is_on("HONEYBEE_METAL_SWARM_JOIN");
    if (join_draws) {
        join_indices.emplace(device, scheduler, JoinIndexBufferSize, "Joined draws' indices");
        render_manager.before_encoder_change = [this] { DrawJoined(); };
    }
}

RasterizerMetal::~RasterizerMetal() {
    scheduler.Finish();
    render_manager.before_encoder_change = nullptr;
}

void RasterizerMetal::FlushSwarm() {
    repeat.valid = false;
    runtime.GetBlitHelper().FlushPending();
}

void RasterizerMetal::TickFrame() {
    repeat.valid = false;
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
    // passed (games stamp IDs into it that way).
    const auto& stencil_test = output_merger.stencil_test;
    using StencilAction = Pica::FramebufferRegs::StencilAction;
    const bool has_stencil_buffer =
        framebuffer.depth_format == Pica::FramebufferRegs::DepthFormat::D24S8;
    const bool changes_stencil = framebuffer.allow_depth_stencil_write != 0 &&
                                 stencil_test.write_mask != 0 &&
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
    if (vertex_batch.empty()) {
        return;
    }
    pipeline_cache.UseTrivialVertexShader();
    Draw(false);
    vertex_batch.clear();
}

bool RasterizerMetal::AccelerateDrawBatch(bool is_indexed) {
    using TriangleTopology = Pica::PipelineRegs::TriangleTopology;
    // Without a geometry shader, the shader topology draws lists (as on Vulkan).
    if (regs.pipeline.use_gs != Pica::PipelineRegs::UseGS::No) {
        return false;
    }
    const VertexArrayInfo info = AnalyzeVertexArray(is_indexed, 4);
    if (info.Invalid()) {
        return true; // Nothing to draw
    }
    VertexLayout layout{};
    if (!SetupVertexArray(info, layout)) {
        return false;
    }
    accelerated.interpreter = false;
    accelerated.strip = regs.pipeline.triangle_topology == TriangleTopology::Strip;
    accelerated.joins =
        join_draws && info.vs_input_index_max - info.vs_input_index_min < RestartIndex;
    if (accelerated.joins) {
        // Written once it's known which draw they go to; the room is found now, as that may have
        // to wait for the GPU, which ends the pass.
        accelerated.info = info;
        accelerated.is_indexed = is_indexed;
        accelerated.count = IndexCount();
        accelerated.indices = join_indices->Map((accelerated.count + 2) * sizeof(u16), 2);
    } else {
        SetupIndices(info, is_indexed);
    }
    vs_pica_data.SetFromRegs(pica.vs_setup);
    if (RepeatsLast()) {
        RepeatDraw();
        return true;
    }
    // One that arrives from here on may not be this draw's.
    const u64 arrivals = send_changes_only ? pipeline_cache.Arrivals() : 0;
    const bool own_shader = pipeline_cache.UseProgrammableVertexShader(regs, pica.vs_setup, layout);
    // While its own shader (or pipeline) is being made, the interpreter runs the program.
    if (!own_shader && !UseVertexInterpreter(layout)) {
        VideoCore::Bump(VideoCore::g_perf_counters.sw_fallback_draws);
        pipeline_cache.UseTrivialVertexShader();
        return false;
    }
    const u64 others_changed = res_cache.others_changed;
    bool drawn = Draw(true);
    if (!drawn && own_shader && UseVertexInterpreter(layout)) {
        drawn = Draw(true);
    }
    if (drawn && accelerated.interpreter) {
        VideoCore::Bump(VideoCore::g_perf_counters.vs_interp_draws);
    }
    if (!drawn) {
        VideoCore::Bump(VideoCore::g_perf_counters.sw_fallback_draws);
    }
    pipeline_cache.UseTrivialVertexShader();
    // What a draw writes may be kept in another texture too, which the next has to make new.
    if (drawn && repeat.possible && res_cache.others_changed == others_changed) {
        KeepForRepeats(arrivals);
    }
    return drawn;
}

bool RasterizerMetal::RepeatsLast() {
    if (!repeat.valid) {
        return false;
    }
    // Anything that ended the pass, or drew in it, needs it all again.
    if (repeat.encoder != scheduler.RenderEncoder() ||
        repeat.pass != render_manager.PassNumber() || bound_pass != repeat.pass ||
        pica.lighting.lut_dirty || pica.fog.lut_dirty || pica.proctex.table_dirty) {
        return false;
    }
    for (u32 word = 0; word < SetupRegisters.size(); ++word) {
        for (u64 dirty = pica.dirty_regs.qwords[word] & SetupRegisters[word]; dirty != 0;
             dirty &= dirty - 1) {
            const u32 reg = word * 64 + static_cast<u32>(std::countr_zero(dirty));
            if (regs.reg_array[reg] != repeat.regs[reg]) {
                return false;
            }
        }
    }
    return repeat.program_hash == pica.vs_setup.GetProgramCodeHash() &&
           repeat.swizzle_hash == pica.vs_setup.GetSwizzleDataHash() &&
           repeat.arrivals == pipeline_cache.Arrivals();
}

void RasterizerMetal::KeepForRepeats(u64 arrivals) {
    repeat.regs = regs.reg_array;
    repeat.program_hash = pica.vs_setup.GetProgramCodeHash();
    repeat.swizzle_hash = pica.vs_setup.GetSwizzleDataHash();
    repeat.arrivals = arrivals;
    repeat.pass = render_manager.PassNumber();
    repeat.encoder = scheduler.RenderEncoder();
    repeat.valid = true;
}

void RasterizerMetal::RepeatDraw() {
    auto& counters = VideoCore::g_perf_counters;
    VideoCore::Bump(counters.draws);
    VideoCore::Bump(counters.repeated_draws);
    pica.dirty_regs.Reset(); // All as it was
    pipeline_cache.CountRepeat();
    CountUbershader(pipeline_cache.UsingUbershader());
    if (accelerated.count == 0) {
        return;
    }
    id<MTLRenderCommandEncoder> encoder = render_manager.Encoder();
    const bool uniforms =
        std::memcmp(&vs_pica_data, &bound.vs_pica_data, sizeof(vs_pica_data)) != 0;
    if (joined.count != 0) {
        if (!uniforms && accelerated.joins && JoinDraw()) {
            VideoCore::Bump(counters.joined_draws);
            return;
        }
        VideoCore::Bump(uniforms ? counters.join_no_vs : counters.join_no_vertices);
        DrawJoined();
    }
    BindVertices(encoder);
    if (uniforms) {
        BindProgramUniforms(encoder);
    }
    EncodeDraw(encoder, !repeat.shadow);
}

void RasterizerMetal::BindVertexBuffer(id<MTLRenderCommandEncoder> encoder, u32 index,
                                       u32 offset) {
    const u32 bit = 1u << index;
    if (!send_changes_only || (bound.vertex_buffers & bit) == 0) {
        [encoder setVertexBuffer:vertex_buffer.Handle()
                          offset:offset
                         atIndex:Binding::VertexBuffers + index];
    } else if (bound.vertex_offsets[index] != offset) {
        [encoder setVertexBufferOffset:offset atIndex:Binding::VertexBuffers + index];
    } else {
        VideoCore::Bump(VideoCore::g_perf_counters.state_kept);
    }
    bound.vertex_buffers |= bit;
    bound.vertex_offsets[index] = offset;
}

void RasterizerMetal::BindVertices(id<MTLRenderCommandEncoder> encoder) {
    for (u32 i = 0; i < accelerated.binding_count; ++i) {
        BindVertexBuffer(encoder, i, accelerated.binding_offsets[i]);
    }
}

void RasterizerMetal::BindProgramUniforms(id<MTLRenderCommandEncoder> encoder) {
    [encoder setVertexBytes:&vs_pica_data
                     length:sizeof(vs_pica_data)
                    atIndex:Binding::VSPicaUniforms];
    bound.vs_pica_data = vs_pica_data;
    bound.vs_pica = true;
}

void RasterizerMetal::EncodeDraw(id<MTLRenderCommandEncoder> encoder, bool joinable) {
    if (accelerated.joins) {
        StartJoined();
        if (!joinable) {
            DrawJoined();
        }
        return;
    }
    const MTLPrimitiveType type =
        accelerated.strip ? MTLPrimitiveTypeTriangleStrip : MTLPrimitiveTypeTriangle;
    if (accelerated.indexed) {
        [encoder drawIndexedPrimitives:type
                            indexCount:accelerated.count
                             indexType:MTLIndexTypeUInt16
                           indexBuffer:vertex_buffer.Handle()
                     indexBufferOffset:accelerated.index_offset];
    } else {
        [encoder drawPrimitives:type vertexStart:0 vertexCount:accelerated.count];
    }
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
    // Decoded once per program (and length).
    const u32 code_length = GLSL::InterpreterCodeLength(pica.vs_setup, *config);
    const u64 key = config->Hash() ^ (u64{code_length} << 48);
    auto [it, is_new] = jelly_programs.try_emplace(key);
    JellyProgram& program = it->second;
    if (is_new) {
        program.code = GLSL::DecodeJellyProgram(pica.vs_setup, code_length);
        program.inputs = GLSL::JellyInputMask(program.code);
    }
    const u32 max_words = GLSL::VSInterpreterData::CodeBase +
                          static_cast<u32>(program.code.size()) +
                          GLSL::VSInterpreterData::AttributeWords;
    // An instruction is read as one uint4.
    const auto mapping = vertex_buffer.Map(max_words * sizeof(u32), 16);
    const u32 words = GLSL::PackVertexInterpreterData(
        pica.vs_setup, *config, 0, pipeline_cache.AccurateMul(),
        std::span<u32>(reinterpret_cast<u32*>(mapping.data), max_words), attributes, program.code);
    reinterpret_cast<u32*>(mapping.data)[GLSL::JellyInputMaskWord] = program.inputs;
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
            offset =
                Common::AlignUp(offset, vertex_attributes.GetElementSizeInBytes(attribute_index));
            packed = Common::AlignUp(packed, 4u);
            const u32 bytes = vertex_attributes.GetStride(attribute_index);
            const u32 reg = regs.vs.GetRegisterForAttribute(attribute_index);
            if (reg >= 16) {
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
            return false;
        }
        const u32 extra = join_draws ? stride : 0;
        const auto mapping = vertex_buffer.Map(stride * vertex_num + extra, 4);
        u32 skipped = 0;
        if (joined.count != 0 && binding == 0 && joined.strides[0] == stride &&
            mapping.offset > joined.offsets[0]) {
            // Whole vertices away from those of the draw it may join
            const u32 past = (mapping.offset - joined.offsets[0]) % stride;
            skipped = past != 0 ? stride - past : 0;
        }
        u8* dst = mapping.data + skipped;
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
        vertex_buffer.Commit(skipped + stride * vertex_num);
        layout.strides[binding] = stride;
        accelerated.strides[binding] = stride;
        accelerated.binding_offsets[binding] = mapping.offset + skipped;
        ++binding;
    }

    // The last binding holds the fixed attributes and the default one, the same for every vertex.
    std::array<float, 17 * 4> fixed{};
    static const Common::Vec4f default_attribute{0.f, 0.f, 0.f, 1.f};
    std::memcpy(fixed.data(), default_attribute.AsArray(), sizeof(Common::Vec4f));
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
        std::memcpy(fixed.data() + fixed_offset / sizeof(float), data.data(), sizeof(data));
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
    FixedAttributes& last = fixed_attributes;
    if (!(send_changes_only || join_draws) || last.tick != scheduler.CurrentTick() ||
        last.size != fixed_offset || std::memcmp(last.data.data(), fixed.data(), last.size) != 0) {
        const auto mapping = vertex_buffer.Map(fixed_offset, 4);
        std::memcpy(mapping.data, fixed.data(), fixed_offset);
        vertex_buffer.Commit(fixed_offset);
        last = {fixed, fixed_offset, mapping.offset, scheduler.CurrentTick()};
    }
    layout.strides[binding] = 0;
    accelerated.strides[binding] = 0;
    accelerated.binding_offsets[binding] = last.offset;
    layout.binding_count = binding + 1;
    accelerated.binding_count = binding + 1;
    return true;
}

void RasterizerMetal::SetupIndices(const VertexArrayInfo& info, bool is_indexed) {
    const u32 count = regs.pipeline.num_vertices;
    const bool fan = regs.pipeline.triangle_topology == Pica::PipelineRegs::TriangleTopology::Fan;
    accelerated.indexed = is_indexed || fan;
    accelerated.count = count;
    if (!accelerated.indexed) {
        return;
    }
    const u32 out_count = IndexCount();
    const auto mapping = vertex_buffer.Map(std::max(out_count, 1u) * sizeof(u16), 4);
    WriteIndices(info, is_indexed, reinterpret_cast<u16*>(mapping.data), 0);
    vertex_buffer.Commit(std::max(out_count, 1u) * sizeof(u16));
    accelerated.index_offset = mapping.offset;
    accelerated.count = out_count;
}

u32 RasterizerMetal::IndexCount() const {
    // Metal has no triangle fans: each triangle of one becomes three indices.
    const u32 count = regs.pipeline.num_vertices;
    if (regs.pipeline.triangle_topology != Pica::PipelineRegs::TriangleTopology::Fan) {
        return count;
    }
    return count >= 3 ? (count - 2) * 3 : 0;
}

u32 RasterizerMetal::WriteIndices(const VertexArrayInfo& info, bool is_indexed, u16* out,
                                  u32 add) const {
    const u32 count = regs.pipeline.num_vertices;
    // Every index as the place of its vertex in the copied data.
    const auto index_at =
        [&,
         data = is_indexed ? memory.GetPhysicalPointer(
                                 regs.pipeline.vertex_attributes.GetPhysicalBaseAddress() +
                                 regs.pipeline.index_array.offset)
                           : nullptr,
         u8_indices = regs.pipeline.index_array.format == 0](u32 i) -> u16 {
        if (!data) {
            return static_cast<u16>(i + add);
        }
        const u32 index = u8_indices ? data[i] : reinterpret_cast<const u16*>(data)[i];
        return static_cast<u16>(index - info.vs_input_index_min + add);
    };
    if (regs.pipeline.triangle_topology == Pica::PipelineRegs::TriangleTopology::Fan) {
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
    return IndexCount();
}

void RasterizerMetal::DrawJoined() {
    if (joined.count == 0) {
        return;
    }
    [render_manager.Encoder()
        drawIndexedPrimitives:joined.strip ? MTLPrimitiveTypeTriangleStrip
                                           : MTLPrimitiveTypeTriangle
                   indexCount:joined.count
                    indexType:MTLIndexTypeUInt16
                  indexBuffer:join_indices->Handle()
            indexBufferOffset:joined.index_offset];
    joined.count = 0;
}

bool RasterizerMetal::JoinDraw() {
    const AcceleratedDraw& draw = accelerated;
    if (joined.strip != draw.strip || joined.binding_count != draw.binding_count ||
        draw.indices.offset != joined.index_offset + joined.count * sizeof(u16)) {
        return false;
    }
    // How many vertices further this one's data is, the same in every buffer
    u32 further = 0;
    for (u32 i = 0; i < draw.binding_count; ++i) {
        const u32 stride = draw.strides[i];
        if (draw.binding_offsets[i] < joined.offsets[i] || stride != joined.strides[i]) {
            return false;
        }
        const u32 bytes = draw.binding_offsets[i] - joined.offsets[i];
        if (i == 0) {
            if (stride == 0 || bytes % stride != 0) {
                return false;
            }
            further = bytes / stride;
        } else if (bytes != further * stride) {
            return false;
        }
    }
    const u32 vertices = draw.info.vs_input_index_max - draw.info.vs_input_index_min + 1;
    if (further + vertices > RestartIndex) {
        return false;
    }
    u16* out = reinterpret_cast<u16*>(draw.indices.data);
    u32 count = 0;
    if (draw.strip) {
        out[count++] = RestartIndex;
    }
    count += WriteIndices(draw.info, draw.is_indexed, out + count, further);
    join_indices->Commit(count * sizeof(u16));
    joined.count += count;
    return true;
}

void RasterizerMetal::StartJoined() {
    const AcceleratedDraw& draw = accelerated;
    // At a multiple of 4 bytes; there is room for one more index.
    const u32 skipped = draw.indices.offset % 4 / sizeof(u16);
    u16* const out = reinterpret_cast<u16*>(draw.indices.data) + skipped;
    const u32 count = WriteIndices(draw.info, draw.is_indexed, out, 0);
    join_indices->Commit((skipped + count) * sizeof(u16));
    joined = {
        .count = count,
        .index_offset = draw.indices.offset + skipped * static_cast<u32>(sizeof(u16)),
        .strip = draw.strip,
        .binding_count = draw.binding_count,
        .offsets = draw.binding_offsets,
        .strides = draw.strides,
    };
}

bool RasterizerMetal::Draw(bool accelerate) {
    VideoCore::Bump(VideoCore::g_perf_counters.draws);
    repeat.valid = false;
    repeat.possible = false;
    SyncDrawState();

    const bool shadow_rendering = regs.framebuffer.IsShadowRendering();
    const bool has_stencil = regs.framebuffer.HasStencil();
    const PipelineKey& key = state.pipeline;
    const DepthStencilKey& ds = state.depth_stencil;

    const bool write_color_fb = shadow_rendering || key.write_mask != 0;
    const bool write_depth_fb =
        (ds.depth_test && ds.depth_write) || (has_stencil && ds.stencil_test && ds.write_mask != 0);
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

    Pica::Shader::FSConfig fs_config{regs};
    if (!framebuffer->Attachment(VideoCore::SurfaceType::DepthStencil)) {
        fs_config.framebuffer.no_depth_output.Assign(1);
    }
    pipeline_cache.UseFragmentShader(fs_config);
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
    const bool merged = !shadow_rendering && !pipeline_cache.CurrentReadsDestination() &&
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

    // Swarm: copies waiting on this draw's targets or textures go out first.
    BlitHelper& swarm = runtime.GetBlitHelper();
    if (swarm.HasPending()) {
        swarm.FlushIfTouches(framebuffer->Attachment(SurfaceType::Color),
                             framebuffer->Attachment(SurfaceType::DepthStencil));
        swarm.FlushIfTouches(framebuffer->ShadowTexture());
        for (id<MTLTexture> texture : textures) {
            swarm.FlushIfTouches(texture);
        }
    }
    // A clear waits for the next pass that draws to its texture; one this draw reads must be done
    // first, so the open pass ends and the next one starts after it. The same goes for a shadow
    // map, which isn't an attachment of its pass.
    if (scheduler.ClearPending(framebuffer->ShadowTexture())) {
        render_manager.EndRendering();
    }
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
        bound = {};
        [encoder setDepthClipMode:MTLDepthClipModeClamp];
    }

    const u32 fb_width = framebuffer->Width();
    const u32 fb_height = framebuffer->Height();
    const u32 scissor_left = std::min(scissor_rect.left, fb_width);
    const u32 scissor_top = std::min(scissor_rect.bottom, fb_height);
    const u32 scissor_right = std::min(scissor_rect.right, fb_width);
    const u32 scissor_bottom = std::min(scissor_rect.top, fb_height);
    if (scissor_right <= scissor_left || scissor_bottom <= scissor_top) {
        return true;
    }
    if (accelerate && accelerated.count == 0) {
        return true;
    }

    auto& counters = VideoCore::g_perf_counters;
    const auto same_bytes = [](const auto& a, const auto& b) {
        static_assert(sizeof(a) == sizeof(b));
        return std::memcmp(&a, &b, sizeof(a)) == 0;
    };
    // With neither of Swarm's two on, everything is set for every draw.
    const bool compare = send_changes_only || join_draws;
    if (new_pass && accelerate && join_draws) {
        VideoCore::Bump(counters.join_no_pass);
    }

    // The same viewport and winding as the Vulkan backend.
    const auto view = fb_helper.Viewport();
    const MTLViewport viewport{static_cast<double>(view.x),
                               static_cast<double>(view.y),
                               static_cast<double>(view.width),
                               static_cast<double>(view.height),
                               0.0,
                               1.0};
    const MTLScissorRect scissor{scissor_left, scissor_top, scissor_right - scissor_left,
                                 scissor_bottom - scissor_top};
    using CullMode = Pica::RasterizerRegs::CullMode;
    MTLCullMode cull = MTLCullModeNone;
    if (state.cull_mode == CullMode::KeepClockWise ||
        state.cull_mode == CullMode::KeepCounterClockWise) {
        cull = state.flip_viewport ? MTLCullModeFront : MTLCullModeBack;
    }
    const MTLWinding winding = state.cull_mode == CullMode::KeepCounterClockWise
                                   ? MTLWindingClockwise
                                   : MTLWindingCounterClockwise;

    // Everything that can keep the draw from joining the one that waits is looked at first.
    struct Changes {
        bool pipeline, depth_stencil, viewport, scissor, cull, winding, blend, stencil;
        bool textures, samplers, vs, vs_pica, fs, luts, uber;
    };
    const bool uses_uber = pipeline_cache.UsingUbershader();
    const auto& uber = pipeline_cache.UberConfig();
    Changes changed{};
    changed.pipeline = pipeline != bound_pipeline;
    changed.depth_stencil = depth_stencil != bound_depth_stencil;
    if (compare) {
        changed.viewport = !bound.output || !same_bytes(viewport, bound.viewport);
        changed.scissor = !bound.output || !same_bytes(scissor, bound.scissor);
        changed.cull = !bound.output || cull != bound.cull;
        changed.winding = !bound.output || winding != bound.winding;
        changed.blend = !bound.output || state.blend_color != bound.blend_color;
        changed.stencil = !bound.output || state.stencil_reference != bound.stencil_reference;
        for (u32 i = 0; i < textures.size(); ++i) {
            changed.textures |= textures[i] && textures[i] != bound.textures[i];
        }
        changed.samplers = samplers != bound.samplers;
        changed.vs = !bound.vs || !same_bytes(vs_data, bound.vs_data);
        changed.vs_pica =
            accelerate && (!bound.vs_pica || !same_bytes(vs_pica_data, bound.vs_pica_data));
        changed.fs = !bound.fs || !same_bytes(fs_data, bound.fs_data);
        changed.luts = !bound.luts;
        changed.uber = uses_uber && (!bound.uber || !same_bytes(uber, bound.uber_data));
    } else {
        changed = {.pipeline = changed.pipeline,
                   .depth_stencil = changed.depth_stencil,
                   .viewport = true,
                   .scissor = true,
                   .cull = true,
                   .winding = true,
                   .blend = true,
                   .stencil = true,
                   .textures = true,
                   .samplers = true,
                   .vs = true,
                   .vs_pica = accelerate,
                   .fs = true,
                   .luts = true,
                   .uber = uses_uber};
    }

    const bool joinable =
        accelerate && accelerated.joins && !accelerated.interpreter && !shadow_rendering;
    // Not when it reads what it draws to: each draw needs its own copy of that.
    repeat.possible =
        send_changes_only && accelerate && !accelerated.interpreter && !reads_target;
    repeat.shadow = shadow_rendering;
    if (joined.count != 0) {
        std::atomic<u64>* reason = nullptr;
        if (changed.pipeline || changed.depth_stencil || changed.viewport || changed.scissor ||
            changed.cull || changed.winding || changed.blend || changed.stencil) {
            reason = &counters.join_no_state;
        } else if (changed.textures || changed.samplers) {
            reason = &counters.join_no_texture;
        } else if (changed.vs || changed.vs_pica) {
            reason = &counters.join_no_vs;
        } else if (changed.fs || changed.luts || changed.uber) {
            reason = &counters.join_no_fs;
        } else if (!joinable || !JoinDraw()) {
            reason = &counters.join_no_vertices;
        }
        if (!reason) {
            VideoCore::Bump(counters.joined_draws);
            vs_data_dirty = false;
            fs_data_dirty = false;
            CountUbershader(uses_uber);
            return true;
        }
        VideoCore::Bump(*reason);
        DrawJoined(); // Before anything is set
    }

    u32 kept = 0;
    const auto send = [&](bool is_changed) {
        kept += !is_changed;
        return is_changed || !send_changes_only;
    };
    if (changed.pipeline) {
        [encoder setRenderPipelineState:pipeline];
        bound_pipeline = pipeline;
    }
    if (changed.depth_stencil) {
        [encoder setDepthStencilState:depth_stencil];
        bound_depth_stencil = depth_stencil;
    }
    if (send(changed.viewport)) {
        [encoder setViewport:viewport];
        bound.viewport = viewport;
    }
    if (send(changed.scissor)) {
        [encoder setScissorRect:scissor];
        bound.scissor = scissor;
    }
    if (send(changed.cull)) {
        [encoder setCullMode:cull];
        bound.cull = cull;
    }
    if (send(changed.winding)) {
        [encoder setFrontFacingWinding:winding];
        bound.winding = winding;
    }
    if (send(changed.blend)) {
        const Common::Vec4f blend{static_cast<float>(state.blend_color & 0xFF) / 255.0f,
                                  static_cast<float>((state.blend_color >> 8) & 0xFF) / 255.0f,
                                  static_cast<float>((state.blend_color >> 16) & 0xFF) / 255.0f,
                                  static_cast<float>((state.blend_color >> 24) & 0xFF) / 255.0f};
        [encoder setBlendColorRed:blend.r() green:blend.g() blue:blend.b() alpha:blend.a()];
        bound.blend_color = state.blend_color;
    }
    if (send(changed.stencil)) {
        [encoder setStencilReferenceValue:state.stencil_reference];
        bound.stencil_reference = state.stencil_reference;
    }
    bound.output = true;

    if (send(changed.vs)) {
        [encoder setVertexBytes:&vs_data length:sizeof(vs_data) atIndex:Binding::VSUniforms];
        bound.vs_data = vs_data;
        bound.vs = true;
    }
    if (accelerate) {
        BindVertices(encoder);
        if (send(changed.vs_pica)) {
            BindProgramUniforms(encoder);
        }
        if (accelerated.interpreter) {
            [encoder setVertexBuffer:vertex_buffer.Handle()
                              offset:accelerated.interp_offset
                             atIndex:Binding::VSInterpData];
            if (send(!bound.vertex_data)) {
                [encoder setVertexBuffer:vertex_buffer.Handle()
                                  offset:0
                                 atIndex:Binding::VertexData];
                bound.vertex_data = true;
            }
        }
    } else {
        BindVertexBuffer(encoder, 0, vertex_offset);
    }
    if (send(changed.fs)) {
        [encoder setFragmentBytes:&fs_data length:sizeof(fs_data) atIndex:Binding::FSUniforms];
        bound.fs_data = fs_data;
        bound.fs = true;
        // The lights below are made from them too.
        changed.uber = uses_uber;
        bound.uber = false;
    }
    if (send(changed.luts)) {
        [encoder setFragmentBuffer:texture_lf_buffer.Handle() offset:0 atIndex:Binding::LutLF];
        [encoder setFragmentBuffer:texture_buffer.Handle() offset:0 atIndex:Binding::LutRG];
        [encoder setFragmentBuffer:texture_buffer.Handle() offset:0 atIndex:Binding::LutRGBA];
        bound.luts = true;
    }
    if (uses_uber && send(changed.uber)) {
        [encoder setFragmentBytes:&uber length:sizeof(uber) atIndex:Binding::UberConfig];
        const auto lights = SlotLights(fs_data, uber);
        [encoder setFragmentBytes:lights.data() length:sizeof(lights) atIndex:Binding::UberLights];
        bound.uber_data = uber;
        bound.uber = true;
    }
    CountUbershader(uses_uber);
    for (u32 i = 0; i < textures.size(); ++i) {
        if (textures[i] && send(textures[i] != bound.textures[i])) {
            [encoder setFragmentTexture:textures[i] atIndex:i];
            bound.textures[i] = textures[i];
        }
    }
    for (u32 i = 0; i < samplers.size(); ++i) {
        if (send(samplers[i] != bound.samplers[i])) {
            [encoder setFragmentSamplerState:samplers[i] atIndex:i];
            bound.samplers[i] = samplers[i];
        }
    }
    if (send_changes_only) {
        VideoCore::Bump(counters.state_kept, kept);
    }
    vs_data_dirty = false;
    fs_data_dirty = false;

    if (!accelerate) {
        [encoder drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:vertex_count];
        return true;
    }
    EncodeDraw(encoder, joinable);
    return true;
}

void RasterizerMetal::CountUbershader(bool uses_uber) const {
    if (!uses_uber) {
        return;
    }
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
}

void RasterizerMetal::FinishStartupWork(const std::atomic_bool& stop_loading) {
    pipeline_cache.FinishStartupWork(stop_loading);
}

void RasterizerMetal::SyncTextureUnits(const Framebuffer* framebuffer) {
    using TextureType = Pica::TexturingRegs::TextureConfig::TextureType;
    textures.fill(nil);
    reads_target = false;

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
                auto info =
                    Pica::Texture::TextureInfo::FromPicaRegister(texture.config, texture.format);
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
            reads_target = true;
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

    if (!pica.proctex.table_dirty) {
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
    repeat.valid = false;
    res_cache.FlushAll();
}

void RasterizerMetal::FlushRegion(PAddr addr, u32 size) {
    // Changes no texture. If it has to read one back, that ends the pass, and repeats with it.
    res_cache.FlushRegion(addr, size);
}

void RasterizerMetal::InvalidateRegion(PAddr addr, u32 size) {
    repeat.valid = false;
    res_cache.InvalidateRegion(addr, size);
}

void RasterizerMetal::FlushAndInvalidateRegion(PAddr addr, u32 size) {
    repeat.valid = false;
    res_cache.FlushRegion(addr, size);
    res_cache.InvalidateRegion(addr, size);
}

void RasterizerMetal::ClearAll(bool flush) {
    repeat.valid = false;
    res_cache.ClearAll(flush);
}

bool RasterizerMetal::AccelerateDisplayTransfer(const Pica::DisplayTransferConfig& config) {
    repeat.valid = false;
    return res_cache.AccelerateDisplayTransfer(config);
}

bool RasterizerMetal::AccelerateTextureCopy(const Pica::DisplayTransferConfig& config) {
    repeat.valid = false;
    return res_cache.AccelerateTextureCopy(config);
}

bool RasterizerMetal::AccelerateFill(const Pica::MemoryFillConfig& config) {
    repeat.valid = false;
    return res_cache.AccelerateFill(config);
}

bool RasterizerMetal::AccelerateDisplay(const Pica::FramebufferConfig& config,
                                        PAddr framebuffer_addr, u32 pixel_stride,
                                        ScreenTexture& screen) {
    repeat.valid = false;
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
