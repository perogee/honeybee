// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#pragma once

#include <algorithm>
#include <array>
#include <set>
#include <string>
#include <vector>
#include <fmt/format.h>
#include "video_core/renderer_metal/mtl_libraries.h"
#include "video_core/shader/generator/msl_pollen.h"
#include "video_core/shader/generator/msl_shader_gen.h"

/**
 * For tests: long color stages as one mini shader, as blocks that are called and as blocks that are
 * linked, and all mini shaders with one or two steps, to be compiled ahead of time.
 */
namespace Metal::MiniTest {

namespace Pollen = Pica::Shader::Generator::MSL::Pollen;
using Pica::Shader::Generator::MSL::MiniShader;
using Pica::Shader::Generator::MSL::UberStage;
using Join = MiniShader::Join;

struct Chain {
    std::string name;
    std::vector<std::string> steps;
    u32 saved; ///< The step whose result goes to the combiner buffer
};

inline const std::vector<Chain>& Chains() {
    static const std::vector<Chain> chains{
        {"effect", {"0", "P", "P", "P0", "P", "PB"}, 2},
        {"mixed", {"V0", "P1", "PV", "P2", "P0V", "PB"}, 2},
        {"short", {"V0", "P"}, 6},
    };
    return chains;
}

/// Numbers for a chain's steps.
/// @param any For the ubershaders, which take the step before (first the vertices' color) as X
inline std::array<UberStage, 6> Numbers(const Chain& chain, bool any) {
    std::array<UberStage, 6> out{};
    for (std::size_t i = 0; i < chain.steps.size(); ++i) {
        const std::string& step = chain.steps[i];
        UberStage& stage = out[i];
        const f32 t = static_cast<f32>(i) * 0.03f;
        stage.scale.fill(1.0f / 255.0f);
        stage.shift.fill(-1024.0f / 255.0f);
        u32 flags = 0x800 | 0x2000; // Ready, and the buffer is read
        if (i == chain.saved) {
            flags |= 0x4000 | 0x8000;
        }
        const auto source = [](char c) -> u32 {
            return c == 'V' ? 0 : c == 'B' ? 13 : c == 'P' ? 15 : 3 + (c - '0');
        };
        stage.start = {0.05f + t, 0.02f, 0.08f - t, 0.0f};
        const std::array<f32, 4> first = {0.9f, 0.95f - t, 0.85f + t, 1.0f};
        const bool own_x = !any || step[0] == (i == 0 ? 'V' : 'P');
        (own_x ? stage.x : stage.y) = first;
        if (!own_x) {
            stage.how = {flags | 0x400, source(step[0]), 0, 0};
            continue;
        }
        stage.how = {flags | source(step[0]), 0, 0, 0};
        if (step.size() > 1) {
            stage.how[0] |= 0x400;
            stage.how[1] = source(step[1]);
            stage.x = {0.3f, 0.2f, 0.4f, 0.0f};
            stage.y = {0.1f, 0.3f - t, 0.2f, 0.0f};
            stage.xy = {0.6f, 0.5f, 0.4f + t, 1.0f};
        }
        if (step.size() > 2) {
            stage.how[0] |= 0x10000;
            stage.how[2] = source(step[2]);
            stage.z = {0.1f, 0.0f, 0.1f, 0.0f};
            stage.xz = {0.2f, 0.3f, 0.1f, 0.0f};
            stage.yz = {0.1f, 0.1f, 0.2f, 0.0f};
        }
    }
    return out;
}

/// How a chain is made as Pollen's mini shaders
enum class PollenKind {
    Sums,       ///< Steps that add up their sources and products
    Wide,       ///< Wide ones that do the same
};

inline u32 PollenSource(char c) {
    return c == 'V'   ? Pollen::VertexColor
           : c == 'B' ? Pollen::Buffer
           : c == 'P' ? Pollen::Previous
                      : Pollen::Texture0 + static_cast<u32>(c - '0');
}

inline Pollen::Mini PollenOf(const Chain& chain, PollenKind kind) {
    Pollen::Mini out{.count = static_cast<u32>(chain.steps.size())};
    for (std::size_t i = 0; i < chain.steps.size(); ++i) {
        Pollen::Step& step = out.steps[i];
        for (const char c : chain.steps[i]) {
            step.sources |= 1u << PollenSource(c);
        }
        if (kind == PollenKind::Wide) {
            step.wide = true;
            for (const char c : chain.steps[i]) {
                step.slots[PollenSource(c)] = 1;
            }
        }
    }
    return out;
}

/// Its numbers, those of a wide one only for how long it takes
inline std::array<UberStage, 6> PollenNumbers(const Chain& chain, PollenKind kind) {
    const std::array<UberStage, 6> sums = Numbers(chain, false);
    const Pollen::Mini mini = PollenOf(chain, kind);
    std::array<UberStage, 6> out{};
    for (std::size_t i = 0; i < chain.steps.size(); ++i) {
        const std::string& step = chain.steps[i];
        const UberStage& from = sums[i];
        UberStage& to = out[i];
        to.start = from.start;
        to.scale = from.scale;
        to.shift = from.shift;
        std::array<u32, 3> place{};
        for (std::size_t k = 0; k < step.size(); ++k) {
            for (u32 source = 0; source < PollenSource(step[k]); ++source) {
                place[k] += mini.steps[i].sources >> source & 1;
            }
        }
        const u32 saves = from.how[0] & 0xC000;
        if (kind == PollenKind::Sums) {
            to.how[0] = saves;
            const std::array singles = {&UberStage::x, &UberStage::y, &UberStage::z};
            // By the two places added up
            const std::array pairs = {&UberStage::xy, &UberStage::xy, &UberStage::xz,
                                      &UberStage::yz};
            for (std::size_t k = 0; k < step.size(); ++k) {
                to.*singles[place[k]] = from.*singles[k];
                for (std::size_t other = k + 1; other < step.size(); ++other) {
                    to.*pairs[place[k] + place[other]] = from.*pairs[k + other];
                }
            }
            continue;
        }
        to.how[0] = saves;
        to.x = from.x;
        to.y = from.y;
        to.z = {0.0f, 0.0f, 1.0f, 1.0f};
        to.w = {};
    }
    return out;
}

/// What a chain's wide steps read, only for how long that takes
inline std::vector<Pollen::WideSlot> WideSlots(const Chain& chain) {
    std::vector<Pollen::WideSlot> out;
    for (const std::string& step : chain.steps) {
        for (std::size_t k = 0; k < step.size(); ++k) {
            Pollen::WideSlot& slot = out.emplace_back();
            // The first one's alpha for the color, and its red for the alpha
            slot.color_part = {0.0f, 0.0f, 0.0f, k == 0 ? 1.0f : 0.0f};
            slot.alpha_part = {k == 0 ? 1.0f : 0.0f, 0.0f, 0.0f, k == 0 ? 0.0f : 1.0f};
            slot.uv = k < 2 ? std::array{0.6f, 0.5f, 0.1f, 0.0f}
                            : std::array{0.0f, 0.0f, 0.9f, 1.0f};
            slot.w = {0.1f, 0.2f, k == 0 ? 0.0f : 1.0f, 0.0f};
        }
    }
    return out;
}

inline std::vector<Pollen::Mini> PollenMinis() {
    std::set<Pollen::Mini> out;
    for (const Chain& chain : Chains()) {
        for (const auto kind : {PollenKind::Sums, PollenKind::Wide}) {
            out.insert(PollenOf(chain, kind));
        }
    }
    return {out.begin(), out.end()};
}

/// Every finish there is with a few steps, to see that they compile and how big they are
inline std::vector<Libraries::Library> Finishes(const Pica::Shader::Profile& profile) {
    using Pollen::Finish;
    constexpr u32 All = (1u << Pollen::NumSources) - 1;
    const auto step = [](u32 sources, bool wide) {
        Pollen::Step out{.sources = sources, .wide = wide};
        for (u32 source = 0; source < Pollen::NumSources && wide; ++source) {
            out.slots[source] = static_cast<u8>(sources >> source & 1);
        }
        return out;
    };
    const auto one = [&step](u32 sources, bool wide) {
        return Pollen::Mini{.count = 1, .steps = {step(sources, wide)}};
    };
    Pollen::Mini all{.count = 6, .delayed = true};
    all.steps.fill(step(All, true));
    const u32 texture = 1u << Pollen::Texture0;
    const u32 light = 1u << Pollen::DiffuseLight | 1u << Pollen::SpecularLight;
    const auto minis = [&](bool lit) {
        return std::vector<Pollen::Mini>{
            one(texture | (lit ? light : 1u << Pollen::VertexColor), false),
            one(texture | (lit ? light : 1u << Pollen::VertexColor), true), all};
    };
    std::vector<Libraries::Library> out;
    const auto add = [&](const Finish& finish) {
        out.push_back({"finish_" + finish.Name(),
                       Pollen::Generate(profile, finish, minis(finish.lit))});
    };
    add({.simple = true});
    add({.simple = true, .opaque = true});
    add({.simple = true, .self_blend = true});
    for (const bool depth : {false, true}) {
        for (const bool blend : {false, true}) {
            add({.lit = true, .everything = true, .depth_output = depth, .self_blend = blend});
            add({.depth_output = depth, .self_blend = blend});
            for (u32 tier = 0; tier < 4; ++tier) {
                add({.lit = true, .light_tier = tier, .depth_output = depth, .self_blend = blend});
            }
        }
        add({.opaque = true, .depth_output = depth});
        for (u32 tier = 0; tier < 4; ++tier) {
            add({.opaque = true, .lit = true, .light_tier = tier, .depth_output = depth});
        }
    }
    add({.everything = true, .shadow = true});
    return out;
}

inline std::string NumbersText(const std::array<UberStage, 6>& stages) {
    std::string out = "{";
    for (const UberStage& stage : stages) {
        out += "{";
        for (const auto* v : {&stage.start, &stage.x, &stage.y, &stage.z, &stage.w, &stage.xy,
                              &stage.xz, &stage.yz, &stage.scale, &stage.shift}) {
            out += fmt::format("float4({:.9e}, {:.9e}, {:.9e}, {:.9e}), ", (*v)[0], (*v)[1],
                               (*v)[2], (*v)[3]);
        }
        out += fmt::format("uint4({}u, 0u, 0u, 0u)}}, ", stage.how[0]);
    }
    return out + "}";
}

/// A block's name: what its steps read
inline std::string BlockName(const std::vector<std::string>& steps, std::size_t at,
                             std::size_t count) {
    std::string out = "block";
    for (std::size_t i = at; i < std::min(at + count, steps.size()); ++i) {
        out += "_" + steps[i];
    }
    return out;
}

/// The blocks that the long chains take, in groups of two steps and one by one
inline std::vector<MiniShader> Blocks() {
    std::vector<MiniShader> out;
    std::set<std::string> known;
    for (const Chain& chain : Chains()) {
        for (const std::size_t count : {std::size_t{1}, std::size_t{2}}) {
            for (std::size_t at = 0; at + count <= chain.steps.size(); at += count) {
                const std::string name = BlockName(chain.steps, at, count);
                if (known.insert(name).second) {
                    out.push_back({name,
                                   {chain.steps.begin() + at, chain.steps.begin() + at + count},
                                   Join::Block});
                }
            }
        }
    }
    return out;
}

/// Everything with one or two steps that read up to three sources each. Textures only count in the
/// order they are used in: which one is which is a matter of what's bound.
inline std::vector<MiniShader> ShortOnes() {
    std::vector<MiniShader> out;
    const auto each = [](bool second, u32 textures, const auto& use) {
        const std::string all = second ? "PV012" : "V012";
        for (u32 set = second ? 1 : 0; set < (1u << all.size()); set += second ? 2 : 1) {
            std::string step;
            u32 known = textures;
            bool in_order = true;
            for (std::size_t k = 0; k < all.size(); ++k) {
                if ((set & (1u << k)) == 0) {
                    continue;
                }
                step += all[k];
                if (all[k] >= '0' && all[k] <= '2') {
                    const u32 texture = all[k] - '0';
                    in_order &= texture <= known;
                    known = std::max(known, texture + 1);
                }
            }
            if (in_order && step.size() <= 3) {
                use(step, known);
            }
        }
    };
    each(false, 0, [&](const std::string& first, u32 textures) {
        out.push_back({"mini_" + first, {first}});
        each(true, textures, [&](const std::string& second, u32) {
            out.push_back({"mini_" + first + "_" + second, {first, second}});
        });
    });
    return out;
}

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

/// A draw with lights
struct LightCase {
    std::string name;
    Pica::Shader::Generator::GLSL::UberFSConfigData config{};
};

inline std::vector<LightCase> LightCases() {
    enum Source : u32 { Vertex, Diffuse, Specular, Tex0, Tex1, Tex2, Saved = 13, Number, Before };
    // Color, then alpha: the first input of it only
    const auto step = [](u32 a, u32 b, u32 c, u32 op, u32 alpha) {
        return std::array<u32, 4>{a | b << 4 | c << 8 | alpha << 16, 0, op, 0};
    };
    std::vector<LightCase> out;
    const auto add = [&out](const char* name, const std::vector<std::array<u32, 4>>& steps,
                            s32 lights, s32 flags) -> auto& {
        auto& config = out.emplace_back(LightCase{name}).config;
        config.fb = {1, 0, 0, 3};
        config.fb2[3] = static_cast<s32>(steps.size());
        for (auto& stage : config.tev) {
            stage = {Before | Before << 16, 0, 0, 0};
        }
        std::ranges::copy(steps, config.tev.begin());
        for (auto& scale : config.lut_scale) {
            scale.fill(1.0f);
        }
        config.tex2[3] = 7;
        config.light[0] = {1, lights, 0, 0};
        for (s32 i = 0; i < 8; ++i) {
            config.lights[i] = {i, 0, 0, flags};
        }
        return config;
    };
    add("1 light, plain", {step(Tex0, Diffuse, 0, 1, Vertex), step(Before, Vertex, 0, 1, Before)},
        1, 0);
    auto& tables = add("1 light, 3 tables", {step(Diffuse, Specular, Tex0, 9, Vertex),
                                             step(Before, Number, 0, 1, Before)}, 1, 0);
    tables.lut[0] = {1, 1, 3, 0};
    tables.lut[1] = {1, 1, 3, 0};
    tables.lut[3] = {1, 1, 0, 0};
    tables.light[1] = {0, 1, 3, 1};
    auto& spots = add("7 spots", {step(Tex0, Diffuse, 0, 1, Vertex),
                                  step(Before, Number, Specular, 8, Before)}, 7, 3);
    spots.lut[0] = {1, 0, 3, 0};
    spots.lut[2] = {1, 1, 4, 0};
    spots.lut[4] = {1, 1, 0, 0};
    auto& eight = add("8 lights", {step(Tex0, Diffuse, 0, 1, Vertex),
                                   step(Before, Number, Specular, 8, Before)}, 8, 1);
    eight.lut[4] = {1, 1, 0, 0};
    return out;
}

inline Pollen::Finish LightFinish(const LightCase& lights) {
    using namespace Pica::Shader::Generator::MSL;
    return {.opaque = true, .lit = true, .light_tier = LightsTier(lights.config)};
}

/// The place of its block among all of them
inline u32 LightBlock(const LightCase& lights,
                      const Pica::Shader::Generator::FSUniformData& uniforms) {
    auto prepared = lights.config;
    const auto draw = Pica::Shader::Generator::MSL::PrepareUberDraw(prepared, uniforms);
    return Pollen::FindLights(prepared, draw);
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

/// The libraries the test takes from the app. "mini_linked" is for the device to compile.
inline std::vector<Libraries::Library> All(const Pica::Shader::Profile& profile) {
    using Pica::Shader::Generator::MSL::GenerateMiniShaders;
    std::vector<MiniShader> whole;
    for (const Chain& chain : Chains()) {
        whole.push_back({"whole_" + chain.name, chain.steps});
        whole.push_back({"fixed_" + chain.name, chain.steps, Join::Inside, 0,
                         NumbersText(Numbers(chain, false))});
    }
    std::vector<MiniShader> called = Blocks();
    const std::vector<std::string> six(6);
    called.push_back({"called_3", six, Join::Table, 3});
    called.push_back({"called_6", six, Join::Table, 6});
    called.push_back({"called_1", {"", ""}, Join::Table, 1});
    std::vector<Libraries::Library> out;
    out.push_back({"mini_vertex", VertexSource});
    out.push_back({"mini_whole", GenerateMiniShaders(profile, whole)});
    out.push_back({"mini_blocks", GenerateMiniShaders(profile, called)});
    out.push_back({"mini_short", GenerateMiniShaders(profile, ShortOnes())});
    out.push_back({"mini_pollen", Pollen::Generate(profile, {.simple = true, .opaque = true},
                                                   PollenMinis())});
    out.push_back(
        {"mini_linked", GenerateMiniShaders(profile, {{"linked", six, Join::Linked, 3}})});
    // Drawing with lights: in the shader, one kind in it, called, and without
    out.push_back({"mini_light_blocks", Pollen::GenerateLights(profile, Pollen::LightKinds())});
    const auto cases = LightCases();
    for (std::size_t i = 0; i < cases.size(); ++i) {
        const std::vector<Pollen::Mini> mini{Pollen::Find(cases[i].config)};
        const Pollen::Finish finish = LightFinish(cases[i]);
        const std::string name = fmt::format("mini_light_{}_", i);
        const std::string in_it = Pollen::Generate(profile, finish, mini);
        out.push_back({name + "asks", in_it});
        out.push_back({name + "built_in",
                       fmt::format("#define LIGHT_BLOCKS\n#define LIGHT_ONLY {}u\n",
                                   Pollen::LightKinds()[LightBlock(cases[i], LightUniforms())]) +
                           in_it});
        out.push_back({name + "called", Pollen::Generate(profile, finish, mini, true)});
        out.push_back({name + "none", Pollen::Generate(profile, {.opaque = true}, mini)});
    }
    return out;
}

/// What Apple's offline compiler takes: the pipelines to have finished code for
/// @param open Try to leave the format and the blending open.
inline std::string PipelinesScript(bool open = false) {
    if (open) {
        // As Metal 4 writes them
        const std::vector<MiniShader> open_minis = ShortOnes();
        std::string functions = "\n    {\"label\": \"vs_mini\", \"name\": \"vs_mini\", "
                                "\"library\": \"mini_vertex\"}";
        std::string made;
        for (std::size_t i = 0; i < open_minis.size(); i += 2) {
            const std::string& name = open_minis[i].name;
            functions += fmt::format(",\n    {{\"label\": \"{0}\", \"name\": \"{0}\", "
                                     "\"library\": \"mini_short\"}}",
                                     name);
            made += fmt::format(
                "{}\n    {{\"vertex_function_descriptor\": \"fnd:vs_mini\", "
                "\"fragment_function_descriptor\": \"fnd:{}\", \"color_attachments\": "
                "[{{\"pixel_format\": \"Unspecialized\", \"write_mask\": \"Unspecialized\", "
                "\"blending_state\": \"Unspecialized\"}}]}}",
                made.empty() ? "" : ",", name);
        }
        return fmt::format(
            "{{\"version\": {{\"major\": 0, \"minor\": 1, \"sub_minor\": 0}},\n"
            " \"generator\": \"MetalFramework\",\n \"libraries\": [\n"
            "    {{\"label\": \"mini_vertex\", \"path\": \"mini_vertex.metallib\"}},\n"
            "    {{\"label\": \"mini_short\", \"path\": \"mini_short.metallib\"}}],\n"
            " \"function_descriptors\": {{\"library_function_descriptors\": [{}]}},\n"
            " \"pipeline_descriptors\": {{\"render_pipeline_descriptors\": [{}]}}}}\n",
            functions, made);
    }
    std::string pipelines;
    const auto add = [&](std::string_view library, const std::string& function) {
        pipelines += fmt::format(
            "{}\n  {{\"vertex_function\": \"alias:mini_vertex#vs_mini\", \"fragment_function\": "
            "\"alias:{}#{}\", \"color_attachments\": [{{\"pixel_format\": "
            "\"RGBA8Unorm\"}}]}}",
            pipelines.empty() ? "" : ",", library, function);
    };
    const std::vector<MiniShader> minis = ShortOnes();
    for (std::size_t i = 0; i < minis.size(); i += 2) {
        add("mini_short", minis[i].name); // The others are for comparison.
    }
    std::string paths;
    for (const char* name : {"mini_vertex", "mini_short"}) {
        paths += fmt::format("{}{{\"label\": \"{}\", \"path\": \"{}.metallib\"}}",
                             paths.empty() ? "" : ", ", name, name);
    }
    return fmt::format("{{\"libraries\": {{\"paths\": [{}]}},\n \"pipelines\": "
                       "{{\"render_pipelines\": [{}]}}}}\n",
                       paths, pipelines);
}

} // namespace Metal::MiniTest
