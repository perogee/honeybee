// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#pragma once

#include <algorithm>
#include <array>
#include <string>
#include <vector>
#include <fmt/format.h>
#include "video_core/renderer_metal/mtl_libraries.h"
#include "video_core/shader/generator/msl_pollen.h"
#include "video_core/shader/generator/msl_shader_gen.h"

/**
 * For tests: the same draws with every way there is to have a shader for them: a ready mini shader,
 * one joined from pieces, one joined from pieces with their numbers fixed, blocks that are called,
 * an ubershader, and the draw's own.
 */
namespace Metal::MiniTest {

namespace Pollen = Pica::Shader::Generator::MSL::Pollen;

inline constexpr const char* VertexSource = R"(#include <metal_stdlib>
using namespace metal;
struct VertOut {
    float4 position [[position, invariant]];
    float4 primary_color [[user(color)]];
    float2 texcoord0 [[user(tc0)]];
    float2 texcoord1 [[user(tc1)]];
    float2 texcoord2 [[user(tc2)]];
    float texcoord0_w [[user(tc0w)]];
    float4 normquat [[user(nq)]];
    half4 first_quat [[user(nqf), flat]];
    float3 view [[user(vw)]];
};
vertex VertOut vs_mini(uint id [[vertex_id]]) {
    const float2 p = float2((id << 1) & 2, id & 2);
    VertOut out;
    out.position = float4(p * 2.0 - 1.0, 0.0, 1.0);
    out.primary_color = float4(p * 0.5, 1.0 - p.x * 0.4, 1.0);
    out.texcoord0 = p * 3.0;
    out.texcoord1 = p.yx * 2.0;
    out.texcoord2 = p * 1.5 + 0.2;
    out.texcoord0_w = 1.0;
    out.normquat = float4(0.0, 0.0, 0.0, 1.0);
    out.first_quat = half4(0.0h, 0.0h, 0.0h, 1.0h);
    out.view = float3(0.0, 0.0, 1.0);
    return out;
}
)";

struct Case {
    std::string name;
    Pica::Shader::Generator::GLSL::UberFSConfigData config{};
};

inline std::vector<Case> Cases() {
    enum Source : u32 { Vertex, Diffuse, Specular, Tex0, Tex1, Tex2, Saved = 13, Number, Before };
    // The color's inputs, then the alpha's first one, which it only takes over
    const auto step = [](u32 a, u32 b, u32 c, u32 op, u32 alpha, u32 modifiers = 0) {
        return std::array<u32, 4>{a | b << 4 | c << 8 | alpha << 16, modifiers, op, 0};
    };
    enum Op : u32 { Replace, Modulate, Add, AddSigned, Lerp, Subtract, MultiplyAdd = 8 };
    std::vector<Case> out;
    const auto add = [&out](const char* name, const std::vector<std::array<u32, 4>>& steps,
                            s32 lights, s32 flags) -> auto& {
        auto& config = out.emplace_back(Case{name}).config;
        config.fb = {1, 0, 0, 3}; // No alpha or scissor test, the color as it is
        config.fb2[3] = static_cast<s32>(steps.size());
        for (auto& stage : config.tev) {
            stage = {Before | Before << 16, 0, 0, 0};
        }
        std::ranges::copy(steps, config.tev.begin());
        for (auto& scale : config.lut_scale) {
            scale.fill(1.0f);
        }
        config.tex2[3] = 7;
        if (lights != 0) {
            config.light[0] = {1, lights, 0, 0};
        }
        for (s32 i = 0; i < 8; ++i) {
            config.lights[i] = {i, 0, 0, flags};
        }
        return config;
    };
    add("2 steps", {step(Tex0, Vertex, 0, Modulate, Tex0), step(Before, Number, 0, Add, Before)},
        0, 0);
    add("4 steps",
        {step(Tex0, Vertex, 0, Modulate, Tex0), step(Before, Tex1, 0, Add, Before),
         step(Before, Vertex, 0, Modulate, Before), step(Before, Number, 0, Subtract, Before)},
        0, 0);
    add("6 steps",
        {step(Tex0, Tex1, Vertex, Lerp, Tex0), step(Before, Vertex, 0, Modulate, Before),
         step(Before, Tex2, 0, Add, Before), step(Before, Tex0, Number, MultiplyAdd, Before),
         step(Before, Vertex, 0, AddSigned, Before), step(Before, Number, 0, Modulate, Before)},
        0, 0);
    // (The first input's alpha for the color)
    add("4 wide steps",
        {step(Tex0, Tex1, Vertex, Lerp, Vertex, 2), step(Before, Tex2, Vertex, MultiplyAdd, Tex1),
         step(Tex2, Before, Tex0, Lerp, Before, 2), step(Before, Number, 0, Modulate, Before)},
        0, 0);
    auto& spots = add("7 lights",
                      {step(Tex0, Diffuse, 0, Modulate, Vertex),
                       step(Before, Number, Specular, MultiplyAdd, Before)},
                      7, 3);
    spots.lut[0] = {1, 0, 3, 0};
    spots.lut[2] = {1, 1, 4, 0};
    spots.lut[4] = {1, 1, 0, 0};
    return out;
}

