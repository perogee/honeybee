// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#pragma once

#include <algorithm>
#include <array>
#include <cmath>
#include <optional>
#include <utility>
#include <boost/container/static_vector.hpp>
#include "video_core/shader/generator/msl_shader_gen.h"

/// What a configuration's color stages come to, for the shaders that take their numbers from
/// buffers
namespace Pica::Shader::Generator::MSL::Recipes {

constexpr u32 PrimaryColor = 0;
constexpr u32 PrimaryFragmentColor = 1;
constexpr u32 SecondaryFragmentColor = 2;
constexpr u32 Texture0 = 3;
constexpr u32 Texture1 = 4;
constexpr u32 Texture2 = 5;
constexpr u32 NoSource = 7;
constexpr u32 PreviousBuffer = 13;
constexpr u32 Constant = 14;
constexpr u32 Previous = 15;

constexpr u32 Bits(u32 value, u32 offset, u32 count) {
    return (value >> offset) & ((1u << count) - 1);
}

/// A color component of a stage, or its alpha, as a sum of products of up to four of the stage's
/// sources: each factor's number has a bit for every source in its product.
struct StageTerms {
    std::array<f32, 16> factors{};

    /// The product, unless it takes one source twice.
    static std::optional<StageTerms> Multiply(const StageTerms& a, const StageTerms& b) {
        StageTerms out;
        for (u32 i = 0; i < 16; ++i) {
            for (u32 j = 0; j < 16 && a.factors[i] != 0.0f; ++j) {
                const f32 product = a.factors[i] * b.factors[j];
                if (product == 0.0f) {
                    continue;
                }
                if ((i & j) != 0) {
                    return std::nullopt;
                }
                out.factors[i | j] += product;
            }
        }
        return out;
    }

    StageTerms Plus(const StageTerms& other, f32 scale) const {
        StageTerms out = *this;
        for (u32 i = 0; i < 16; ++i) {
            out.factors[i] += other.factors[i] * scale;
        }
        return out;
    }
};

/// What a stage does, with its constant color and settings worked out
struct StageForm {
    static constexpr u32 NoSlot = 4;

    struct Used {
        u32 source = NoSource;
        u32 color_part = ~0u; ///< Not used for the color
        u32 alpha_part = ~0u;

        /// Which of its parts it takes, as UberStage::how has them: 0 for each its own
        u32 Parts() const {
            const u32 color = color_part == ~0u ? 0 : color_part;
            const u32 alpha = alpha_part == ~0u ? 0 : alpha_part;
            return color << 4 | alpha << 7 | (color || alpha ? 0x200 : 0);
        }
    };
    std::array<Used, 4> used;
    std::array<StageTerms, 4> terms; ///< Red, green, blue, alpha
    /// What the terms are multiplied with once they're limited, if it's not 1
    std::array<std::optional<StageTerms>, 4> multipliers;
    std::array<bool, 4> is_product{}; ///< The terms are one product: any part may come last.
    std::array<f32, 4> scale{};
    std::array<f32, 4> add{}; ///< After rounding and multiplying with the scale

    bool HasMultiplier() const {
        return std::ranges::any_of(multipliers, [](const auto& m) { return m.has_value(); });
    }

