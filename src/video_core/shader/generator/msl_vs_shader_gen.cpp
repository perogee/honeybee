// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include <cctype>
#include <string_view>
#include <fmt/format.h>
#include "common/assert.h"
#include "video_core/pica/regs_rasterizer.h"
#include "video_core/pica/shader_setup.h"
#include "video_core/shader/generator/glsl_shader_decompiler.h"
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

} // Anonymous namespace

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
    const auto vector = [&](std::initializer_list<VSOutputAttributes::Semantic> slots) {
        std::string list;
        for (const auto slot : slots) {
            list += list.empty() ? "" : ", ";
            list += semantic(slot);
        }
        return list;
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

    using S = VSOutputAttributes::Semantic;
    out += fmt::format("    float4 vtx_pos = float4({});\n",
                       vector({S::POSITION_X, S::POSITION_Y, S::POSITION_Z, S::POSITION_W}));
    // The rest as the trivial vertex shader does it.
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
    out += "    return out;\n}\n";
    return out;
}

} // namespace Pica::Shader::Generator::MSL
