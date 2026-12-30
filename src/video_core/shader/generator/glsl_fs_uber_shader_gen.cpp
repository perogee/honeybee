// Copyright 2026 Honeybee Emulator Project
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include <algorithm>
#include <fmt/format.h>
#include "common/assert.h"
#include "video_core/pica/regs_lighting.h"
#include "video_core/pica/regs_texturing.h"
#include "video_core/shader/generator/glsl_fs_shader_gen.h"
#include "video_core/shader/generator/glsl_fs_uber_shader_gen.h"

namespace Pica::Shader::Generator::GLSL {

using TevStageConfig = Pica::TexturingRegs::TevStageConfig;
using TextureType = Pica::TexturingRegs::TextureConfig::TextureType;
using LightingSampler = Pica::LightingRegs::LightingSampler;
using LogicOp = Pica::FramebufferRegs::LogicOp;

namespace {

bool IsPassThroughTevStage(const TevStageConfig& stage) {
    return stage.color_op == TevStageConfig::Operation::Replace &&
           stage.alpha_op == TevStageConfig::Operation::Replace &&
           stage.color_source1 == TevStageConfig::Source::Previous &&
           stage.alpha_source1 == TevStageConfig::Source::Previous &&
           stage.color_modifier1 == TevStageConfig::ColorModifier::SourceColor &&
           stage.alpha_modifier1 == TevStageConfig::AlphaModifier::SourceAlpha &&
           stage.GetColorMultiplier() == 1 && stage.GetAlphaMultiplier() == 1;
}

/// The number of stages up to the last one that does something.
s32 CountTevStages(const FSConfig& config) {
    const auto& stages = config.texture.tev_stages;
    s32 count = static_cast<s32>(stages.size());
    while (count > 0 && IsPassThroughTevStage(stages[count - 1])) {
        count--;
    }
    return count;
}

/**
 * Bitmask of the texture units (0-3, 3 = procedural texture) the configuration samples, so the
 * ubershader only pays for the texture fetches that are actually used.
 */
s32 ComputeTexelMask(const FSConfig& config) {
    u32 mask = 0;
    const auto add_source = [&mask](TevStageConfig::Source source) {
        const u32 value = static_cast<u32>(source);
        const u32 tex0 = static_cast<u32>(TevStageConfig::Source::Texture0);
        if (value >= tex0 && value <= tex0 + 3) {
            mask |= 1u << (value - tex0);
        }
    };
    for (const auto& raw : config.texture.tev_stages) {
        const TevStageConfig stage = raw;
        if (IsPassThroughTevStage(stage)) {
            continue;
        }
        add_source(stage.color_source1);
        add_source(stage.color_source2);
        add_source(stage.color_source3);
        add_source(stage.alpha_source1);
        add_source(stage.alpha_source2);
        add_source(stage.alpha_source3);
    }
    if (config.lighting.enable) {
        if (config.lighting.bump_mode != LightingRegs::LightingBumpMode::None) {
            mask |= 1u << config.lighting.bump_selector.Value();
        }
        if (config.lighting.enable_shadow) {
            mask |= 1u << config.lighting.shadow_selector.Value();
        }
    }
    return static_cast<s32>(mask);
}

std::array<s32, 4> PackLut(const LutConfig& lut, LightingRegs::LightingConfig config,
                           LightingSampler sampler) {
    const bool enabled = lut.enable && LightingRegs::IsLightingSamplerSupported(config, sampler);
    return {enabled, static_cast<s32>(lut.abs_input.Value()), static_cast<s32>(lut.type.Value()),
            0};
}

FSConfig WithProfile(const FSConfig& config, const Profile& profile) {
    FSConfig copy = config;
    copy.ApplyProfile(profile);
    return copy;
}

} // Anonymous namespace

const char* UberShaderIncompatibility(const FSConfig& original, const UserConfig& user,
                                      const Profile& profile, bool self_blend) {
    FSConfig config = WithProfile(original, profile);
    if (user.raw != 0) {
        return "custom normal map";
    }
    if (self_blend) {
        return nullptr;
    }
    if (config.framebuffer.requested_rgb_blend.RequiresMinMaxEmulation() ||
        config.framebuffer.requested_alpha_blend.RequiresMinMaxEmulation()) {
        return "emulated min/max blending";
    }
    switch (config.framebuffer.logic_op.Value()) {
    case LogicOp::Copy:
    case LogicOp::Clear:
    case LogicOp::Set:
    case LogicOp::NoOp:
        return nullptr;
    default:
        return "emulated logic op";
    }
}

bool IsUberShaderCompatible(const FSConfig& config, const UserConfig& user,
                            const Profile& profile) {
    return UberShaderIncompatibility(config, user, profile) == nullptr;
}

void PackUberFSConfig(const FSConfig& original, const Profile& profile, UberFSConfigData& out) {
    const FSConfig config = WithProfile(original, profile);
    out = {};

    for (std::size_t i = 0; i < config.texture.tev_stages.size(); ++i) {
        const auto& stage = config.texture.tev_stages[i];
        out.tev[i] = {stage.sources_raw, stage.modifiers_raw, stage.ops_raw, stage.scales_raw};
    }

    const auto& fb = config.framebuffer;
    out.fb = {static_cast<s32>(fb.alpha_test_func.Value()),
              static_cast<s32>(fb.scissor_test_mode.Value()) |
                  static_cast<s32>(fb.pixel_mask.Value()) << 2,
              fb.depthmap_enable == RasterizerRegs::DepthBuffering::WBuffering,
              static_cast<s32>(fb.logic_op.Value())};

    const auto& tex = config.texture;
    s32 border_mask = 0;
    for (u32 i = 0; i < 3; ++i) {
        border_mask |= tex.texture_border_color[i].enable_s ? (1 << (i * 2)) : 0;
        border_mask |= tex.texture_border_color[i].enable_t ? (1 << (i * 2 + 1)) : 0;
    }
    out.tex = {static_cast<s32>(tex.texture0_type.Value()),
               static_cast<s32>(tex.texture2_use_coord1.Value()),
               static_cast<s32>(tex.combiner_buffer_input.Value()),
               static_cast<s32>(tex.fog_mode.Value())};
    border_mask |= static_cast<s32>(tex.one_size_units.Value() << 6 |
                                    tex.always_corrects_corners.Value() << 9);
    out.tex2 = {static_cast<s32>(tex.fog_flip.Value()), border_mask,
                static_cast<s32>(config.proctex.enable.Value()), ComputeTexelMask(config)};

    const auto& lighting = config.lighting;
    const auto lcfg = lighting.config.Value();
    out.light[0] = {static_cast<s32>(lighting.enable.Value()),
                    static_cast<s32>(lighting.src_num.Value()),
                    static_cast<s32>(lighting.bump_mode.Value()),
                    static_cast<s32>(lighting.bump_selector.Value())};
    out.light[1] = {static_cast<s32>(lighting.bump_renorm.Value()),
                    static_cast<s32>(lighting.clamp_highlights.Value()), static_cast<s32>(lcfg),
                    static_cast<s32>(lighting.enable_primary_alpha.Value())};
    out.light[2] = {static_cast<s32>(lighting.enable_secondary_alpha.Value()),
                    static_cast<s32>(lighting.enable_shadow.Value()),
                    static_cast<s32>(lighting.shadow_primary.Value()),
                    static_cast<s32>(lighting.shadow_secondary.Value())};
    out.light[3] = {static_cast<s32>(lighting.shadow_invert.Value()),
                    static_cast<s32>(lighting.shadow_alpha.Value()),
                    static_cast<s32>(lighting.shadow_selector.Value()), 0};

    out.lut[0] = PackLut(lighting.lut_d0, lcfg, LightingSampler::Distribution0);
    out.lut[1] = PackLut(lighting.lut_d1, lcfg, LightingSampler::Distribution1);
    out.lut[2] = PackLut(lighting.lut_sp, lcfg, LightingSampler::SpotlightAttenuation);
    out.lut[3] = PackLut(lighting.lut_fr, lcfg, LightingSampler::Fresnel);
    out.lut[4] = PackLut(lighting.lut_rr, lcfg, LightingSampler::ReflectRed);
    out.lut[5] = PackLut(lighting.lut_rg, lcfg, LightingSampler::ReflectGreen);
    out.lut[6] = PackLut(lighting.lut_rb, lcfg, LightingSampler::ReflectBlue);
    out.lut_scale[0] = {lighting.lut_d0.GetScale(), lighting.lut_d1.GetScale(),
                        lighting.lut_sp.GetScale(), lighting.lut_fr.GetScale()};
    out.lut_scale[1] = {lighting.lut_rr.GetScale(), lighting.lut_rg.GetScale(),
                        lighting.lut_rb.GetScale(), 0.0f};

    for (std::size_t i = 0; i < lighting.lights.size(); ++i) {
        const auto& light = lighting.lights[i];
        const s32 flags = (light.dist_atten_enable ? 1 : 0) | (light.spot_atten_enable ? 2 : 0) |
                          (light.geometric_factor_0 ? 4 : 0) | (light.geometric_factor_1 ? 8 : 0) |
                          (light.shadow_enable ? 16 : 0);
        out.lights[i] = {static_cast<s32>(light.num.Value()),
                         static_cast<s32>(light.directional.Value()),
                         static_cast<s32>(light.two_sided_diffuse.Value()), flags};
    }

    const auto& proctex = config.proctex;
    out.proctex[0] = {static_cast<s32>(proctex.coord.Value()),
                      static_cast<s32>(proctex.u_clamp.Value()),
                      static_cast<s32>(proctex.v_clamp.Value()),
                      static_cast<s32>(proctex.color_combiner.Value())};
    out.proctex[1] = {static_cast<s32>(proctex.alpha_combiner.Value()),
                      static_cast<s32>(proctex.lut_filter.Value()),
                      static_cast<s32>(proctex.separate_alpha.Value()),
                      static_cast<s32>(proctex.noise_enable.Value())};
    out.proctex[2] = {static_cast<s32>(proctex.u_shift.Value()),
                      static_cast<s32>(proctex.v_shift.Value()), proctex.lut_width, 0};
    out.proctex[3] = {proctex.lut_offset0, proctex.lut_offset1, proctex.lut_offset2,
                      proctex.lut_offset3};
    out.proctex_lod = {std::max(0.0f, static_cast<f32>(proctex.lod_min)),
                       std::min(7.0f, static_cast<f32>(proctex.lod_max)), 0.0f, 0.0f};
    out.fb2 = {static_cast<s32>(fb.shadow_rendering.Value()),
               static_cast<s32>(tex.shadow_texture_orthographic.Value()), 0,
               CountTevStages(config)};
}

UberVariant GetUberVariant(const UberFSConfigData& config, const Profile& profile,
                           bool reads_destination) {
    using CompareFunc = Pica::FramebufferRegs::CompareFunc;
    using FogMode = Pica::TexturingRegs::FogMode;
    const bool w_buffer = config.fb[2] != 0;
    const bool shadow_rendering = config.fb2[0] != 0;
    const s32 texel_mask = config.tex2[3];
    const bool uses_proctex = (texel_mask & 8) != 0 && config.tex2[2] != 0;
    const auto tex0_type = static_cast<TextureType>(config.tex[0]);
    const bool uses_shadow_cube = (texel_mask & 1) != 0 && tex0_type == TextureType::ShadowCube;
    if (!profile.has_vertex_depth_range || w_buffer || shadow_rendering || uses_proctex ||
        uses_shadow_cube || config.tex[3] == static_cast<s32>(FogMode::Gas)) {
        return UberVariant::General;
    }
    const bool discards = config.fb[0] != static_cast<s32>(CompareFunc::Always) ||
                          config.fb[1] != static_cast<s32>(RasterizerRegs::ScissorMode::Disabled);
    const bool lit = config.light[0][0] != 0;
    if (discards || reads_destination) {
        return lit ? UberVariant::Lean : UberVariant::LeanUnlit;
    }
    return lit ? UberVariant::Opaque : UberVariant::OpaqueUnlit;
}

// The shader below mirrors FragmentModule (glsl_fs_shader_gen.cpp) statement by statement, with
// every configuration-dependent choice turned into a branch on uniform data. Keep them in sync.
constexpr std::string_view UBER_FS_BODY = R"(
layout (location = 1) in vec4 primary_color;
layout (location = 2) in vec2 texcoord0;
layout (location = 3) in vec2 texcoord1;
layout (location = 4) in vec2 texcoord2;
layout (location = 5) in float texcoord0_w;
#ifdef USE_BARYCENTRIC
layout (location = 6) pervertexEXT in vec4 normquats[];
#else
layout (location = 6) in vec4 normquat;
#endif
layout (location = 7) in vec3 view;

layout (location = 0) out vec4 color;

#define NUM_TEV_STAGES 6
#define NUM_LIGHTS 8
#define NUM_LIGHTING_SAMPLERS 24
struct LightSrc {
    vec3 specular_0;
    vec3 specular_1;
    vec3 diffuse;
    vec3 ambient;
    vec3 position;
    vec3 spot_direction;
    float dist_atten_bias;
    float dist_atten_scale;
};
layout (set = 0, binding = 2, std140) uniform fs_data {
    int framebuffer_scale;
    int alphatest_ref;
    float depth_scale;
    float depth_offset;
    float shadow_bias_constant;
    float shadow_bias_linear;
    int scissor_x1;
    int scissor_y1;
    int scissor_x2;
    int scissor_y2;
    int fog_lut_offset;
    int proctex_noise_lut_offset;
    int proctex_color_map_offset;
    int proctex_alpha_map_offset;
    int proctex_lut_offset;
    int proctex_diff_lut_offset;
    float proctex_bias;
    int shadow_texture_bias;
    ivec4 lighting_lut_offset[NUM_LIGHTING_SAMPLERS / 4];
    vec3 fog_color;
    vec2 proctex_noise_f;
    vec2 proctex_noise_a;
    vec2 proctex_noise_p;
    vec3 lighting_global_ambient;
    LightSrc light_src[NUM_LIGHTS];
    vec4 const_color[NUM_TEV_STAGES];
    vec4 tev_combiner_buffer_color;
    vec3 tex_lod_bias;
    vec4 tex_border_color[3];
    vec4 blend_color;
};

layout (set = 0, binding = 6, std140) uniform fs_uber_config {
    uvec4 u_tev[6];
    ivec4 u_fb;
    ivec4 u_tex;
    ivec4 u_tex2;
    ivec4 u_light[4];
    ivec4 u_lut[7];
    vec4 u_lut_scale[2];
    ivec4 u_lights[8];
    ivec4 u_proctex[4];
    vec4 u_proctex_lod;
    ivec4 u_fb2;
};

layout (set = 0, binding = 3) uniform samplerBuffer texture_buffer_lut_lf;
layout (set = 0, binding = 4) uniform samplerBuffer texture_buffer_lut_rg;
layout (set = 0, binding = 5) uniform samplerBuffer texture_buffer_lut_rgba;

layout (set = 1, binding = 0) uniform sampler2D tex0;
layout (set = 1, binding = 3) uniform samplerCube tex0_cube;
layout (set = 1, binding = 4) uniform usampler2D tex0_shadow_cube[6];
// Shadow map: written by shadow rendering, read by Shadow2D sampling.
#ifdef LEAN
layout (set = 2, binding = 0, r32ui) uniform readonly uimage2D shadow_buffer;
#else
layout (set = 2, binding = 0, r32ui) uniform uimage2D shadow_buffer;
#endif
layout (set = 1, binding = 1) uniform sampler2D tex1;
layout (set = 1, binding = 2) uniform sampler2D tex2;

// PICA enum values
#define TEX_2D 0
#define TEX_CUBE 1
#define TEX_SHADOW_2D 2
#define TEX_PROJECTION_2D 3
#define TEX_SHADOW_CUBE 4
#define TEX_DISABLED 5
#define FOG_FOG 5
#define FOG_GAS 7
#define LUT_D0 0
#define LUT_D1 1
#define LUT_SP 2
#define LUT_FR 3
#define LUT_RR 4
#define LUT_RG 5
#define LUT_RB 6
#define SAMPLER_D0 0
#define SAMPLER_D1 1
#define SAMPLER_FR 3
#define SAMPLER_RB 4
#define SAMPLER_RG 5
#define SAMPLER_RR 6
#define SAMPLER_SP 8
#define SAMPLER_DA 16
#define LIGHTING_CONFIG7 8

vec4 rounded_primary_color;
vec4 primary_fragment_color = vec4(0.0);
vec4 secondary_fragment_color = vec4(0.0);
vec4 combiner_buffer = vec4(0.0);
vec4 next_combiner_buffer;
vec4 combiner_output = vec4(0.0);
vec4 texel[4];

vec3 normal;
vec3 tangent;
vec3 light_vector = vec3(0.0);
vec3 spot_dir = vec3(0.0);
vec3 view_direction = vec3(0.0);
vec3 half_direction = vec3(0.0);

// A switch, as indexing the array with a variable can move it out of the GPU's registers.
vec4 Texel(int unit) {
    switch (unit & 3) {
    case 0: return texel[0];
    case 1: return texel[1];
    case 2: return texel[2];
    default: return texel[3];
    }
}

vec3 quaternion_rotate(vec4 q, vec3 v) {
    return v + 2.0 * cross(q.xyz, cross(q.xyz, v) + q.w * v);
}

float byteround(float x) {
    return round(x * 255.0) * (1.0 / 255.0);
}

vec3 byteround(vec3 x) {
    return round(x * 255.0) * (1.0 / 255.0);
}

vec4 byteround(vec4 x) {
    return round(x * 255.0) * (1.0 / 255.0);
}

bool BorderS(int unit) {
    return (u_tex2.y & (1 << (unit * 2))) != 0;
}

bool BorderT(int unit) {
    return (u_tex2.y & (1 << (unit * 2 + 1))) != 0;
}

bool OutsideBorder(int unit, vec2 uv) {
    return (BorderS(unit) && (uv.x < 0.0 || uv.x > 1.0)) ||
           (BorderT(unit) && (uv.y < 0.0 || uv.y > 1.0));
}

// Same as getLod(coord * size) in the specialized shaders: the derivative is taken of the
// unscaled coordinate (in uniform control flow) and scaled by the texture size afterwards.
float LodFromDerivatives(vec2 duv, ivec2 size) {
    vec2 d = duv * vec2(size);
    return log2(max(d.x, d.y));
}

// ---------------------------------------------------------------------------------------------
// Shadows (same math as the specialized generator)
// ---------------------------------------------------------------------------------------------

uvec2 DecodeShadow(uint pixel) {
    return uvec2(pixel >> 8, pixel & 0xFFu);
}

uint EncodeShadow(uvec2 pixel) {
    return (pixel.x << 8) | pixel.y;
}

uint UpdateShadow(uint pixel, uint d, uint s) {
    uvec2 ref = DecodeShadow(pixel);
    if (d < ref.x) {
        if (s == 0u) {
            ref.x = d;
        } else {
            s = uint(float(s) / (shadow_bias_constant + shadow_bias_linear * float(d) / float(ref.x)));
            ref.y = min(s, ref.y);
        }
    }
    return EncodeShadow(ref);
}

float CompareShadow(uint pixel, uint z) {
    uvec2 p = DecodeShadow(pixel);
    return mix(float(p.y) * (1.0 / 255.0), 0.0, p.x <= z);
}

float mix2(vec4 s, vec2 a) {
    vec2 t = mix(s.xy, s.zw, a.yy);
    return mix(t.x, t.y, a.x);
}

float SampleShadow2D(ivec2 uv, uint z) {
    if (any(bvec4(lessThan(uv, ivec2(0)), greaterThanEqual(uv, imageSize(shadow_buffer)))))
        return 1.0;
    return CompareShadow(imageLoad(shadow_buffer, uv).x, z);
}

vec4 shadowTexture(vec2 uv, float w) {
    if (u_fb2.y == 0) {
        uv /= w;
    }
    uint z = uint(max(0, int(min(abs(w), 1.0) * float(0xFFFFFF)) - shadow_texture_bias));
    vec2 coord = vec2(imageSize(shadow_buffer)) * uv - vec2(0.5);
    vec2 coord_floor = floor(coord);
    vec2 f = coord - coord_floor;
    ivec2 i = ivec2(coord_floor);
    vec4 s = vec4(
        SampleShadow2D(i              , z),
        SampleShadow2D(i + ivec2(1, 0), z),
        SampleShadow2D(i + ivec2(0, 1), z),
        SampleShadow2D(i + ivec2(1, 1), z));
    return vec4(mix2(s, f));
}

// Constant indices only: the face varies per pixel.
uint FetchShadowCube(int face, ivec2 c) {
    switch (face) {
    case 0: return texelFetch(tex0_shadow_cube[0], c, 0).r;
    case 1: return texelFetch(tex0_shadow_cube[1], c, 0).r;
    case 2: return texelFetch(tex0_shadow_cube[2], c, 0).r;
    case 3: return texelFetch(tex0_shadow_cube[3], c, 0).r;
    case 4: return texelFetch(tex0_shadow_cube[4], c, 0).r;
    default: return texelFetch(tex0_shadow_cube[5], c, 0).r;
    }
}

vec4 shadowTextureCube(vec2 uv, float w) {
    ivec2 size = textureSize(tex0_shadow_cube[0], 0);
    vec3 c = vec3(uv, w);
    vec3 a = abs(c);
    if (a.x > a.y && a.x > a.z) {
        w = a.x;
        uv = -c.zy;
        if (c.x < 0.0) uv.x = -uv.x;
    } else if (a.y > a.z) {
        w = a.y;
        uv = c.xz;
        if (c.y < 0.0) uv.y = -uv.y;
    } else {
        w = a.z;
        uv = -c.xy;
        if (c.z > 0.0) uv.x = -uv.x;
    }
    uint z = uint(max(0, int(min(w, 1.0) * float(0xFFFFFF)) - shadow_texture_bias));
    vec2 coord = vec2(size) * (uv / w * vec2(0.5) + vec2(0.5)) - vec2(0.5);
    vec2 coord_floor = floor(coord);
    vec2 f = coord - coord_floor;
    ivec2 i00 = ivec2(coord_floor);
    ivec2 cmin = ivec2(0), cmax = size - ivec2(1, 1);
    ivec2 i10 = clamp(i00 + ivec2(1, 0), cmin, cmax);
    ivec2 i01 = clamp(i00 + ivec2(0, 1), cmin, cmax);
    ivec2 i11 = clamp(i00 + ivec2(1, 1), cmin, cmax);
    i00 = clamp(i00, cmin, cmax);
    int face;
    if (a.x > a.y && a.x > a.z) {
        face = c.x > 0.0 ? 0 : 1;
    } else if (a.y > a.z) {
        face = c.y > 0.0 ? 2 : 3;
    } else {
        face = c.z > 0.0 ? 4 : 5;
    }
    vec4 s = vec4(
        CompareShadow(FetchShadowCube(face, i00), z),
        CompareShadow(FetchShadowCube(face, i10), z),
        CompareShadow(FetchShadowCube(face, i01), z),
        CompareShadow(FetchShadowCube(face, i11), z));
    return vec4(mix2(s, f));
}

vec4 SampleTexUnit0(vec2 duv) {
    int type = u_tex.x;
    vec4 result;
    if (type == TEX_2D) {
        result = textureLod(tex0, texcoord0,
                            LodFromDerivatives(duv, textureSize(tex0, 0)) + tex_lod_bias[0]);
    } else if (type == TEX_PROJECTION_2D) {
        result = textureProj(tex0, vec3(texcoord0, texcoord0_w));
    } else if (type == TEX_CUBE) {
        result = texture(tex0_cube, vec3(texcoord0, texcoord0_w));
    } else if (type == TEX_SHADOW_2D) {
        result = shadowTexture(texcoord0, texcoord0_w);
#ifndef LEAN
    } else if (type == TEX_SHADOW_CUBE) {
        result = shadowTextureCube(texcoord0, texcoord0_w);
#endif
    } else {
        return vec4(0.0);
    }
    return OutsideBorder(0, texcoord0) ? tex_border_color[0] : result;
}

vec4 SampleTexUnit1(vec2 duv) {
    vec4 result = textureLod(tex1, texcoord1,
                             LodFromDerivatives(duv, textureSize(tex1, 0)) + tex_lod_bias[1]);
    return OutsideBorder(1, texcoord1) ? tex_border_color[1] : result;
}

vec4 SampleTexUnit2(vec2 uv, vec2 duv) {
    vec4 result = textureLod(tex2, uv,
                             LodFromDerivatives(duv, textureSize(tex2, 0)) + tex_lod_bias[2]);
    return OutsideBorder(2, uv) ? tex_border_color[2] : result;
}

// ---------------------------------------------------------------------------------------------
// Procedural texture
// ---------------------------------------------------------------------------------------------

float ProcTexLookupLUT(int offset, float coord) {
    coord *= 128.0;
    float index_i = clamp(floor(coord), 0.0, 127.0);
    float index_f = coord - index_i;
    vec2 entry = texelFetch(texture_buffer_lut_rg, int(index_i) + offset).rg;
    return clamp(entry.r + entry.g * index_f, 0.0, 1.0);
}

int ProcTexNoiseRand1D(int v) {
    const int table[] = int[](0,4,10,8,4,9,7,12,5,15,13,14,11,15,2,11);
    return ((v % 9 + 2) * 3 & 0xF) ^ table[(v / 9) & 0xF];
}

float ProcTexNoiseRand2D(vec2 point) {
    const int table[] = int[](10,2,15,8,0,7,4,5,5,13,2,6,13,9,3,14);
    int u2 = ProcTexNoiseRand1D(int(point.x));
    int v2 = ProcTexNoiseRand1D(int(point.y));
    v2 += ((u2 & 3) == 1) ? 4 : 0;
    v2 ^= (u2 & 1) * 6;
    v2 += 10 + u2;
    v2 &= 0xF;
    v2 ^= table[u2];
    return -1.0 + float(v2) * (2.0/15.0);
}

float ProcTexNoiseCoef(vec2 x) {
    vec2 grid  = 9.0 * proctex_noise_f * abs(x + proctex_noise_p);
    vec2 point = floor(grid);
    vec2 frac  = grid - point;

    float g0 = ProcTexNoiseRand2D(point) * (frac.x + frac.y);
    float g1 = ProcTexNoiseRand2D(point + vec2(1.0, 0.0)) * (frac.x + frac.y - 1.0);
    float g2 = ProcTexNoiseRand2D(point + vec2(0.0, 1.0)) * (frac.x + frac.y - 1.0);
    float g3 = ProcTexNoiseRand2D(point + vec2(1.0, 1.0)) * (frac.x + frac.y - 2.0);

    float x_noise = ProcTexLookupLUT(proctex_noise_lut_offset, frac.x);
    float y_noise = ProcTexLookupLUT(proctex_noise_lut_offset, frac.y);
    float x0 = mix(g0, g1, x_noise);
    float x1 = mix(g2, g3, x_noise);
    return mix(x0, x1, y_noise);
}

float ProcTexShiftOffset(float v, int mode, int clamp_mode) {
    float offset = (clamp_mode == 3) ? 1.0 : 0.5;
    if (mode == 1) {
        return offset * float((int(v) / 2) % 2);
    } else if (mode == 2) {
        return offset * float(((int(v) + 1) / 2) % 2);
    }
    return 0.0;
}

float ProcTexClamp(float v, int mode) {
    switch (mode) {
    case 0: return v > 1.0 ? 0.0 : v;
    case 2: return fract(v);
    case 3: return int(v) % 2 == 0 ? fract(v) : 1.0 - fract(v);
    case 4: return v > 0.5 ? 1.0 : 0.0;
    default: return min(v, 1.0);
    }
}

float ProcTexCombineAndMap(int combiner, float u, float v, int offset) {
    float combined;
    switch (combiner) {
    case 0: combined = u; break;
    case 1: combined = u * u; break;
    case 2: combined = v; break;
    case 3: combined = v * v; break;
    case 4: combined = (u + v) * 0.5; break;
    case 5: combined = (u * u + v * v) * 0.5; break;
    case 6: combined = min(sqrt(u * u + v * v), 1.0); break;
    case 7: combined = min(u, v); break;
    case 8: combined = max(u, v); break;
    case 9: combined = min(((u + v) * 0.5 + sqrt(u * u + v * v)) * 0.5, 1.0); break;
    default: combined = 0.0; break;
    }
    return ProcTexLookupLUT(offset, combined);
}

vec4 SampleProcTexColor(float lut_coord, int level) {
    level = clamp(level, 0, 7);
    int lut_width = u_proctex[2].z >> level;
    int lut_offsets[8] = int[](u_proctex[3].x, u_proctex[3].y, u_proctex[3].z, u_proctex[3].w,
                               0xF0, 0xF8, 0xFC, 0xFE);
    int lut_offset = lut_offsets[level];
    lut_coord *= float(lut_width - 1);

    int lut_filter = u_proctex[1].y;
    if (lut_filter == 1 || lut_filter == 3 || lut_filter == 5) {
        int lut_index_i = int(lut_coord) + lut_offset;
        float lut_index_f = fract(lut_coord);
        return texelFetch(texture_buffer_lut_rgba, lut_index_i + proctex_lut_offset) +
               lut_index_f *
               texelFetch(texture_buffer_lut_rgba, lut_index_i + proctex_diff_lut_offset);
    }
    lut_coord += float(lut_offset);
    return texelFetch(texture_buffer_lut_rgba, int(round(lut_coord)) + proctex_lut_offset);
}

vec4 ProcTex() {
    int coord = u_proctex[0].x;
    vec2 uv = abs(coord == 1 ? texcoord1 : (coord == 2 ? texcoord2 : texcoord0));

    vec2 duv = max(abs(dFdx(uv)), abs(dFdy(uv)));
    float lod = log2(abs(float(u_proctex[2].z) * proctex_bias) * (duv.x + duv.y));
    if (proctex_bias == 0.0) lod = 0.0;
    lod = clamp(lod, u_proctex_lod.x, u_proctex_lod.y);

    int u_clamp = u_proctex[0].y;
    int v_clamp = u_proctex[0].z;
    float u_shift = ProcTexShiftOffset(uv.y, u_proctex[2].x, u_clamp);
    float v_shift = ProcTexShiftOffset(uv.x, u_proctex[2].y, v_clamp);

    if (u_proctex[1].w != 0) {
        uv += proctex_noise_a * ProcTexNoiseCoef(uv);
        uv = abs(uv);
    }

    float u = ProcTexClamp(uv.x + u_shift, u_clamp);
    float v = ProcTexClamp(uv.y + v_shift, v_clamp);

    float lut_coord = ProcTexCombineAndMap(u_proctex[0].w, u, v, proctex_color_map_offset);

    int lut_filter = u_proctex[1].y;
    vec4 final_color;
    if (lut_filter == 0 || lut_filter == 1) {
        final_color = SampleProcTexColor(lut_coord, 0);
    } else if (lut_filter == 2 || lut_filter == 3) {
        final_color = SampleProcTexColor(lut_coord, int(round(lod)));
    } else {
        int lod_i = int(lod);
        float lod_f = fract(lod);
        final_color = mix(SampleProcTexColor(lut_coord, lod_i),
                          SampleProcTexColor(lut_coord, lod_i + 1), lod_f);
    }

    if (u_proctex[1].z != 0) {
        float final_alpha =
            ProcTexCombineAndMap(u_proctex[1].x, u, v, proctex_alpha_map_offset);
        return vec4(final_color.xyz, final_alpha);
    }
    return final_color;
}

// ---------------------------------------------------------------------------------------------
// Fragment lighting
// ---------------------------------------------------------------------------------------------

float LookupLightingLUT(int lut_index, int index, float delta) {
    vec2 entry = texelFetch(texture_buffer_lut_lf,
                            lighting_lut_offset[lut_index >> 2][lut_index & 3] + index).rg;
    return entry.r + entry.g * delta;
}

float LookupLightingLUTUnsigned(int lut_index, float pos) {
    int index = int(clamp(floor(pos * 256.0), 0.f, 255.f));
    float delta = pos * 256.0 - float(index);
    return LookupLightingLUT(lut_index, index, delta);
}

float LookupLightingLUTSigned(int lut_index, float pos) {
    int index = int(clamp(floor(pos * 128.0), -128.f, 127.f));
    float delta = pos * 128.0 - float(index);
    if (index < 0) index += 256;
    return LookupLightingLUT(lut_index, index, delta);
}

float LightingLutInput(int input_type) {
    switch (input_type) {
    case 0: return dot(normal, half_direction);
    case 1: return dot(view_direction, half_direction);
    case 2: return dot(normal, view_direction);
    case 3: return dot(light_vector, normal);
    case 4: return dot(light_vector, spot_dir);
    case 5:
        if (u_light[1].z == LIGHTING_CONFIG7) {
            vec3 half_angle_proj =
                half_direction - normal * dot(normal, half_direction);
            return dot(half_angle_proj, tangent);
        }
        return 0.0;
    default: return 0.0;
    }
}

// Mirrors get_lut_value in the specialized generator, including its choice of looking up the
// two-sided flag with the hardware light number.
float LightingLutValue(int lut, int lut_sampler, int light_num) {
    float index = LightingLutInput(u_lut[lut].z);
    if (u_lut[lut].y != 0) {
        index = u_lights[light_num & 7].z != 0 ? abs(index) : max(index, 0.0);
        return LookupLightingLUTUnsigned(lut_sampler, index);
    }
    return LookupLightingLUTSigned(lut_sampler, index);
}

float LutScale(int lut) {
    return u_lut_scale[lut >> 2][lut & 3];
}

void ComputeLighting() {
    vec4 diffuse_sum = vec4(0.0, 0.0, 0.0, 1.0);
    vec4 specular_sum = vec4(0.0, 0.0, 0.0, 1.0);
    float light_distance = 0.0;
    vec3 refl_value = vec3(0.0);
    float dot_product = 0.0;
    float clamp_highlights = 1.0;
    float geo_factor = 1.0;

    int bump_mode = u_light[0].z;
    int bump_selector = u_light[0].w;
    vec3 surface_normal = vec3(0.0, 0.0, 1.0);
    vec3 surface_tangent = vec3(1.0, 0.0, 0.0);
    if (bump_mode == 1) {
        surface_normal = 2.0 * Texel(bump_selector).rgb - 1.0;
        if (u_light[1].x != 0) {
            float val = (1.0 - (surface_normal.x*surface_normal.x +
                                surface_normal.y*surface_normal.y));
            surface_normal.z = sqrt(max(val, 0.0));
        }
    } else if (bump_mode == 2) {
        surface_tangent = 2.0 * Texel(bump_selector).rgb - 1.0;
    }

#ifdef USE_BARYCENTRIC
    vec4 normquat_0 = normquats[0];
    vec4 normquat_1 = mix(normquats[1], -normquats[1], bvec4(dot(normquats[0], normquats[1]) < 0.0));
    vec4 normquat_2 = mix(normquats[2], -normquats[2], bvec4(dot(normquats[0], normquats[2]) < 0.0));
    vec4 normquat = gl_BaryCoordEXT.x * normquat_0 + gl_BaryCoordEXT.y * normquat_1 +
                    gl_BaryCoordEXT.z * normquat_2;
#endif

#ifdef USE_QUATERNION_DERIVATIVES
    vec4 normalized_normquat = normalize(CorrectQuaternion(normquat, gl_BaryCoordEXT));
#else
    vec4 normalized_normquat = normalize(normquat);
#endif
    normal = quaternion_rotate(normalized_normquat, surface_normal);
    tangent = quaternion_rotate(normalized_normquat, surface_tangent);

    vec4 shadow = vec4(1.0);
    if (u_light[2].y != 0) {
        shadow = Texel(u_light[3].z);
        if (u_light[3].x != 0) {
            shadow = vec4(1.0) - shadow;
        }
    }

    view_direction = normalize(view);

    // Clamped so that garbage uniform data can never produce a runaway loop (GPU hang).
    int src_num = clamp(u_light[0].y, 0, NUM_LIGHTS);
    for (int light_index = 0; light_index < src_num; ++light_index) {
        ivec4 light = u_lights[light_index];
        int num = light.x & 7;
        int flags = light.w;

        if (light.y != 0) {
            light_vector = light_src[num].position;
        } else {
            light_vector = light_src[num].position + view;
        }
        light_distance = length(light_vector);
        light_vector = normalize(light_vector);

        spot_dir = light_src[num].spot_direction;
        vec3 half_vector = view_direction + light_vector;
        half_direction = normalize(half_vector);

        if (light.z != 0) {
            dot_product = abs(dot(light_vector, normal));
        } else {
            dot_product = max(dot(light_vector, normal), 0.0);
        }

        if (u_light[1].y != 0) {
            clamp_highlights = sign(dot_product);
        }

        float spot_atten = 1.0;
        if ((flags & 2) != 0 && u_lut[LUT_SP].x != 0) {
            spot_atten = LutScale(LUT_SP) * LightingLutValue(LUT_SP, SAMPLER_SP + num, num);
        }

        float dist_atten = 1.0;
        if ((flags & 1) != 0) {
            float index = clamp(light_src[num].dist_atten_scale * light_distance +
                                light_src[num].dist_atten_bias, 0.0, 1.0);
            dist_atten = LookupLightingLUTUnsigned(SAMPLER_DA + num, index);
        }

        if ((flags & 12) != 0) {
            geo_factor = dot(half_vector, half_vector);
            geo_factor = geo_factor == 0.0 ? 0.0 : min(dot_product / geo_factor, 1.0);
        }

        float d0_lut_value = 1.0;
        if (u_lut[LUT_D0].x != 0) {
            d0_lut_value = LutScale(LUT_D0) * LightingLutValue(LUT_D0, SAMPLER_D0, num);
        }
        vec3 specular_0 = d0_lut_value * light_src[num].specular_0;
        if ((flags & 4) != 0) {
            specular_0 *= geo_factor;
        }

        refl_value.r = u_lut[LUT_RR].x != 0 ?
            LutScale(LUT_RR) * LightingLutValue(LUT_RR, SAMPLER_RR, num) : 1.0;
        refl_value.g = u_lut[LUT_RG].x != 0 ?
            LutScale(LUT_RG) * LightingLutValue(LUT_RG, SAMPLER_RG, num) : refl_value.r;
        refl_value.b = u_lut[LUT_RB].x != 0 ?
            LutScale(LUT_RB) * LightingLutValue(LUT_RB, SAMPLER_RB, num) : refl_value.r;

        float d1_lut_value = 1.0;
        if (u_lut[LUT_D1].x != 0) {
            d1_lut_value = LutScale(LUT_D1) * LightingLutValue(LUT_D1, SAMPLER_D1, num);
        }
        vec3 specular_1 = d1_lut_value * refl_value * light_src[num].specular_1;
        if ((flags & 8) != 0) {
            specular_1 *= geo_factor;
        }

        if (light_index == src_num - 1 && u_lut[LUT_FR].x != 0) {
            float value = LutScale(LUT_FR) * LightingLutValue(LUT_FR, SAMPLER_FR, num);
            if (u_light[1].w != 0) {
                diffuse_sum.a = value;
            }
            if (u_light[2].x != 0) {
                specular_sum.a = value;
            }
        }

        bool shadow_enable = (flags & 16) != 0;
        vec3 shadow_primary = (u_light[2].z != 0 && shadow_enable) ? shadow.rgb : vec3(1.0);
        vec3 shadow_secondary = (u_light[2].w != 0 && shadow_enable) ? shadow.rgb : vec3(1.0);

        diffuse_sum.rgb += ((light_src[num].diffuse * dot_product * shadow_primary) +
                            light_src[num].ambient) * dist_atten * spot_atten;
        specular_sum.rgb += (specular_0 + specular_1) * clamp_highlights * dist_atten *
                            spot_atten * shadow_secondary;
    }

    if (u_light[3].y != 0) {
        if (u_light[1].w != 0) {
            diffuse_sum.a *= shadow.a;
        }
        if (u_light[2].x != 0) {
            specular_sum.a *= shadow.a;
        }
    }

    diffuse_sum.rgb += lighting_global_ambient;
    primary_fragment_color = clamp(diffuse_sum, vec4(0.0), vec4(1.0));
    secondary_fragment_color = clamp(specular_sum, vec4(0.0), vec4(1.0));
}

// ---------------------------------------------------------------------------------------------
// Texture combiners
// ---------------------------------------------------------------------------------------------

vec4 GetSource(uint source, int stage) {
    switch (source) {
    case 0u: return rounded_primary_color;
    case 1u: return primary_fragment_color;
    case 2u: return secondary_fragment_color;
    case 3u: return texel[0];
    case 4u: return texel[1];
    case 5u: return texel[2];
    case 6u: return texel[3];
    case 13u: return combiner_buffer;
    case 14u: return const_color[stage];
    case 15u: return combiner_output;
    default: return vec4(0.0);
    }
}

vec3 ColorModifier(uint modifier, vec4 v) {
    switch (modifier) {
    case 0u: return v.rgb;
    case 1u: return vec3(1.0) - v.rgb;
    case 2u: return v.aaa;
    case 3u: return vec3(1.0) - v.aaa;
    case 4u: return v.rrr;
    case 5u: return vec3(1.0) - v.rrr;
    case 8u: return v.ggg;
    case 9u: return vec3(1.0) - v.ggg;
    case 12u: return v.bbb;
    case 13u: return vec3(1.0) - v.bbb;
    default: return vec3(0.0);
    }
}

float AlphaModifier(uint modifier, vec4 v) {
    switch (modifier) {
    case 0u: return v.a;
    case 1u: return 1.0 - v.a;
    case 2u: return v.r;
    case 3u: return 1.0 - v.r;
    case 4u: return v.g;
    case 5u: return 1.0 - v.g;
    case 6u: return v.b;
    case 7u: return 1.0 - v.b;
    default: return 0.0;
    }
}

vec3 ColorCombine(uint op, vec3 r1, vec3 r2, vec3 r3) {
    switch (op) {
    case 0u: return r1;
    case 1u: return r1 * r2;
    case 2u: return r1 + r2;
    case 3u: return r1 + r2 - vec3(0.5);
    case 4u: return mix(r2, r1, r3);
    case 5u: return r1 - r2;
    case 6u:
    case 7u: return vec3(dot(r1 - vec3(0.5), r2 - vec3(0.5)) * 4.0);
    case 8u: return fma(r1, r2, r3);
    case 9u: return min(r1 + r2, vec3(1.0)) * r3;
    default: return vec3(0.0);
    }
}

float AlphaCombine(uint op, float r1, float r2, float r3) {
    switch (op) {
    case 0u: return r1;
    case 1u: return r1 * r2;
    case 2u: return r1 + r2;
    case 3u: return r1 + r2 - 0.5;
    case 4u: return mix(r2, r1, r3);
    case 5u: return r1 - r2;
    case 8u: return fma(r1, r2, r3);
    case 9u: return min(r1 + r2, 1.0) * r3;
    default: return 0.0;
    }
}

uint Multiplier(uint scale) {
    return scale < 3u ? (1u << scale) : 1u;
}

void RunTevStage(int index) {
    uvec4 stage = u_tev[index];
    uint cs1 = bitfieldExtract(stage.x, 0, 4);
    uint cs2 = bitfieldExtract(stage.x, 4, 4);
    uint cs3 = bitfieldExtract(stage.x, 8, 4);
    uint as1 = bitfieldExtract(stage.x, 16, 4);
    uint as2 = bitfieldExtract(stage.x, 20, 4);
    uint as3 = bitfieldExtract(stage.x, 24, 4);
    uint cm1 = bitfieldExtract(stage.y, 0, 4);
    uint cm2 = bitfieldExtract(stage.y, 4, 4);
    uint cm3 = bitfieldExtract(stage.y, 8, 4);
    uint am1 = bitfieldExtract(stage.y, 12, 3);
    uint am2 = bitfieldExtract(stage.y, 16, 3);
    uint am3 = bitfieldExtract(stage.y, 20, 3);
    uint color_op = bitfieldExtract(stage.z, 0, 4);
    uint alpha_op = bitfieldExtract(stage.z, 16, 4);
    uint color_mul = Multiplier(bitfieldExtract(stage.w, 0, 2));
    uint alpha_mul = Multiplier(bitfieldExtract(stage.w, 16, 2));

    bool pass_through = color_op == 0u && alpha_op == 0u && cs1 == 15u && as1 == 15u &&
                        cm1 == 0u && am1 == 0u && color_mul == 1u && alpha_mul == 1u;
    if (!pass_through) {
        // On the first stage, "previous" means the third source (see AppendColorModifier).
        bool first = index == 0;
        vec3 color_results_1 = ColorModifier(cm1, GetSource(first && cs1 == 15u ? cs3 : cs1, index));
        // Only a few operations use all three sources, so don't pay for the others.
        vec3 color_results_2 = vec3(0.0);
        vec3 color_results_3 = vec3(0.0);
        if (color_op != 0u) {
            color_results_2 = ColorModifier(cm2, GetSource(first && cs2 == 15u ? cs3 : cs2, index));
        }
        if (color_op == 4u || color_op >= 8u) {
            color_results_3 = ColorModifier(cm3, GetSource(cs3, index));
        }
        vec3 color_output = byteround(clamp(
            ColorCombine(color_op, color_results_1, color_results_2, color_results_3),
            vec3(0.0), vec3(1.0)));

        float alpha_output;
        if (color_op == 7u) {
            alpha_output = color_output[0];
        } else {
            float alpha_results_1 = AlphaModifier(am1, GetSource(first && as1 == 15u ? as3 : as1, index));
            float alpha_results_2 = 0.0;
            float alpha_results_3 = 0.0;
            if (alpha_op != 0u) {
                alpha_results_2 = AlphaModifier(am2, GetSource(first && as2 == 15u ? as3 : as2, index));
            }
            if (alpha_op == 4u || alpha_op >= 8u) {
                alpha_results_3 = AlphaModifier(am3, GetSource(as3, index));
            }
            alpha_output = byteround(clamp(
                AlphaCombine(alpha_op, alpha_results_1, alpha_results_2, alpha_results_3),
                0.0, 1.0));
        }

        combiner_output = vec4(clamp(color_output * float(color_mul), vec3(0.0), vec3(1.0)),
                               clamp(alpha_output * float(alpha_mul), 0.0, 1.0));
    }

    combiner_buffer = next_combiner_buffer;
    if (index < 4) {
        int update_mask = u_tex.z;
        if ((update_mask & (1 << index)) != 0) {
            next_combiner_buffer.rgb = combiner_output.rgb;
        }
        if (((update_mask >> 4) & (1 << index)) != 0) {
            next_combiner_buffer.a = combiner_output.a;
        }
    }
}

bool AlphaTestFails(int func) {
    int alpha = int(combiner_output.a * 255.0);
    switch (func) {
    case 0: return true;
    case 2: return alpha != alphatest_ref;
    case 3: return alpha == alphatest_ref;
    case 4: return alpha >= alphatest_ref;
    case 5: return alpha > alphatest_ref;
    case 6: return alpha <= alphatest_ref;
    case 7: return alpha < alphatest_ref;
    default: return false;
    }
}

void ShadeFragment() {
    rounded_primary_color = byteround(primary_color);

#ifndef OPAQUE
    int alpha_test_func = u_fb.x;
    if (alpha_test_func == 0) {
        discard;
    }

    int scissor_mode = u_fb.y & 3;
    if (scissor_mode != 0) {
        bool inside = gl_FragCoord.x >= float(scissor_x1) && gl_FragCoord.y >= float(scissor_y1) &&
                      gl_FragCoord.x < float(scissor_x2) && gl_FragCoord.y < float(scissor_y2);
        if (scissor_mode == 3 ? !inside : inside) {
            discard;
        }
    }
    int pixel_mask = u_fb.y >> 2;
    if (pixel_mask != 0) {
        ivec2 pixel = ivec2(gl_FragCoord.xy) / framebuffer_scale;
        if ((pixel.x & 1) != 0 || (pixel_mask == 2 && (pixel.y & 1) == 0)) {
            discard;
        }
    }

#endif

#ifdef VERTEX_DEPTH_RANGE
    float depth = gl_FragCoord.z;
#else
    float depth = -gl_FragCoord.z * depth_scale + depth_offset;
#endif
#ifndef LEAN
    if (u_fb.z != 0) {
        depth = (-gl_FragCoord.z * depth_scale + depth_offset) / gl_FragCoord.w;
    }
#endif

    // Sample every texture unit the configuration uses up front, in uniform control flow.
    int texel_mask = u_tex2.w;
    vec2 duv0 = max(abs(dFdx(texcoord0)), abs(dFdy(texcoord0)));
    vec2 duv1 = max(abs(dFdx(texcoord1)), abs(dFdy(texcoord1)));
    vec2 uv2 = u_tex.y != 0 ? texcoord1 : texcoord2;
    vec2 duv2 = max(abs(dFdx(uv2)), abs(dFdy(uv2)));
    texel[0] = (texel_mask & 1) != 0 ? SampleTexUnit0(duv0) : vec4(0.0);
    texel[1] = (texel_mask & 2) != 0 ? SampleTexUnit1(duv1) : vec4(0.0);
    texel[2] = (texel_mask & 4) != 0 ? SampleTexUnit2(uv2, duv2) : vec4(0.0);
#ifdef LEAN
    texel[3] = vec4(0.0);
#else
    texel[3] = ((texel_mask & 8) != 0 && u_tex2.z != 0) ? ProcTex() : vec4(0.0);
#endif

#ifndef UNLIT
    if (u_light[0].x != 0) {
        ComputeLighting();
    }
#endif

    next_combiner_buffer = tev_combiner_buffer_color;
    int num_stages = min(u_fb2.w, NUM_TEV_STAGES);
    for (int i = 0; i < num_stages; ++i) {
        RunTevStage(i);
    }

#ifndef OPAQUE
    if (AlphaTestFails(alpha_test_func)) {
        discard;
    }
#endif

    int fog_mode = u_tex.w;
    if (fog_mode == FOG_FOG) {
        float fog_index = u_tex2.x != 0 ? (1.0 - float(depth)) * 128.0 : depth * 128.0;
        float fog_i = clamp(floor(fog_index), 0.0, 127.0);
        float fog_f = fog_index - fog_i;
        vec2 fog_lut_entry = texelFetch(texture_buffer_lut_lf, int(fog_i) + fog_lut_offset).rg;
        float fog_factor = clamp(fog_lut_entry.r + fog_lut_entry.g * fog_f, 0.0, 1.0);
        combiner_output.rgb = mix(fog_color.rgb, combiner_output.rgb, fog_factor);
    }
#ifndef LEAN
    else if (fog_mode == FOG_GAS) {
        // Unimplemented gas mode: transparent pixel, fixed-function depth.
        gl_FragDepth = gl_FragCoord.z;
        color = vec4(0.0);
        return;
    }

    if (u_fb2.x != 0) {
        // Shadow rendering: update the shadow map with a bounded compare-and-swap loop. Like the
        // specialized shader it writes no color and keeps the fixed-function depth.
        uint d = uint(clamp(depth, 0.0, 1.0) * float(0xFFFFFF));
        uint s = uint(combiner_output.g * float(0xFF));
        ivec2 image_coord = ivec2(gl_FragCoord.xy);
        uint old = imageLoad(shadow_buffer, image_coord).x;
        for (int attempt = 0; attempt < 64; ++attempt) {
            uint expected = old;
            old = imageAtomicCompSwap(shadow_buffer, image_coord, expected,
                                      UpdateShadow(expected, d, s));
            if (old == expected) {
                break;
            }
        }
        gl_FragDepth = gl_FragCoord.z;
        return;
    }

    gl_FragDepth = depth;
#endif
    combiner_output = byteround(combiner_output);
    color = combiner_output;

#ifndef SELF_BLEND
    int logic_op = u_fb.w;
    if (logic_op == 0) {
        color = vec4(0);
    } else if (logic_op == 4) {
        color = vec4(1);
    }
#endif
}

#ifdef SELF_BLEND
layout (input_attachment_index = 0, set = 2, binding = 2) uniform subpassInput dest_image;

vec4 GetBlendFactor(uint factor, vec4 src, vec4 dst) {
    switch (factor) {
    case 0u: return vec4(0.0);
    case 1u: return vec4(1.0);
    case 2u: return src;
    case 3u: return vec4(1.0) - src;
    case 4u: return dst;
    case 5u: return vec4(1.0) - dst;
    case 6u: return src.aaaa;
    case 7u: return vec4(1.0) - src.aaaa;
    case 8u: return dst.aaaa;
    case 9u: return vec4(1.0) - dst.aaaa;
    case 10u: return blend_color;
    case 11u: return vec4(1.0) - blend_color;
    case 12u: return blend_color.aaaa;
    case 13u: return vec4(1.0) - blend_color.aaaa;
    case 14u: return vec4(vec3(min(src.a, 1.0 - dst.a)), 1.0);
    default: return vec4(1.0);
    }
}

// Like the fixed-function blending of the specialized pipelines, min and max ignore the factors.
vec4 BlendEquation(uint equation, vec4 src, vec4 src_factor, vec4 dst, vec4 dst_factor) {
    switch (equation) {
    case 1u: return src * src_factor - dst * dst_factor;
    case 2u: return dst * dst_factor - src * src_factor;
    case 3u: return min(src, dst);
    case 4u: return max(src, dst);
    default: return src * src_factor + dst * dst_factor;
    }
}

uvec4 LogicOp(uint op, uvec4 s, uvec4 d) {
    switch (op) {
    case 0u: return uvec4(0u);
    case 1u: return s & d;
    case 2u: return s & ~d;
    case 3u: return s;
    case 4u: return uvec4(0xFFu);
    case 5u: return ~s;
    case 6u: return d;
    case 7u: return ~d;
    case 8u: return ~(s & d);
    case 9u: return s | d;
    case 10u: return ~(s | d);
    case 11u: return s ^ d;
    case 12u: return ~(s ^ d);
    case 13u: return ~s & d;
    case 14u: return s | ~d;
    default: return ~s | d;
    }
}

// Does the output merger's work on the color. See PackSelfBlendState for the layout.
void ApplyBlendState() {
    uint state = uint(u_fb2.z);
    uint write_mask = (state >> 26) & 0xFu;
    uint logic_op = (state >> 22) & 0xFu;
    bool blend_enable = (state & (1u << 30)) != 0u;
    if (!blend_enable && logic_op == 3u && write_mask == 0xFu) {
        return; // The common opaque draw doesn't read the destination.
    }
    vec4 src = color;
    vec4 dst = subpassLoad(dest_image);
    vec4 result = src;
    if (blend_enable) {
        vec4 src_rgb = GetBlendFactor(state & 0xFu, src, dst);
        vec4 dst_rgb = GetBlendFactor((state >> 4) & 0xFu, src, dst);
        vec4 src_a = GetBlendFactor((state >> 11) & 0xFu, src, dst);
        vec4 dst_a = GetBlendFactor((state >> 15) & 0xFu, src, dst);
        result.rgb = BlendEquation((state >> 8) & 7u, src, src_rgb, dst, dst_rgb).rgb;
        result.a = BlendEquation((state >> 19) & 7u, src, src_a, dst, dst_a).a;
    } else if (logic_op != 3u) {
        uvec4 s = uvec4(round(src * 255.0));
        uvec4 d = uvec4(round(dst * 255.0));
        result = vec4(LogicOp(logic_op, s, d) & 0xFFu) / 255.0;
    }
    bvec4 mask = bvec4((write_mask & 1u) != 0u, (write_mask & 2u) != 0u, (write_mask & 4u) != 0u,
                       (write_mask & 8u) != 0u);
    color = mix(dst, clamp(result, vec4(0.0), vec4(1.0)), mask);
}
#endif

void main() {
    ShadeFragment();
#ifdef SELF_BLEND
    ApplyBlendState();
#endif
}
)";

