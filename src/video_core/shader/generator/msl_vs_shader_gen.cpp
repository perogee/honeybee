// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include <cctype>
#include <functional>
#include <string_view>
#include <fmt/format.h>
#include "common/assert.h"
#include "video_core/pica/regs_rasterizer.h"
#include "video_core/pica/shader_setup.h"
#include "video_core/shader/generator/glsl_shader_decompiler.h"
#include "video_core/shader/generator/glsl_shader_gen.h"
#include "video_core/shader/generator/msl_shader_defs.h"
#include "video_core/shader/generator/msl_shader_gen.h"
#include "video_core/shader/generator/shader_gen.h"

namespace Pica::Shader::Generator::MSL {

using namespace Defs;
using VSOutputAttributes = Pica::RasterizerRegs::VSOutputAttributes;

namespace {

/// What the GLSL decompiler's code needs that Metal names differently or doesn't have.
constexpr std::string_view GlslCompat = R"(
typedef bool2 bvec2;
typedef bool3 bvec3;
typedef bool4 bvec4;

float inversesqrt(float x) { return rsqrt(x); }
vec4 mix(vec4 a, vec4 b, bool4 c) { return select(a, b, c); }
vec2 to_vec2(vec4 v) { return v.xy; }
ivec2 to_ivec2(vec4 v) { return ivec2(v.xy); }

#define DEFINE_COMPARE(name, op) \
    bool2 name(vec2 a, vec2 b) { return a op b; } \
    bool4 name(vec4 a, vec4 b) { return a op b; }
DEFINE_COMPARE(equal, ==)
DEFINE_COMPARE(notEqual, !=)
DEFINE_COMPARE(lessThan, <)
DEFINE_COMPARE(lessThanEqual, <=)
DEFINE_COMPARE(greaterThan, >)
DEFINE_COMPARE(greaterThanEqual, >=)

struct PicaUniforms {
    uint b;
    uint4 i[4];
    float4 f[96];
};

struct VSData {
    uint enable_clip1;
    uint flip_viewport;
    float depth_scale;
    float depth_offset;
    float4 clip_coef;
};

struct VertOut {
    float4 position [[position, invariant]];
    float4 primary_color [[user(color)]];
    float2 texcoord0 [[user(tc0)]];
    float2 texcoord1 [[user(tc1)]];
    float2 texcoord2 [[user(tc2)]];
    float texcoord0_w [[user(tc0w)]];
    float4 normquat [[user(nq)]];
    float3 view [[user(vw)]];
    float clip_distance [[clip_distance]] [3];
};
)";

/// Replaces calls of `name` (not of names that end with it) by calls of `replacement`.
std::string ReplaceCalls(const std::string& text, std::string_view name,
                         std::string_view replacement) {
    std::string out;
    out.reserve(text.size() + 1024);
    const std::string call = std::string{name} + "(";
    std::size_t pos = 0;
    while (true) {
        const std::size_t found = text.find(call, pos);
        if (found == std::string::npos) {
            out.append(text, pos, std::string::npos);
            return out;
        }
        const char before = found == 0 ? ' ' : text[found - 1];
        const bool part_of_name = std::isalnum(static_cast<unsigned char>(before)) || before == '_';
        out.append(text, pos, found - pos);
        out += part_of_name ? call : std::string{replacement} + "(";
        pos = found + call.size();
    }
}

/// The decompiled program, made to fit in a struct: GLSL's prototypes are left out, and the
/// conversions Metal only allows between vectors of the same size are spelled out.
std::string AdaptProgram(const std::string& program) {
    std::string kept;
    kept.reserve(program.size());
    std::size_t pos = 0;
    while (pos < program.size()) {
        std::size_t end = program.find('\n', pos);
        end = end == std::string::npos ? program.size() : end + 1;
        const std::string_view line{program.data() + pos, end - pos};
        const bool prototype = line.starts_with("bool sub_") && line.find("();") != line.npos &&
                               line.find('{') == line.npos;
        if (!prototype) {
            kept += line;
        }
        pos = end;
    }
    return ReplaceCalls(ReplaceCalls(kept, "ivec2", "to_ivec2"), "vec2", "to_vec2");
}

/// The interpreter's data and vertex reads (GLSL's VSInterpreterBlock and VSFetchVertices).
constexpr std::string_view InterpreterAccess = R"(
device const uint* interp_data;
device const uint* vertex_data;
constant PicaUniforms* pica_uniforms;

uint DataByte(uint word_base, uint index) {
    return (interp_data[word_base + (index >> 2)] >> ((index & 3u) * 8u)) & 0xFFu;
}
uint EntryPoint() { return interp_data[0]; }
uint CodeLength() { return interp_data[3]; }
uint ReadSwizzle(uint index) { return interp_data[SWIZZLE_BASE + index]; }
uint ReadCode(uint index) { return interp_data[CODE_BASE + index]; }
uint OutputAttribute(uint reg) { return DataByte(4u, reg); }
uint SemanticSource(uint slot) { return DataByte(8u, slot); }
uint AttributeEntry(uint reg) { return interp_data[14] + reg * 2u; }
vec4 FloatUniform(uint index) { return pica_uniforms->f[index]; }
uvec4 IntUniform(uint index) { return pica_uniforms->i[index]; }
uint BoolUniforms() { return pica_uniforms->b; }

// Attributes can start at any byte.
uint ReadVertexWord(uint address) {
    uint word = vertex_data[address >> 2];
    uint shift = (address & 3u) * 8u;
    return shift == 0u ? word
                       : (word >> shift) | (vertex_data[(address >> 2) + 1u] << (32u - shift));
}

vec4 FetchAttribute(uint reg, uint vtx) {
    uint entry = AttributeEntry(reg);
    uint format = interp_data[entry + 1u];
    uint address = interp_data[entry] + (format & 0xFFFFu) * vtx;
    uint type = (format >> 16) & 3u;
    uint size = (format >> 18) & 7u;
    vec4 value = vec4(0.0, 0.0, 0.0, 1.0);
    if (type == 3u) { // FLOAT
        for (uint i = 0u; i < size; ++i) {
            value[i] = as_type<float>(ReadVertexWord(address + i * 4u));
        }
    } else if (type == 2u) { // SHORT
        for (uint i = 0u; i < size; ++i) {
            uint word = vertex_data[(address + i * 2u) >> 2];
            value[i] = float(extract_bits(int(word), ((address + i * 2u) & 2u) * 8u, 16u));
        }
    } else {
        for (uint i = 0u; i < size; ++i) {
            uint word = vertex_data[(address + i) >> 2];
            uint shift = ((address + i) & 3u) * 8u;
            value[i] = type == 0u ? float(extract_bits(int(word), shift, 8u))
                                  : float(extract_bits(word, shift, 8u));
        }
    }
    return value;
}
)";