    /**
     * Its numbers with the source in slot order[0] as X and so on, up to W. False if it can't be
     * written with these.
     * @param multiply Limited, then multiplied with Z
     */
    bool Write(const std::array<u32, 4>& order, bool multiply, UberStage& out) const {
        const auto bit = [&order](u32 place) {
            return order[place] == NoSlot ? 0u : 1u << order[place];
        };
        const u32 x = bit(0), y = bit(1), z = bit(2), w = bit(3);
        for (u32 k = 0; k < 4; ++k) {
            StageTerms left = terms[k];
            const auto take = [&left](u32 slots) {
                const f32 factor = slots == 0 ? 0.0f : left.factors[slots];
                left.factors[slots] = slots == 0 ? left.factors[0] : 0.0f;
                return factor;
            };
            out.z[k] = out.xz[k] = out.yz[k] = 0.0f;
            if (multiply) {
                StageTerms by;
                by.factors[0] = 1.0f;
                const auto has_z = [&](u32 slots) {
                    return left.factors[slots] != 0.0f && (slots & z) != 0;
                };
                bool takes_z = false;
                for (u32 slots = 0; slots < 16; ++slots) {
                    takes_z |= has_z(slots);
                }
                if (multipliers[k]) {
                    if (takes_z) {
                        return false;
                    }
                    by = *multipliers[k];
                } else if (takes_z && !is_product[k]) {
                    // Only Z and a constant: 1, multiplied with those
                    for (u32 slots = 1; slots < 16; ++slots) {
                        if (left.factors[slots] != 0.0f && slots != z) {
                            return false;
                        }
                    }
                    by = left;
                    left = {};
                    left.factors[0] = 1.0f;
                } else if (takes_z) {
                    // A product with Z in all of it: the rest, multiplied with Z
                    StageTerms rest;
                    for (u32 slots = 0; slots < 16; ++slots) {
                        if (left.factors[slots] == 0.0f) {
                            continue;
                        }
                        if ((slots & z) == 0) {
                            return false;
                        }
                        rest.factors[slots & ~z] = left.factors[slots];
                    }
                    left = rest;
                    by = {};
                    by.factors[z] = 1.0f;
                }
                for (u32 slots = 1; slots < 16; ++slots) {
                    if (by.factors[slots] != 0.0f && slots != z) {
                        return false;
                    }
                }
                out.z[k] = z == 0 ? 0.0f : by.factors[z];
                out.xz[k] = by.factors[0];
            } else {
                if (multipliers[k]) {
                    return false;
                }
                out.z[k] = take(z);
                out.xz[k] = x == 0 || z == 0 ? 0.0f : take(x | z);
                out.yz[k] = y == 0 || z == 0 ? 0.0f : take(y | z);
            }
            out.x[k] = take(x);
            out.y[k] = take(y);
            out.w[k] = take(w);
            out.xy[k] = x == 0 || y == 0 ? 0.0f : take(x | y);
            out.start[k] = left.factors[0];
            for (u32 slots = 1; slots < 16; ++slots) {
                if (left.factors[slots] != 0.0f) {
                    return false;
                }
            }
            // From the 1024 more that rounding leaves (steps_of): exact, as 1024 is a power of 2
            out.scale[k] = scale[k] * (1.0f / 255.0f);
            out.shift[k] = add[k] - out.scale[k] * 1024.0f;
        }
        return true;
    }
};

/// Whether an operation takes one of its three sources.
constexpr bool TakesSource(u32 op, u32 index) {
    return index == 0 || (index == 1 && op != 0) || (index == 2 && (op == 4 || op == 8 || op == 9));
}

/// One of a stage's inputs for the color or the alpha
struct Operand {
    enum class Kind : u8 {
        Number,
        Source,
        Step, ///< What another step hands on
    };
    Kind kind = Kind::Number;
    u8 source = NoSource;
    /// For the color 0 is its own three, then alpha, red, green, blue. For the alpha 0 is that,
    /// then red, green, blue.
    u8 part = 0;
    bool inverted = false; ///< 1 less it is meant.
    u8 step = 0;
    std::array<f32, 3> numbers{}; ///< Whole steps from 0 to 1, for the alpha only the first

