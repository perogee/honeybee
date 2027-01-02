// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include <algorithm>
#include <bit>
#include <map>
#include <set>
#include <string_view>
#include <utility>
#include <vector>
#include <fmt/format.h>
#include "common/assert.h"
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

/// A source with the parts of it that a wide step takes. For the color and the alpha one each.
struct Taken {
    u32 source;
    std::array<std::optional<u8>, 2> parts;
};

/// What a step reads, by source, and for each input of the color and the alpha where that is
struct Reads {
    std::vector<Taken> taken;
    std::array<std::array<u32, 3>, 2> places{};
};

Reads ReadsOf(const std::array<Combine, 2>& step) {
    Reads out;
    const auto each = [&step](const auto& use) {
        for (u32 group = 0; group < 2; ++group) {
            for (u32 k = 0; k < 3; ++k) {
                const Operand& operand = step[group].operands[k];
                if (TakesSource(step[group].op, k) && operand.kind != Operand::Kind::Number) {
                    use(group, k, SourceOf(operand), operand.part);
                }
            }
        }
    };
    const auto find = [&out](u32 group, u32 source, u8 part) {
        return std::ranges::find_if(out.taken, [&](const Taken& taken) {
            return taken.source == source && taken.parts[group].value_or(part) == part;
        });
    };
    each([&](u32 group, u32, u32 source, u8 part) {
        const auto it = find(group, source, part);
        Taken& taken = it != out.taken.end() ? *it : out.taken.emplace_back(Taken{source, {}});
        taken.parts[group] = part;
    });
    std::ranges::stable_sort(out.taken, {}, &Taken::source);
    each([&](u32 group, u32 k, u32 source, u8 part) {
        out.places[group][k] = static_cast<u32>(find(group, source, part) - out.taken.begin());
    });
    return out;
}

Step WideStep(const std::array<Combine, 2>& step) {
    Step out{.wide = true};
    for (const Taken& taken : ReadsOf(step).taken) {
        out.sources |= 1u << taken.source;
        ++out.slots[taken.source];
    }
    return out;
}

/// A sum of what a step reads
struct Sum {
    std::array<f32, 6> factors{};
    std::array<f32, 3> number{};

    Sum Plus(const Sum& other, f32 factor, f32 more = 0.0f) const {
        Sum out = *this;
        for (std::size_t i = 0; i < factors.size(); ++i) {
            out.factors[i] += other.factors[i] * factor;
        }
        for (std::size_t i = 0; i < number.size(); ++i) {
            out.number[i] += other.number[i] * factor + more;
        }
        return out;
    }
};

/// The numbers of a wide step: WideColor in WideCode has what they're for.
bool WriteWide(const std::array<Combine, 2>& step, const Step& wide, UberStage& out,
               std::vector<WideSlot>& slots) {
    const Reads reads = ReadsOf(step);
    // Where each one is among the step's own, which can have more
    std::vector<std::size_t> at;
    for (std::size_t i = 0, nth = 0; i < reads.taken.size(); ++i) {
        const u32 source = reads.taken[i].source;
        nth = i > 0 && reads.taken[i - 1].source == source ? nth + 1 : 0;
        if (nth >= wide.slots[source]) {
            return false;
        }
        std::size_t place = slots.size() + nth;
        for (u32 before = 0; before < source; ++before) {
            place += wide.slots[before];
        }
        at.push_back(place);
    }
    std::size_t count = 0;
    for (const u8 times : wide.slots) {
        count += times;
    }
    slots.resize(slots.size() + count);
    for (std::size_t i = 0; i < reads.taken.size(); ++i) {
        const auto& parts = reads.taken[i].parts;
        WideSlot& slot = slots[at[i]];
        const u32 color = parts[0].value_or(0);
        slot.w[2] = color == 0 ? 1.0f : 0.0f;
        if (color != 0) {
            slot.color_part[(color + 2) % 4] = 1.0f; // (Alpha is their first and here the last.)
        }
        slot.alpha_part[(parts[1].value_or(0) + 3) % 4] = 1.0f;
    }
    out = {};
    for (u32 group = 0; group < 2; ++group) {
        const Combine& combine = step[group];
        std::array<Sum, 3> inputs;
        for (u32 k = 0; k < 3; ++k) {
            const Operand& operand = combine.operands[k];
            if (!TakesSource(combine.op, k)) {
                continue;
            }
            if (operand.kind == Operand::Kind::Number) {
                inputs[k].number = operand.numbers;
            } else {
                inputs[k].factors[reads.places[group][k]] = operand.inverted ? -1.0f : 1.0f;
                inputs[k].number.fill(operand.inverted ? 1.0f : 0.0f);
            }
        }
        const auto& [a, b, c] = inputs;
        Sum u, v, w;
        f32 least = -1.0f;
        bool dot = false;
        switch (combine.op) {
        case 0:
            w = a;
            break;
        case 1:
            u = a;
            v = b;
            break;
        case 2:
            w = a.Plus(b, 1.0f);
            break;
        case 3:
            w = a.Plus(b, 1.0f, -0.5f);
            break;
        case 4:
            u = a.Plus(b, -1.0f);
            v = c;
            w = b;
            break;
        case 5:
            w = a.Plus(b, -1.0f);
            break;
        case Recipes::DotColor:
        case Recipes::DotColorAlpha:
            dot = true;
            if (group == 0) { // (The alpha has the color's.)
                u = a.Plus({}, 0.0f, -0.5f);
                v = b.Plus({}, 0.0f, -0.5f);
            }
            break;
        case 8:
            u = a;
            v = b;
            w = c;
            break;
        case 9:
            least = 0.0f;
            u = a.Plus(b, 1.0f);
            v = c;
            break;
        default:
            break;
        }
        for (std::size_t i = 0; i < reads.taken.size(); ++i) {
            slots[at[i]].uv[group] = u.factors[i];
            slots[at[i]].uv[2 + group] = v.factors[i];
            slots[at[i]].w[group] = w.factors[i];
        }
        out.z[group] = least;
        out.z[2 + group] = dot ? 0.0f : 1.0f;
        out.w[group] = dot ? 4.0f : 0.0f;
        for (u32 i = 0; i < (group == 0 ? 3u : 1u); ++i) {
            const u32 k = group * 3 + i;
            out.start[k] = u.number[i];
            out.x[k] = v.number[i];
            out.y[k] = w.number[i];
            // (See StageForm::Write.)
            out.scale[k] = combine.times * (1.0f / 255.0f);
            out.shift[k] = combine.add[i] - out.scale[k] * 1024.0f;
        }
    }
    return true;
}

/// What wide steps need in a shader
constexpr std::string_view WideCode = R"(
struct WideSlot {
    vec4 color_part;
    vec4 alpha_part;
    vec4 uv;
    vec4 w; // z: how much of its own three the colors get
};

// What a wide step has, with one more of its sources
vec4 Taken(vec4 source, constant WideSlot& slot) {
    return vec4(fma(source.rgb, vec3(slot.w.z), vec3(dot(source, slot.color_part))),
                dot(source, slot.alpha_part));
}

void AddSlot(vec4 source, constant WideSlot& slot, thread vec4& u, thread vec4& v,
             thread vec4& w) {
    const vec4 taken = Taken(source, slot);
    u = fma(taken, slot.uv.xxxy, u);
    v = fma(taken, slot.uv.zzzw, v);
    w = fma(taken, slot.w.xxxy, w);
}

// limit(u) * v + w. Dot products add that up, with 0 of the rest.
vec4 WideColor(vec4 u, vec4 v, vec4 w, constant UberStage& stage) {
    const vec4 limited = clamp(u, stage.z.xxxy, vec4(1.0));
    const float product = dot(limited.rgb, v.rgb);
    return fma(limited * stage.z.zzzw, v, fma(vec4(product), stage.w.xxxy, w));
}

)";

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
    auto steps = RecipeMaker::Steps(config, fs);
    delayed = !steps;
    return steps ? *steps : AsTheyAre(config, fs);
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
        bool covers = steps[i].wide || !needed.wide;
        for (u32 source = 0; source < NumSources; ++source) {
            covers &= steps[i].Slots(source) >= needed.Slots(source);
        }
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
        out += step.wide ? "x" : "";
        for (u32 source = 0; source < NumSources; ++source) {
            out.append(step.Slots(source), Letters[source]);
        }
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
        out.steps[i] = WriteSum(list.steps[i], sources, numbers)
                           ? Step{.sources = sources}
                           : WideStep(list.steps[i]);
    }
    return out;
}

std::optional<StepNumbers> Numbers(const Mini& mini, const GLSL::UberFSConfigData& config,
                                   const FSUniformData& fs) {
    bool delayed = false;
    StepList list = StepsOf(config, &fs, delayed);
    if (list.steps.size() > mini.count || delayed != mini.delayed) {
        return std::nullopt;
    }
    StepNumbers out;
    while (list.steps.size() < mini.count) {
        for (Combine& combine : list.steps.emplace_back()) {
            combine.operands[0] = {.kind = Operand::Kind::Source, .source = Recipes::Previous};
        }
    }
    for (u32 i = 0; i < mini.count; ++i) {
        const Step& step = mini.steps[i];
        UberStage& stage = out.stages[i];
        const bool written = step.wide ? WriteWide(list.steps[i], step, stage, out.slots)
                                       : (SourcesOf(list.steps[i]) & ~step.sources) == 0 &&
                                             WriteSum(list.steps[i], step.sources, stage);
        if (!written) {
            return std::nullopt;
        }
        stage.how[0] |= (list.saves[i][0] ? SaveColor : 0) | (list.saves[i][1] ? SaveAlpha : 0);
    }
    return out;
}

