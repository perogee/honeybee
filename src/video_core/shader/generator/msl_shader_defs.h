// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#pragma once

#include <string_view>

/// Text shared by the MSL generators (msl_shader_gen.cpp, msl_fs_uber_shader_gen.cpp).
namespace Pica::Shader::Generator::MSL::Defs {

/**
 * GLSL names for Metal's types, so that the math reads like the GLSL generator's, and the uniform
 * blocks laid out like std140 (packed_float3 where GLSL has a vec3).
 */
inline constexpr std::string_view Prelude = R"(#include <metal_stdlib>
using namespace metal;
typedef float2 vec2;
typedef float3 vec3;
typedef float4 vec4;
typedef int2 ivec2;
typedef int3 ivec3;
typedef int4 ivec4;
typedef uint2 uvec2;
typedef uint3 uvec3;
typedef uint4 uvec4;

// SPIRV-Cross's way to keep a multiply and an add apart (GLSL's precise).
template <typename T> T spvFMul(T l, T r) { return fma(l, r, T(0)); }
template <typename T> T spvFAdd(T l, T r) { return fma(T(1), l, r); }
)";

inline constexpr std::string_view FSUniformsDef = R"(
struct LightSrc {
    packed_float3 specular_0; float pad0;
    packed_float3 specular_1; float pad1;
    packed_float3 diffuse; float pad2;
    packed_float3 ambient; float pad3;
    packed_float3 position; float pad4;
    packed_float3 spot_direction;
    float dist_atten_bias;
    float dist_atten_scale;
    float pad5[3];
};

struct FSData {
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
    int pad_a[2];
    int4 lighting_lut_offset[6];
    packed_float3 fog_color; float pad_b;
    float2 proctex_noise_f;
    float2 proctex_noise_a;
    float2 proctex_noise_p;
    float2 pad_c;
    packed_float3 lighting_global_ambient; float pad_d;
    LightSrc light_src[8];
    float4 const_color[6];
    float4 tev_combiner_buffer_color;
    packed_float3 tex_lod_bias; float pad_e;
    float4 tex_border_color[3];
    float4 blend_color;
};

/// The ubershader's configuration (GLSL::UberFSConfigData).
struct UberCfg {
    uint4 tev[6];
    int4 fb;
    int4 tex;
    int4 tex2;
    int4 light[4];
    int4 lut[7];
    float4 lut_scale[2];
    int4 lights[8];
    int4 proctex[4];
    float4 proctex_lod;
    int4 fb2;
};

/// The ubershader's lights in slot order (Metal::UberLight): everything about a light in one
/// place, so the light loop reads it without first looking up the light's number.
struct UberLight {
    float4 position;       // w: how much of the view is added, 1 unless it's directional
    float4 spot_direction; // w: 1 for two-sided diffuse light
    float4 specular_0;
    float4 specular_1;
    float4 diffuse;        // w: 1 for two-sided tables
    float4 ambient;
    float4 atten; // x: distance attenuation bias, y: scale
    int4 info;    // x: spot table place, y: distance table place, z: the tables' two-sided flag,
                  // w: flags (PrepareUberDraw)
};

/// A color stage worked out once per draw (Metal::UberStage, RunReadyStage).
struct UberStage {
    float4 start;
    float4 x;
    float4 y;
    float4 z;
    float4 w;
    float4 xy;
    float4 xz;
    float4 yz;
    float4 scale; // From steps_of to what the stage hands on
    float4 shift;
    uint4 how; // Each source and which of its parts; x: flags (PrepareUberDraw)
};

/// How a lighting table is read (Metal::UberTable, TableValue).
struct UberTable {
    float scale;
    float steps;  // Entries for 1
    float offset; // The entry for 0
    float sided;  // -1: negative inputs have entries of their own. 0: they count as 0 or, for
                  // two-sided lights, as positive ones.
    packed_float3 usual_input; // How much of n_h, n_v and l_n it takes (USUAL_INPUTS)
    int flip;                  // The negative half comes second.
};

struct UberDraw {
    UberLight lights[8];
    UberStage stages[6];
    UberTable tables[7];
};

