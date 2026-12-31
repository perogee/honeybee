// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#pragma once

#include <algorithm>
#include <array>
#include <string>
#include <string_view>
#include <utility>
#include <vector>
#include "common/common_types.h"
#include "video_core/renderer_metal/mtl_helper_shaders.h"
#include "video_core/renderer_metal/mtl_screen_shaders.h"
#include "video_core/shader/generator/glsl_fs_uber_shader_gen.h"
#include "video_core/shader/generator/msl_pollen.h"
#include "video_core/shader/generator/msl_shader_gen.h"
#include "video_core/shader/generator/profile.h"

/**
 * The shader libraries Metal needs from the start. The build compiles them ahead of time (see
 * tools/metal-libraries), and the app loads those when their source still matches.
 */
namespace Metal::Libraries {

/// What these GPUs can do.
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
/// then shadow rendering; then the lean lit tiers 1-3 (MSL::UberLightingTier), each Lean and Opaque
/// with and without self-blending; then ready stages (unlit Lean and Opaque, both); then, for the
/// W-buffer, with a depth output: the lean lit tiers again, and Lean and Opaque unlit; then plain
/// layers (MSL::GetLayer), without and with self-blending; then the shapes of layers, each with and
/// without tests.
constexpr u32 ShadowUbershader = NumVariants * 2 + 2;
constexpr u32 TierUbershaderBase = NumVariants * 2 + 3;
constexpr u32 CombinerUbershaderBase = TierUbershaderBase + 12;
constexpr u32 DepthTierUbershaderBase = CombinerUbershaderBase + 4;
constexpr u32 DepthUnlitUbershaderBase = DepthTierUbershaderBase + 12;
constexpr u32 PlainUbershaderBase = DepthUnlitUbershaderBase + 4;
constexpr u32 ShapeUbershaderBase = PlainUbershaderBase + 2;
constexpr u32 NumUbershaders =
    ShapeUbershaderBase + Pica::Shader::Generator::MSL::NumLayerShapes * 2;

/// The lean lit ubershader of a tier (1-3) for Lean (else Opaque), with or without self-blending.
constexpr u32 TierUbershader(u32 tier, bool opaque, bool self_blend) {
    return TierUbershaderBase + (tier - 1) * 4 + (opaque ? 2 : 0) + (self_blend ? 1 : 0);
}

/// The ubershader with only ready stages for unlit Lean (else Opaque), with or without
/// self-blending.
constexpr u32 CombinerUbershader(bool opaque, bool self_blend) {
    return CombinerUbershaderBase + (opaque ? 2 : 0) + (self_blend ? 1 : 0);
}

/// The lean lit ubershader of a tier that writes the depth (for the W-buffer).
constexpr u32 DepthTierUbershader(u32 tier, bool opaque, bool self_blend) {
    return DepthTierUbershaderBase + (tier - 1) * 4 + (opaque ? 2 : 0) + (self_blend ? 1 : 0);
}

/// The lean unlit ubershader that writes the depth (for the W-buffer), with only ready stages.
constexpr u32 DepthUnlitUbershader(bool opaque, bool self_blend) {
    return DepthUnlitUbershaderBase + (opaque ? 2 : 0) + (self_blend ? 1 : 0);
}

/// The ubershader for a shape of layers. (None blends itself.)
constexpr u32 ShapeUbershader(u32 shape, bool opaque) {
    return ShapeUbershaderBase + shape * 2 + (opaque ? 1 : 0);
}

/// What a pixel costs with the ubershader for a shape of layers, as a share of the wide ones'
constexpr double ShapeShare(u32 shape) {
    constexpr std::array<double, Pica::Shader::Generator::MSL::NumLayerShapes> shares{
        0.2, 0.2, 0.3, 0.35, 0.3, 0.4, 0.4, 0.5, 0.5, 0.8, 0.8, 1.0};
    return shares[shape];
}

/// Whether an ubershader is for layers of a shape that may have an alpha or scissor test.
constexpr bool IsOpenShape(u32 index) {
    return index >= ShapeUbershaderBase && (index - ShapeUbershaderBase) % 2 == 0;
}

/// Whether an ubershader writes the depth (and so needs a depth buffer).
constexpr bool UbershaderWritesDepth(u32 index) {
    if (index >= PlainUbershaderBase) {
        return false;
    }
    return index < 2 || index >= DepthTierUbershaderBase;
}

/// Whether an ubershader's stencil test comes first: it never discards or writes the depth.
constexpr bool UbershaderTestsFirst(u32 index) {
    using Pica::Shader::Generator::GLSL::UberVariant;
    if (UbershaderWritesDepth(index)) {
        return false;
    }
    if (index >= PlainUbershaderBase) {
        return !IsOpenShape(index);
    }
    if (index >= TierUbershaderBase) {
        return index < DepthTierUbershaderBase && (index - TierUbershaderBase) % 4 >= 2;
    }
    const auto variant = static_cast<UberVariant>(index / 2);
    return variant == UberVariant::Opaque || variant == UberVariant::OpaqueUnlit;
}

/// Whether an ubershader blends with what's there (needs a color target).
constexpr bool UbershaderSelfBlends(u32 index) {
    if (index >= ShapeUbershaderBase) {
        return false;
    }
    if (index >= TierUbershaderBase) {
        return ((index - TierUbershaderBase) & 1) != 0;
    }
    return index % 2 == 1 && index < NumVariants * 2 + 2;
}

inline std::string Ubershader(const Pica::Shader::Profile& profile, u32 index) {
    using Pica::Shader::Generator::GLSL::UberVariant;
    if (index >= CombinerUbershaderBase && index < DepthTierUbershaderBase) {
        return Pica::Shader::Generator::MSL::GenerateUberFragmentShader(
            profile,
            index - CombinerUbershaderBase >= 2 ? UberVariant::OpaqueUnlit : UberVariant::LeanUnlit,
            UbershaderSelfBlends(index), false, false, false, 0, true);
    }
    if (index >= PlainUbershaderBase) {
        using namespace Pica::Shader::Generator::MSL;
        Layer layer{.kind = LayerKind::Plain};
        if (index >= ShapeUbershaderBase) {
            layer = {.kind = LayerKind::Shape,
                     .shape = (index - ShapeUbershaderBase) / 2,
                     .opaque = !IsOpenShape(index)};
        }
        return GenerateUberFragmentShader(profile, UberVariant::LeanUnlit,
                                          UbershaderSelfBlends(index), false, false, false, 0,
                                          false, false, layer);
    }
    if (index >= DepthUnlitUbershaderBase) {
        const u32 sub = index - DepthUnlitUbershaderBase;
        return Pica::Shader::Generator::MSL::GenerateUberFragmentShader(
            profile, sub >= 2 ? UberVariant::OpaqueUnlit : UberVariant::LeanUnlit, (sub & 1) != 0,
            false, true, false, 0, true);
    }
    if (index >= TierUbershaderBase) {
        const bool depth = index >= DepthTierUbershaderBase;
        const u32 offset = index - (depth ? DepthTierUbershaderBase : TierUbershaderBase);
        const u32 sub = offset % 4;
        const u32 tier = offset / 4 + 1;
        return Pica::Shader::Generator::MSL::GenerateUberFragmentShader(
            profile, sub >= 2 ? UberVariant::Opaque : UberVariant::Lean, (sub & 1) != 0, false,
            depth, false, tier);
    }
    // Of the variants with a depth output, only General writes it.
    const bool variant = index < NumVariants * 2;
    return Pica::Shader::Generator::MSL::GenerateUberFragmentShader(
        profile, variant ? static_cast<UberVariant>(index / 2) : UberVariant::General,
        (index & 1) != 0, false, index < 2, index == ShadowUbershader);
}

/// Bloom's libraries: one per variant, configuration in function constants, no self-blending;
/// then General with a depth output (W-buffer and gas fog); then the lean lit tiers 1-2, Lean
/// and Opaque; then simple combiners, unlit Lean; then, for the W-buffer, with a depth output:
/// unlit Lean and the lean lit tiers.
constexpr u32 BloomDepthLibrary = NumVariants;
constexpr u32 BloomTierBase = NumVariants + 1;
constexpr u32 BloomCombinerBase = BloomTierBase + 4;
constexpr u32 BloomLeanDepthBase = BloomCombinerBase + 1;
constexpr u32 NumBloomKinds = BloomLeanDepthBase + 3;
/// Then all of them once more for materials: the scene's settings (MSL::ClearSceneSettings) come
/// from the buffers.
constexpr u32 NumBloomLibraries = NumBloomKinds * 2;

constexpr u32 BloomTierLibrary(u32 tier, bool opaque) {
    return BloomTierBase + (tier - 1) * 2 + (opaque ? 1 : 0);
}

constexpr u32 BloomCombinerLibrary() {
    return BloomCombinerBase;
}

/// The lean library with a depth output for a lighting tier (0 = unlit).
constexpr u32 BloomLeanDepthLibrary(u32 tier) {
    return BloomLeanDepthBase + tier;
}

inline std::string BloomLibrary(const Pica::Shader::Profile& profile, u32 variant) {
    using Pica::Shader::Generator::GLSL::UberVariant;
    const bool material = variant >= NumBloomKinds;
    variant %= NumBloomKinds;
    if (variant >= BloomLeanDepthBase) {
        const u32 tier = variant - BloomLeanDepthBase;
        return Pica::Shader::Generator::MSL::GenerateUberFragmentShader(
            profile, tier != 0 ? UberVariant::Lean : UberVariant::LeanUnlit, false, true, true,
            false, tier, false, material);
    }
    if (variant >= BloomCombinerBase) {
        return Pica::Shader::Generator::MSL::GenerateUberFragmentShader(
            profile, UberVariant::LeanUnlit, false, true, false, false, 0, true, material);
    }
    if (variant >= BloomTierBase) {
        const u32 sub = variant - BloomTierBase;
        return Pica::Shader::Generator::MSL::GenerateUberFragmentShader(
            profile, (sub & 1) != 0 ? UberVariant::Opaque : UberVariant::Lean, false, true, false,
            false, sub / 2 + 1, false, material);
    }
    const bool depth_output = variant == BloomDepthLibrary;
    return Pica::Shader::Generator::MSL::GenerateUberFragmentShader(
        profile, depth_output ? UberVariant::General : static_cast<UberVariant>(variant), false,
        true, depth_output, false, 0, false, material);
}

struct Library {
    std::string name;
    std::string source;
    /// Made with the default options, like MakeLibrary does it, not PipelineCache's.
    bool is_plain = false;
    /// What the app checks instead of the source, if that takes long to write
    std::string key = {};
};

/// All of them, with the names of their files.
inline std::vector<Library> All(const Pica::Shader::Profile& profile) {
    std::vector<Library> out;
    out.push_back({"vs_trivial", Pica::Shader::Generator::MSL::GenerateTrivialVertexShader()});
    out.push_back(
        {"vs_interpreter", Pica::Shader::Generator::MSL::GenerateVertexInterpreterShader()});
    for (u32 i = 0; i < NumUbershaders; ++i) {
        out.push_back({"uber_" + std::to_string(i), Ubershader(profile, i)});
    }
    for (u32 v = 0; v < NumBloomLibraries; ++v) {
        out.push_back({"bloom_" + std::to_string(v), BloomLibrary(profile, v)});
    }
    namespace Pollen = Pica::Shader::Generator::MSL::Pollen;
    const auto& frames = Pollen::Frames();
    for (std::size_t i = 0; i < frames.size(); ++i) {
        out.push_back(
            {"frame_" + std::to_string(i), Pollen::GenerateFrame(profile, frames[i])});
        if (!frames[i].shadow) { // Those have no color.
            out.push_back(
                {"caller_" + std::to_string(i), Pollen::GenerateCaller(profile, frames[i])});
        }
    }
    for (u32 i = 0; i < Pollen::NumBlockParts; ++i) {
        out.push_back({"blocks_" + std::to_string(i),
                       Pollen::GenerateBlocks(profile, Pollen::BlocksOfPart(i)), false,
                       Pollen::BlocksKey(profile, i)});
    }
    out.push_back({"pollen_pieces", Pollen::GeneratePieces(profile)});
    out.push_back(
        {"pollen_lights", Pollen::GenerateLights(profile, Pollen::LightKinds(), true)});
    for (u32 i = 0; i < Pollen::ReadyFinishes().size(); ++i) {
        out.push_back({"ready_" + std::to_string(i), Pollen::GenerateReady(profile, i), false,
                       Pollen::ReadyKey(profile, i)});
    }
    out.push_back({"helpers", HelperShaderSource, true});
    out.push_back({"screens", ScreenShaderSource, true});
    return out;
}

/// The libraries with the vertex functions that pipelines are finished with ahead of time
constexpr std::array<std::string_view, 2> FinishedVertex{"vs_trivial", "vs_interpreter"};

/// The pipelines finished ahead of time come in groups, each in its own file. The build only makes
/// those again whose shaders changed.
constexpr std::array<std::string_view, 8> FinishedGroups{
    "ubershaders", "layers", "unlit", "unlit_depth", "lit", "lit_depth", "everything", "blending"};
constexpr u32 UbershaderGroup = 0;

/// The one for Pollen's ready shaders with a finish
inline u32 FinishedGroup(const Pica::Shader::Generator::MSL::Pollen::Finish& finish) {
    return finish.self_blend   ? 7
           : finish.everything ? 6
           : finish.simple     ? 1
                               : 2 + (finish.lit ? 2 : 0) + (finish.depth_output ? 1 : 0);
}

struct Script {
    std::string text;
    std::vector<std::string> libraries; ///< What it's made of
};

/**
 * What Apple's compiler takes to finish a group's pipelines ahead of time for a GPU: the
 * ubershaders or Pollen's ready shaders, as PipelineCache::DescribePetal describes them. The app
 * only finds those that are described the same way.
 */
inline Script PipelinesScript(u32 group) {
    namespace Pollen = Pica::Shader::Generator::MSL::Pollen;
    struct Fragment {
        std::string library, function;
        bool color, no_color;
    };
    std::vector<Fragment> fragments;
    for (u32 i = 0; i < NumUbershaders && group == UbershaderGroup; ++i) {
        const bool shadow = i == ShadowUbershader;
        fragments.push_back({"uber_" + std::to_string(i), "fs_uber", !shadow,
                             shadow || !UbershaderSelfBlends(i)});
    }
    for (const Pollen::ReadyMini& ready : Pollen::ReadyMinis()) {
        if (FinishedGroup(Pollen::ReadyFinishes()[ready.finish]) != group) {
            continue;
        }
        fragments.push_back({"ready_" + std::to_string(ready.finish), ready.mini.Name(),
                             ready.color, ready.no_color});
    }
    std::vector<std::string> libraries;
    std::string functions;
    const auto add_function = [&](const std::string& library, const std::string& name) {
        if (std::find(libraries.begin(), libraries.end(), library) == libraries.end()) {
            libraries.push_back(library);
        }
        functions += functions.empty() ? "" : ",\n";
        functions += "{\"label\": \"" + library + "." + name + "\", \"name\": \"" + name +
                     "\", \"library\": \"" + library + "\"}";
    };
    for (const std::string_view vertex : FinishedVertex) {
        add_function(std::string{vertex}, "vs_main");
    }
    // RasterizerAccelerated::HardwareVertex
    constexpr std::array<std::pair<const char*, u32>, 8> attributes{
        {{"Float4", 4}, {"Float4", 4}, {"Float2", 2}, {"Float2", 2},
         {"Float2", 2}, {"Float", 1}, {"Float4", 4}, {"Float3", 3}}};
    const u32 buffer = Pica::Shader::Generator::MSL::Binding::VertexBuffers;
    std::string layout = "\"vertex_descriptor\": {\"attributes\": [";
    u32 offset = 0;
    for (const auto& [format, size] : attributes) {
        layout += std::string{offset == 0 ? "" : ", "} + "{\"format\": \"" + format + "\"";
        layout += offset == 0 ? "" : ", \"offset\": " + std::to_string(offset);
        layout += ", \"buffer_index\": " + std::to_string(buffer) + "}";
        offset += size * sizeof(float);
    }
    layout += "], \"layouts\": [";
    for (u32 i = 0; i < buffer; ++i) {
        layout += "{}, ";
    }
    layout += "{\"stride\": " + std::to_string(offset) + "}]}, ";
    std::string pipelines;
    for (const Fragment& fragment : fragments) {
        add_function(fragment.library, fragment.function);
        for (const std::string_view vertex : FinishedVertex) {
            for (const bool color : {true, false}) {
                if (!(color ? fragment.color : fragment.no_color)) {
                    continue;
                }
                pipelines += pipelines.empty() ? "" : ",\n";
                pipelines += "{\"vertex_function_descriptor\": \"fnd:";
                pipelines += vertex;
                pipelines += ".vs_main\", \"fragment_function_descriptor\": \"fnd:" +
                             fragment.library + "." + fragment.function + "\", ";
                pipelines += vertex == FinishedVertex[0] ? layout : "";
                pipelines += "\"input_primitive_topology\": \"Triangle\"";
                pipelines += color ? ", \"color_attachments\": [{\"pixel_format\": "
                                     "\"Unspecialized\", \"write_mask\": \"Unspecialized\", "
                                     "\"blending_state\": \"Unspecialized\"}]}"
                                   : "}";
            }
        }
    }
    std::string paths;
    for (const std::string& library : libraries) {
        paths += paths.empty() ? "" : ",\n";
        paths += "{\"label\": \"" + library + "\", \"path\": \"" + library + ".metallib\"}";
    }
    std::string text =
        "{\"version\": {\"major\": 0, \"minor\": 1, \"sub_minor\": 0},\n"
        "\"generator\": \"MetalFramework\",\n\"libraries\": [\n" +
        paths + "],\n\"function_descriptors\": {\"library_function_descriptors\": [\n" +
        functions + "]},\n\"pipeline_descriptors\": {\"render_pipeline_descriptors\": [\n" +
        pipelines + "]}}\n";
    return {std::move(text), std::move(libraries)};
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