    bool IsOwn() const {
        return part == 0;
    }
};

/// What a stage does for the color or for the alpha
struct Combine {
    u32 op = 0;
    std::array<Operand, 3> operands;
    /// Once rounded, it's multiplied with this, and the rest is added.
    f32 times = 1.0f;
    std::array<f32, 3> add{};
};

/// These colors are the dot product of the first two inputs. DotColorAlpha has it as its alpha too.
constexpr u32 DotColor = 6;
constexpr u32 DotColorAlpha = 7;

/// Its settings for the color or the alpha
inline Combine ReadCombine(const std::array<u32, 4>& stage, bool alpha, bool first, bool lit,
                           const Common::Vec4f& constant) {
    const u32 shift = alpha ? 16 : 0;
    const u32 scale = Bits(stage[3], shift, 2);
    Combine out;
    out.op = Bits(stage[2], shift, 4);
    out.times = scale < 3 ? static_cast<f32>(1u << scale) : 1.0f;
    if (alpha && Bits(stage[2], 0, 4) == DotColorAlpha) {
        out.op = DotColorAlpha; // Whatever its own settings are
        return out;
    }
    if (alpha && (out.op == DotColor || out.op == DotColorAlpha)) {
        out.op = 0; // Only for colors: 0
        return out;
    }
    for (u32 i = 0; i < 3; ++i) {
        if (!TakesSource(out.op, i)) {
            continue;
        }
        Operand& operand = out.operands[i];
        u32 source = Bits(stage[0], shift + i * 4, 4);
        if (first && source == Previous) { // It means the third source there.
            source = Bits(stage[0], shift + 8, 4);
        }
        u32 modifier, part;
        if (alpha) {
            modifier = Bits(stage[1], 12 + i * 4, 3);
            part = modifier >> 1; // a, r, g, b
        } else {
            modifier = Bits(stage[1], i * 4, 4);
            constexpr std::array<u32, 8> Parts = {0, 1, 2, 5, 3, 5, 4, 5};
            part = Parts[modifier >> 1]; // rgb, aaa, rrr, ggg, bbb
            if (part == 5) {
                continue; // Nothing
            }
        }
        const bool inverted = (modifier & 1) != 0;
        if (source == Constant || (source > 6 && source < 13) ||
            (!lit && (source == PrimaryFragmentColor || source == SecondaryFragmentColor))) {
            for (u32 k = 0; k < 3; ++k) {
                constexpr std::array<u32, 4> AlphaParts = {3, 0, 1, 2};
                constexpr std::array<u32, 5> ColorParts = {0, 3, 0, 1, 2};
                const u32 component = alpha ? AlphaParts[part] : part == 0 ? k : ColorParts[part];
                const f32 steps =
                    source == Constant ? std::floor(constant[component] * 255.0f + 0.5f) : 0.0f;
                operand.numbers[k] = (inverted ? 255.0f - steps : steps) / 255.0f;
            }
            continue;
        }
        operand.kind = Operand::Kind::Source;
        operand.source = static_cast<u8>(source);
        operand.part = static_cast<u8>(part);
        operand.inverted = inverted;
    }
    return out;
}

inline u32 ActiveStages(const GLSL::UberFSConfigData& config) {
    return static_cast<u32>(std::clamp(config.fb2[3], 0, 6));
}

/// Writes a stage as sums and products of its sources. Nothing if it can't be.
inline std::optional<StageForm> FormOf(const std::array<Combine, 2>& stage) {
    StageForm out;
    for (const bool alpha : {false, true}) {
        const Combine& combine = stage[alpha ? 1 : 0];
        const u32 op = combine.op;
        if (op == DotColor || op == DotColorAlpha) {
            return std::nullopt;
        }
        // Per component of the color
        std::array<std::array<StageTerms, 3>, 3> terms;
        // What's multiplied with each other has slots of its own, also if it's the same source.
        std::array<u32, 3> slots{};
        const std::array<u32, 3> apart = {0u, op == 1 || op == 8 ? 1u : 0u,
                                          op == 4 || op == 9 ? 3u : 0u};
        for (u32 i = 0; i < 3; ++i) {
            if (!TakesSource(op, i)) {
                continue;
            }
            const Operand& operand = combine.operands[i];
            if (operand.kind == Operand::Kind::Number) {
                for (u32 k = 0; k < (alpha ? 1u : 3u); ++k) {
                    terms[i][k].factors[0] = operand.numbers[k];
                }
                continue;
            }
            const u32 taken =
                ((apart[i] & 1) != 0 ? slots[0] : 0) | ((apart[i] & 2) != 0 ? slots[1] : 0);
            u32 slot = 0;
            for (; slot < out.used.size(); ++slot) {
                if ((taken >> slot & 1) != 0) {
                    continue;
                }
                auto& use = out.used[slot];
                u32& used_part = alpha ? use.alpha_part : use.color_part;
                if (use.source == NoSource ||
                    (use.source == operand.source &&
                     (used_part == ~0u || used_part == operand.part))) {
                    use.source = operand.source;
                    used_part = operand.part;
                    break;
                }
            }
            if (slot == out.used.size()) {
                return std::nullopt;
            }
            slots[i] = 1u << slot;
            for (u32 k = 0; k < (alpha ? 1u : 3u); ++k) {
                terms[i][k].factors[0] = operand.inverted ? 1.0f : 0.0f;
                terms[i][k].factors[slots[i]] = operand.inverted ? -1.0f : 1.0f;
            }
        }
        for (u32 k = 0; k < (alpha ? 1u : 3u); ++k) {
            const StageTerms& a = terms[0][k];
            const StageTerms& b = terms[1][k];
            const StageTerms& c = terms[2][k];
            std::optional<StageTerms> result;
            switch (op) {
            case 0:
                result = a;
                break;
            case 1:
            case 8:
                result = StageTerms::Multiply(a, b);
                break;
            case 2:
            case 3:
            case 9:
                result = a.Plus(b, 1.0f);
                break;
            case 4:
                result = StageTerms::Multiply(a.Plus(b, -1.0f), c);
                break;
            case 5:
                result = a.Plus(b, -1.0f);
                break;
            default:
                result = StageTerms{};
                break;
            }
            if (!result) {
                return std::nullopt;
            }
            if (op == 3) {
                result->factors[0] -= 0.5f;
            } else if (op == 4) {
                result = result->Plus(b, 1.0f);
            } else if (op == 8) {
                result = result->Plus(c, 1.0f);
            } else if (op == 9) {
                out.multipliers[alpha ? 3 : k] = c;
            }
            const u32 at = alpha ? 3 : k;
            out.terms[at] = *result;
            out.is_product[at] = op <= 1;
            out.scale[at] = combine.times;
            out.add[at] = combine.add[k];
        }
    }
    return out;
}

/// Whether a stage hands on what it gets.
inline bool PassesOn(const std::array<u32, 4>& stage) {
    const u32 color_scale = stage[3] & 3;
    const u32 alpha_scale = (stage[3] >> 16) & 3;
    return (stage[2] & 0x000F000F) == 0 && (stage[0] & 0x000F000F) == 0x000F000F &&
           (stage[1] & 0x700F) == 0 && color_scale % 3 == 0 && alpha_scale % 3 == 0;
}

/**
 * A configuration's color stages in as few steps as they come to, with the same results to the
 * bit. Games often leave stages in that do nothing for the picture: they hand on a color, make
 * one that's always the same, or one that nothing reads. Colors and alphas are followed apart from
 * each other, also through the combiner buffer.
 */
struct StepList {
    boost::container::static_vector<std::array<Combine, 2>, 6> steps; ///< For the color, the alpha
    std::array<std::array<bool, 2>, 6> saves{}; ///< The color and the alpha go to the buffer.
    u32 last_read = 0; ///< The last step that reads the buffer
    u32 sources = 0;   ///< All that are read, a bit each
};

struct Recipe {
    boost::container::static_vector<StageForm, 6> steps;
    std::array<std::array<bool, 2>, 6> saves{}; ///< The color and the alpha go to the buffer.
    u32 last_read = 0; ///< The last step that reads the buffer
    u32 sources = 0;   ///< All that are read, a bit each
};

class RecipeMaker {
public:
    /// @param fs Without it any constants are used. What the steps are like doesn't depend on them.
    static std::optional<StepList> Steps(const GLSL::UberFSConfigData& config,
                                         const FSUniformData* fs) {
        RecipeMaker maker;
        if (maker.Follow(config, fs) && (maker.PlaceSteps(true) || maker.PlaceSteps(false))) {
            return maker.List();
        }
        return std::nullopt;
    }

