// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include <bit>
#include <string_view>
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
constexpr u32 NotOwnParts = 0x200;

constexpr std::array<std::string_view, NumSources> Names = {
    "vertex_color", "diffuse_light", "specular_light", "texel0",  "texel1",
    "texel2",       "texel3",        "buffer_color",   "previous"};
constexpr std::string_view Letters = "VDS0123BP";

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

/// As three inputs and how they're combined
void WriteAny(const std::array<Combine, 2>& step, u32 sources, UberStage& out) {
    out = {};
    for (u32 group = 0; group < 2; ++group) {
        const Combine& combine = step[group];
        out.how[0] |= combine.op << (group * 4);
        const u32 first = group * 3;
        const u32 count = group == 0 ? 3 : 1;
        for (u32 k = 0; k < 3; ++k) {
            const Operand& operand = combine.operands[k];
            auto& number = k == 0 ? out.start : k == 1 ? out.y : out.w;
            auto& factor = k == 0 ? out.x : k == 1 ? out.z : out.xy;
            if (!TakesSource(combine.op, k)) {
                continue;
            }
            const bool is_number = operand.kind == Operand::Kind::Number;
            for (u32 c = 0; c < count; ++c) {
                number[first + c] = is_number ? operand.numbers[c] : operand.inverted ? 1.0f : 0.0f;
                factor[first + c] = is_number ? 0.0f : operand.inverted ? -1.0f : 1.0f;
            }
            if (!is_number) {
                out.how[k + 1] |= PlaceOf(sources, SourceOf(operand)) << (group * 10);
                out.how[k + 1] |= static_cast<u32>(operand.part) << (4 + group * 3);
                out.how[k + 1] |= operand.part != 0 ? NotOwnParts : 0;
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

/// @param delayed Set if they're the stages as they are
StepList StepsOf(const GLSL::UberFSConfigData& config, const FSUniformData* fs, bool& delayed) {
    auto list = RecipeMaker::Steps(config, fs);
    delayed = !list;
    return list ? *list : AsTheyAre(config, fs);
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
        const u32 needed = i < other.count ? other.steps[i].sources : 1u << Previous;
        if ((needed & ~steps[i].sources) != 0 ||
            (i < other.count && other.steps[i].any && !steps[i].any)) {
            return false;
        }
    }
    return true;
}

std::string Mini::Name() const {
    std::string out = delayed ? "pollen_all" : "pollen";
    for (u32 i = 0; i < count; ++i) {
        out += '_';
        for (u32 source = 0; source < NumSources; ++source) {
            if ((steps[i].sources >> source & 1) != 0) {
                out += Letters[source];
            }
        }
        out += steps[i].any ? "x" : "";
    }
    return out;
}

Mini Find(const GLSL::UberFSConfigData& config) {
    Mini out;
    const StepList list = StepsOf(config, nullptr, out.delayed);
    out.count = static_cast<u32>(list.steps.size());
    for (u32 i = 0; i < out.count; ++i) {
        UberStage numbers{};
        const u32 sources = SourcesOf(list.steps[i]);
        out.steps[i] = {sources,
                        out.delayed || !WriteSum(list.steps[i], sources, numbers)};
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
        if ((SourcesOf(list.steps[i]) & ~step.sources) != 0) {
            return std::nullopt;
        }
        if (step.any) {
            WriteAny(list.steps[i], step.sources, out[i]);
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

std::string Generate(const Profile& profile, const Finish& finish,
                     const std::vector<Mini>& minis) {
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
    std::string out = whole.substr(0, body);
    out += Helpers();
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

std::string_view Helpers() {
    return R"(
// One of a step's three inputs: a number, or a part of one of its sources, which may be another one
// for the alpha than for the color.
vec4 AnyInput(vec4 color, vec4 alpha, uint how, vec4 factor, vec4 number) {
    vec4 v = vec4(color.rgb, alpha.a);
    if ((how & 0x200u) != 0u) {
        v = vec4(TakeParts(color, how).rgb, TakeParts(alpha, how).a);
    }
    return fma(v, factor, number);
}

vec4 AnyCombine(vec4 a, vec4 b, vec4 c, constant UberStage& stage) {
    const uint color_op = extract_bits(stage.how.x, 0, 4);
    const uint alpha_op = extract_bits(stage.how.x, 4, 4);
    const vec3 color = ColorCombine(color_op, a.rgb, b.rgb, c.rgb);
    const float alpha = alpha_op == 7u ? color.r : AlphaCombine(alpha_op, a.a, b.a, c.a);
    return vec4(color, alpha);
}
)";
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
        for (u32 source = 0, k = 0; source < NumSources; ++source) {
            if ((step.sources >> source & 1) != 0) {
                out += fmt::format("const vec4 s{} = {}; ", k++, Names[source]);
            }
        }
        if (step.any && count != 0) {
            const auto pick = [count](std::string_view how, u32 offset) {
                std::string value = "s0";
                for (u32 k = 1; k < count; ++k) {
                    value = fmt::format("extract_bits({}, {}, 4) == {}u ? s{} : ({})", how, offset,
                                        k, k, value);
                }
                return value;
            };
            constexpr std::array<std::array<std::string_view, 4>, 3> Inputs{{
                {"a", "how.y", "x", "start"},
                {"b", "how.z", "z", "y"},
                {"c", "how.w", "xy", "w"},
            }};
            for (const auto& [name, how, factor, number] : Inputs) {
                const std::string settings = fmt::format("{}.{}", stage, how);
                out += fmt::format("const vec4 {0} = AnyInput({1}, {2}, {3}, {4}.{5}, {4}.{6}); ",
                                   name, pick(settings, 0), pick(settings, 10), settings, stage,
                                   factor, number);
            }
            out += fmt::format("const vec4 color = AnyCombine(a, b, c, {}); ", stage);
        } else if (step.any) {
            out += fmt::format("const vec4 color = AnyCombine({0}.start, {0}.y, {0}.w, {0}); ",
                               stage);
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
