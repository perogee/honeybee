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
 * What makes them different from each other is what each step reads and, where that isn't all, how
 * it's combined. All the rest is numbers (UberStage). No step asks for its settings, or reads or
 * works out anything a draw has no use for.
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

/// One of a step's inputs
struct Input {
    u8 source = NumSources; ///< None: only a number
    u8 part = 0;            ///< As Recipes::Operand has it

    auto operator<=>(const Input&) const = default;
};

struct Step {
    u32 sources = 0; ///< A bit for each
    /// Not a sum of up to three sources and their products, but an operation of its own for the
    /// color and one for the alpha, with these inputs
    bool fixed = false;
    std::array<u8, 2> ops{};
    std::array<std::array<Input, 3>, 2> inputs{};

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
    /// Like "V0_P". Fixed steps have an x, then the operation and the inputs of the color, a y and
    /// those of the alpha.
    std::string Name() const;
};

/// The parts of a texture that take the place of its own, as Recipes::Operand has them
struct TextureParts {
    u8 color = 0; ///< One for all three colors
    u8 alpha = 0;

    auto operator<=>(const TextureParts&) const = default;
};

/// How textures 0 to 2 have to be bound for a configuration's mini shader. If all of its steps take
/// the same parts of a texture, a view of it has those in place already, and the steps are the
/// usual ones.
std::array<TextureParts, 3> RearrangedTextures(const GLSL::UberFSConfigData& config);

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
/// @param light_blocks Lit ones call a block for their lights, from a table with all of them
///                     (Binding::LightBlocks, in the order of LightKinds), instead of having the
///                     lighting in them.
std::string Generate(const Profile& profile, const Finish& finish, const std::vector<Mini>& minis,
                     bool light_blocks = false);

/// What makes a block for lights different from the others: the tables any of its lights reads
enum LightPart : u32 {
    LightDistance = 1 << 0,
    LightSpot = 1 << 1,
    LightFresnel = 1 << 2,
    LightSpecular = 1 << 3, ///< Those after it are only there with it.
    LightD0 = 1 << 4,
    LightD1 = 1 << 5,
    LightRed = 1 << 6,    ///< One reflection table for all three colors
    LightColors = 1 << 7, ///< One for each; asks which ones there are
    /// Alone: asks for everything. For tables read by something they usually aren't.
    LightAsks = 1 << 8,
    LightGeometry = 1 << 9, ///< With LightSpecular: a light's geometry factors
};

/// All the kinds there can be, each a sum of LightParts
const std::vector<u32>& LightKinds();

/// The place in LightKinds of the one a draw needs
/// @param config The configuration as PrepareUberDraw leaves it. The shaders have the place in its
///               light[3][3].
u32 FindLights(const GLSL::UberFSConfigData& config, const UberDraw& draw);

/// One library with a block for each of these kinds, each a function with its name
std::string GenerateLights(const Profile& profile, const std::vector<u32>& kinds);

std::string LightName(u32 kind);

/// The code of a mini shader's steps, from previous, buffer_color and its sources by their names
std::string StepsCode(const Mini& mini, std::string_view stages);

} // namespace Pica::Shader::Generator::MSL::Pollen