    /// The same with its steps as sums and products, if all of them can be
    static std::optional<Recipe> Make(const GLSL::UberFSConfigData& config,
                                      const FSUniformData* fs) {
        const auto list = Steps(config, fs);
        if (!list) {
            return std::nullopt;
        }
        Recipe out{.steps = {},
                   .saves = list->saves,
                   .last_read = list->last_read,
                   .sources = list->sources};
        for (const auto& step : list->steps) {
            const auto form = FormOf(step);
            if (!form) {
                return std::nullopt;
            }
            out.steps.push_back(*form);
        }
        return out;
    }

    /// If the color is the sum of two curves of texture 0's and the alpha is a number: each curve's
    /// two steps, then what the sum is multiplied with and what's added
    static bool MakeCurves(const GLSL::UberFSConfigData& config, const FSUniformData* fs,
                           std::array<UberStage, 6>& out) {
        RecipeMaker maker;
        return maker.Follow(config, fs) && maker.Curves(out);
    }

private:
    static constexpr u32 MaxSteps = 14;
    static constexpr u32 NoStep = ~0u;

    /// A color or an alpha that a stage hands on
    struct Step {
        Combine combine;
        u32 stage = 0;
        bool alpha = false;
        u32 uses = 0; ///< How often it's taken. If never, it's left out.
        u32 place = 0;
        /// Before the last limits it can be
        bool below = false; ///< less than 0
        bool above = false; ///< more than 1
        bool adds = false; ///< It adds something after rounding.
    };
    boost::container::static_vector<Step, MaxSteps> steps;
    std::array<u32, 2> result{}; ///< The steps with the color and the alpha at the end
    std::array<std::array<bool, 2>, 6> saves{};
    std::array<std::array<u32, 2>, 6> placed{}; ///< The steps in each place
    u32 count = 0; ///< Places