namespace {
/// Needed for draws without a color target
GLSL::UberFSConfigData WithoutColor(const GLSL::UberFSConfigData& config) {
    constexpr s32 Always = static_cast<s32>(FramebufferRegs::CompareFunc::Always);
    constexpr s32 Gas = static_cast<s32>(TexturingRegs::FogMode::Gas);
    if (config.fb2[0] != 0 || config.tex[3] == Gas) {
        return config; // What these work out isn't a color.
    }
    GLSL::UberFSConfigData out = config;
    out.tex[3] = static_cast<s32>(TexturingRegs::FogMode::None);
    if (config.fb[0] == Always) {
        out.fb2[3] = 0; // Nothing looks at the alpha either.
        out.light[0][0] = 0;
        return out;
    }
    const auto bits = [](u32 value, u32 offset, u32 count) {
        return value >> offset & ((1u << count) - 1);
    };
    constexpr u32 Dot3Alpha = 7;
    constexpr u32 FromBuffer = 13;
    bool has_light = false;
    const u32 num_stages = static_cast<u32>(config.fb2[3]);
    for (u32 i = 0; i < num_stages; ++i) {
        const auto& stage = config.tev[i];
        if (bits(stage[2], 0, 4) == Dot3Alpha) {
            return out;
        }
        for (u32 operand = 0; operand < 3; ++operand) {
            const u32 source = bits(stage[0], 16 + operand * 4, 4);
            const bool is_alpha = bits(stage[1], 12 + operand * 4, 3) < 2;
            if (source >= FromBuffer && !is_alpha) {
                return out; // It's one of a color's parts that an earlier stage may have made.
            }
            has_light |= source == 1 || source == 2;
        }
    }
    constexpr u32 Colors = 0xFFF;
    constexpr u32 AlphaHalf = 0xFFFF0000;
    for (u32 i = 0; i < num_stages; ++i) {
        auto& stage = out.tev[i];
        stage[0] = (stage[0] & AlphaHalf) | (i == 0 ? 0xEEE : Colors); // A constant, handed on
        stage[1] &= ~Colors;
        stage[2] &= AlphaHalf;
        stage[3] &= AlphaHalf;
    }
    out.tex[2] &= ~0xF; // No color is saved.
    if (!has_light) {
        out.light[0][0] = 0;
    }
    return out;
}
} // Anonymous namespace