/// What the GLSL shader has as globals: the uniforms, the tables and the inputs.
struct Ctx {
    constant FSData* fs;
    constant UberCfg* u;          // Ubershader only
    constant UberLight* lights;   // Ubershader only, without function constants
    constant UberStage* stages;   // The same
    constant UberTable* tables;   // The same
    const device float2* lut_lf;
    const device float2* lut_rg;
    const device float4* lut_rgba;
    float4 m_frag_coord;
    float4 m_primary_color;
    float2 m_texcoord0;
    float2 m_texcoord1;
    float2 m_texcoord2;
    float m_texcoord0_w;
    float4 m_normquat;
    float4 m_first_quat; // Of the triangle's first corner
    float3 m_view;
    float3 m_bary;
};

#define framebuffer_scale (c.fs->framebuffer_scale)
#define alphatest_ref (c.fs->alphatest_ref)
#define depth_scale (c.fs->depth_scale)
#define depth_offset (c.fs->depth_offset)
#define shadow_bias_constant (c.fs->shadow_bias_constant)
#define shadow_bias_linear (c.fs->shadow_bias_linear)
#define scissor_x1 (c.fs->scissor_x1)
#define scissor_y1 (c.fs->scissor_y1)
#define scissor_x2 (c.fs->scissor_x2)
#define scissor_y2 (c.fs->scissor_y2)
#define fog_lut_offset (c.fs->fog_lut_offset)
#define proctex_noise_lut_offset (c.fs->proctex_noise_lut_offset)
#define proctex_color_map_offset (c.fs->proctex_color_map_offset)
#define proctex_alpha_map_offset (c.fs->proctex_alpha_map_offset)
#define proctex_lut_offset (c.fs->proctex_lut_offset)
#define proctex_diff_lut_offset (c.fs->proctex_diff_lut_offset)
#define proctex_bias (c.fs->proctex_bias)
#define shadow_texture_bias (c.fs->shadow_texture_bias)
#define lighting_lut_offset (c.fs->lighting_lut_offset)
#define fog_color (float3(c.fs->fog_color))
#define proctex_noise_f (c.fs->proctex_noise_f)
#define proctex_noise_a (c.fs->proctex_noise_a)
#define proctex_noise_p (c.fs->proctex_noise_p)
#define lighting_global_ambient (float3(c.fs->lighting_global_ambient))
#define light_src (c.fs->light_src)
#define const_color (c.fs->const_color)
#define tev_combiner_buffer_color (c.fs->tev_combiner_buffer_color)
#define tex_lod_bias (c.fs->tex_lod_bias)
#define tex_border_color (c.fs->tex_border_color)
#define blend_color (c.fs->blend_color)

#define gl_FragCoord (c.m_frag_coord)
#define primary_color (c.m_primary_color)
#define texcoord0 (c.m_texcoord0)
#define texcoord1 (c.m_texcoord1)
#define texcoord2 (c.m_texcoord2)
#define texcoord0_w (c.m_texcoord0_w)
#define normquat (c.m_normquat)
#define view (c.m_view)
#define texture_buffer_lut_lf (c.lut_lf)
#define texture_buffer_lut_rg (c.lut_rg)
#define texture_buffer_lut_rgba (c.lut_rgba)

// Texel buffers of two and four floats, read like GLSL's texelFetch.
float4 texelFetch(const device float2* buffer, int index) {
    return float4(buffer[index], 0.0, 1.0);
}
float4 texelFetch(const device float4* buffer, int index) {
    return buffer[index];
}
)";

inline constexpr std::string_view HelpersDef = R"(
vec3 quaternion_rotate(vec4 q, vec3 v) {
    return v + 2.0 * cross(q.xyz, cross(q.xyz, v) + q.w * v);
}

// Where that puts (0, 0, 1), for a quaternion of any length
vec3 quaternion_normal(vec4 q) {
    vec3 n = vec3(fma(q.x, q.z, q.w * q.y), fma(q.y, q.z, -(q.x * q.w)),
                  0.5 * (q.z * q.z + q.w * q.w - q.x * q.x - q.y * q.y));
    return n * (2.0 / dot(q, q));
}

// Hive: colors in whole steps from 0 to 255, as the PICA200 has them. A half has no room for parts of
// a step once 1024 is added, so converting to one rounds, at no cost of its own; floor() takes four
// times as long as an addition. The little that's added too makes halves go up.
#define HALF_STEPS 1024.0
#define ROUNDING 1024.000244140625