    /// A number that's neither 0 nor 1 and not like another, for any constant
    static f32 AnyNumber(u32 which, u32 k) {
        return static_cast<f32>(60 + (which * 11 + k * 37) % 130) / 255.0f;
    }

    static bool IsStep(const Operand& operand) {
        return operand.kind == Operand::Kind::Step;
    }

    /// What a stage's operand is, with what the stages before it handed on put in
    static Operand Resolve(const Operand& operand, bool alpha,
                           const std::array<Operand, 2>& previous,
                           const std::array<Operand, 2>& buffer) {
        if (operand.kind != Operand::Kind::Source ||
            (operand.source != Previous && operand.source != PreviousBuffer)) {
            return operand;
        }
        const auto& from = operand.source == Previous ? previous : buffer;
        const bool takes_alpha = operand.part == (alpha ? 0 : 1);
        Operand out = from[takes_alpha ? 1 : 0];
        if (out.kind != Operand::Kind::Number) {
            out.part = operand.part;
            out.inverted = operand.inverted;
            return out;
        }
        const auto numbers = out.numbers;
        for (u32 k = 0; k < 3; ++k) {
            const u32 component = takes_alpha         ? 0
                                  : alpha             ? operand.part - 1
                                  : operand.part == 0 ? k
                                                      : operand.part - 2;
            const f32 number = numbers[component];
            out.numbers[k] = operand.inverted ? (255.0f - std::round(number * 255.0f)) / 255.0f
                                              : number;
        }
        return out;
    }

    /// A stage's result, if all it takes are numbers
    static std::array<f32, 3> WorkOut(const Combine& combine) {
        std::array<f32, 3> out{};
        f32 dot = 0.0f;
        for (u32 k = 0; k < 3; ++k) {
            dot += (combine.operands[0].numbers[k] - 0.5f) *
                   (combine.operands[1].numbers[k] - 0.5f) * 4.0f;
        }
        for (u32 k = 0; k < 3; ++k) {
            const f32 a = combine.operands[0].numbers[k];
            const f32 b = combine.operands[1].numbers[k];
            const f32 c = combine.operands[2].numbers[k];
            f32 value = 0.0f;
            switch (combine.op) {
            case 0:
                value = a;
                break;
            case 1:
                value = a * b;
                break;
            case 2:
                value = a + b;
                break;
            case 3:
                value = a + b - 0.5f;
                break;
            case 4:
                value = std::fma(a - b, c, b);
                break;
            case 5:
                value = a - b;
                break;
            case DotColor:
                value = dot;
                break;
            case 8:
                value = std::fma(a, b, c);
                break;
            case 9:
                value = std::min(a + b, 1.0f) * c;
                break;
            default:
                break;
            }
            // (Halves go up, also those that came out a bit less.)
            const f32 rounded =
                std::floor(std::clamp(value, 0.0f, 1.0f) * 255.0f + 0.500244140625f);
            out[k] = std::min(rounded * combine.times, 255.0f) / 255.0f;
        }
        return out;
    }

    u32 Add(const Combine& combine, u32 stage, bool alpha) {
        steps.push_back({.combine = combine,
                         .stage = stage,
                         .alpha = alpha,
                         .above = combine.times > 1.0f});
        return static_cast<u32>(steps.size()) - 1;
    }