GLSL::UberFSConfigData Needed(const GLSL::UberFSConfigData& config, bool has_color) {
    GLSL::UberFSConfigData out = has_color ? config : WithoutColor(config);
    if (out.fb2[0] == 0 && out.light[0][0] != 0) {
        const u32 sources = Find(out).Sources();
        const bool diffuse = (sources >> DiffuseLight & 1) != 0;
        const bool specular = (sources >> SpecularLight & 1) != 0;
        if (!diffuse && !specular) {
            out.light[0][0] = 0;
        } else if (!specular && out.light[1][3] == 0) {
            out.lut[3][0] = 0; // Fresnel is only in the light's alphas.
        }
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

std::string GenerateLights(const Profile& profile, const std::vector<u32>& kinds, bool pieces) {
    std::string out = "#define LIGHT_BLOCKS\n";
    out += GenerateUberFragmentShader(profile, GLSL::UberVariant::Opaque, false, false, false,
                                      false, 0, false, false, {});
    out.resize(out.find("// Shadow rendering writes the shadow map"));
    for (const u32 kind : kinds) {
        out += fmt::format("[[{}]] LightSums {}(LIGHT_ARGUMENTS) {{\n"
                           "    return AllLights<{}u>(normal, tangent, to_view, shadow, draw, "
                           "settings, uniforms,\n                          table_entries);\n}}\n",
                           pieces ? "stitchable" : "visible", LightName(kind), kind);
    }
    return out;
}

namespace {
/// A shader with a finish, still without its color stages
std::string WithoutSteps(const Profile& profile, const Finish& finish) {
    using GLSL::UberVariant;
    const UberVariant variant = finish.everything                ? UberVariant::General
                                : finish.lit && finish.opaque    ? UberVariant::Opaque
                                : finish.lit                     ? UberVariant::Lean
                                : finish.opaque                  ? UberVariant::OpaqueUnlit
                                                                 : UberVariant::LeanUnlit;
    return GenerateUberFragmentShader(
        profile, variant, finish.self_blend, false, finish.depth_output, finish.shadow,
        finish.light_tier, false, false,
        {.kind = LayerKind::Pollen, .opaque = finish.opaque, .simple = finish.simple});
}
} // Anonymous namespace

namespace {
/// The last node is the result. It takes all that the function is given: Metal could leave out what
/// no node takes, and the rest would then come in the wrong places.
void AddResult(Wiring& wiring, u32 color) {
    std::vector<u32> all = {color};
    for (u32 input = 0; input < Wiring::NumInputs; ++input) {
        all.push_back(input);
    }
    wiring.nodes.push_back({"piece_result", std::move(all)});
}
} // Anonymous namespace

Wiring Wire(const Mini& mini) {
    Wiring out;
    const auto add = [&out](std::string piece, std::vector<u32> inputs) {
        out.nodes.push_back({std::move(piece), std::move(inputs)});
        return static_cast<u32>(Wiring::NumInputs + out.nodes.size() - 1);
    };
    // The last step that reads what earlier ones saved
    u32 last_read = 0;
    for (u32 at = 0; at < mini.count; ++at) {
        if ((mini.steps[at].sources >> Buffer & 1) != 0) {
            last_read = at;
        }
    }
    u32 previous = Wiring::Zero;
    u32 buffer = Wiring::Zero; // What this step reads
    u32 next_buffer = Wiring::FirstBuffer;
    for (u32 at = 0, slot = 0; at < mini.count; ++at) {
        const Step& step = mini.steps[at];
        const auto source_of = [&](u32 source) -> u32 {
            return source == Buffer     ? buffer
                   : source == Previous ? previous
                                        : Wiring::FirstSource + source;
        };
        u32 color = 0;
        if (step.wide) {
            std::array<u32, 3> sums{};
            for (u32 i = 0; i < sums.size(); ++i) {
                sums[i] = add(fmt::format("piece_{}_{}", "uvw"[i], at), {Wiring::Stages});
            }
            for (u32 source = 0; source < NumSources; ++source) {
                for (u32 times = 0; times < step.slots[source]; ++times, ++slot) {
                    for (u32 i = 0; i < sums.size(); ++i) {
                        sums[i] = add(fmt::format("piece_add_{}_{}", "uvw"[i], slot),
                                      {source_of(source), sums[i], Wiring::Slots});
                    }
                }
            }
            color = add(fmt::format("piece_wide_{}", at),
                        {sums[0], sums[1], sums[2], Wiring::Stages});
        } else {
            std::vector<u32> inputs;
            for (u32 source = 0; source < NumSources; ++source) {
                if ((step.sources >> source & 1) != 0) {
                    inputs.push_back(source_of(source));
                }
            }
            if (inputs.empty()) {
                color = add(fmt::format("piece_u_{}", at), {Wiring::Stages});
            } else {
                color = add(fmt::format("piece_x_{}", at), {inputs[0], Wiring::Stages});
            }
            if (inputs.size() > 1) {
                color = add(fmt::format("piece_y_{}", at),
                            {color, inputs[0], inputs[1], Wiring::Stages});
            }
            if (inputs.size() > 2) {
                color = add(fmt::format("piece_z_{}", at),
                            {color, inputs[0], inputs[1], inputs[2], Wiring::Stages});
            }
        }
        previous = add(fmt::format("piece_done_{}", at), {color, Wiring::Stages});
        if (at < last_read) {
            const std::string save = fmt::format("piece_save_{}", at);
            if (mini.delayed) {
                buffer = next_buffer;
                next_buffer = add(save, {previous, next_buffer, Wiring::Stages});
            } else {
                buffer = add(save, {previous, buffer, Wiring::Stages});
            }
        }
    }
    AddResult(out, previous);
    return out;
}

std::string GeneratePieces(const Profile& profile) {
    std::string out = WithoutSteps(profile, {.opaque = true});
    out.resize(out.find("// Shadow rendering writes the shadow map"));
    out += WideCode;
    out += "[[stitchable]] vec4 piece_result(vec4 color, vec4, vec4, vec4, vec4, vec4, vec4, vec4, "
           "vec4, vec4,\n                                  constant UberStage*, constant WideSlot*) "
           "{\n    return color;\n}\n";
    const auto add = [&out](std::string_view name, u32 at, std::string_view arguments,
                            const std::string& result) {
        out += fmt::format("[[stitchable]] vec4 piece_{}_{}({}) {{\n    return {};\n}}\n", name, at,
                           arguments, result);
    };
    for (u32 at = 0; at < 6; ++at) {
        const std::string stage = fmt::format("stages[{}]", at);
        add("u", at, "constant UberStage* stages", stage + ".start");
        add("v", at, "constant UberStage* stages", stage + ".x");
        add("w", at, "constant UberStage* stages", stage + ".y");
        add("x", at, "vec4 x, constant UberStage* stages", fmt::format("WithX(x, {})", stage));
        add("y", at, "vec4 color, vec4 x, vec4 y, constant UberStage* stages",
            fmt::format("WithY(color, x, y, {})", stage));
        add("z", at, "vec4 color, vec4 x, vec4 y, vec4 z, constant UberStage* stages",
            fmt::format("WithZ(color, x, y, z, {})", stage));
        add("wide", at, "vec4 u, vec4 v, vec4 w, constant UberStage* stages",
            fmt::format("WideColor(u, v, w, {})", stage));
        add("done", at, "vec4 color, constant UberStage* stages",
            fmt::format("Finished(color, {})", stage));
        add("save", at, "vec4 color, vec4 saved, constant UberStage* stages",
            fmt::format("vec4(({0}.how.x & {1}u) != 0u ? color.rgb : saved.rgb, "
                        "({0}.how.x & {2}u) != 0u ? color.a : saved.a)",
                        stage, SaveColor, SaveAlpha));
    }
    // A step reads up to six: three for its color, three for its alpha.
    for (u32 at = 0; at < 6 * 6; ++at) {
        constexpr std::string_view Arguments = "vec4 source, vec4 sum, constant WideSlot* slots";
        const std::string taken = fmt::format("fma(Taken(source, slots[{0}]), slots[{0}]", at);
        add("add_u", at, Arguments, taken + ".uv.xxxy, sum)");
        add("add_v", at, Arguments, taken + ".uv.zzzw, sum)");
        add("add_w", at, Arguments, taken + ".w.xxxy, sum)");
    }
    return out;
}

namespace {
/// A mini shader by its name without the "pollen_" (Mini::Name)
Mini FromName(std::string_view name) {
    Mini out{.count = 1};
    constexpr std::string_view Delayed = "all_";
    if (name.starts_with(Delayed)) {
        out.delayed = true;
        name.remove_prefix(Delayed.size());
    }
    for (const char letter : name) {
        Step& step = out.steps[out.count - 1];
        if (letter == '_') {
            ++out.count;
        } else if (letter == 'x') {
            step.wide = true;
        } else {
            const u32 source = static_cast<u32>(Letters.find(letter));
            step.sources |= 1u << source;
            step.slots[source] += step.wide ? 1 : 0;
        }
    }
    return out;
}

std::vector<Mini> FromNames(std::string_view names) {
    std::vector<Mini> out;
    while (!names.empty()) {
        const std::size_t end = std::min(names.find(' '), names.size());
        out.push_back(FromName(names.substr(0, end)));
        names.remove_prefix(std::min(end + 1, names.size()));
    }
    return out;
}

/// Steps that go well with each other: a layer, and something done with it
const std::vector<Mini>& LayerMinis() {
    static const std::vector<Mini> minis = [] {
        std::vector<Mini> out;
        for (const Mini& first : FromNames("0 1 2 V V0 V1 V2 01 V01 x0 xV0")) {
            out.push_back(first);
            for (const Mini& then : FromNames("P 0P 1P 2P VP BP xP xVP")) {
                Mini both = first;
                both.count = 2;
                both.steps[1] = then.steps[0];
                out.push_back(both);
            }
        }
        return out;
    }();
    return minis;
}

/// What more elaborate color stages mostly come to. Each has just what it needs.
const std::vector<Mini>& UnlitMinis() {
    static const std::vector<Mini> minis = [] {
        std::vector<Mini> out = FromNames(
            "0 V 01 V0 x0 xV0 0_P V0_P 0_VP V0_VP V0_0P V01_VP V0_xPP x00_xVP xV01_1P "
            "01_2P 01_2P_P 01_P_VP_P 0_0P_VP 0_1P_2P 0_1P_P_VP 0_P_0P_P_BP 0_P_VP 0_P_xP_P "
            "0_VP_P 0_x00P_VP_P 0_x0P_xVBP_VP 0_xP_BP_BP_BP 0_xP_xVP 2_1P_0P 2_1P_0P_P "
            "V0_0P_P V0_P_BP V0_P_P V0_P_P_P_P_P V0_xVP_P_xP_BP_P x00_xP_xPP_x0PP_xVP_P "
            "x01_01P_VP_VP x01_x01_BP_P_xV0PP_xVBPP x0_x0P_x0P x0_x0P_x0_BP_xBP_0P xV0_P_BP "
            "xV0_xV0P_xVP "
            "V_0P_P V_0P_1P V0_VP_VP 0_0P_VP_P 01_1P_VBP_VP 01_P_BP_VP_P xV001_2P_VP_BP_P "
            "xV0_xVP_0P_xBBP 1_x22P x012_VP x01_P_2P 0_1P_xBP_P V0_P_V0_P_BP V_xVP_P x0_VP_P "
            "xV01 all_xV00_V0P_V0B_BP_P_BP");
        out.insert(out.begin(), Mini{.count = 1}); // Only numbers
        return out;
    }();
    return minis;
}

/// The same with lights
const std::vector<Mini>& LitMinis() {
    static const std::vector<Mini> minis = FromNames(
        "VD0 VD0_0P VD0_12P VD0_D1P V0_0P_DP V0_xDP_P 0_xDP_P xV01_DP xVD01_2P xVD01_1P_2BP_0P "
        "V2_xV01PP_VP_DP_x0P xV00_x11P_VP_BP_DP xV2_12P_xVBP_BP_DP_x0P xV_01P_xVBP_BP_DP_x1P "
        "xV_xV1P_1P_DP_x0P xV_xV1P_x12P_1P_DP_x0P "
        "VD0_SP VD0_S0P VD0_x01P_SP VD1_SP_x0P V01_xV2P_SP_P V1_xSP_DP_BP V1_xSP_DP_BP_P "
        "V1_xSP_DP_BP_xDP V1_xSP_DP_BP_xDP_P V1_xSP_DP_xDP_BP V1_2P_xSP_DP_BP "
        "V1_2P_xSP_DP_xDP_BP V1_xVSP_xDBP_SP_xBP 1_x22P_xSP_xDP_xVBP 1_xVDP_0P_P_xSP_xBP "
        "1_xVP_xDBP_SP_xBP 1_xVSP_xDBP_SP_xBP D1_xS2P_xSP_BP VS_x02P_1P_x12P_P xS_DP_VP "
        "xS_DP_xDP_VP xS_xDP_VP_1P_xS2P xV01_DP_SP xV1_SP_x0P xVDS0_V0P_P xVS1_2P_xDBP_xSP_BP "
        "xVS1_2P_xDBP_xSP_xDP_BP xVS1_xDPP_xSP_BP xVS1_xDPP_xSP_xDP_BP xVS2_x02P_1P_P "
        "V0_DP VD0_VP V_0P_DP V_0P_D1P V01_VP_DP V0_01P_1P_DP 01_VP_BP_DP 012_VP_BP_DP "
        "V01_2P_BP_VP_BP_DP V02_0P_1P_2BP_DP V0_xV02P_1P_2BP_DP V2_x1PP_VP_DP_x0P "
        "x001_V1P_VP_BP_DP x002_V1P_2P_VP_BP_DP x002_xV11P_2P_VP_BP_DP x011_xVP_0P_xVDP "
        "xV00_1P_2P_VP_BP_DP xV01_01P_xVDP xV1_01P_xVBP_BP_DP_x1P "
        "V0_SP VD0_SP_P V0_1P_P_SP V0_DP_0P_SP V0_DP_0P_1P_2P_SP V1_xDSP_2P_xSP_BP "
        "012_VDP_xSBP_P 012_VDP_BP_SP_P xV01_DP_SP_P xS_xDP_VP_1P_2P xDS0_V0P_P_xVBP_P "
        "1_xVP_xDBP_SP_xBP");
    return minis;
}

/// The same with rarer kinds of lights
const std::vector<Mini>& RareLitMinis() {
    static const std::vector<Mini> minis = FromNames(
        "1_xVP_xDBP_SP_xBP 1_xVDP_01_P_xSBP_xBP 12_xVP_xDBP_x1P_VSP_xBPP VD0_VP_x1P_x12P_SP "
        "xV011_xDS1P_VP_1P_SP xVD01_x12P_0P_VP_SP all_1_xVP_xDBP_xP_VSP_xBPP "
        "all_12_xVP_xDBP_xP_VSP_xBPP");
    return minis;
}

/// More that fit just what they're for, by the finishes that draws need them with
struct FinishMinis {
    std::string_view finish; ///< Finish::Name
    std::string_view minis;
    std::string_view testing; ///< For draws without a color target
};
constexpr std::array MoreMinis{
    FinishMinis{"layer_opaque",
        "01_x2P_P_x2P_P 0_0P_P 0_xVVP V01_P_BP V01_P_BP_P_xVP V0_x0P V1_P_xP V_1P_1P_P V_1P_P "
        "all_0_xP_xBP_xBP_xBP_xPP all_x0_0P_0BP_BP_0BP_BP x011_x01P_BP x012_P "
        "x01_x02_xBP_x0PP_P_xPP x0_0P_P_P xV xV00_VP_BP_1P_2P_P xV01_P_BP 0_xPP",
        ""},
    FinishMinis{"layer",
        "",
        "01_VP 02_VP 0_P 1_V0P_VBP V0_1P V0_V2P V_P x012_P"},
    FinishMinis{"unlit_opaque",
        "01_x2P_P_x2P_P V01_P V0_V0P_xVBP V0_VP_xVBP V0_x0P V0_xP V_P x02_x12P_VP_P x0_P x0_V0P "
        "x0_xV0P_x0P_xVP x0_xVP xV xV01_P_P xV0_0P xV0_0P_VP xV0_P xV0_P_P xV0_V0_BP_P_P "
        "xV0_x1P_P_xVP_BP_x2P",
        ""},
    FinishMinis{"unlit",
        "01_VP 1_V0_xV0BP_xVBP x0_P",
        "x1_P x2_P x0_P"},
    FinishMinis{"unlit_opaque_depth",
        "01_x2P_P_x2P_P V0_VP_xVBP V0_x0P x02_x12P_VP_P x0_V0P x0_xV0P_x0P_xVP xV0_0P_VP "
        "xV0_P_P xV0_V0_BP_P_P xV0_x1P_P_xVP_BP_x2P",
        ""},
    FinishMinis{"unlit_depth",
        "",
        "x1_P x2_P"},
    FinishMinis{"lit1_opaque",
        "0_DP D1_02P_1P_VP_P D1_VP_02P_P V01_VDP_0P_xVBP V0_D1P V1_12P_DP_x0P V1_DP_x0P "
        "VD0_0P_1P_P VD0_P VD0_x1P_0P VD1_02P_1P_P VD_x1P_2P_x02P VD_x1P_2P_x0P_x2BP "
        "xV012_DP_VP xV02_VDP_x1P_BP xV1_xVDP_BP_xBP_BP_x0P xV2_xV2P_1BP_xDBP_BP_x0P "
        "xV2_xV2P_1BP_xDP_BP_x0P xVD01_02P_VP_P xVD01_0P_P xVD01_P xVD02_1P_P xVD0_P xVD2_01P_P",
        ""},
    FinishMinis{"lit1",
        "D0_P V1_DP_x0P VD1_02P_1P_P xD01_P xD12_VP_x02P_P",
        "1_DP_P 1_VP_P_DP 1_VP_P_DP_1P 1_VP_P_DP_P V1_P_DP"},
    FinishMinis{"lit2_opaque",
        "0_DP 1_VP_DP_DSP_01P V01_S0P_2BP_P V0_SP_x1P_0P V1_DP_x0P V1_VP_DP_DSP_01P "
        "VD0_01P_xS0P VD0_01P_xS0P_DP VD0_SP_x2P_x1P_0P VD0_VP_SP VD0_x01P_S0P VD0_xS0P "
        "VD1_02P_P VD_SP_x2P_x1P_0P xD12_VP_0P_x2P_SBP xV012_DP_VP_SP xV01_DP_x12P_SP "
        "xV02_VP_SP_x1P_BP xV1_xVDP_BP_xBP_BP_x0P xV2_12P_xVBP_BP_DP_x0P "
        "xV2_xV2P_1BP_xDBP_BP_x0P xV2_xV2P_1BP_xDP_BP_x0P xVD01_S0P xVDS02_VP_02P_1P_BP_P "
        "xV_xV1P_1P_DP_x0P xV_xV1P_x12P_1P_DP_x0P",
        ""},
    FinishMinis{"lit2",
        "01_VP_P_DP_P 1_VP_DP_DSP_01P 1_VP_DP_DSP_0P V1_DP_x0P V1_P_DP_SP_0P V1_VP_DP_DSP_01P "
        "V1_VP_DP_DSP_0P x012_VDP_SP_BP_xP_P x12_V1P_P_DP_SBP_0P xV12_1P_DP_DP_SBP_0P "
        "xV_xV1P_1P_DP_x0P xV_xV1P_x12P_1P_DP_x0P",
        ""},
    FinishMinis{"lit3_opaque",
        "12_xVSP_xD1P_1P_SP_xBP 12_xVSP_xD1P_SP_xBP 12_xVSP_xD1P_xBP_SP_xBP "
        "1_xVDP_0P_xS1P_P_xBP 1_xVDP_0P_xS2P_P_xBP 1_xVP_xDBP_2P_SP_xBP "
        "1_xVSP_xD1BP_2P_xSBP_xBP 1_xVSP_xD1BP_xBP_SP_xBP 1_xVSP_xDBP_1P_SP_xBP "
        "1_xVSP_xDBP_1P_xS2P_xBP 1_xVSP_xDBP_2P_SP_xBP 1_xVSP_xDBP_x2BP_SP_xBP "
        "1_xVSP_xDBP_xBP_SP_xBP S S_P all_xDS012_xVD0P_xD1BP_xBPP_xPP_x1P "
        "xDS012_xV01P_xD1P_x1BP_x1P_xPP xDS0_V0P_P_xVBP_x0PP_P",
        ""},
    FinishMinis{"lit3",
        "1_xVSP_xDBP_2P_SP_xBP S12_D1P_DBP_P_xSP_BP S12_D1P_DBP_xSP_BP V1_xVP_xDBP_2P_xS2P_xBP "
        "V1_xVP_xDBP_SP_xBP",
        ""},
    FinishMinis{"lit0_opaque",
        "12_xVSP_xD1BP_xBP_SP_xBP 1_2P_xD1BP_xBP_SP_xBP 1_2P_xD1BP_xSP_xSBP_xBP "
        "1_xVDP_01_xS1P_xBP_xBP 1_xVP_xDBP_xBP_SP_xBP VD0_VP_SP VD1_1P_S2P VD1_S2P VS0_x0P_P "
        "xV001_DP_VP_SP xV011_DP_VP_SP xV0_SP xVS02_VP_0P",
        ""},
    FinishMinis{"lit0",
        "12_xVSP_xVD1BP_xBP_SP_xBP VD1_1P_S2P VD1_S2P xDS12_S2P xVD01_x2P_D1P",
        "xS2_P"},
    FinishMinis{"lit1_opaque_depth",
        "D1_02P_1P_VP_P VD0_0P_1P_P xV012_DP_VP xVD01_0P_P xVD2_01P_P",
        ""},
    FinishMinis{"lit1_depth",
        "xD01_P xD12_VP_x02P_P",
        ""},
    FinishMinis{"lit2_opaque_depth",
        "V01_S0P_2BP_P VD0_VP_SP xV012_DP_VP_SP",
        ""},
    FinishMinis{"lit3_opaque_depth",
        "all_xDS012_xVD0P_xD1BP_xBPP_xPP_x1P xDS012_xV01P_xD1P_x1BP_x1P_xPP "
        "xDS0_V0P_P_xVBP_x0PP_P",
        ""},
    FinishMinis{"lit3_depth",
        "V0_xDP_P",
        ""},
    FinishMinis{"lit0_opaque_depth",
        "VD0_VP_SP xV001_DP_VP_SP xV011_DP_VP_SP xVS02_VP_0P",
        ""},
};

std::vector<Mini> MoreMinisOf(const Finish& finish, bool testing) {
    const std::string name = finish.Name();
    const auto it = std::ranges::find(MoreMinis, std::string_view{name}, &FinishMinis::finish);
    return it == MoreMinis.end() ? std::vector<Mini>{}
                                 : FromNames(testing ? it->testing : it->minis);
}

/// Every step is wide and reads the same.
Mini EvenMini(u32 count, bool delayed, const std::array<u8, NumSources>& slots) {
    Mini out{.count = count, .delayed = delayed};
    for (u32 i = 0; i < count; ++i) {
        Step& step = out.steps[i];
        step.wide = true;
        step.slots = slots;
        if (i == 0 && slots[Previous] < 3) {
            step.slots[Previous] = 0; // There's no step before it.
        }
        for (u32 source = 0; source < NumSources; ++source) {
            step.sources |= step.slots[source] != 0 ? 1u << source : 0;
        }
    }
    return out;
}

/// For steps that no other mini shader fits: these can do more than a draw needs.
std::vector<Mini> EvenMinis(const Finish& finish) {
    std::vector<Mini> out;
    using Set = std::vector<Source>;
    const std::vector<Set> sets =
        finish.everything
            ? std::vector<Set>{}
        : finish.lit ? std::vector<Set>{{Texture0},
                                        {Texture0, Buffer},
                                        {Texture1, Buffer},
                                        {Texture0, Texture1},
                                        {Texture0, Texture1, Buffer},
                                        {Texture0, Texture1, Texture2, Buffer}}
                     : std::vector<Set>{{Texture0, VertexColor},
                                        {Texture0, VertexColor, Buffer},
                                        {Texture0, Texture1, VertexColor},
                                        {Texture0, Texture1, Texture2},
                                        {Texture0, Texture1, Texture2, VertexColor, Buffer}};
    for (const Set& set : sets) {
        std::array<u8, NumSources> slots{};
        slots[Previous] = 2;
        for (const Source source : set) {
            slots[source] = finish.lit ? 1 : 2;
        }
        if (finish.lit) {
            slots[VertexColor] = 2;
            slots[DiffuseLight] = slots[SpecularLight] = 1;
        }
        out.push_back(EvenMini(3, false, slots));
        out.push_back(EvenMini(6, false, slots));
    }
    std::array<u8, NumSources> all{};
    all.fill(3); // Also what's turned off or not there: steps can read it anyway.
    for (const bool delayed : {false, true}) {
        out.push_back(EvenMini(6, delayed, all));
    }
    return out;
}

/// The mini shaders that come with a finish and fit just what they're for
std::vector<Mini> FittingMinis(const Finish& finish) {
    std::vector<Mini> out;
    const auto add = [&out](const std::vector<Mini>& minis, const auto& wanted) {
        for (const Mini& mini : minis) {
            if (wanted(mini) && std::ranges::find(out, mini) == out.end()) {
                out.push_back(mini);
            }
        }
    };
    const auto all = [](const Mini&) { return true; };
    add(MoreMinisOf(finish, false), all);
    if (finish.self_blend && (finish.lit || finish.depth_output)) {
        return out; // Rare, and else only until a draw's pipeline is finished
    }
    if (finish.shadow) {
        // What a shadow map gets is one number, and what's cut out of it.
        add(UnlitMinis(), [](const Mini& mini) {
            constexpr u32 Few = 1u << Texture0 | 1u << VertexColor | 1u << Previous;
            return mini.count <= 2 && (mini.Sources() & ~Few) == 0;
        });
    } else if (finish.lit && !finish.everything && finish.light_tier == 0) {
        add(RareLitMinis(), all);
    } else if (finish.lit && finish.light_tier != 0) {
        if (finish.depth_output && !finish.opaque && finish.light_tier != 2) {
            return out; // Hardly ever drawn
        }
        add(LitMinis(), [&finish](const Mini& mini) {
            // The first tier has no highlights, the others are mostly for what has.
            const bool highlights = (mini.Sources() >> SpecularLight & 1) != 0;
            return highlights == (finish.light_tier != 1) ||
                   (finish.light_tier == 3 && mini.count <= 3);
        });
    } else if (!finish.lit) {
        add(UnlitMinis(), all);
        if (finish.simple || finish.self_blend || finish.depth_output) {
            add(LayerMinis(), all);
        }
    }
    return out;
}

/// How much a mini shader has to do for a pixel, roughly: a texture is 4, a read 1 and a step 2.
u32 WorkOf(const Mini& mini) {
    u32 work = mini.count * 2;
    for (u32 i = 0; i < mini.count; ++i) {
        for (u32 source = 0; source < NumSources; ++source) {
            work += mini.steps[i].Slots(source);
        }
    }
    constexpr u32 Textures =
        1u << Texture0 | 1u << Texture1 | 1u << Texture2 | 1u << ProceduralTexture;
    return work + static_cast<u32>(std::popcount(mini.Sources() & Textures)) * 4;
}

/// The same for what comes before and after its steps
u32 WorkOf(const Finish& finish) {
    constexpr std::array<u32, 4> Lights{24, 8, 12, 16}; // By LightsTier
    return (finish.opaque ? 0 : 1) + (finish.simple || finish.lit ? 0 : 1) +
           (finish.lit ? Lights[finish.light_tier] : 0) + (finish.everything ? 10 : 0) +
           (finish.self_blend ? 6 : 0);
}
} // Anonymous namespace

bool Fits(u32 ready, const Mini& mini, const Finish& finish) {
    const ReadyMini& has = ReadyMinis()[ready];
    if (finish.everything) {
        return has.mini == mini;
    }
    return WorkOf(has.mini) + WorkOf(ReadyFinishes()[has.finish]) <= WorkOf(mini) + WorkOf(finish);
}

namespace {
/// How often a mini shader's wide steps read something
u32 WideReads(const Mini& mini) {
    u32 reads = 0;
    for (const Step& step : mini.steps) {
        for (u32 source = 0; source < NumSources && step.wide; ++source) {
            reads += step.slots[source];
        }
    }
    return reads;
}
} // Anonymous namespace

double PixelShare(const Mini& mini, const Finish& finish, const Costs& costs) {
    Finish unlit = finish;
    unlit.lit = false;
    // (What it does besides its lights is work like that of the steps.)
    const u32 work = WorkOf(mini) + WorkOf(unlit) - (finish.lit && !finish.simple ? 1 : 0);
    return costs.base + work * costs.work + WideReads(mini) * costs.wide_read +
           (finish.lit ? costs.lights[finish.light_tier] : 0.0);
}

const std::vector<Finish>& ReadyFinishes() {
    static const std::vector<Finish> finishes = [] {
        std::vector<Finish> out;
        for (const bool opaque : {true, false}) {
            out.push_back({.simple = true, .opaque = opaque});
        }
        for (const bool depth : {false, true}) {
            for (const bool opaque : {true, false}) {
                out.push_back({.opaque = opaque, .depth_output = depth});
                for (const u32 tier : {1, 2, 3, 0}) {
                    out.push_back({.opaque = opaque,
                                   .lit = true,
                                   .light_tier = tier,
                                   .depth_output = depth});
                }
            }
        }
        out.push_back({.lit = true, .everything = true});
        out.push_back({.lit = true, .everything = true, .depth_output = true});
        out.push_back({.lit = true, .everything = true, .shadow = true});
        for (const bool depth : {false, true}) {
            out.push_back({.depth_output = depth, .self_blend = true});
            out.push_back({.lit = true, .depth_output = depth, .self_blend = true});
            out.push_back(
                {.lit = true, .everything = true, .depth_output = depth, .self_blend = true});
        }
        return out;
    }();
    return finishes;
}

namespace {
/// For draws without a color target: what's left of others' steps for their tests
const std::vector<Mini>& TestingMinis() {
    static const std::vector<Mini> minis = FromNames(
        "V 0 1 V0 V0_P V0_VP 1_P V1_P 0_VP_P V0_P_P xV2_P 01_P_VP_P 0_x0P_xVBP_VP");
    return minis;
}
} // Anonymous namespace

const std::vector<ReadyMini>& ReadyMinis() {
    static const std::vector<ReadyMini> minis = [] {
        std::vector<ReadyMini> out;
        const auto& finishes = ReadyFinishes();
        for (u32 i = 0; i < finishes.size(); ++i) {
            const Finish& finish = finishes[i];
            // Draws without a color target only have their tests and depth (Needed).
            const bool only_depth =
                !finish.opaque && !finish.self_blend && (!finish.lit || finish.light_tier == 0);
            for (const Mini& mini : FittingMinis(finish)) {
                const bool fits_depth =
                    mini == Mini{.count = 1} ||
                    (only_depth && !finish.simple &&
                     (mini.count <= 2 || std::ranges::none_of(mini.steps, &Step::wide)));
                out.push_back({.mini = mini,
                               .finish = i,
                               .color = !finish.shadow,
                               .no_color = finish.shadow || (fits_depth && !finish.lit &&
                                                             !finish.self_blend)});
            }
            std::vector<Mini> testing = MoreMinisOf(finish, true);
            if (only_depth && !finish.lit) {
                testing.insert(testing.end(), TestingMinis().begin(), TestingMinis().end());
            }
            if (!testing.empty()) {
                const std::size_t end = out.size();
                for (const Mini& mini : testing) {
                    const auto same = std::find_if(
                        out.begin(), out.begin() + end, [&](const ReadyMini& ready) {
                            return ready.finish == i && ready.mini == mini;
                        });
                    if (same != out.begin() + end) {
                        same->no_color = true;
                    } else {
                        out.push_back(
                            {.mini = mini, .finish = i, .color = false, .no_color = true});
                    }
                }
            }
            for (const Mini& mini : EvenMinis(finish)) {
                out.push_back({.mini = mini,
                               .finish = i,
                               .color = !finish.shadow,
                               .no_color = finish.shadow || (only_depth && !finish.simple) ||
                                           (finish.everything && !finish.self_blend)});
            }
        }
        return out;
    }();
    return minis;
}

namespace {
std::vector<Mini> MinisOf(u32 finish) {
    std::vector<Mini> out;
    for (const ReadyMini& ready : ReadyMinis()) {
        if (ready.finish == finish) {
            out.push_back(ready.mini);
        }
    }
    return out;
}

/// Whether a finish does all that another one does
bool CanFinish(const Finish& finish, const Finish& other) {
    if (finish.shadow != other.shadow || finish.everything != other.everything ||
        finish.depth_output != other.depth_output || finish.self_blend != other.self_blend ||
        (finish.opaque && !other.opaque) || (finish.simple && !other.simple)) {
        return false;
    }
    // The second tier can do all of the first.
    return finish.everything ||
           (finish.lit == other.lit &&
            (finish.light_tier == 0 || finish.light_tier == other.light_tier ||
             (finish.light_tier == 2 && other.light_tier == 1)));
}
} // Anonymous namespace

std::string GenerateReady(const Profile& profile, u32 finish) {
    return Generate(profile, ReadyFinishes()[finish], MinisOf(finish));
}

std::string ReadyKey(const Profile& profile, u32 finish) {
    const std::vector<Mini> minis = MinisOf(finish);
    std::string out = Generate(profile, ReadyFinishes()[finish], {minis.back()});
    for (const Mini& mini : minis) {
        out += mini.Name() + StepsCode(mini, "") + "\n";
    }
    return out;
}

std::optional<u32> FindReady(const Mini& mini, const Finish& finish, bool has_color) {
    const auto& minis = ReadyMinis();
    std::optional<u32> best;
    u32 least = ~0u;
    for (u32 i = 0; i < minis.size(); ++i) {
        const ReadyMini& ready = minis[i];
        const Finish& has = ReadyFinishes()[ready.finish];
        if (!(has_color ? ready.color : ready.no_color) || !CanFinish(has, finish) ||
            !ready.mini.Covers(mini)) {
            continue;
        }
        if (const u32 work = WorkOf(ready.mini) + WorkOf(has); work < least) {
            least = work;
            best = i;
        }
    }
    return best;
}

const std::vector<Mini>& Blocks() {
    static const std::vector<Mini> blocks = [] {
        std::vector<Mini> out;
        // Every step is one of these: up to three sources, or a wide one with up to six reads.
        for (u32 sources = 0; sources < 1u << NumSources; ++sources) {
            if (std::popcount(sources) <= 3) {
                out.push_back({.count = 1, .steps = {Step{.sources = sources}}});
            }
        }
        Step step{.wide = true};
        const auto add = [&](const auto& self, u32 source, u32 left) -> void {
            if (source == NumSources) {
                out.push_back({.count = 1, .steps = {step}});
                return;
            }
            const u32 before = step.sources;
            for (u32 times = 0; times <= std::min(left, 3u); ++times) {
                step.slots[source] = static_cast<u8>(times);
                step.sources = before | (times != 0 ? 1u << source : 0);
                self(self, source + 1, left - times);
            }
            step.slots[source] = 0;
            step.sources = before;
        };
        add(add, 0, 6);

        std::set<Mini> known;
        const auto add_run = [&](const Mini& run) {
            if (run.count > 1 && known.insert(run).second) {
                out.push_back(run);
            }
        };
        std::set<Step> steps;
        for (const auto* minis : {&UnlitMinis(), &LitMinis(), &RareLitMinis()}) {
            for (const Mini& mini : *minis) {
                for (u32 first = 0; first < mini.count; ++first) {
                    steps.insert(mini.steps[first]);
                    Mini run{.delayed = false};
                    for (u32 at = first; at < mini.count && run.count < MostBlockSteps; ++at) {
                        run.steps[run.count++] = mini.steps[at];
                        if (!mini.delayed) {
                            add_run(run);
                        }
                    }
                }
            }
        }
        // Any two of them, too
        for (const Step& first : steps) {
            for (const Step& second : steps) {
                if ((second.sources >> Previous & 1) != 0) {
                    add_run({.count = 2, .steps = {first, second}});
                }
            }
        }
        return out;
    }();
    return blocks;
}

std::string BlockName(const Mini& block) {
    return "block" + block.Name().substr(std::string_view{"pollen"}.size());
}

BlockCalls Split(const Mini& mini) {
    static const std::map<Mini, u32> places = [] {
        std::map<Mini, u32> out;
        const auto& blocks = Blocks();
        for (u32 i = 0; i < blocks.size(); ++i) {
            out.emplace(blocks[i], i);
        }
        return out;
    }();
    BlockCalls out;
    if (mini.delayed) {
        return out; // No blocks for those: what the buffer has is different.
    }
    for (u32 stage = 0, slot = 0; stage < mini.count;) {
        for (u32 count = std::min(mini.count - stage, MostBlockSteps);; --count) {
            Mini block{.count = count};
            std::copy_n(mini.steps.begin() + stage, count, block.steps.begin());
            const auto it = places.find(block);
            if (it == places.end()) {
                if (count == 1) {
                    return {}; // (A step that can do more than any draw needs)
                }
                continue;
            }
            out.calls[out.count++] = {.block = it->second, .stage = stage, .slot = slot};
            stage += count;
            for (u32 i = 0; i < count; ++i) {
                for (u32 source = 0; source < NumSources && block.steps[i].wide; ++source) {
                    slot += block.steps[i].slots[source];
                }
            }
            break;
        }
    }
    return out;
}

namespace {
/// What blocks and their callers have in common
std::string BlockCode() {
    return std::string{WideCode} + R"(
struct BlockState {
    vec4 previous;
    vec4 buffer_color;
};
#define BLOCK_ARGUMENTS \
    vec4 previous, vec4 buffer_color, vec4 vertex_color, vec4 diffuse_light, vec4 specular_light, \
    vec4 texel0, vec4 texel1, vec4 texel2, vec4 texel3, constant UberStage* stages, \
    constant WideSlot* wide_slots
)";
}

constexpr u32 MostWideSlots = 6 * 6; ///< A step has up to six.
} // Anonymous namespace

std::vector<Mini> BlocksOfPart(u32 part) {
    std::vector<Mini> out;
    const auto& blocks = Blocks();
    for (std::size_t i = part; i < blocks.size(); i += NumBlockParts) {
        out.push_back(blocks[i]);
    }
    return out;
}

std::string GenerateBlocks(const Profile& profile, const std::vector<Mini>& blocks) {
    std::string out = WithoutSteps(profile, {.opaque = true});
    out.resize(out.find("// Shadow rendering writes the shadow map"));
    out += BlockCode();
    // What goes between them where they're joined
    out += "[[stitchable]] vec4 block_color(BlockState state) {\n    return state.previous;\n}\n"
           "[[stitchable]] vec4 block_buffer(BlockState state) {\n    return state.buffer_color;\n"
           "}\n";
    for (u32 at = 1; at < 6; ++at) {
        out += fmt::format("[[stitchable]] constant UberStage* block_stages_{0}("
                           "constant UberStage* stages) {{\n    return stages + {0};\n}}\n",
                           at);
    }
    for (u32 at = 1; at < MostWideSlots; ++at) {
        out += fmt::format("[[stitchable]] constant WideSlot* block_slots_{0}("
                           "constant WideSlot* slots) {{\n    return slots + {0};\n}}\n",
                           at);
    }
    // (Such functions can be called through a table, too.)
    for (const Mini& block : blocks) {
        out += fmt::format("[[stitchable]] BlockState {}(BLOCK_ARGUMENTS) {{\n"
                           "   {}\n    return {{previous, buffer_color}};\n}}\n",
                           BlockName(block), StepsCode(block, "stages", true));
    }
    return out;
}

std::string BlocksKey(const Profile& profile, u32 part) {
    const std::vector<Mini> blocks = BlocksOfPart(part);
    std::vector<Mini> some;
    for (std::size_t i = 0; i < blocks.size(); i += 37) {
        some.push_back(blocks[i]);
    }
    std::string out = GenerateBlocks(profile, some);
    for (const Mini& block : blocks) {
        out += BlockName(block) + "\n";
    }
    return out;
}

std::optional<Wiring> WireBlocks(const Mini& mini) {
    const BlockCalls blocks = Split(mini);
    if (blocks.count == 0) {
        return std::nullopt;
    }
    Wiring out;
    const auto add = [&out](std::string piece, std::vector<u32> inputs) {
        out.nodes.push_back({std::move(piece), std::move(inputs)});
        return static_cast<u32>(Wiring::NumInputs + out.nodes.size() - 1);
    };
    u32 previous = Wiring::Zero;
    u32 buffer = Wiring::Zero;
    for (u32 i = 0; i < blocks.count; ++i) {
        const auto& call = blocks.calls[i];
        std::vector<u32> inputs = {previous, buffer};
        for (u32 source = 0; source < Buffer; ++source) {
            inputs.push_back(Wiring::FirstSource + source);
        }
        inputs.push_back(call.stage == 0 ? static_cast<u32>(Wiring::Stages)
                                         : add(fmt::format("block_stages_{}", call.stage),
                                               {Wiring::Stages}));
        inputs.push_back(call.slot == 0 ? static_cast<u32>(Wiring::Slots)
                                        : add(fmt::format("block_slots_{}", call.slot),
                                              {Wiring::Slots}));
        const u32 state = add(BlockName(Blocks()[call.block]), std::move(inputs));
        previous = add("block_color", {state});
        if (i + 1 < blocks.count) {
            buffer = add("block_buffer", {state});
        }
    }
    AddResult(out, previous);
    return out;
}

double CallsShare(const BlockCalls& calls, const Finish& finish, const Costs& costs) {
    return calls.count == 0 ? 0.0
                            : costs.kept[finish.lit ? 1 + finish.light_tier : 0] +
                                  calls.count * costs.call;
}

std::array<double, Costs::NumValues> Costs::Values() const {
    return {base,      work,        wide_read,   lights[0],  lights[1], lights[2],
            lights[3], call,        kept[0],     kept[1],    kept[2],   kept[3],
            kept[4],   left_out[0], left_out[1], left_out[2]};
}

Costs Costs::FromValues(const std::array<double, NumValues>& v) {
    return {.base = v[0],
            .work = v[1],
            .wide_read = v[2],
            .lights = {v[3], v[4], v[5], v[6]},
            .call = v[7],
            .kept = {v[8], v[9], v[10], v[11], v[12]},
            .left_out = {v[13], v[14], v[15]}};
}

FSUniformData CostSettings() {
    FSUniformData out{};
    for (auto& color : out.const_color) {
        color = {0.4f, 0.7f, 0.2f, 1.0f};
    }
    for (u32 i = 0; i < 8; ++i) {
        const f32 t = static_cast<f32>(i);
        auto& light = out.light_src[i];
        light.position = {t * 0.4f - 0.5f, 1.0f - t * 0.3f, 1.5f};
        light.spot_direction = {0.1f * t - 0.3f, 0.2f, 0.9f};
        light.diffuse = {0.3f, 0.2f, 0.25f};
        light.ambient = {0.02f, 0.01f, 0.03f};
        light.specular_0 = {0.1f, 0.15f, 0.1f};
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

std::optional<std::vector<CostDraw>> CostDraws(const Profile& profile) {
    enum Source : u32 { Vertex, Diffuse, Specular, Tex0, Tex1, Tex2, Number = 14, Before = 15 };
    enum Op : u32 { Modulate = 1, Add, AddSigned, Lerp, Subtract, MultiplyAdd = 8 };
    constexpr u32 ItsAlpha = 2; // The first input's alpha for the color
    // The color's inputs, then what the alpha takes over
    const auto step = [](u32 a, u32 b, u32 c, u32 op, u32 alpha, u32 modifiers = 0) {
        return std::array<u32, 4>{a | b << 4 | c << 8 | alpha << 16, modifiers, op, 0};
    };
    std::vector<CostDraw> out;
    const auto add = [&out](const std::vector<std::array<u32, 4>>& steps) -> auto& {
        auto& config = out.emplace_back().config;
        config.fb = {1, 0, 0, 3}; // No alpha or scissor test, the color as it is
        config.fb2[3] = static_cast<s32>(steps.size());
        config.tev.fill({Before | Before << 16, 0, 0, 0});
        std::ranges::copy(steps, config.tev.begin());
        for (auto& scale : config.lut_scale) {
            scale.fill(1.0f);
        }
        config.tex2[3] = 7;
        return config;
    };
    const auto first = step(Tex0, Vertex, 0, Modulate, Tex0);
    const auto number = step(Before, Number, 0, Modulate, Before);
    const auto other = step(Before, Number, 0, Subtract, Before);
    add({first});
    add({step(Tex0, Number, 0, Modulate, Tex0), step(Before, Tex1, 0, Add, Before), other,
         step(Before, Vertex, 0, Modulate, Before)});
    add({first, other, number, other, number, other});
    add({step(Tex0, Number, 0, Modulate, Vertex, ItsAlpha),
         step(Before, Tex0, 0, Modulate, Tex0, ItsAlpha),
         step(Before, Tex0, 0, Add, Tex0, ItsAlpha)});
    // Ready ones that can do more draw these.
    add({step(Tex0, Tex1, Vertex, Lerp, Tex0), step(Before, Vertex, 0, Modulate, Before),
         step(Before, Tex2, 0, Add, Before), step(Before, Tex0, Number, MultiplyAdd, Before),
         step(Before, Vertex, 0, AddSigned, Before), number});
    add({step(Tex0, Tex1, Vertex, Lerp, Vertex, ItsAlpha),
         step(Before, Tex2, Vertex, MultiplyAdd, Tex1),
         step(Tex2, Before, Tex0, Lerp, Before, ItsAlpha), number});
    for (u32 tier = 0; tier < 4; ++tier) {
        constexpr s32 Lights = 2;
        const auto lit = step(Tex0, Diffuse, 0, Modulate, Vertex);
        const auto shine = step(Before, Specular, 0, Add, Before);
        auto& config = tier == 0   ? add({lit, step(Before, Vertex, 0, Modulate, Before), shine})
                       : tier == 1 ? add({lit, number})
                                   : add({lit, shine});
        config.light[0] = {1, Lights, 0, 0};
        for (s32 i = 0; i < 8; ++i) {
            config.lights[i] = {i, 0, 0, 0};
        }
        if (tier != 1) {
            // Its first table, by an input that's rare for it in the first tier
            config.lut[0] = {1, 0, tier == 0 ? 5 : 0, 0};
        }
        if (tier == 3) {
            config.lut[3] = {1, 0, 2, 0};
        }
    }
    for (CostDraw& draw : out) {
        draw.finish = FindFinish(draw.config, profile, false, true);
        draw.mini = Find(draw.config);
        const auto ready = FindReady(draw.mini, draw.finish, true);
        const auto frame = FindFrame(draw.finish);
        draw.calls = Split(draw.mini);
        if (!ready || !frame || draw.calls.count == 0) {
            return std::nullopt;
        }
        draw.ready = *ready;
        draw.frame = *frame;
    }
    return out;
}

std::optional<CostDraw> LeftOutDraw(const Profile& profile) {
    const auto draws = CostDraws(profile);
    if (!draws) {
        return std::nullopt;
    }
    std::optional<CostDraw> out;
    for (CostDraw draw : *draws) {
        constexpr s32 AboveZero = static_cast<s32>(FramebufferRegs::CompareFunc::GreaterThan);
        draw.config.fb[0] = AboveZero;
        draw.finish = FindFinish(draw.config, profile, false, true);
        const auto ready = FindReady(draw.mini, draw.finish, true);
        if (ready && !draw.finish.TestsFirst()) {
            draw.ready = *ready;
            out = draw; // The last ones have the most to do.
        }
    }
    return out;
}

namespace {
/// Numbers of 0 or more that come closest to the values, each off by as small a part of it as can
/// be: value = row[0] * number[0] + row[1] * number[1] + ...
template <std::size_t Count>
std::array<double, Count> Fit(
    const std::vector<std::pair<std::array<double, Count>, double>>& all) {
    std::array<bool, Count> used;
    used.fill(true);
    while (true) {
        std::array<std::array<double, Count + 1>, Count> sums{};
        for (const auto& [row, value] : all) {
            const double weight = 1.0 / (value * value);
            for (std::size_t i = 0; i < Count; ++i) {
                for (std::size_t j = 0; j < Count; ++j) {
                    sums[i][j] += used[i] && used[j] ? row[i] * row[j] * weight : 0.0;
                }
                sums[i][Count] += used[i] ? row[i] * value * weight : 0.0;
            }
        }
        std::array<double, Count> out{};
        for (std::size_t i = 0; i < Count; ++i) {
            sums[i][i] = used[i] ? sums[i][i] : 1.0;
        }
        for (std::size_t i = 0; i < Count; ++i) {
            for (std::size_t j = 0; j < Count; ++j) {
                if (i == j || sums[i][i] == 0.0) {
                    continue;
                }
                const double times = sums[j][i] / sums[i][i];
                for (std::size_t k = i; k <= Count; ++k) {
                    sums[j][k] -= sums[i][k] * times;
                }
            }
        }
        for (std::size_t i = 0; i < Count; ++i) {
            out[i] = sums[i][i] == 0.0 ? 0.0 : sums[i][Count] / sums[i][i];
        }
        const auto least = std::ranges::min_element(out);
        if (*least >= 0.0) {
            return out;
        }
        used[least - out.begin()] = false;
    }
}
} // Anonymous namespace

std::optional<Costs> CostsFrom(const std::vector<CostDraw>& draws, double uber,
                               const std::vector<CostTimes>& times) {
    if (draws.empty() || draws.size() != times.size() || !(uber > 0.0) ||
        std::ranges::any_of(times, [](const CostTimes& time) {
            return !(time.ready > 0.0) || !(time.called > 0.0);
        })) {
        return std::nullopt;
    }
    Costs out;
    std::vector<std::pair<std::array<double, 3>, double>> steps;
    for (std::size_t i = 0; i < draws.size(); ++i) {
        if (!draws[i].finish.lit) {
            const Mini& mini = ReadyMinis()[draws[i].ready].mini;
            steps.push_back({{1.0, static_cast<double>(WorkOf(mini)),
                              static_cast<double>(WideReads(mini))},
                             times[i].ready / uber});
        }
    }
    const auto found = Fit(steps);
    out.base = found[0];
    out.work = found[1];
    out.wide_read = found[2];
    out.lights.fill(0.0);
    for (std::size_t i = 0; i < draws.size(); ++i) {
        if (draws[i].finish.lit) {
            const double rest = PixelShare(ReadyMinis()[draws[i].ready].mini, draws[i].finish, out);
            out.lights[draws[i].finish.light_tier] = std::max(times[i].ready / uber - rest, 0.0);
        }
    }
    // What the calls add, too little to matter at the least
    const auto extra = [&](std::size_t i) {
        constexpr double Least = 0.01;
        return std::max(times[i].called / uber - PixelShare(draws[i].mini, draws[i].finish, out),
                        Least);
    };
    std::vector<std::pair<std::array<double, 2>, double>> calls;
    for (std::size_t i = 0; i < draws.size(); ++i) {
        if (!draws[i].finish.lit) {
            calls.push_back({{1.0, static_cast<double>(draws[i].calls.count)}, extra(i)});
        }
    }
    const auto per_call = Fit(calls);
    out.kept[0] = per_call[0];
    out.call = per_call[1];
    for (std::size_t i = 0; i < draws.size(); ++i) {
        if (draws[i].finish.lit) {
            out.kept[1 + draws[i].finish.light_tier] =
                std::max(extra(i) - draws[i].calls.count * out.call, 0.0);
        }
    }
    return out.work > 0.0 ? std::optional{out} : std::nullopt;
}

std::string GenerateCaller(const Profile& profile, const Finish& finish) {
    const std::string whole = WithoutSteps(profile, finish);
    const std::size_t body = whole.find("// Shadow rendering writes the shadow map");
    std::string out = whole.substr(0, body) + BlockCode();
    out += fmt::format(R"(
using BlockFunction = BlockState(BLOCK_ARGUMENTS);
struct BlockCall {{
    uint block;
    uint stage;
    uint slot;
    uint unused;
}};
struct BlockCalls {{
    uint count;
    uint unused[3];
    BlockCall calls[6];
}};
// How many calls there are, if a pipeline is only for that many
constant uint fixed_calls [[function_constant(0)]];
constant bool has_fixed_calls = is_function_constant_defined(fixed_calls);
#undef LAYER_SHAPE
#define SHAPE_TEXTURE1
#define SHAPE_TEXTURE2
#define SHAPE_TEXTURE3
#define SHAPE_LIGHT
#define WIDE_SLOTS {}
#define CALL_BLOCK(i) \
    constant BlockCall& call = block_calls.calls[i]; \
    const BlockState state = blocks[call.block]( \
        previous, buffer_color, vertex_color, diffuse_light, specular_light, texel0, texel1, \
        texel2, texel3, uber_draw.stages + call.stage, wide_slots + call.slot); \
    previous = state.previous; \
    buffer_color = state.buffer_color;
// One in the other: nothing has to be kept for later after the last of them.
#define LAYER_SHAPE \
    const uint calls = has_fixed_calls ? fixed_calls : block_calls.count; \
    if (calls > 0u) {{ CALL_BLOCK(0) \
    if (calls > 1u) {{ CALL_BLOCK(1) \
    if (calls > 2u) {{ CALL_BLOCK(2) \
    if (calls > 3u) {{ CALL_BLOCK(3) \
    if (calls > 4u) {{ CALL_BLOCK(4) \
    if (calls > 5u) {{ CALL_BLOCK(5) }}}}}}}}}}}}
)",
                       Binding::WideSlots);
    std::string shader = whole.substr(body);
    constexpr std::string_view Slots =
        "    , constant WideSlot* wide_slots [[buffer(WIDE_SLOTS)]]\n";
    const std::size_t slots = shader.find(Slots);
    ASSERT(slots != std::string::npos);
    shader.insert(slots + Slots.size(),
                  fmt::format("    , constant BlockCalls& block_calls [[buffer({})]]\n"
                              "    , visible_function_table<BlockFunction> blocks "
                              "[[buffer({})]]\n",
                              Binding::BlockCalls, Binding::Blocks));
    return out + shader;
}

const std::vector<Finish>& Frames() {
    static const std::vector<Finish> frames = [] {
        std::vector<Finish> out;
        for (const bool opaque : {false, true}) {
            out.push_back({.simple = true, .opaque = opaque});
            for (const bool depth : {false, true}) {
                out.push_back({.opaque = opaque, .depth_output = depth});
                for (const u32 tier : {0, 2, 3}) {
                    out.push_back({.opaque = opaque,
                                   .lit = true,
                                   .light_tier = tier,
                                   .depth_output = depth});
                }
            }
        }
        out.push_back({.lit = true, .everything = true});
        out.push_back({.lit = true, .everything = true, .depth_output = true});
        out.push_back({.lit = true, .everything = true, .shadow = true});
        return out;
    }();
    return frames;
}

std::optional<u32> FindFrame(const Finish& finish) {
    Finish wanted = finish;
    wanted.lit |= wanted.everything;
    // Only the lights' block is different then.
    wanted.light_tier = wanted.light_tier == 1 ? 2 : wanted.light_tier;
    const auto& frames = Frames();
    const auto it = std::ranges::find(frames, wanted);
    return it == frames.end() ? std::nullopt : std::optional{static_cast<u32>(it - frames.begin())};
}

std::string GenerateFrame(const Profile& profile, const Finish& finish) {
    const std::string whole = WithoutSteps(profile, finish);
    const std::size_t body = whole.find("// Shadow rendering writes the shadow map");
    std::string out = "#define LIGHT_BLOCKS\n#define LIGHT_LINKED\n";
    out += whole.substr(0, body);
    out += WideCode;
    out += fmt::format(
        "extern vec4 linked_steps(vec4 zero, vec4 first_buffer, vec4 vertex_color, "
        "vec4 diffuse_light,\n                         vec4 specular_light, vec4 texel0, "
        "vec4 texel1, vec4 texel2, vec4 texel3,\n                         "
        "constant UberStage* stages, constant WideSlot* slots);\n"
        "#undef LAYER_SHAPE\n#define SHAPE_TEXTURE1\n#define SHAPE_TEXTURE2\n"
        "#define SHAPE_TEXTURE3\n#define SHAPE_LIGHT\n#define SHAPE_FIRST_BUFFER\n"
        "#define WIDE_SLOTS {}\n"
        "#define LAYER_SHAPE previous = linked_steps(vec4(0.0), buffer_color, vertex_color, "
        "diffuse_light, specular_light, texel0, texel1, texel2, texel3, uber_draw.stages, "
        "wide_slots);\n",
        Binding::WideSlots);
    out += whole.substr(body);
    return out;
}

std::string Generate(const Profile& profile, const Finish& finish, const std::vector<Mini>& minis,
                     bool light_blocks) {
    const std::string whole = WithoutSteps(profile, finish);
    // The shader itself comes after everything it uses, so only that is there several times.
    const std::size_t body = whole.find("// Shadow rendering writes the shadow map");
    const std::string shader = whole.substr(body);
    constexpr std::string_view Function = "fs_uber";
    std::string out = light_blocks ? fmt::format("#define LIGHT_BLOCKS\n#define "
                                                 "BINDING_LIGHT_BLOCKS {}\n",
                                                 Binding::LightBlocks)
                                   : "";
    out += whole.substr(0, body);
    out += WideCode;
    for (const Mini& mini : minis) {
        const u32 sources = mini.Sources();
        const auto takes = [sources](Source source) { return (sources >> source & 1) != 0; };
        out += "#undef LAYER_SHAPE\n#undef SHAPE_TEXTURE1\n#undef SHAPE_TEXTURE2\n"
               "#undef SHAPE_TEXTURE3\n#undef SHAPE_LIGHT\n#undef SHAPE_FIRST_BUFFER\n"
               "#undef WIDE_SLOTS\n";
        out += takes(Texture1) ? "#define SHAPE_TEXTURE1\n" : "";
        out += takes(Texture2) ? "#define SHAPE_TEXTURE2\n" : "";
        out += takes(ProceduralTexture) ? "#define SHAPE_TEXTURE3\n" : "";
        out += takes(DiffuseLight) || takes(SpecularLight) ? "#define SHAPE_LIGHT\n" : "";
        out += mini.delayed ? "#define SHAPE_FIRST_BUFFER\n" : "";
        if (std::ranges::any_of(mini.steps, &Step::wide)) {
            out += fmt::format("#define WIDE_SLOTS {}\n", Binding::WideSlots);
        }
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

std::string StepsCode(const Mini& mini, std::string_view stages, bool keeps_buffer) {
    std::string out;
    if (mini.delayed) {
        out += " vec4 next_buffer = buffer_color; buffer_color = vec4(0.0);";
    }
    for (u32 at = 0, slot = 0; at < mini.count; ++at) {
        const Step& step = mini.steps[at];
        const std::string stage = fmt::format("{}[{}]", stages, at);
        const u32 count = static_cast<u32>(std::popcount(step.sources));
        out += " { ";
        for (u32 source = 0, k = 0; source < NumSources && !step.wide; ++source) {
            if ((step.sources >> source & 1) != 0) {
                out += fmt::format("const vec4 s{} = {}; ", k++, Names[source]);
            }
        }
        if (step.wide) {
            out += fmt::format("vec4 u = {0}.start; vec4 v = {0}.x; vec4 w = {0}.y; ", stage);
            for (u32 source = 0; source < NumSources; ++source) {
                for (u32 times = 0; times < step.slots[source]; ++times) {
                    out += fmt::format("AddSlot({}, wide_slots[{}], u, v, w); ", Names[source],
                                       slot++);
                }
            }
            out += fmt::format("const vec4 color = WideColor(u, v, w, {}); ", stage);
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
        bool read_later = keeps_buffer;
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
