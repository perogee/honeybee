// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#pragma once

#include <array>
#include <optional>
#include <string>
#include <string_view>
#include <vector>
#include "video_core/shader/generator/msl_shader_gen.h"

/**
 * Pollen: small shaders made ahead of time that between them do all the PICA's color stages can.
 * What makes them different from each other is only what each step reads. All the rest is numbers
 * (UberStage), and no step reads or works out anything a draw has no use for.
 */
namespace Pica::Shader::Generator::MSL::Pollen {

/// What a step can read, in the order the shaders have them
enum Source : u32 {
    VertexColor,
    DiffuseLight,
    SpecularLight,
    Texture0,
    Texture1,
    Texture2,
    ProceduralTexture,
    Buffer,   ///< What an earlier step saved
    Previous, ///< What the step before hands on
    NumSources,
};

struct Step {
    u32 sources = 0; ///< A bit for each
    /// Three inputs with their settings, instead of a sum of up to three sources and their products
    bool any = false;

    auto operator<=>(const Step&) const = default;
};

struct Mini {
    u32 count = 0;
    /// Steps read what was in the buffer before the last one saved, as the PICA's stages do.
    /// Otherwise the steps are in an order where that doesn't matter.
    bool delayed = false;
    std::array<Step, 6> steps{};

    auto operator<=>(const Mini&) const = default;

    /// All that its steps read
    u32 Sources() const;
    /// Whether this one can draw whatever other can
    bool Covers(const Mini& other) const;
    /// Like "V0_P", with a + after steps that are any
    std::string Name() const;
};

/// The one that does just what a configuration's color stages come to. There is one for all.
Mini Find(const GLSL::UberFSConfigData& config);

/// The numbers for a draw. Nothing if the mini shader doesn't cover the configuration.
std::optional<std::array<UberStage, 6>> Numbers(const Mini& mini,
                                                const GLSL::UberFSConfigData& config,
                                                const FSUniformData& fs);

/// Everything about a shader besides its color stages: what there is before and after them
struct Finish {
    /// Without lights, fog or anything rare: a textured layer (IsSimpleLayer)
    bool simple = false;
    bool opaque = false;     ///< No alpha test, scissor or blending
    bool lit = false;
    u32 light_tier = 0;      ///< If lit, LightsTier
    bool everything = false; ///< Shadow cubes, procedural textures, gas
    bool depth_output = false;
    bool self_blend = false;
    bool shadow = false; ///< Draws into a shadow map

    auto operator<=>(const Finish&) const = default;

    std::string Name() const;
};

/// @param reads_color It has to blend by itself, with the color that's there already.
/// @param has_depth There's a depth buffer.
Finish FindFinish(const GLSL::UberFSConfigData& config, const Profile& profile, bool reads_color,
                  bool has_depth);

/// One library with all of these shaders for a finish, each a function with its name
std::string Generate(const Profile& profile, const Finish& finish, const std::vector<Mini>& minis);

/// The code of a mini shader's steps, from previous, buffer_color and its sources by their names
std::string StepsCode(const Mini& mini, std::string_view stages);

/// The functions StepsCode needs, besides the ubershaders' own
std::string_view Helpers();

} // namespace Pica::Shader::Generator::MSL::Pollen