    bool Read(const GLSL::UberFSConfigData& config, const FSUniformData* fs) {
        const bool lit = config.light[0][0] != 0;
        const u32 active = static_cast<u32>(std::clamp(config.fb2[3], 0, 6));
        std::array<Operand, 2> previous{}; // Nothing: 0
        std::array<Operand, 2> buffer{};
        std::array<Operand, 2> next_buffer{};
        const auto to_steps = [](f32 number) {
            return std::floor(number * 255.0f + 0.5f) / 255.0f;
        };
        for (u32 k = 0; k < 4; ++k) {
            next_buffer[k / 3].numbers[k % 3] =
                fs ? to_steps(fs->tev_combiner_buffer_color[k]) : AnyNumber(6, k);
        }
        for (u32 i = 0; i < active; ++i) {
            if (!PassesOn(config.tev[i])) {
                Common::Vec4f constant;
                for (u32 k = 0; k < 4; ++k) {
                    constant[k] = fs ? fs->const_color[i][k] : AnyNumber(i, k);
                }
                std::array<Operand, 2> now;
                for (const bool alpha : {false, true}) {
                    Combine combine = ReadCombine(config.tev[i], alpha, i == 0, lit, constant);
                    if (combine.op == DotColorAlpha) {
                        return false; // Its color and its alpha can't be followed apart.
                    }
                    bool numbers = true;
                    for (u32 k = 0; k < 3; ++k) {
                        if (TakesSource(combine.op, k)) {
                            combine.operands[k] =
                                Resolve(combine.operands[k], alpha, previous, buffer);
                            numbers &= combine.operands[k].kind == Operand::Kind::Number;
                        }
                    }
                    Operand& out = now[alpha ? 1 : 0];
                    const Operand& only = combine.operands[0];
                    if (numbers) {
                        out.numbers = WorkOut(combine);
                        for (u32 k = 0; k < 3 && !fs; ++k) {
                            out.numbers[k] = AnyNumber(7 + i * 2 + (alpha ? 1 : 0), k);
                        }
                    } else if (combine.op == 0 && only.IsOwn() && !only.inverted &&
                               combine.times == 1.0f &&
                               (IsStep(only) || only.source == PrimaryColor)) {
                        out = only; // Whole steps already
                    } else {
                        out.kind = Operand::Kind::Step;
                        out.step = static_cast<u8>(Add(combine, i, alpha));
                    }
                }
                previous = now;
            }
            buffer = next_buffer;
            for (u32 group = 0; group < 2 && i < 4; ++group) {
                if ((config.tex[2] >> (i + group * 4) & 1) != 0) {
                    next_buffer[group] = previous[group];
                }
            }
        }
        for (u32 group = 0; group < 2; ++group) {
            if (IsStep(previous[group])) {
                result[group] = previous[group].step;
            } else {
                Combine combine;
                combine.operands[0] = previous[group];
                result[group] = Add(combine, active, group == 1);
            }
        }
        return true;
    }

    /// The steps that matter
    bool Follow(const GLSL::UberFSConfigData& config, const FSUniformData* fs) {
        if (!Read(config, fs)) {
            return false;
        }
        FindUsed();
        JoinSums();
        return true;
    }

    void FindUsed() {
        steps[result[0]].uses = 1;
        steps[result[1]].uses = 1;
        for (std::size_t i = steps.size(); i-- > 0;) {
            const Step& step = steps[i];
            for (u32 k = 0; k < 3 && step.uses != 0; ++k) {
                if (TakesSource(step.combine.op, k) && IsStep(step.combine.operands[k])) {
                    ++steps[step.combine.operands[k].step].uses;
                }
            }
        }
    }

