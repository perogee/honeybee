// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include <algorithm>
#include <bit>
#include <string_view>
#include <utility>
#include <vector>
#include <fmt/format.h>
#include "video_core/shader/generator/msl_color_recipe.h"
#include "video_core/shader/generator/msl_pollen.h"

namespace Pica::Shader::Generator::MSL::Pollen {

using Recipes::Combine;
using Recipes::Operand;
using Recipes::RecipeMaker;
using Recipes::StageForm;
using Recipes::StepList;
using Recipes::TakesSource;

namespace {
constexpr u32 SaveColor = 0x4000;
constexpr u32 SaveAlpha = 0x8000;

constexpr std::array<std::string_view, NumSources> Names = {
    "vertex_color", "diffuse_light", "specular_light", "texel0",  "texel1",
    "texel2",       "texel3",        "buffer_color",   "previous"};
constexpr std::string_view Letters = "VDS0123BPN"; // (N: a number)

u32 SourceOf(const Operand& operand) {
    switch (operand.source) {
    case Recipes::PrimaryColor:
        return VertexColor;
    case Recipes::PrimaryFragmentColor:
        return DiffuseLight;
    case Recipes::SecondaryFragmentColor:
        return SpecularLight;
    case Recipes::PreviousBuffer:
        return Buffer;
    case Recipes::Previous:
        return Previous;
    default:
        return Texture0 + operand.source - Recipes::Texture0;
    }
}

/// The place of a source among those a step reads
u32 PlaceOf(u32 sources, u32 source) {
    return static_cast<u32>(std::popcount(sources & ((1u << source) - 1)));
}

/// The color stages one by one as the PICA runs them, for the few configurations whose steps can't
/// be put in an order of their own
StepList AsTheyAre(const GLSL::UberFSConfigData& config, const FSUniformData* fs) {
    StepList out;
    for (u32 i = 0; i < Recipes::ActiveStages(config); ++i) {
        auto& stage = out.steps.emplace_back();
        Common::Vec4f constant{};
        for (u32 k = 0; k < 4 && fs; ++k) {
            constant[k] = fs->const_color[i][k];
        }
        for (u32 group = 0; group < 2; ++group) {
            if (Recipes::PassesOn(config.tev[i])) {
                stage[group].operands[0] = {.kind = Operand::Kind::Source,
                                            .source = Recipes::Previous};
            } else {
                stage[group] = Recipes::ReadCombine(config.tev[i], group == 1, i == 0,
                                                    config.light[0][0] != 0, constant);
            }
            out.saves[i][group] = i < 4 && (config.tex[2] >> (i + group * 4) & 1) != 0;
        }
    }
    return out;
}

/// The slots of the sources in a sum, in the order of a step's. Nothing if it has others.
std::optional<std::array<u32, 4>> Order(const StageForm& form, u32 sources) {
    std::array<u32, 4> order;
    order.fill(StageForm::NoSlot);
    for (u32 slot = 0; slot < form.used.size(); ++slot) {
        const auto& used = form.used[slot];
        if (used.source == Recipes::NoSource) {
            continue;
        }
        const u32 source = SourceOf({.source = static_cast<u8>(used.source)});
        const u32 place = PlaceOf(sources, source);
        if ((sources >> source & 1) == 0 || used.Parts() != 0 || place >= 3 ||
            order[place] != StageForm::NoSlot) {
            return std::nullopt;
        }
        order[place] = slot;
    }
    return order;
}

/// As a sum of up to three sources and their products, each with its own parts
bool WriteSum(const std::array<Combine, 2>& step, u32 sources, UberStage& out) {
    const auto form = Recipes::FormOf(step);
    const auto order = form ? Order(*form, sources) : std::nullopt;
    return order && form->Write(*order, false, out);
}

/// The same with its first two inputs in the order the shaders have them, if it doesn't matter
Combine InOrder(Combine combine) {
    const auto place = [](const Operand& operand) {
        const bool number = operand.kind == Operand::Kind::Number;
        return number ? 0xFFFFu : SourceOf(operand) << 8 | operand.part;
    };
    const u32 op = combine.op;
    const bool either_way = op == 1 || op == 2 || op == 3 || op >= 6;
    if (either_way && place(combine.operands[0]) > place(combine.operands[1])) {
        std::swap(combine.operands[0], combine.operands[1]);
    }
    return combine;
}

/// As two operations and their inputs
Step FixedStep(const std::array<Combine, 2>& step, u32 sources) {
    Step out{.sources = sources, .fixed = true};
    for (u32 group = 0; group < 2; ++group) {
        const Combine combine = InOrder(step[group]);
        out.ops[group] = static_cast<u8>(combine.op);
        for (u32 k = 0; k < 3; ++k) {
            const Operand& operand = combine.operands[k];
            if (TakesSource(combine.op, k) && operand.kind != Operand::Kind::Number) {
                out.inputs[group][k] = {static_cast<u8>(SourceOf(operand)), operand.part};
            }
        }
    }
    return out;
}

/// The numbers of those: what each input is multiplied with, and what's added
void WriteFixed(const std::array<Combine, 2>& step, UberStage& out) {
    out = {};
    for (u32 group = 0; group < 2; ++group) {
        const Combine combine = InOrder(step[group]);
        const u32 first = group * 3;
        const u32 count = group == 0 ? 3 : 1;
        for (u32 k = 0; k < 3; ++k) {
            if (!TakesSource(combine.op, k)) {
                continue;
            }
            const Operand& operand = combine.operands[k];
            auto& number = k == 0 ? out.start : k == 1 ? out.y : out.w;
            auto& factor = k == 0 ? out.x : k == 1 ? out.z : out.xy;
            const bool is_number = operand.kind == Operand::Kind::Number;
            for (u32 c = 0; c < count; ++c) {
                number[first + c] = is_number ? operand.numbers[c] : operand.inverted ? 1.0f : 0.0f;
                factor[first + c] = is_number ? 0.0f : operand.inverted ? -1.0f : 1.0f;
            }
        }
        for (u32 c = 0; c < count; ++c) {
            // (See StageForm::Write.)
            out.scale[first + c] = combine.times * (1.0f / 255.0f);
            out.shift[first + c] = combine.add[c] - out.scale[first + c] * 1024.0f;
        }
    }
}

u32 SourcesOf(const std::array<Combine, 2>& step) {
    u32 out = 0;
    for (const Combine& combine : step) {
        for (u32 k = 0; k < 3; ++k) {
            const Operand& operand = combine.operands[k];
            if (TakesSource(combine.op, k) && operand.kind != Operand::Kind::Number) {
                out |= 1u << SourceOf(operand);
            }
        }
    }
    return out;
}

/// Whether nothing but the color stages reads a texture, and all it gives comes from its texels
bool OnlyForSteps(const GLSL::UberFSConfigData& config, u32 unit) {
    constexpr s32 Texture2D = static_cast<s32>(TexturingRegs::TextureConfig::Texture2D);
    constexpr s32 Projection2D = static_cast<s32>(TexturingRegs::TextureConfig::Projection2D);
    if (unit == 0 && config.tex[0] != Texture2D && config.tex[0] != Projection2D) {
        return false;
    }
    if ((config.tex2[1] >> (unit * 2) & 3) != 0) {
        return false; // Its border has a color of its own.
    }
    const bool lit = config.light[0][0] != 0;
    const bool bumps = config.light[0][2] != 0 && static_cast<u32>(config.light[0][3]) == unit;
    const bool shadows = config.light[2][1] != 0 && static_cast<u32>(config.light[3][2]) == unit;
    return !lit || (!bumps && !shadows);
}

/// Has steps take the textures' own parts wherever a view can have the right ones in their place.
std::array<TextureParts, 3> Rearrange(const GLSL::UberFSConfigData& config, StepList& list) {
    std::array<TextureParts, 3> out{};
    for (u32 unit = 0; unit < out.size(); ++unit) {
        std::array<std::optional<u8>, 2> parts;
        bool same = OnlyForSteps(config, unit);
        const auto each = [&](const auto& use) {
            for (auto& step : list.steps) {
                for (u32 group = 0; group < 2; ++group) {
                    for (u32 k = 0; k < 3; ++k) {
                        Operand& operand = step[group].operands[k];
                        if (TakesSource(step[group].op, k) &&
                            operand.kind == Operand::Kind::Source &&
                            operand.source == Recipes::Texture0 + unit) {
                            use(group, operand);
                        }
                    }
                }
            }
        };
        each([&](u32 group, const Operand& operand) {
            same &= parts[group].value_or(operand.part) == operand.part;
            parts[group] = operand.part;
        });
        if (same) {
            out[unit] = {parts[0].value_or(0), parts[1].value_or(0)};
            each([](u32, Operand& operand) { operand.part = 0; });
        }
    }
    return out;
}

/// @param delayed Set if they're the stages as they are
StepList StepsOf(const GLSL::UberFSConfigData& config, const FSUniformData* fs, bool& delayed,
                 std::array<TextureParts, 3>* textures = nullptr) {
    auto steps = RecipeMaker::Steps(config, fs);
    delayed = !steps;
    StepList list = steps ? *steps : AsTheyAre(config, fs);
    const auto rearranged = Rearrange(config, list);
    if (textures) {
        *textures = rearranged;
    }
    return list;
}
} // Anonymous namespace

u32 Mini::Sources() const {
    u32 out = 0;
    for (u32 i = 0; i < count; ++i) {
        out |= steps[i].sources;
    }
    return out;
}

bool Mini::Covers(const Mini& other) const {
    if (count < other.count || delayed != other.delayed) {
        return false;
    }
    for (u32 i = 0; i < count; ++i) {
        const Step needed = i < other.count ? other.steps[i] : Step{.sources = 1u << Previous};
        const bool covers = steps[i].fixed || needed.fixed
                                ? steps[i] == needed
                                : (needed.sources & ~steps[i].sources) == 0;
        if (!covers) {
            return false;
        }
    }
    return true;
}

std::string Mini::Name() const {
    std::string out = delayed ? "pollen_all" : "pollen";
    for (u32 i = 0; i < count; ++i) {
        out += '_';
        const Step& step = steps[i];
        for (u32 source = 0; source < NumSources && !step.fixed; ++source) {
            if ((step.sources >> source & 1) != 0) {
                out += Letters[source];
            }
        }
        for (u32 group = 0; group < 2 && step.fixed; ++group) {
            out += fmt::format("{}{}", group == 0 ? 'x' : 'y', step.ops[group]);
            for (u32 k = 0; k < 3; ++k) {
                if (TakesSource(step.ops[group], k)) {
                    const Input& input = step.inputs[group][k];
                    out += Letters[input.source];
                    out += input.part == 0 ? "" : std::string(1, "argb"[input.part - 1 + group]);
                }
            }
        }
    }
    return out;
}

std::array<TextureParts, 3> RearrangedTextures(const GLSL::UberFSConfigData& config) {
    std::array<TextureParts, 3> out;
    bool delayed = false;
    StepsOf(config, nullptr, delayed, &out);
    return out;
}

Mini Find(const GLSL::UberFSConfigData& config) {
    Mini out;
    const StepList list = StepsOf(config, nullptr, out.delayed);
    out.count = static_cast<u32>(list.steps.size());
    for (u32 i = 0; i < out.count; ++i) {
        UberStage numbers{};
        const u32 sources = SourcesOf(list.steps[i]);
        out.steps[i] = WriteSum(list.steps[i], sources, numbers)
                           ? Step{.sources = sources}
                           : FixedStep(list.steps[i], sources);
    }
    return out;
}

std::optional<std::array<UberStage, 6>> Numbers(const Mini& mini,
                                                const GLSL::UberFSConfigData& config,
                                                const FSUniformData& fs) {
    bool delayed = false;
    StepList list = StepsOf(config, &fs, delayed);
    if (list.steps.size() > mini.count || delayed != mini.delayed) {
        return std::nullopt;
    }
    std::array<UberStage, 6> out{};
    while (list.steps.size() < mini.count) {
        for (Combine& combine : list.steps.emplace_back()) {
            combine.operands[0] = {.kind = Operand::Kind::Source, .source = Recipes::Previous};
        }
    }
    for (u32 i = 0; i < mini.count; ++i) {
        const Step& step = mini.steps[i];
        const u32 sources = SourcesOf(list.steps[i]);
        if ((sources & ~step.sources) != 0) {
            return std::nullopt;
        }
        if (step.fixed) {
            if (step != FixedStep(list.steps[i], sources)) {
                return std::nullopt;
            }
            WriteFixed(list.steps[i], out[i]);
        } else if (!WriteSum(list.steps[i], step.sources, out[i])) {
            return std::nullopt;
        }
        out[i].how[0] |= (list.saves[i][0] ? SaveColor : 0) | (list.saves[i][1] ? SaveAlpha : 0);
    }
    return out;
}

std::string Finish::Name() const {
    std::string out = shadow       ? "shadow"
                      : everything ? "everything"
                      : simple     ? "layer"
                      : !lit       ? "unlit"
                                   : fmt::format("lit{}", light_tier);
    out += opaque ? "_opaque" : "";
    out += depth_output ? "_depth" : "";
    out += self_blend ? "_blend" : "";
    return out;
}

Finish FindFinish(const GLSL::UberFSConfigData& config, const Profile& profile, bool reads_color,
                  bool has_depth) {
    using GLSL::UberVariant;
    constexpr s32 Gas = static_cast<s32>(TexturingRegs::FogMode::Gas);
    if (config.fb2[0] != 0) {
        return {.everything = true, .shadow = true};
    }
    // Only the W-buffer's depth has to be written.
    GLSL::UberFSConfigData usual = config;
    usual.fb[2] = 0;
    const UberVariant variant = GLSL::GetUberVariant(usual, profile, reads_color);
    Finish out{.lit = config.light[0][0] != 0,
               .depth_output = has_depth && (config.fb[2] != 0 || config.tex[3] == Gas),
               .self_blend = reads_color};
    out.everything = variant == UberVariant::General;
    if (out.everything) {
        out.lit = true; // It has that too.
        return out;
    }
    out.opaque = variant == UberVariant::Opaque || variant == UberVariant::OpaqueUnlit;
    out.simple = IsSimpleLayer(config);
    out.light_tier = out.lit ? LightsTier(config) : 0;
    return out;
}

const std::vector<u32>& LightKinds() {
    static const std::vector<u32> kinds = [] {
        std::vector<u32> out;
        constexpr u32 OfSpecular = LightD0 | LightD1 | LightRed | LightColors | LightGeometry;
        for (u32 kind = 0; kind < 1 << 10; ++kind) {
            const auto has = [kind](u32 parts) { return (kind & parts) != 0; };
            if (kind == LightAsks ||
                (!has(LightAsks) && (has(LightSpecular) || !has(OfSpecular)) &&
                 !(has(LightRed) && has(LightColors)))) {
                out.push_back(kind);
            }
        }
        return out;
    }();
    return kinds;
}

u32 FindLights(const GLSL::UberFSConfigData& config, const UberDraw& draw) {
    enum Table { D0, D1, Spot, Fresnel, Red, Green, Blue };
    const s32 count = config.light[0][0] != 0 ? config.light[0][1] & 0xFF : 0;
    s32 flags = 0;
    for (s32 i = 0; i < count; ++i) {
        flags |= draw.lights[i].info[3];
    }
    u32 kind = (flags & 1) != 0 ? u32{LightDistance} : 0;
    bool usual = true;
    const auto add = [&](Table table, LightPart part, bool used) {
        if (used && config.lut[table][0] != 0) {
            kind |= part;
            usual &= table == Spot ? config.lut[table][2] == 4 : config.lut[table][2] < 4;
        }
    };
    add(Spot, LightSpot, (flags & 2) != 0);
    // The last light's, for the alpha of either color
    add(Fresnel, LightFresnel,
        (flags & 0x200) != 0 && (config.light[1][3] != 0 || config.light[2][0] != 0));
    if ((flags & 0x100) != 0) {
        kind |= LightSpecular | ((flags & 12) != 0 ? u32{LightGeometry} : 0);
        add(D0, LightD0, true);
        add(D1, LightD1, true);
        const bool colors = config.lut[Green][0] != 0 || config.lut[Blue][0] != 0;
        for (const Table table : {Red, Green, Blue}) {
            add(table, colors ? LightColors : LightRed, true);
        }
    }
    const auto& kinds = LightKinds();
    const auto it = std::lower_bound(kinds.begin(), kinds.end(), usual ? kind : LightAsks);
    return static_cast<u32>(it - kinds.begin());
}

std::string LightName(u32 kind) {
    constexpr std::array<std::string_view, 10> PartNames{
        "distance", "spot", "fresnel", "specular", "d0",
        "d1",       "red",  "colors",  "asks",     "geometry"};
    std::string out = "light";
    for (u32 i = 0; i < PartNames.size(); ++i) {
        if ((kind >> i & 1) != 0) {
            out += fmt::format("_{}", PartNames[i]);
        }
    }
    return out;
}

std::string GenerateLights(const Profile& profile, const std::vector<u32>& kinds) {
    std::string out = "#define LIGHT_BLOCKS\n";
    out += GenerateUberFragmentShader(profile, GLSL::UberVariant::Opaque, false, false, false,
                                      false, 0, false, false, {});
    out.resize(out.find("// Shadow rendering writes the shadow map"));
    for (const u32 kind : kinds) {
        out += fmt::format("[[visible]] LightSums {}(LIGHT_ARGUMENTS) {{\n"
                           "    return AllLights<{}u>(normal, tangent, to_view, shadow, draw, "
                           "settings, uniforms,\n                          table_entries);\n}}\n",
                           LightName(kind), kind);
    }
    return out;
}

std::string Generate(const Profile& profile, const Finish& finish, const std::vector<Mini>& minis,
                     bool light_blocks) {
    using GLSL::UberVariant;
    const UberVariant variant = finish.everything                ? UberVariant::General
                                : finish.lit && finish.opaque    ? UberVariant::Opaque
                                : finish.lit                     ? UberVariant::Lean
                                : finish.opaque                  ? UberVariant::OpaqueUnlit
                                                                 : UberVariant::LeanUnlit;
    const std::string whole = GenerateUberFragmentShader(
        profile, variant, finish.self_blend, false, finish.depth_output, finish.shadow,
        finish.light_tier, false, false,
        {.kind = LayerKind::Pollen, .opaque = finish.opaque, .simple = finish.simple});
    // The shader itself comes after everything it uses, so only that is there several times.
    const std::size_t body = whole.find("// Shadow rendering writes the shadow map");
    const std::string shader = whole.substr(body);
    constexpr std::string_view Function = "fs_uber";
    std::string out = light_blocks ? fmt::format("#define LIGHT_BLOCKS\n#define "
                                                 "BINDING_LIGHT_BLOCKS {}\n",
                                                 Binding::LightBlocks)
                                   : "";
    out += whole.substr(0, body);
    for (const Mini& mini : minis) {
        const u32 sources = mini.Sources();
        const auto takes = [sources](Source source) { return (sources >> source & 1) != 0; };
        out += "#undef LAYER_SHAPE\n#undef SHAPE_TEXTURE1\n#undef SHAPE_TEXTURE2\n"
               "#undef SHAPE_TEXTURE3\n#undef SHAPE_LIGHT\n#undef SHAPE_FIRST_BUFFER\n";
        out += takes(Texture1) ? "#define SHAPE_TEXTURE1\n" : "";
        out += takes(Texture2) ? "#define SHAPE_TEXTURE2\n" : "";
        out += takes(ProceduralTexture) ? "#define SHAPE_TEXTURE3\n" : "";
        out += takes(DiffuseLight) || takes(SpecularLight) ? "#define SHAPE_LIGHT\n" : "";
        out += mini.delayed ? "#define SHAPE_FIRST_BUFFER\n" : "";
        out += "#define LAYER_SHAPE" + StepsCode(mini, "uber_draw.stages") + "\n";
        std::size_t from = 0;
        for (std::size_t at; (at = shader.find(Function, from)) != std::string::npos;) {
            out += shader.substr(from, at - from) + mini.Name();
            from = at + Function.size();
        }
        out += shader.substr(from);
    }
    return out;
}

std::string StepsCode(const Mini& mini, std::string_view stages) {
    std::string out;
    if (mini.delayed) {
        out += " vec4 next_buffer = buffer_color; buffer_color = vec4(0.0);";
    }
    for (u32 at = 0; at < mini.count; ++at) {
        const Step& step = mini.steps[at];
        const std::string stage = fmt::format("{}[{}]", stages, at);
        const u32 count = static_cast<u32>(std::popcount(step.sources));
        out += " { ";
        for (u32 source = 0, k = 0; source < NumSources && !step.fixed; ++source) {
            if ((step.sources >> source & 1) != 0) {
                out += fmt::format("const vec4 s{} = {}; ", k++, Names[source]);
            }
        }
        if (step.fixed) {
            // Each input's parts are picked by name, which costs nothing.
            constexpr std::array<std::array<std::string_view, 3>, 3> Inputs{{
                {"a", "x", "start"},
                {"b", "z", "y"},
                {"c", "xy", "w"},
            }};
            for (u32 k = 0; k < 3; ++k) {
                const auto& [name, factor, number] = Inputs[k];
                const Input& color = step.inputs[0][k];
                const Input& alpha = step.inputs[1][k];
                if (color.source == NumSources && alpha.source == NumSources) {
                    out += fmt::format("const vec4 {} = {}.{}; ", name, stage, number);
                    continue;
                }
                const std::string rgb =
                    color.source == NumSources ? "vec3(0.0)"
                    : color.part == 0
                        ? fmt::format("{}.rgb", Names[color.source])
                        : fmt::format("vec3({}.{})", Names[color.source], "argb"[color.part - 1]);
                const std::string a =
                    alpha.source == NumSources
                        ? "0.0"
                        : fmt::format("{}.{}", Names[alpha.source], "argb"[alpha.part]);
                out += fmt::format("const vec4 {0} = fma(vec4({1}, {2}), {3}.{4}, {3}.{5}); ", name,
                                   rgb, a, stage, factor, number);
            }
            out += fmt::format("const vec3 rgb = ColorCombine({}u, a.rgb, b.rgb, c.rgb); ",
                               step.ops[0]);
            // (With this operation the color is the alpha's too.)
            out += step.ops[1] == Recipes::DotColorAlpha
                       ? "const vec4 color = vec4(rgb, rgb.r); "
                       : fmt::format("const vec4 color = vec4(rgb, AlphaCombine({}u, a.a, b.a, "
                                     "c.a)); ",
                                     step.ops[1]);
        } else {
            out += count == 0 ? fmt::format("vec4 color = {}.start; ", stage)
                              : fmt::format("vec4 color = WithX(s0, {}); ", stage);
            if (count > 1) {
                out += fmt::format("color = WithY(color, s0, s1, {}); ", stage);
            }
            if (count > 2) {
                out += fmt::format("color = WithZ(color, s0, s1, s2, {}); ", stage);
            }
        }
        out += fmt::format("previous = Finished(color, {}); ", stage);
        bool read_later = false;
        for (u32 later = at + 1; later < mini.count; ++later) {
            read_later |= (mini.steps[later].sources >> Buffer & 1) != 0;
        }
        if (read_later) {
            const std::string_view to = mini.delayed ? "next_buffer" : "buffer_color";
            out += mini.delayed ? "buffer_color = next_buffer; " : "";
            out += fmt::format("if (({0}.how.x & {1}u) != 0u) {{ {3}.rgb = previous.rgb; }} "
                               "if (({0}.how.x & {2}u) != 0u) {{ {3}.a = previous.a; }} ",
                               stage, SaveColor, SaveAlpha, to);
        }
        out += "}";
    }
    return out;
}

} // namespace Pica::Shader::Generator::MSL::Pollen
