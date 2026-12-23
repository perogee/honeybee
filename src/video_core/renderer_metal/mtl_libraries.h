// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#pragma once

#include <cstdlib>
#include <string>
#include <string_view>
#include <vector>
#include "common/common_types.h"
#include "video_core/shader/generator/glsl_fs_uber_shader_gen.h"
#include "video_core/shader/generator/msl_shader_gen.h"
#include "video_core/shader/generator/profile.h"

/**
 * The shader libraries Metal needs from the start. The build compiles them ahead of time (see
 * tools/metal-libraries), and the app loads those when their source still matches.
 */
namespace Metal::Libraries {

/// What MoltenVK told the Vulkan backend about these GPUs, so both draw the same.
inline Pica::Shader::Profile MakeProfile() {
    return Pica::Shader::Profile{
        .has_separable_shaders = true,
        .has_clip_planes = true,
        .has_geometry_shader = false,
        .has_custom_border_color = false,
        .has_fragment_shader_interlock = true,
        .has_fragment_shader_barycentric = true,
        .has_only_barycentric_coordinates = true,
        .has_blend_minmax_factor = false,
        .has_minus_one_to_one_range = false,
        .has_logic_op = false,
        .has_vertex_depth_range = true,
        .has_hardware_scissor = true,
        .is_vulkan = true,
    };
}

constexpr u32 NumVariants = static_cast<u32>(Pica::Shader::Generator::GLSL::UberVariant::Count);
/// Every variant with and without self-blending, then General without a depth output (both),
/// then shadow rendering, then the lean lit ones (SIMPLE_LIGHTING): Lean and Opaque, with and
/// without self-blending.
constexpr u32 ShadowUbershader = NumVariants * 2 + 2;
constexpr u32 SimpleUbershaderBase = NumVariants * 2 + 3;
/// Split stages (measuring only): the lighting step, full and lean; then the second step for Lean
/// and Opaque, with and without self-blending.
constexpr u32 SplitLightUbershader = SimpleUbershaderBase + 4;
constexpr u32 SplitLightSimpleUbershader = SplitLightUbershader + 1;
constexpr u32 SplitTevBase = SplitLightUbershader + 2;
constexpr u32 NumUbershaders = SplitTevBase + 4;

/// The lean lit ubershader for Lean (else Opaque), with or without self-blending.
constexpr u32 SimpleUbershader(bool opaque, bool self_blend) {
    return SimpleUbershaderBase + (opaque ? 2 : 0) + (self_blend ? 1 : 0);
}

constexpr u32 SplitTevUbershader(bool opaque, bool self_blend) {
    return SplitTevBase + (opaque ? 2 : 0) + (self_blend ? 1 : 0);
}

/// Whether an ubershader blends with what's there (needs a color target).
constexpr bool UbershaderSelfBlends(u32 index) {
    if (index >= SplitTevBase) {
        return ((index - SplitTevBase) & 1) != 0;
    }
    if (index >= SplitLightUbershader) {
        return false;
    }
    if (index >= SimpleUbershaderBase) {
        return ((index - SimpleUbershaderBase) & 1) != 0;
    }
    return index % 2 == 1 && index < NumVariants * 2 + 2;
}

/// Split stages need two more color targets in every game pass, kept in tile memory only.
inline bool SplitStages() {
    static const bool on = [] {
        const char* value = std::getenv("HONEYBEE_METAL_SPLIT");
        return value && *value == '1';
    }();
    return on;
}

inline std::string Ubershader(const Pica::Shader::Profile& profile, u32 index) {
    using Pica::Shader::Generator::GLSL::UberVariant;
    if (index >= SplitTevBase) {
        const u32 tev = index - SplitTevBase;
        return Pica::Shader::Generator::MSL::GenerateUberFragmentShader(
            profile, tev >= 2 ? UberVariant::Opaque : UberVariant::Lean, (tev & 1) != 0, false,
            true, false, false, 2);
    }
    if (index >= SplitLightUbershader) {
        return Pica::Shader::Generator::MSL::GenerateUberFragmentShader(
            profile, UberVariant::Opaque, false, false, false, false,
            index == SplitLightSimpleUbershader, 1);
    }
    if (index >= SimpleUbershaderBase) {
        const u32 simple = index - SimpleUbershaderBase;
        return Pica::Shader::Generator::MSL::GenerateUberFragmentShader(
            profile, simple >= 2 ? UberVariant::Opaque : UberVariant::Lean, (simple & 1) != 0,
            false, true, false, true);
    }
    const bool depth_output = index < NumVariants * 2;
    return Pica::Shader::Generator::MSL::GenerateUberFragmentShader(
        profile, depth_output ? static_cast<UberVariant>(index / 2) : UberVariant::General,
        (index & 1) != 0, false, depth_output, index == ShadowUbershader);
}

/// Bloom's libraries: one per variant, configuration in function constants, no self-blending;
/// then General with a depth output (W-buffer and gas fog); then the lean lit Lean and Opaque.
constexpr u32 BloomDepthLibrary = NumVariants;
constexpr u32 BloomSimpleLean = NumVariants + 1;
constexpr u32 BloomSimpleOpaque = NumVariants + 2;
constexpr u32 NumBloomLibraries = NumVariants + 3;

inline std::string BloomLibrary(const Pica::Shader::Profile& profile, u32 variant) {
    using Pica::Shader::Generator::GLSL::UberVariant;
    if (variant == BloomSimpleLean || variant == BloomSimpleOpaque) {
        return Pica::Shader::Generator::MSL::GenerateUberFragmentShader(
            profile, variant == BloomSimpleOpaque ? UberVariant::Opaque : UberVariant::Lean,
            false, true, true, false, true);
    }
    const bool depth_output = variant == BloomDepthLibrary;
    return Pica::Shader::Generator::MSL::GenerateUberFragmentShader(
        profile, depth_output ? UberVariant::General : static_cast<UberVariant>(variant), false,
        true, depth_output);
}

/// The name of Jelly's interpreter library for its options.
inline std::string JellyLibrary(bool inputs, bool select) {
    return std::string{"vs_jelly"} + (inputs ? "_i" : "") + (select ? "_s" : "");
}

struct Library {
    std::string name;
    std::string source;
};

/// All of them, with the names of their files.
inline std::vector<Library> All(const Pica::Shader::Profile& profile) {
    std::vector<Library> out;
    out.push_back({"vs_trivial", Pica::Shader::Generator::MSL::GenerateTrivialVertexShader()});
    out.push_back(
        {"vs_interpreter", Pica::Shader::Generator::MSL::GenerateVertexInterpreterShader()});
    for (const bool inputs : {false, true}) {
        for (const bool select : {false, true}) {
            out.push_back({JellyLibrary(inputs, select),
                           Pica::Shader::Generator::MSL::GenerateVertexInterpreterShader(
                               true, inputs, select)});
        }
    }
    for (u32 i = 0; i < NumUbershaders; ++i) {
        out.push_back({"uber_" + std::to_string(i), Ubershader(profile, i)});
    }
    for (u32 v = 0; v < NumBloomLibraries; ++v) {
        out.push_back({"bloom_" + std::to_string(v), BloomLibrary(profile, v)});
    }
    return out;
}

/// Names a source, so the app can tell whether a prebuilt library was made from it.
inline u64 SourceHash(std::string_view source) {
    u64 hash = 0xcbf29ce484222325ULL; // FNV-1a
    for (const char c : source) {
        hash = (hash ^ static_cast<u8>(c)) * 0x100000001b3ULL;
    }
    return hash;
}

} // namespace Metal::Libraries