/// Writes out the PICA's outputs (vtx_pos and the semantics) like the trivial vertex shader.
std::string VertexOutputs(const std::function<std::string(VSOutputAttributes::Semantic)>& semantic) {
    const auto vector = [&](std::initializer_list<VSOutputAttributes::Semantic> slots) {
        std::string list;
        for (const auto slot : slots) {
            list += list.empty() ? "" : ", ";
            list += semantic(slot);
        }
        return list;
    };
    using S = VSOutputAttributes::Semantic;
    std::string out = fmt::format(
        "    float4 vtx_pos = float4({});\n",
        vector({S::POSITION_X, S::POSITION_Y, S::POSITION_Z, S::POSITION_W}));
    out += R"(
    float ndc_z = vtx_pos.z / vtx_pos.w;
    if (ndc_z > 0.f && ndc_z < 0.000001f) {
        vtx_pos.z = 0.f;
    }
    if (ndc_z < -1.f && ndc_z > -1.00001f) {
        vtx_pos.z = -vtx_pos.w;
    }
    if (vs.flip_viewport != 0u) {
        vtx_pos.y = -vtx_pos.y;
    }
    VertOut out;
    float z = spvFAdd(spvFMul(vtx_pos.z, vs.depth_scale), spvFMul(vtx_pos.w, vs.depth_offset));
    out.position = float4(vtx_pos.x, -vtx_pos.y, z, vtx_pos.w);
    out.clip_distance[0] = -vtx_pos.z;
    out.clip_distance[1] = vs.enable_clip1 != 0u ? dot(vs.clip_coef, vtx_pos) : 0.0;
    out.clip_distance[2] = vtx_pos.z + vtx_pos.w;
)";
    out += fmt::format("    out.normquat = float4({});\n",
                       vector({S::QUATERNION_X, S::QUATERNION_Y, S::QUATERNION_Z,
                               S::QUATERNION_W}));
    out += fmt::format("    out.primary_color = min(abs(float4({})), float4(1.0));\n",
                       vector({S::COLOR_R, S::COLOR_G, S::COLOR_B, S::COLOR_A}));
    out += fmt::format("    out.texcoord0 = float2({});\n",
                       vector({S::TEXCOORD0_U, S::TEXCOORD0_V}));
    out += fmt::format("    out.texcoord1 = float2({});\n",
                       vector({S::TEXCOORD1_U, S::TEXCOORD1_V}));
    out += fmt::format("    out.texcoord0_w = {};\n", semantic(S::TEXCOORD0_W));
    out += fmt::format("    out.view = float3({});\n", vector({S::VIEW_X, S::VIEW_Y, S::VIEW_Z}));
    out += fmt::format("    out.texcoord2 = float2({});\n",
                       vector({S::TEXCOORD2_U, S::TEXCOORD2_V}));
    out += "    return out;\n";
    return out;
}