inline Pollen::Finish FinishOf(const Case& draw) {
    return Pollen::FindFinish(draw.config, Libraries::MakeProfile(), false, true);
}

inline Pica::Shader::Generator::FSUniformData LightUniforms() {
    Pica::Shader::Generator::FSUniformData out{};
    for (u32 i = 0; i < 6; ++i) {
        out.const_color[i] = {0.4f, 0.7f, 0.2f, 1.0f};
    }
    for (u32 i = 0; i < 8; ++i) {
        const f32 t = static_cast<f32>(i);
        auto& light = out.light_src[i];
        light.position = {t * 0.4f - 1.5f, 1.0f - t * 0.3f, 1.5f};
        light.spot_direction = {0.1f * t - 0.3f, 0.2f, 0.9f};
        light.diffuse = {0.12f + 0.02f * t, 0.1f, 0.15f};
        light.ambient = {0.02f, 0.01f, 0.03f};
        light.specular_0 = {0.1f, 0.15f + 0.01f * t, 0.1f};
        light.specular_1 = {0.12f, 0.1f, 0.08f};
        light.dist_atten_bias = 0.2f;
        light.dist_atten_scale = 0.1f;
    }
    for (s32 i = 0; i < 24; ++i) {
        out.lighting_lut_offset[i / 4][i % 4] = i * 256;
    }
    out.lighting_global_ambient = {0.05f, 0.06f, 0.04f};
    return out;
}

constexpr u32 NumBlockLibraries = 8;
inline u32 BlocksPerLibrary() {
    return static_cast<u32>(Pollen::Blocks().size() + NumBlockLibraries - 1) / NumBlockLibraries;
}

/// Where a fixed step's numbers are among its constants: UberStage's vectors, then its slots'
constexpr u32 NumStageVectors = 10;
constexpr u32 VectorsPerSlot = 4;
constexpr u32 MostSlots = 6;