// 1024 more than a color from 0 to 1 has steps
half steps_of(float x) {
    return half(fma(x, 255.0, ROUNDING));
}

half3 steps_of(vec3 x) {
    return half3(fma(x, vec3(255.0), vec3(ROUNDING)));
}

half4 steps_of(vec4 x) {
    return half4(fma(x, vec4(255.0), vec4(ROUNDING)));
}

// Colors from 0 to 1, rounded to whole steps
float byteround(float x) {
    return fma(float(steps_of(x)), 1.0 / 255.0, -HALF_STEPS * (1.0 / 255.0));
}

vec3 byteround(vec3 x) {
    return fma(vec3(steps_of(x)), vec3(1.0 / 255.0), vec3(-HALF_STEPS * (1.0 / 255.0)));
}

vec4 byteround(vec4 x) {
    return fma(vec4(steps_of(x)), vec4(1.0 / 255.0), vec4(-HALF_STEPS * (1.0 / 255.0)));
}

// The same for colors that count in steps already
float whole_step(float x) {
    return float(half(x + ROUNDING)) - HALF_STEPS;
}

vec3 whole_step(vec3 x) {
    return vec3(half3(x + ROUNDING)) - HALF_STEPS;
}

vec4 whole_steps(vec4 x) {
    return vec4(steps_of(x)) - HALF_STEPS;
}

float getLod(vec2 coord) {
    vec2 d = max(abs(dfdx(coord)), abs(dfdy(coord)));
    return log2(max(d.x, d.y));
}

uvec2 DecodeShadow(uint pixel) {
    return uvec2(pixel >> 8, pixel & 0xFFu);
}
)";

// Same as GLSL's QuaternionDerivativesDef.
inline constexpr std::string_view QuaternionDerivativesDef = R"(
vec4 CorrectQuaternion(vec4 quat, vec3 bary) {
    vec4 quat_dx = dfdx(quat);
    vec4 quat_dy = dfdy(quat);
    vec2 bary_dx = dfdx(bary.xy);
    vec2 bary_dy = dfdy(bary.xy);
    float det = bary_dx.x * bary_dy.y - bary_dx.y * bary_dy.x;
    vec4 edge_0 = (quat_dx * bary_dy.y - quat_dy * bary_dx.y) / det;
    vec4 edge_1 = (quat_dy * bary_dx.x - quat_dx * bary_dy.x) / det;
    vec4 quat_2 = quat - bary.x * edge_0 - bary.y * edge_1;
    vec4 quat_0 = quat_2 + edge_0;
    vec4 quat_1 = quat_2 + edge_1;
    vec4 corrected = quat;
    if (dot(quat_0, quat_1) < 0.0) {
        corrected -= 2.0 * bary.y * quat_1;
    }
    if (dot(quat_0, quat_2) < 0.0) {
        corrected -= 2.0 * bary.z * quat_2;
    }
    return corrected;
}

// Whether a corner's quaternion points away from the first corner's. Only its sign matters, so one
// number per corner does, without dividing.
bool HasTurnedCorner(vec4 quat, vec4 first, vec3 bary) {
    float s = dot(quat, first);
    float s_dx = dfdx(s);
    float s_dy = dfdy(s);
    vec2 bary_dx = dfdx(bary.xy);
    vec2 bary_dy = dfdy(bary.xy);
    float det = bary_dx.x * bary_dy.y - bary_dx.y * bary_dy.x;
    float edge_0 = s_dx * bary_dy.y - s_dy * bary_dx.y;
    float edge_1 = s_dy * bary_dx.x - s_dx * bary_dy.x;
    float s_2 = s * det - bary.x * edge_0 - bary.y * edge_1;
    vec3 corners = vec3(s_2 + edge_0, s_2 + edge_1, s_2) * sign(det);
    return min(corners.x, min(corners.y, corners.z)) < 0.0;
}

// Few triangles have one, so the others skip working out all corners.
vec4 LightingQuaternion(vec4 quat, vec4 first, vec3 bary, bool always_correct) {
    if (always_correct || HasTurnedCorner(quat, first, bary)) {
        return CorrectQuaternion(quat, bary);
    }
    return quat;
}
)";

} // namespace Pica::Shader::Generator::MSL::Defs
