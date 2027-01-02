// Copyright 2026 Honeybee Emulator Project
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#pragma once

#include <array>
#include <string>
#include "common/common_types.h"
#include "video_core/shader/generator/pica_fs_config.h"
#include "video_core/shader/generator/profile.h"

namespace Pica::Shader::Generator::GLSL {

/**
 * Runtime copy of an FSConfig, laid out for a std140 uniform block, which the fragment
 * ubershader interprets instead of having the configuration baked in. Every member is a
 * 16-byte vector so the C++ and GLSL layouts trivially agree.
 */
struct UberFSConfigData {
    std::array<std::array<u32, 4>, 6> tev;   // sources, modifiers, ops, scales
    std::array<s32, 4> fb;                   // alpha_test_func, scissor_mode, w_buffer, logic_op
    std::array<s32, 4> tex;                  // tex0_type, tex2_coord1, combiner_buf_input, fog
    std::array<s32, 4> tex2;                 // fog_flip, border_mask, proctex_enable, texel_mask
    std::array<std::array<s32, 4>, 4> light; // see PackUberFSConfig
    std::array<std::array<s32, 4>, 7> lut;   // enabled, abs_input, input, 0 (d0 d1 sp fr rr rg rb)
    std::array<std::array<f32, 4>, 2> lut_scale; // d0 d1 sp fr | rr rg rb -
    std::array<std::array<s32, 4>, 8> lights;    // num, directional, two_sided_diffuse, flags
    std::array<std::array<s32, 4>, 4> proctex;   // see PackUberFSConfig
    std::array<f32, 4> proctex_lod; // lod_min, lod_max; Metal: halvings, log2 of a block's width
    std::array<s32, 4> fb2;                      // shadow_rendering, shadow_orthographic,
                                                 // blend state (PackSelfBlendState), tev stages

    bool operator==(const UberFSConfigData&) const = default;
};
static_assert(sizeof(UberFSConfigData) == 36 * 16);
static_assert(std::is_trivially_copyable_v<UberFSConfigData>);

/**
 * Blend state for the self-blending ubershader: blend factors and equations (as in the PICA
 * registers packed by BlendingState) in bits 0-21, logic op in 22-25, color write mask in 26-29,
 * blend enable in 30.
 */
constexpr s32 PackSelfBlendState(u32 factors, u32 logic_op, u32 write_mask, bool blend_enable) {
    return static_cast<s32>((factors & 0x3FFFFF) | (logic_op & 0xF) << 22 |
                            (write_mask & 0xF) << 26 | (blend_enable ? 1u << 30 : 0u));
}

/**
 * Returns true when the ubershader can render the given configuration identically to the
 * specialized shader. Rare features (shadows, custom normals, emulated blending) are excluded.
 */
bool IsUberShaderCompatible(const FSConfig& config, const UserConfig& user, const Profile& profile);

/**
 * Short reason why IsUberShaderCompatible rejects a configuration, or nullptr if it does not.
 * @param self_blend The ubershader does its own blending, so it covers every blend mode.
 */
const char* UberShaderIncompatibility(const FSConfig& config, const UserConfig& user,
                                      const Profile& profile, bool self_blend = false);

/// Converts a (profile-adjusted) fragment configuration to its ubershader uniform representation.
void PackUberFSConfig(const FSConfig& config, const Profile& profile, UberFSConfigData& out);

/**
 * Versions of the self-blending ubershader. The GPU can skip hidden pixels when the shader leaves
 * the depth alone, and shade each visible one only once when it doesn't discard or blend either.
 * The compiler also needs fewer registers without the rare features and the lighting.
 */
enum class UberVariant : u32 {
    General = 0, ///< Covers everything
    Lean,        ///< No w-buffering, shadow rendering, shadow cubes or procedural textures
    LeanUnlit,   ///< Nor lighting
    Opaque,      ///< Like Lean, without an alpha test, scissor or blending
    OpaqueUnlit, ///< Nor lighting
    Count,
};

/// Returns the cheapest variant for a configuration.
UberVariant GetUberVariant(const UberFSConfigData& config, const Profile& profile,
                           bool reads_destination);

/**
 * Generates the Vulkan GLSL source of the fragment ubershader.
 * @param allow_barycentric Use per-vertex (barycentric) inputs for quaternion interpolation when
 *                          the profile supports them.
 * @param self_blend Blend, apply the logic op and mask the output in the shader, reading the
 *                   current pixel as an input attachment (set 2, binding 2). The pipeline then
 *                   needs no blend state at all.
 * @param use_constants Take the configuration from specialization constants instead of the uniform
 *                      buffer: constant N is word N of UberFSConfigData. The compiler then makes a
 *                      shader for one configuration, without reading any new source code.
 */
std::string GenerateUberFragmentShader(const Profile& profile, bool allow_barycentric = true,
                                       bool self_blend = false,
                                       UberVariant variant = UberVariant::General,
                                       bool use_constants = false);

} // namespace Pica::Shader::Generator::GLSL
