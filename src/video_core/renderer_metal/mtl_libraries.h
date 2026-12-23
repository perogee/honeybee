// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#pragma once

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
/// then shadow rendering.
constexpr u32 NumUbershaders = NumVariants * 2 + 3;
constexpr u32 ShadowUbershader = NumVariants * 2 + 2;

inline std::string Ubershader(const Pica::Shader::Profile& profile, u32 index) {
    using Pica::Shader::Generator::GLSL::UberVariant;
    const bool depth_output = index < NumVariants * 2;
    return Pica::Shader::Generator::MSL::GenerateUberFragmentShader(
        profile, depth_output ? static_cast<UberVariant>(index / 2) : UberVariant::General,
        (index & 1) != 0, false, depth_output, index == ShadowUbershader);
}

/// Bloom's libraries: one per variant, configuration in function constants, no self-blending;
/// then General with a depth output (W-buffer and gas fog).
constexpr u32 NumBloomLibraries = NumVariants + 1;
constexpr u32 BloomDepthLibrary = NumVariants;

inline std::string BloomLibrary(const Pica::Shader::Profile& profile, u32 variant) {
    using Pica::Shader::Generator::GLSL::UberVariant;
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