    /// Steps that only add numbers to another's result, or take it from one, become a part of
    /// that one: whole steps stay whole, so it doesn't matter when it's rounded.
    void JoinSums() {
        for (u32 i = 0; i < steps.size(); ++i) {
            Step& step = steps[i];
            const Combine& combine = step.combine;
            if (step.uses == 0 || (combine.op != 0 && combine.op != 2 && combine.op != 5)) {
                continue;
            }
            u32 from = NoStep;
            f32 sign = 1.0f;
            std::array<f32, 3> sum{};
            // Whatever the numbers are, from 0 to 1
            f32 least = 0.0f;
            f32 most = 0.0f;
            bool fits = true;
            for (u32 k = 0; k < (combine.op == 0 ? 1u : 2u); ++k) {
                const Operand& operand = combine.operands[k];
                const f32 operand_sign = k == 1 && combine.op == 5 ? -1.0f : 1.0f;
                if (operand.kind == Operand::Kind::Number) {
                    for (u32 c = 0; c < 3; ++c) {
                        sum[c] += operand_sign * operand.numbers[c];
                    }
                    (operand_sign > 0.0f ? most : least) += operand_sign;
                } else if (IsStep(operand) && operand.IsOwn() && from == NoStep &&
                           steps[operand.step].alpha == step.alpha) {
                    from = operand.step;
                    sign = operand.inverted ? -operand_sign : operand_sign;
                    const f32 start = operand.inverted ? operand_sign : 0.0f;
                    least += start;
                    most += start;
                    for (f32& number : sum) {
                        number += start;
                    }
                } else {
                    fits = false;
                }
            }
            if (!fits || from == NoStep || steps[from].uses != 1) {
                continue;
            }
            Step& before = steps[from];
            // It was limited in between. That has to come to the same without it.
            if (sign > 0.0f ? (before.above && least < 0.0f) || (before.below && most > 0.0f)
                            : (before.below && least < 1.0f) || (before.above && most > 1.0f)) {
                continue;
            }
            // What's added only stays exact enough if nothing is multiplied with it.
            const f32 times = combine.times;
            const bool only_times = combine.op == 0 && sign > 0.0f && !before.adds;
            if (!only_times && std::abs(before.combine.times * times) != 1.0f) {
                continue;
            }
            before.adds |= !only_times;
            before.combine.times *= sign * times;
            for (u32 k = 0; k < 3; ++k) {
                before.combine.add[k] = (before.combine.add[k] * sign + sum[k]) * times;
            }
            const bool was_above = sign > 0.0f ? before.above : before.below;
            const bool was_below = sign > 0.0f ? before.below : before.above;
            const f32 highest = sign > 0.0f ? 1.0f + most : most;
            const f32 lowest = sign > 0.0f ? least : least - 1.0f;
            before.above = was_above || highest * times > 1.0f;
            before.below = was_below || lowest < 0.0f;
            before.uses = std::exchange(step.uses, 0);
            for (u32 later = i + 1; later < steps.size(); ++later) {
                for (Operand& operand : steps[later].combine.operands) {
                    if (IsStep(operand) && operand.step == i) {
                        operand.step = static_cast<u8>(from);
                    }
                }
            }
            for (u32& which : result) {
                which = which == i ? from : which;
            }
        }
    }

    /// The step whose result is there when one at that place begins
    u32 LastBefore(u32 place, bool alpha) const {
        while (place-- > 0) {
            if (const u32 step = placed[place][alpha ? 1 : 0]; step != NoStep) {
                return step;
            }
        }
        return NoStep;
    }

    /// Puts each step in its place, a color and an alpha next to each other.
    /// @param early As early as what it takes is there. Otherwise in the order of the stages.
    bool PlaceSteps(bool early) {
        std::array<u32, 2> next{};
        u32 stage = NoStep;
        count = 0;
        placed.fill({NoStep, NoStep});
        // (Joined steps have the place of the first of them.)
        for (u32 i = 0; i < steps.size(); ++i) {
            Step& step = steps[i];
            if (step.uses == 0) {
                continue;
            }
            if (early) {
                step.place = next[step.alpha ? 1 : 0];
                for (u32 k = 0; k < 3; ++k) {
                    const Operand& operand = step.combine.operands[k];
                    if (TakesSource(step.combine.op, k) && IsStep(operand)) {
                        step.place = std::max(step.place, steps[operand.step].place + 1);
                    }
                }
                next[step.alpha ? 1 : 0] = step.place + 1;
                count = std::max(count, step.place + 1);
            } else {
                count += step.stage != stage ? 1 : 0;
                stage = step.stage;
                step.place = count - 1;
            }
            if (count > placed.size()) {
                return false;
            }
            placed[step.place][step.alpha ? 1 : 0] = i;
        }
        if (LastBefore(count, false) != result[0] ||
            LastBefore(count, true) != result[1]) {
            return false;
        }
        // What isn't there anymore has to be in the buffer.
        saves = {};
        for (const Step& step : steps) {
            for (u32 k = 0; k < 3 && step.uses != 0; ++k) {
                const Operand& operand = step.combine.operands[k];
                if (!TakesSource(step.combine.op, k) || !IsStep(operand)) {
                    continue;
                }
                const Step& from = steps[operand.step];
                if (LastBefore(step.place, from.alpha) != operand.step) {
                    saves[from.place][from.alpha ? 1 : 0] = true;
                }
            }
        }
        for (const Step& step : steps) {
            for (u32 k = 0; k < 3 && step.uses != 0; ++k) {
                const Operand& operand = step.combine.operands[k];
                if (!TakesSource(step.combine.op, k) || !IsStep(operand)) {
                    continue;
                }
                const Step& from = steps[operand.step];
                for (u32 place = from.place + 1;
                     place < step.place && LastBefore(step.place, from.alpha) != operand.step;
                     ++place) {
                    if (saves[place][from.alpha ? 1 : 0]) {
                        return false;
                    }
                }
            }
        }
        return true;
    }

