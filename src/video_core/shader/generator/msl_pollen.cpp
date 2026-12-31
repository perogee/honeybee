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
    // The last node is the result. It takes all that the function is given: Metal could leave out
    // what no node takes, and the rest would then come in the wrong places.
    std::vector<u32> all = {previous};
    for (u32 input = 0; input < Wiring::NumInputs; ++input) {
        all.push_back(input);
    }
    add("piece_result", std::move(all));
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
/// Without lights, and with no step that has to read a source more than once
const std::vector<Mini>& UsualMinis() {
    static const std::vector<Mini> minis = [] {
        constexpr std::array Sources{Texture0, VertexColor, Texture1, Texture2, Buffer};
        std::vector<Mini> out;
        for (u32 count = 1; count <= 6; ++count) {
            for (u32 set = 0; set < 1u << Sources.size(); ++set) {
                if (std::popcount(set) != 3) {
                    continue;
                }
                for (u32 left_out = 0; left_out < Sources.size(); ++left_out) {
                    if ((set >> left_out & 1) == 0) {
                        continue;
                    }
                    u32 first = 0;
                    for (u32 i = 0; i < Sources.size(); ++i) {
                        first |= (set >> i & 1) << Sources[i];
                    }
                    Mini mini{.count = count};
                    mini.steps[0].sources = first;
                    for (u32 i = 1; i < count; ++i) {
                        mini.steps[i].sources =
                            (first & ~(1u << Sources[left_out])) | 1u << Previous;
                    }
                    if (std::ranges::find(out, mini) == out.end()) {
                        out.push_back(mini);
                    }
                }
            }
        }
        return out;
    }();
    return minis;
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

/// What a finish has besides UsualMinis, the ones that read the least first
std::vector<Mini> EvenMinis(const Finish& finish) {
    std::vector<Mini> out;
    const bool some = !finish.everything;
    constexpr std::array Textures{Texture0, Texture1, Texture2};
    constexpr std::array Unlit{Texture0, VertexColor, Texture1, Texture2, Buffer};
    for (u32 set = 0; some && finish.lit && set < 1u << 4; ++set) {
        std::array<u8, NumSources> slots{};
        slots[VertexColor] = slots[Previous] = 2;
        slots[DiffuseLight] = slots[SpecularLight] = 1;
        slots[Buffer] = set >> 3 & 1;
        for (u32 i = 0; i < Textures.size(); ++i) {
            slots[Textures[i]] = set >> i & 1;
        }
        if (!finish.depth_output) {
            out.push_back(EvenMini(3, false, slots));
        }
        out.push_back(EvenMini(6, false, slots));
    }
    for (u32 set = 0; some && !finish.lit && set < 1u << Unlit.size(); ++set) {
        if (std::popcount(set) == 3) {
            std::array<u8, NumSources> slots{};
            slots[Previous] = 2;
            for (u32 i = 0; i < Unlit.size(); ++i) {
                slots[Unlit[i]] = (set >> i & 1) * 2;
            }
            out.push_back(EvenMini(3, false, slots));
            out.push_back(EvenMini(6, false, slots));
        }
    }
    std::ranges::stable_sort(out, {}, [](const Mini& mini) {
        u32 reads = 0;
        for (const Step& step : mini.steps) {
            for (u32 source = 0; source < NumSources; ++source) {
                reads += step.slots[source] * (source >= Texture0 && source <= Texture2 ? 2 : 1);
            }
        }
        return reads;
    });
    std::array<u8, NumSources> all{};
    all.fill(3); // Also what's turned off or not there: steps can read it anyway.
    for (const bool delayed : {false, true}) {
        out.push_back(EvenMini(6, delayed, all));
    }
    return out;
}
} // Anonymous namespace

const std::vector<Finish>& ReadyFinishes() {
    static const std::vector<Finish> finishes = [] {
        std::vector<Finish> out;
        out.push_back({.simple = true, .opaque = true});
        out.push_back({});
        out.push_back({.opaque = true, .depth_output = true});
        out.push_back({.depth_output = true});
        for (const bool depth : {false, true}) {
            for (const bool opaque : {true, false}) {
                for (const u32 tier : {2, 3, 0}) {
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
    return finishes;
}

const std::vector<ReadyMini>& ReadyMinis() {
    static const std::vector<ReadyMini> minis = [] {
        std::vector<ReadyMini> out;
        const auto& finishes = ReadyFinishes();
        for (u32 i = 0; i < finishes.size(); ++i) {
            const Finish& finish = finishes[i];
            if (finish.shadow) {
                out.push_back({.mini = {}, .finish = i, .color = false, .no_color = true});
            }
            if (!finish.lit && !finish.depth_output) {
                for (const Mini& mini : UsualMinis()) {
                    out.push_back({.mini = mini, .finish = i});
                }
            }
            // Draws without a color target only have their tests and depth.
            const bool only_depth = !finish.lit && !finish.opaque;
            for (const Mini& mini : EvenMinis(finish)) {
                out.push_back({.mini = mini,
                               .finish = i,
                               .color = !finish.shadow,
                               .no_color = finish.shadow || only_depth});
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
    const u32 tier = other.light_tier == 1 ? 2 : other.light_tier; // As in FindFrame
    return finish.everything ||
           (finish.lit == other.lit && (finish.light_tier == 0 || finish.light_tier == tier));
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
    const auto it = std::ranges::find_if(minis, [&](const ReadyMini& ready) {
        return (has_color ? ready.color : ready.no_color) &&
               CanFinish(ReadyFinishes()[ready.finish], finish) && ready.mini.Covers(mini);
    });
    return it == minis.end() ? std::nullopt : std::optional{static_cast<u32>(it - minis.begin())};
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

std::string StepsCode(const Mini& mini, std::string_view stages) {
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