/// Whole steps with their numbers as constants, to join shaders from. Those of up to three sources
/// are called fixed_<sources>, the wide ones fixed_wide_<reads>.
inline std::string FixedPieces(const Pica::Shader::Profile& profile) {
    std::string out = Pollen::GeneratePieces(profile);
    constexpr std::array<const char*, NumStageVectors> Names = {
        "start", "x", "y", "z", "w", "xy", "xz", "yz", "scale", "shift"};
    for (u32 i = 0; i < NumStageVectors; ++i) {
        out += fmt::format("constant float4 fixed_{} [[function_constant({})]];\n", Names[i], i);
    }
    constexpr std::array<const char*, VectorsPerSlot> Parts = {"color_part", "alpha_part", "uv",
                                                               "w"};
    for (u32 slot = 0; slot < MostSlots; ++slot) {
        for (u32 i = 0; i < VectorsPerSlot; ++i) {
            out += fmt::format("constant float4 slot{}_{} [[function_constant({})]];\n", slot,
                               Parts[i], NumStageVectors + slot * VectorsPerSlot + i);
        }
    }
    out += R"(
vec4 FixedDone(vec4 color) {
    return saturate(fma(vec4(steps_of(saturate(color))), fixed_scale, fixed_shift));
}
[[stitchable]] vec4 fixed_0() {
    return FixedDone(fixed_start);
}
[[stitchable]] vec4 fixed_1(vec4 a) {
    return FixedDone(fma(a, fixed_x, fixed_start));
}
[[stitchable]] vec4 fixed_2(vec4 a, vec4 b) {
    return FixedDone(fma(b, fma(a, fixed_xy, fixed_y), fma(a, fixed_x, fixed_start)));
}
[[stitchable]] vec4 fixed_3(vec4 a, vec4 b, vec4 c) {
    const vec4 color = fma(b, fma(a, fixed_xy, fixed_y), fma(a, fixed_x, fixed_start));
    return FixedDone(fma(c, fma(b, fixed_yz, fma(a, fixed_xz, fixed_z)), color));
}
[[stitchable]] vec4 fixed_rgb(vec4 color, vec4 saved) {
    return vec4(color.rgb, saved.a);
}
[[stitchable]] vec4 fixed_alpha(vec4 color, vec4 saved) {
    return vec4(saved.rgb, color.a);
}
#define FIXED_SLOT(source, slot) { \
    const vec4 taken = vec4(fma(source.rgb, vec3(slot##_w.z), \
                                vec3(dot(source, slot##_color_part))), \
                            dot(source, slot##_alpha_part)); \
    u = fma(taken, slot##_uv.xxxy, u); \
    v = fma(taken, slot##_uv.zzzw, v); \
    w = fma(taken, slot##_w.xxxy, w); \
}
)";
    for (u32 reads = 1; reads <= MostSlots; ++reads) {
        std::string arguments, slots;
        for (u32 i = 0; i < reads; ++i) {
            arguments += fmt::format("{}vec4 s{}", i == 0 ? "" : ", ", i);
            slots += fmt::format("    FIXED_SLOT(s{0}, slot{0})\n", i);
        }
        out += fmt::format("[[stitchable]] vec4 fixed_wide_{}({}) {{\n"
                           "    vec4 u = fixed_start, v = fixed_x, w = fixed_y;\n{}"
                           "    const vec4 limited = clamp(u, fixed_z.xxxy, vec4(1.0));\n"
                           "    const float product = dot(limited.rgb, v.rgb);\n"
                           "    return FixedDone(fma(limited * fixed_z.zzzw, v,\n"
                           "                         fma(vec4(product), fixed_w.xxxy, w)));\n"
                           "}}\n",
                           reads, arguments, slots);
    }
    return out;
}

/// The libraries the test takes from the app
inline std::vector<Libraries::Library> All(const Pica::Shader::Profile& profile) {
    using Pica::Shader::Generator::GLSL::UberVariant;
    std::vector<Libraries::Library> out;
    out.push_back({"mini_vertex", VertexSource});
    for (u32 i = 0; i < NumBlockLibraries; ++i) {
        out.push_back({fmt::format("mini_blocks_{}", i),
                       Pollen::GenerateBlocks(profile, i * BlocksPerLibrary(),
                                              BlocksPerLibrary())});
    }
    out.push_back({"mini_pieces", Pollen::GeneratePieces(profile)});
    out.push_back({"mini_lights", Pollen::GenerateLights(profile, Pollen::LightKinds(), true)});
    out.push_back({"mini_fixed", FixedPieces(profile)});
    const auto cases = Cases();
    for (std::size_t i = 0; i < cases.size(); ++i) {
        const Pollen::Finish finish = FinishOf(cases[i]);
        const auto add = [&](const char* name, std::string source) {
            out.push_back({fmt::format("mini_{}_{}", name, i), std::move(source)});
        };
        add("exact", Pollen::Generate(profile, finish, {Pollen::Find(cases[i].config)}));
        add("caller", Pollen::GenerateCaller(profile, finish));
        add("frame", Pollen::GenerateFrame(profile, Pollen::Frames()[*Pollen::FindFrame(finish)]));
        add("own", Libraries::BloomLibrary(
                       profile, static_cast<u32>(finish.lit ? UberVariant::Opaque
                                                            : UberVariant::OpaqueUnlit)));
        const u32 uber = finish.lit ? 2 * static_cast<u32>(UberVariant::Opaque)
                                    : Libraries::CombinerUbershader(true, false);
        add("uber", Libraries::Ubershader(profile, uber));
    }
    return out;
}

/// What Apple's offline compiler may take to finish the blocks: the older kind of script, and
/// different guesses at the newer one, whose words for them aren't known
/// @param key Where they're listed, empty for the older kind
inline std::string BlocksScript(std::string_view key, std::string_view inside = "") {
    std::string paths, functions, made;
    const auto& blocks = Pollen::Blocks();
    for (u32 i = 0; i < NumBlockLibraries; ++i) {
        paths += fmt::format("{}{{\"label\": \"mini_blocks_{}\", \"path\": "
                             "\"mini_blocks_{}.metallib\"}}",
                             i == 0 ? "" : ", ", i, i);
    }
    for (u32 i = 0; i < blocks.size(); ++i) {
        const std::string name = Pollen::BlockName(blocks[i]);
        const u32 library = i / BlocksPerLibrary();
        const char* const comma = i == 0 ? "" : ",\n";
        if (key.empty()) {
            made += fmt::format("{}{{\"function\": \"alias:mini_blocks_{}#{}\"}}", comma, library,
                                name);
            continue;
        }
        functions += fmt::format(
            "{}{{\"label\": \"{}\", \"name\": \"{}\", \"library\": \"mini_blocks_{}\"}}", comma,
            name, name, library);
        made += fmt::format("{}{{\"name\": \"{}\", \"function_descriptor\": \"fnd:{}\"}}", comma,
                            name, name);
    }
    if (key.empty()) {
        return fmt::format("{{\"libraries\": {{\"paths\": [{}]}},\n"
                           " \"functions\": {{\"visible_functions\": [{}]}}}}\n",
                           paths, made);
    }
    const std::string list = fmt::format("\"{}\": [{}]", key, made);
    return fmt::format("{{\"version\": {{\"major\": 0, \"minor\": 1, \"sub_minor\": 0}},\n"
                       " \"generator\": \"MetalFramework\",\n \"libraries\": [{}],\n"
                       " \"function_descriptors\": {{\"library_function_descriptors\": [{}]}},\n"
                       " {}}}\n",
                       paths, functions,
                       inside.empty() ? list : fmt::format("\"{}\": {{{}}}", inside, list));
}

} // namespace Metal::MiniTest