    /// Whether a step only adds numbers to a source or a step, or takes it from one
    static bool OnlyAdds(const Combine& combine) {
        return combine.op == 0 || combine.op == 2 || combine.op == 5;
    }

    /// Its input, if all that a step takes is one color
    static std::optional<Operand> OnlyInput(const Combine& combine) {
        std::optional<Operand> out;
        for (u32 k = 0; k < 3; ++k) {
            const Operand& operand = combine.operands[k];
            if (!TakesSource(combine.op, k) || operand.kind == Operand::Kind::Number) {
                continue;
            }
            if (!operand.IsOwn() || (out && (out->kind != operand.kind ||
                                             out->source != operand.source ||
                                             out->step != operand.step))) {
                return std::nullopt;
            }
            out = operand;
        }
        return out;
    }

    bool Curves(std::array<UberStage, 6>& out) const {
        const Combine& sum = steps[result[0]].combine;
        const Combine& alpha = steps[result[1]].combine;
        if (sum.op != 2 || alpha.op != 0 || alpha.operands[0].kind != Operand::Kind::Number) {
            return false;
        }
        const auto numbers = [](Combine combine, UberStage& stage) {
            for (Operand& operand : combine.operands) {
                if (operand.kind != Operand::Kind::Number) {
                    operand.kind = Operand::Kind::Source;
                    operand.source = Previous;
                }
            }
            constexpr u32 None = StageForm::NoSlot;
            const auto form = FormOf({combine, Combine{}});
            return form && form->Write({0, None, None, None}, false, stage);
        };
        out = {};
        for (u32 i = 0; i < 2; ++i) {
            const Operand& operand = sum.operands[i];
            if (!IsStep(operand) || !operand.IsOwn() || operand.inverted ||
                steps[operand.step].alpha) {
                return false;
            }
            Combine first = steps[operand.step].combine;
            Combine then;
            then.operands[0].kind = Operand::Kind::Source;
            if (const auto input = OnlyInput(first); input && IsStep(*input)) {
                then = std::exchange(first, steps[input->step].combine);
            }
            const auto input = OnlyInput(first);
            if (!OnlyAdds(first) || !input || input->kind != Operand::Kind::Source ||
                input->source != Texture0 || !numbers(first, out[i * 2]) ||
                !numbers(then, out[i * 2 + 1])) {
                return false;
            }
            out[i * 2].y.fill(first.times);
            std::copy_n(first.add.begin(), 3, out[i * 2].w.begin());
        }
        out[4].x.fill(sum.times);
        std::copy_n(sum.add.begin(), 3, out[4].start.begin());
        out[4].start[3] = alpha.operands[0].numbers[0];
        return true;
    }

    StepList List() const {
        StepList out;
        out.saves = saves;
        for (u32 place = 0; place < count; ++place) {
            std::array<Combine, 2>& stage = out.steps.emplace_back();
            for (u32 group = 0; group < 2; ++group) {
                Combine& combine = stage[group];
                if (placed[place][group] == NoStep) {
                    // Without a step of its own there it's handed on.
                    if (LastBefore(place, group == 1) != NoStep) {
                        combine.operands[0].kind = Operand::Kind::Source;
                        combine.operands[0].source = Previous;
                    }
                    continue;
                }
                combine = steps[placed[place][group]].combine;
                for (u32 k = 0; k < 3; ++k) {
                    Operand& operand = combine.operands[k];
                    if (!TakesSource(combine.op, k) || operand.kind == Operand::Kind::Number) {
                        continue;
                    }
                    if (IsStep(operand)) {
                        const bool there =
                            LastBefore(place, steps[operand.step].alpha) == operand.step;
                        operand.kind = Operand::Kind::Source;
                        operand.source = there ? Previous : PreviousBuffer;
                        out.last_read = there ? out.last_read : place;
                    }
                    out.sources |= 1u << operand.source;
                }
            }
        }
        return out;
    }
};

} // namespace Pica::Shader::Generator::MSL::Recipes