/**
 * Replaces the uniform buffer with the configuration by specialization constants. GLSL doesn't
 * allow arrays of them, so the arrays become functions.
 */
static std::string UseConstants(std::string_view body) {
    struct Member {
        std::string_view name;
        char type;
        u32 count; ///< 0: not an array
    };
    static constexpr std::array members = {
        // Like fs_uber_config
        Member{"u_tev", 'u', 6},         Member{"u_fb", 'i', 0},     Member{"u_tex", 'i', 0},
        Member{"u_tex2", 'i', 0},        Member{"u_light", 'i', 4},  Member{"u_lut", 'i', 7},
        Member{"u_lut_scale", 'f', 2},   Member{"u_lights", 'i', 8}, Member{"u_proctex", 'i', 4},
        Member{"u_proctex_lod", 'f', 0}, Member{"u_fb2", 'i', 0},
    };

    std::string constants;
    std::string definitions;
    u32 id = 0;
    const auto next_vector = [&](char type) {
        const std::string_view scalar = type == 'u' ? "uint" : type == 'i' ? "int" : "float";
        const std::string_view vector = type == 'u' ? "uvec4" : type == 'i' ? "ivec4" : "vec4";
        constants += fmt::format("layout (constant_id = {0}) const {4} c{0} = {4}(0);\n"
                                 "layout (constant_id = {1}) const {4} c{1} = {4}(0);\n"
                                 "layout (constant_id = {2}) const {4} c{2} = {4}(0);\n"
                                 "layout (constant_id = {3}) const {4} c{3} = {4}(0);\n",
                                 id, id + 1, id + 2, id + 3, scalar);
        id += 4;
        return fmt::format("{}(c{}, c{}, c{}, c{})", vector, id - 4, id - 3, id - 2, id - 1);
    };

    std::string out{body};
    for (const auto& [name, type, count] : members) {
        const std::string_view vector = type == 'u' ? "uvec4" : type == 'i' ? "ivec4" : "vec4";
        if (count == 0) {
            definitions += fmt::format("const {} {} = {};\n", vector, name, next_vector(type));
            continue;
        }
        definitions += fmt::format("{} {}(int i) {{\n    switch (i) {{\n", vector, name);
        for (u32 i = 0; i < count; ++i) {
            definitions += fmt::format("    {} return {};\n",
                                       i == count - 1 ? "default:" : fmt::format("case {}:", i),
                                       next_vector(type));
        }
        definitions += "    }\n}\n";
    }
    ASSERT(id == sizeof(UberFSConfigData) / sizeof(u32));

    const std::size_t begin = out.find("layout (set = 0, binding = 6, std140)");
    const std::size_t end = out.find("};", begin) + 2;
    const std::size_t code = begin + constants.size() + definitions.size();
    out.replace(begin, end - begin, constants + definitions);
    for (const auto& [name, type, count] : members) {
        if (count == 0) {
            continue;
        }
        const std::string access = fmt::format("{}[", name);
        for (std::size_t pos = code; (pos = out.find(access, pos)) != std::string::npos;) {
            pos += access.size();
            std::size_t close = pos;
            for (u32 depth = 1; depth != 0; ++close) {
                depth += out[close] == '[' ? 1 : out[close] == ']' ? -1 : 0;
            }
            out[pos - 1] = '(';
            out[close - 1] = ')';
        }
    }
    return out;
}