/// Replaces the one place of `from` in `text` (asserts there is one).
std::string ReplaceOnce(std::string text, std::string_view from, std::string_view to) {
    const std::size_t pos = text.find(from);
    ASSERT_MSG(pos != std::string::npos && text.find(from, pos + 1) == std::string::npos,
               "Metal interpreter: '{}' not found once", from);
    text.replace(pos, from.size(), to);
    return text;
}

} // Anonymous namespace

std::string GenerateVertexInterpreterShader() {
    // GLSL's interpreter core, made to fit in a struct and Metal's rules.
    std::string core{GLSL::VertexInterpreterCode()};
    core = ReplaceOnce(core, "const uint MAX_STEPS = 65536u;\n", "");
    core = ReplaceOnce(core, "dot(vec3(sanitize_mul(src1, src2)), vec3(1.0))",
                       "dot(sanitize_mul(src1, src2).xyz, vec3(1.0))");

    std::string out{Prelude};
    out += GlslCompat;
    out += "constant uint SWIZZLE_BASE = 16u;\nconstant uint CODE_BASE = 144u;\n";
    out += "constant uint MAX_STEPS = 65536u;\n\n";
    out += "struct Interpreter {\n";
    out += InterpreterAccess;
    out += core;
    out += "};\n\n";
    out += fmt::format(
        "vertex VertOut vs_main(uint vertex_index [[vertex_id]], "
        "constant VSData& vs [[buffer({})]], constant PicaUniforms& pica [[buffer({})]], "
        "device const uint* interp [[buffer({})]], device const uint* vertices [[buffer({})]]) {{\n",
        Binding::VSUniforms, Binding::VSPicaUniforms, Binding::VSInterpData, Binding::VertexData);
    out += R"(    Interpreter p;
    p.interp_data = interp;
    p.vertex_data = vertices;
    p.pica_uniforms = &pica;
    p.accurate_mul = (interp[1] & 1u) != 0u;
    uint zero_w = interp[2];
    for (uint i = 0u; i < 16u; ++i) {
        p.reg_in[i] = p.FetchAttribute(i, vertex_index);
        if (((zero_w >> i) & 1u) != 0u) {
            p.reg_in[i].w = 0.0;
        }
        p.reg_tmp[i] = vec4(0.0, 0.0, 0.0, 1.0);
        p.out_attr[i] = vec4(0.0, 0.0, 0.0, 1.0);
    }
    p.cond_code = bool2(false);
    p.address_registers = int3(0);
    p.ExecShader();
)";
    out += VertexOutputs([](VSOutputAttributes::Semantic slot) {
        return fmt::format("p.Semantic({}u)", static_cast<u32>(slot));
    });
    out += "}\n";
    return out;
}