std::string GenerateUberFragmentShader(const Profile& profile, bool allow_barycentric,
                                       bool self_blend, UberVariant variant, bool use_constants) {
    std::string out;
    out.reserve(UBER_FS_BODY.size() + 256);
    out += "#extension GL_ARB_separate_shader_objects : enable\n";
    if (profile.has_fragment_shader_barycentric && allow_barycentric) {
        out += "#extension GL_EXT_fragment_shader_barycentric : enable\n";
        out += "#define USE_BARYCENTRIC\n";
    } else if (profile.has_only_barycentric_coordinates) {
        out += "#extension GL_EXT_fragment_shader_barycentric : enable\n";
        out += "#define USE_QUATERNION_DERIVATIVES\n";
        out += QuaternionDerivativesDef;
    }
    if (self_blend) {
        out += "#define SELF_BLEND\n";
    }
    if (profile.has_vertex_depth_range) {
        out += "#define VERTEX_DEPTH_RANGE\n";
    }
    if (variant != UberVariant::General) {
        out += "#define LEAN\n";
    }
    if (variant == UberVariant::LeanUnlit || variant == UberVariant::OpaqueUnlit) {
        out += "#define UNLIT\n";
    }
    if (variant == UberVariant::Opaque || variant == UberVariant::OpaqueUnlit) {
        out += "#define OPAQUE\n";
    }
    if (use_constants) {
        out += UseConstants(UBER_FS_BODY);
    } else {
        out += UBER_FS_BODY;
    }
    return out;
}

} // namespace Pica::Shader::Generator::GLSL