std::string GenerateVertexShader(const Pica::ShaderSetup& setup, const PicaVSConfig& config,
                                 const ExtraVSConfig& extra) {
    std::array<bool, 16> used_regs{};
    const auto get_input_reg = [&used_regs](u32 reg) {
        ASSERT(reg < 16);
        used_regs[reg] = true;
        return fmt::format("vs_in_reg{}", reg);
    };
    const auto get_output_reg = [&](u32 reg) -> std::string {
        ASSERT(reg < 16);
        if (config.state.output_map[reg] < config.state.num_outputs) {
            return fmt::format("vs_out_attr{}", config.state.output_map[reg]);
        }
        return "";
    };
    const std::string program =
        GLSL::DecompileProgram(setup.GetProgramCode(), setup.GetSwizzleData(),
                               config.state.main_offset, get_input_reg, get_output_reg,
                               extra.sanitize_mul);
    if (program.empty()) {
        return "";
    }

    std::string out{Prelude};
    out += GlslCompat;

    // The vertex data, in the types the vertex formats give.
    out += "struct VertIn {\n";
    for (u32 i = 0; i < used_regs.size(); ++i) {
        if (!used_regs[i]) {
            continue;
        }
        const auto flags = extra.load_flags[i];
        const std::string_view type = True(flags & AttribLoadFlags::Sint)   ? "int4"
                                      : True(flags & AttribLoadFlags::Uint) ? "uint4"
                                                                            : "float4";
        out += fmt::format("    {} reg{} [[attribute({})]];\n", type, i, i);
    }
    out += "};\n\n";

    // The decompiler's globals become the members of a struct, its functions member functions.
    out += "struct Program {\n";
    out += "constant PicaUniforms* pica_uniforms;\n";
    out += "#define uniforms (*pica_uniforms)\n";
    for (u32 i = 0; i < used_regs.size(); ++i) {
        if (used_regs[i]) {
            out += fmt::format("vec4 vs_in_reg{};\n", i);
        }
    }
    for (u32 i = 0; i < config.state.num_outputs; ++i) {
        out += fmt::format("vec4 vs_out_attr{} = vec4(0.0, 0.0, 0.0, 1.0);\n", i);
    }
    out += AdaptProgram(program);
    out += "#undef uniforms\n};\n\n";

    const auto semantic_maps = config.state.gs_state.GetSemanticMaps();
    const auto semantic = [&](VSOutputAttributes::Semantic slot_semantic) -> std::string {
        const u32 slot = static_cast<u32>(slot_semantic);
        const u32 attrib = semantic_maps[slot].attribute_index;
        const u32 comp = semantic_maps[slot].component_index;
        if (attrib < config.state.gs_state.gs_output_attributes_count) {
            return fmt::format("p.vs_out_attr{}.{}", attrib, "xyzw"[comp]);
        }
        return "1.0";
    };
    out += fmt::format(
        "vertex VertOut vs_main(VertIn v [[stage_in]], constant VSData& vs [[buffer({})]], "
        "constant PicaUniforms& pica [[buffer({})]]) {{\n",
        Binding::VSUniforms, Binding::VSPicaUniforms);
    out += "    Program p;\n    p.pica_uniforms = &pica;\n";
    for (u32 i = 0; i < used_regs.size(); ++i) {
        if (!used_regs[i]) {
            continue;
        }
        out += fmt::format("    p.vs_in_reg{0} = vec4(v.reg{0});\n", i);
        if (True(extra.load_flags[i] & AttribLoadFlags::ZeroW)) {
            out += fmt::format("    p.vs_in_reg{}.w = 0.0;\n", i);
        }
    }
    out += "    p.exec_shader();\n";
    out += VertexOutputs(semantic);
    out += "}\n";
    return out;
}

} // namespace Pica::Shader::Generator::MSL
