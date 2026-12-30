// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include <algorithm>
#include <array>
#include <cmath>
#include <optional>
#include <string>
#include <vector>
#include <boost/container/static_vector.hpp>
#include <fmt/format.h>
#include "common/assert.h"
#include "video_core/shader/generator/msl_shader_defs.h"
#include "video_core/shader/generator/msl_shader_gen.h"

namespace Pica::Shader::Generator::MSL {

using namespace Defs;

bool IsUberShaderCompatible(const FSConfig& config, const UserConfig& user,
                            const Profile& profile) {
    // Shadow rendering has its own ubershader (shadow = true below).
    return GLSL::UberShaderIncompatibility(config, user, profile, true) == nullptr;
}

namespace {

// Mirrors GLSL's UBER_FS_BODY statement by statement (and so FragmentModule). Keep them in sync.
constexpr std::string_view UberBody = R"(
// PICA enum values
#define TEX_2D 0
#define TEX_CUBE 1
#define TEX_SHADOW_2D 2
#define TEX_PROJECTION_2D 3
#define TEX_SHADOW_CUBE 4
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
#define NUM_TEV_STAGES 6
#define NUM_LIGHTS 8

/// What GLSL keeps in globals.
struct St {
    vec4 primary; // The vertex color
    vec4 primary_fragment_color;
    vec4 secondary_fragment_color;
    vec4 combiner_buffer;
    vec4 next_combiner_buffer;
    vec4 combiner_output;
    vec4 texel0;
    vec4 texel1;
    vec4 texel2;
    vec4 texel3;
};

// The vectors of the light being computed.
struct Lv {
    vec3 normal;
    vec3 tangent;
    vec3 light_vector;
    vec3 spot_dir;
    vec3 view_direction;
    float half_square; // The length of the viewer's and the light's directions together, squared
    float n_t;         // Between the normal and the tangent
    // The six lookup-table inputs, worked out once per light rather than once per table
    float n_h, v_h, n_v, l_n, l_s, t_h;
    int input_mask;
};

vec4 Texel(thread const St& s, int unit) {
    switch (unit & 3) {
    case 0: return s.texel0;
    case 1: return s.texel1;
    case 2: return s.texel2;
    default: return s.texel3;
    }
}

bool OutsideBorder(thread const Ctx& c, int unit, vec2 uv) {
    bool border_s = (u_tex2.y & (1 << (unit * 2))) != 0;
    bool border_t = (u_tex2.y & (1 << (unit * 2 + 1))) != 0;
    return (border_s && (uv.x < 0.0 || uv.x > 1.0)) || (border_t && (uv.y < 0.0 || uv.y > 1.0));
}

// Same as getLod(coord * size) in the specialized shaders.
float LodFromDerivatives(vec2 duv, ivec2 size) {
    vec2 d = duv * vec2(size);
    return log2(max(d.x, d.y));
}

// ---------------------------------------------------------------------------------------------
// Shadows (same math as the specialized generator)
// ---------------------------------------------------------------------------------------------

#ifdef SHADOW_RENDERING
uint EncodeShadow(uvec2 pixel) {
    return (pixel.x << 8) | pixel.y;
}

uint UpdateShadow(thread const Ctx& c, uint pixel, uint d, uint s) {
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
#endif

float CompareShadow(uint pixel, uint z) {
    uvec2 p = DecodeShadow(pixel);
    return p.x <= z ? 0.0 : float(p.y) * (1.0 / 255.0);
}

float mix2(vec4 s, vec2 a) {
    vec2 t = mix(s.xy, s.zw, a.yy);
    return mix(t.x, t.y, a.x);
}

float SampleShadow2D(texture2d<uint> shadow_texture_px, ivec2 uv, uint z) {
    ivec2 size = ivec2(shadow_texture_px.get_width(), shadow_texture_px.get_height());
    if (any(uv < ivec2(0)) || any(uv >= size))
        return 1.0;
    return CompareShadow(shadow_texture_px.read(uint2(uv)).x, z);
}

vec4 shadowTexture(thread const Ctx& c, texture2d<uint> shadow_texture_px, vec2 uv, float w) {
    if (u_fb2.y == 0) {
        uv /= w;
    }
    uint z = uint(max(0, int(min(abs(w), 1.0) * float(0xFFFFFF)) - shadow_texture_bias));
    vec2 coord = vec2(shadow_texture_px.get_width(), shadow_texture_px.get_height()) * uv - vec2(0.5);
    vec2 coord_floor = floor(coord);
    vec2 f = coord - coord_floor;
    ivec2 i = ivec2(coord_floor);
    vec4 s = vec4(
        SampleShadow2D(shadow_texture_px, i              , z),
        SampleShadow2D(shadow_texture_px, i + ivec2(1, 0), z),
        SampleShadow2D(shadow_texture_px, i + ivec2(0, 1), z),
        SampleShadow2D(shadow_texture_px, i + ivec2(1, 1), z));
    return vec4(mix2(s, f));
}

#ifndef LEAN
uvec4 SampleShadowCube(texture2d<uint> face, ivec2 i00, ivec2 i10, ivec2 i01, ivec2 i11) {
    return uvec4(
        face.read(uint2(i00)).r,
        face.read(uint2(i10)).r,
        face.read(uint2(i01)).r,
        face.read(uint2(i11)).r);
}

vec4 shadowTextureCube(thread const Ctx& c, texture2d<uint> face0, texture2d<uint> face1,
                       texture2d<uint> face2, texture2d<uint> face3, texture2d<uint> face4,
                       texture2d<uint> face5, vec2 uv, float w) {
    ivec2 size = ivec2(face0.get_width(), face0.get_height());
    vec3 cv = vec3(uv, w);
    vec3 a = abs(cv);
    if (a.x > a.y && a.x > a.z) {
        w = a.x;
        uv = -cv.zy;
        if (cv.x < 0.0) uv.x = -uv.x;
    } else if (a.y > a.z) {
        w = a.y;
        uv = cv.xz;
        if (cv.y < 0.0) uv.y = -uv.y;
    } else {
        w = a.z;
        uv = -cv.xy;
        if (cv.z > 0.0) uv.x = -uv.x;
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
    uvec4 pixels;
    if (a.x > a.y && a.x > a.z) {
        pixels = cv.x > 0.0 ? SampleShadowCube(face0, i00, i10, i01, i11)
                            : SampleShadowCube(face1, i00, i10, i01, i11);
    } else if (a.y > a.z) {
        pixels = cv.y > 0.0 ? SampleShadowCube(face2, i00, i10, i01, i11)
                            : SampleShadowCube(face3, i00, i10, i01, i11);
    } else {
        pixels = cv.z > 0.0 ? SampleShadowCube(face4, i00, i10, i01, i11)
                            : SampleShadowCube(face5, i00, i10, i01, i11);
    }
    vec4 s = vec4(
        CompareShadow(pixels.x, z),
        CompareShadow(pixels.y, z),
        CompareShadow(pixels.z, z),
        CompareShadow(pixels.w, z));
    return vec4(mix2(s, f));
}
#endif

// (Worked out where a unit samples: draws use one texture more often than three.)
vec2 TexCoordChange(vec2 uv) {
    return max(abs(dfdx(uv)), abs(dfdy(uv)));
}

// How far a texture is scaled down, in halvings. The settings say when that makes no difference: the
// texture has one size, and the same filter whether it's scaled up or down.
float SizeStep(thread const Ctx& c, int unit, vec2 uv, ivec2 size) {
    if ((u_tex2.y & (64 << unit)) != 0) {
        return 0.0;
    }
    return LodFromDerivatives(TexCoordChange(uv), size) + tex_lod_bias[unit];
}

vec4 SampleTexUnit0(thread const Ctx& c, texture2d<float> tex0, sampler tex0_s,
                    texturecube<float> tex0_cube, texture2d<uint> shadow_texture_px
#ifndef LEAN
                    , texture2d<uint> face0, texture2d<uint> face1, texture2d<uint> face2,
                    texture2d<uint> face3, texture2d<uint> face4, texture2d<uint> face5
#endif
                    ) {
    int type = u_tex.x;
    vec4 result;
    if (type == TEX_2D) {
        const ivec2 size = ivec2(tex0.get_width(), tex0.get_height());
        result = tex0.sample(tex0_s, texcoord0, level(SizeStep(c, 0, texcoord0, size)));
    } else if (type == TEX_PROJECTION_2D) {
        result = tex0.sample(tex0_s, texcoord0 / texcoord0_w);
    } else if (type == TEX_CUBE) {
        result = tex0_cube.sample(tex0_s, vec3(texcoord0, texcoord0_w));
    } else if (type == TEX_SHADOW_2D) {
        result = shadowTexture(c, shadow_texture_px, texcoord0, texcoord0_w);
#ifndef LEAN
    } else if (type == TEX_SHADOW_CUBE) {
        result = shadowTextureCube(c, face0, face1, face2, face3, face4, face5, texcoord0,
                                   texcoord0_w);
#endif
    } else {
        return vec4(0.0);
    }
    return OutsideBorder(c, 0, texcoord0) ? tex_border_color[0] : result;
}

vec4 SampleTexUnit1(thread const Ctx& c, texture2d<float> tex1, sampler tex1_s) {
    const ivec2 size = ivec2(tex1.get_width(), tex1.get_height());
    vec4 result = tex1.sample(tex1_s, texcoord1, level(SizeStep(c, 1, texcoord1, size)));
    return OutsideBorder(c, 1, texcoord1) ? tex_border_color[1] : result;
}

vec4 SampleTexUnit2(thread const Ctx& c, texture2d<float> tex2, sampler tex2_s) {
    vec2 uv = u_tex.y != 0 ? texcoord1 : texcoord2;
    const ivec2 size = ivec2(tex2.get_width(), tex2.get_height());
    vec4 result = tex2.sample(tex2_s, uv, level(SizeStep(c, 2, uv, size)));
    return OutsideBorder(c, 2, uv) ? tex_border_color[2] : result;
}

// ---------------------------------------------------------------------------------------------
// Procedural texture
// ---------------------------------------------------------------------------------------------

#ifndef LEAN
constant int proctex_rand1d_table[16] = {0, 4, 10, 8, 4, 9, 7, 12, 5, 15, 13, 14, 11, 15, 2, 11};
constant int proctex_rand2d_table[16] = {10, 2, 15, 8, 0, 7, 4, 5, 5, 13, 2, 6, 13, 9, 3, 14};

float ProcTexLookupLUT(thread const Ctx& c, int offset, float coord) {
    coord *= 128.0;
    float index_i = clamp(floor(coord), 0.0, 127.0);
    float index_f = coord - index_i;
    vec2 entry = texelFetch(texture_buffer_lut_rg, int(index_i) + offset).rg;
    return clamp(entry.r + entry.g * index_f, 0.0, 1.0);
}

int ProcTexNoiseRand1D(int v) {
    return ((v % 9 + 2) * 3 & 0xF) ^ proctex_rand1d_table[(v / 9) & 0xF];
}

float ProcTexNoiseRand2D(vec2 point) {
    int u2 = ProcTexNoiseRand1D(int(point.x));
    int v2 = ProcTexNoiseRand1D(int(point.y));
    v2 += ((u2 & 3) == 1) ? 4 : 0;
    v2 ^= (u2 & 1) * 6;
    v2 += 10 + u2;
    v2 &= 0xF;
    v2 ^= proctex_rand2d_table[u2];
    return -1.0 + float(v2) * (2.0 / 15.0);
}

float ProcTexNoiseCoef(thread const Ctx& c, vec2 x) {
    vec2 grid = 9.0 * proctex_noise_f * abs(x + proctex_noise_p);
    vec2 point = floor(grid);
    vec2 frac = grid - point;

    float g0 = ProcTexNoiseRand2D(point) * (frac.x + frac.y);
    float g1 = ProcTexNoiseRand2D(point + vec2(1.0, 0.0)) * (frac.x + frac.y - 1.0);
    float g2 = ProcTexNoiseRand2D(point + vec2(0.0, 1.0)) * (frac.x + frac.y - 1.0);
    float g3 = ProcTexNoiseRand2D(point + vec2(1.0, 1.0)) * (frac.x + frac.y - 2.0);

    float x_noise = ProcTexLookupLUT(c, proctex_noise_lut_offset, frac.x);
    float y_noise = ProcTexLookupLUT(c, proctex_noise_lut_offset, frac.y);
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

float ProcTexCombineAndMap(thread const Ctx& c, int combiner, float u, float v, int offset) {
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
    return ProcTexLookupLUT(c, offset, combined);
}

vec4 SampleProcTexColor(thread const Ctx& c, float lut_coord, int level) {
    level = clamp(level, 0, 7);
    int lut_width = u_proctex[2].z >> level;
    int lut_offsets[8] = {u_proctex[3].x, u_proctex[3].y, u_proctex[3].z, u_proctex[3].w,
                          0xF0, 0xF8, 0xFC, 0xFE};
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

vec4 ProcTex(thread const Ctx& c) {
    int coord = u_proctex[0].x;
    vec2 uv = abs(coord == 1 ? texcoord1 : (coord == 2 ? texcoord2 : texcoord0));

    vec2 duv = max(abs(dfdx(uv)), abs(dfdy(uv)));
    float lod = log2(abs(float(u_proctex[2].z) * proctex_bias) * (duv.x + duv.y));
    if (proctex_bias == 0.0) lod = 0.0;
    lod = clamp(lod, u_proctex_lod.x, u_proctex_lod.y);

    int u_clamp = u_proctex[0].y;
    int v_clamp = u_proctex[0].z;
    float u_shift = ProcTexShiftOffset(uv.y, u_proctex[2].x, u_clamp);
    float v_shift = ProcTexShiftOffset(uv.x, u_proctex[2].y, v_clamp);

    if (u_proctex[1].w != 0) {
        uv += proctex_noise_a * ProcTexNoiseCoef(c, uv);
        uv = abs(uv);
    }

    float u = ProcTexClamp(uv.x + u_shift, u_clamp);
    float v = ProcTexClamp(uv.y + v_shift, v_clamp);

    float lut_coord = ProcTexCombineAndMap(c, u_proctex[0].w, u, v, proctex_color_map_offset);

    int lut_filter = u_proctex[1].y;
    vec4 final_color;
    if (lut_filter == 0 || lut_filter == 1) {
        final_color = SampleProcTexColor(c, lut_coord, 0);
    } else if (lut_filter == 2 || lut_filter == 3) {
        final_color = SampleProcTexColor(c, lut_coord, int(round(lod)));
    } else {
        int lod_i = int(lod);
        float lod_f = fract(lod);
        final_color = mix(SampleProcTexColor(c, lut_coord, lod_i),
                          SampleProcTexColor(c, lut_coord, lod_i + 1), lod_f);
    }

    if (u_proctex[1].z != 0) {
        float final_alpha =
            ProcTexCombineAndMap(c, u_proctex[1].x, u, v, proctex_alpha_map_offset);
        return vec4(final_color.xyz, final_alpha);
    }
    return final_color;
}
#endif

// ---------------------------------------------------------------------------------------------
// Fragment lighting
// ---------------------------------------------------------------------------------------------

#ifndef UNLIT
/// Where a lighting table starts in the table buffer.
int LutPlace(thread const Ctx& c, int sampler) {
    // Read as one array: picking a vector's component by a changing index costs far more.
    return ((constant int*)lighting_lut_offset)[sampler];
}

float LookupLightingLUT(thread const Ctx& c, int place, int index, float delta) {
    vec2 entry = texelFetch(texture_buffer_lut_lf, place + index).rg;
    return fma(entry.g, delta, entry.r);
}

float LookupLightingLUTUnsigned(thread const Ctx& c, int place, float pos) {
    // (Never negative. Whole numbers are cut off by the conversion, which limits them to 0 too.)
    int index = int(min(uint(pos * 256.0), 255u));
    float delta = fma(pos, 256.0, -float(index));
    return LookupLightingLUT(c, place, index, delta);
}

float LookupLightingLUTSigned(thread const Ctx& c, int place, float pos) {
    int index = int(min(uint(fma(pos, 128.0, 128.0)), 255u));
    float delta = fma(pos, 128.0, 128.0 - float(index));
    return LookupLightingLUT(c, place, index ^ 128, delta); // The negative half comes second.
}

// Only the inputs the draw's tables use: bit n for input n, from every table that's on (the same
// for all of the draw's pixels).
int LightingInputMask(thread const Ctx& c) {
    int mask = 0;
    for (int t = 0; t < 7; ++t) {
        if (u_lut[t].x != 0) {
            mask |= 1 << (u_lut[t].z & 7);
        }
    }
    return mask;
}
#define NEEDS_INPUT(n) ((l.input_mask & (1 << (n))) != 0)

// The inputs that only need the light's own direction. The one between the viewer and the normal is
// the same for every light (ComputeLighting).
void LightInputs(thread const Ctx& c, thread Lv& l) {
    l.l_n = dot(l.light_vector, l.normal);
    l.l_s = 0.0;
    if (NEEDS_INPUT(4)) {
        l.l_s = dot(l.light_vector, l.spot_dir);
    }
}

// The inputs from the direction halfway between the light and the viewer. Both have length 1, so the
// viewer's part of their sum is half of its square.
void HalfwayInputs(thread const Ctx& c, thread Lv& l) {
    const vec3 sum = l.view_direction + l.light_vector;
    l.half_square = dot(sum, sum);
    const float to_unit = rsqrt(max(l.half_square, 1e-20));
    l.n_h = dot(l.normal, sum) * to_unit;
    l.v_h = 0.5 * l.half_square * to_unit;
    l.t_h = 0.0;
#ifndef LIGHT_NO_BUMP // (No tangent frame there)
    if (u_light[1].z == LIGHTING_CONFIG7) {
        // Of its projection on the surface
        l.t_h = fma(dot(sum, l.tangent), to_unit, -l.n_h * l.n_t);
    }
#endif
}

float LightingLutInput(thread const Ctx& c, thread const Lv& l, int input_type) {
    switch (input_type) {
    case 0: return l.n_h;
    case 1: return l.v_h;
    case 2: return l.n_v;
    case 3: return l.l_n;
    case 4: return l.l_s;
    case 5: return l.t_h;
    default: return 0.0;
    }
}

// Mirrors get_lut_value in the specialized generator, including its choice of looking up the
// two-sided flag with the hardware light number.
float LightingLutValue(thread const Ctx& c, thread const Lv& l, int lut, int place,
                       int two_sided) {
    float index = LightingLutInput(c, l, u_lut[lut].z);
    if (u_lut[lut].y != 0) {
        index = two_sided != 0 ? abs(index) : max(index, 0.0);
        return LookupLightingLUTUnsigned(c, place, index);
    }
    return LookupLightingLUTSigned(c, place, index);
}

float LutScale(thread const Ctx& c, int lut) {
#ifndef USE_CONSTANTS
    // Read as one array: picking a vector's component by a changing index costs far more.
    return ((constant float*)u_lut_scale)[lut];
#else
    return u_lut_scale[lut >> 2][lut & 3]; // Function constants: folds to one value
#endif
}

#ifndef USE_CONSTANTS
// What a table gives, with how it's read as numbers instead of choices
float TableValue(thread const Ctx& c, int place, float pos, constant UberTable& table,
                 float two_sided) {
    // Negative inputs: the same with 1, 0 with 0, and as they are with -1
    const float sides = fma(table.sided + 1.0, two_sided, table.sided);
    pos = max(pos, -pos * sides);
    const int index = int(min(uint(fma(pos, table.steps, table.offset)), 255u));
    const float delta = fma(pos, table.steps, table.offset - float(index));
    return table.scale * LookupLightingLUT(c, place, index ^ int(table.offset), delta);
}

float TableInput(thread const Ctx& c, thread const Lv& l, int lut) {
#ifdef USUAL_INPUTS
    if (lut == LUT_SP) {
        return l.l_s;
    }
    if (lut == LUT_RR) {
        return l.n_h;
    }
    return dot(vec4(l.n_h, l.v_h, l.n_v, l.l_n), c.tables[lut].usual_input);
#else
    return LightingLutInput(c, l, u_lut[lut].z);
#endif
}
#endif

// One light's share of the lighting, for the light in slot light_index.
void ApplyLight(thread const Ctx& c, thread Lv& l, int light_index, int src_num, vec4 shadow,
                thread vec4& diffuse_sum, thread vec4& specular_sum,
                thread float& clamp_highlights, thread float& geo_factor) {
    float light_distance = 0.0;
    vec3 refl_value = vec3(0.0);
    float dot_product = 0.0;
#if defined(USE_CONSTANTS) && !defined(MATERIAL_ONLY)
    ivec4 light = u_lights[light_index];
    int num = light.x & 7;
    int flags = light.w;
    const bool directional = light.y != 0;
    const bool two_sided_diffuse = light.z != 0;
    // The light's number is a constant here, so these read the uniforms directly.
#define LIGHT_VEC(field) vec3(light_src[num].field)
#define LIGHT_ATTEN_BIAS light_src[num].dist_atten_bias
#define LIGHT_ATTEN_SCALE light_src[num].dist_atten_scale
#define LIGHT_SP_PLACE LutPlace(c, SAMPLER_SP + num)
#define LIGHT_DA_PLACE LutPlace(c, SAMPLER_DA + num)
#define LIGHT_TWO_SIDED u_lights[num & 7].z
#else
    // The same values, put in slot order for each draw: one read, no lookups by light number.
    constant UberLight& slot = c.lights[light_index];
#define LIGHT_VEC(field) slot.field.xyz
#define LIGHT_ATTEN_BIAS slot.atten.x
#define LIGHT_ATTEN_SCALE slot.atten.y
#define LIGHT_SP_PLACE slot.info.x
#define LIGHT_DA_PLACE slot.info.y
#define LIGHT_TWO_SIDED slot.info.z
#define LIGHT_BY_NUMBERS
    // Worked out once per draw, by PrepareUberDraw: lights that add nothing aren't there.
    const int flags = slot.info.w;
#endif
#ifdef USE_CONSTANTS
#define TABLE_AT(lut, place) \
    (LutScale(c, lut) * LightingLutValue(c, l, lut, place, LIGHT_TWO_SIDED))
#else
#define TABLE_AT(lut, place) \
    TableValue(c, place, TableInput(c, l, lut), c.tables[lut], slot.diffuse.w)
#endif
#define TABLE(lut, sampler) TABLE_AT(lut, LutPlace(c, sampler))

#if defined(USE_CONSTANTS) && !defined(MATERIAL_ONLY)
    // Zero colors make a part add exactly nothing: its table reads are left out.
    bool has_specular = any(LIGHT_VEC(specular_0) != vec3(0.0)) ||
                        any(LIGHT_VEC(specular_1) != vec3(0.0));
    const bool has_diffuse = any(LIGHT_VEC(diffuse) != vec3(0.0)) ||
                             any(LIGHT_VEC(ambient) != vec3(0.0));
#ifndef LIGHT_NO_FRESNEL
    // The last light's alpha, whatever its colors are and wherever it reaches.
    const bool has_fresnel = light_index == src_num - 1 && u_lut[LUT_FR].x != 0;
#else
    const bool has_fresnel = false;
#endif
    if (!has_specular && !has_diffuse && !has_fresnel) {
        return;
    }
#else
#ifndef LIGHT_DIFFUSE_ONLY
    bool has_specular = (flags & 0x100) != 0;
#else
    bool has_specular = false;
#endif
    const bool has_diffuse = (flags & 0x80) != 0;
#ifndef LIGHT_NO_FRESNEL
    const bool has_fresnel = (flags & 0x200) != 0 && u_lut[LUT_FR].x != 0;
#else
    const bool has_fresnel = false;
#endif
#endif

#ifdef LIGHT_BY_NUMBERS
    const vec3 light_vector = fma(view, vec3(slot.position.w), LIGHT_VEC(position));
#else
    vec3 light_vector = LIGHT_VEC(position);
    if (!directional) {
        light_vector += view;
    }
#endif
    const float square = max(dot(light_vector, light_vector), 1e-20);
    const float to_unit = rsqrt(square);
    light_distance = square * to_unit;

    // Everything below is multiplied by both attenuations: a pixel the light doesn't reach is done
    // as soon as one of them is 0, before the other tables are read.
    float dist_atten = 1.0;
    if ((flags & 1) != 0) {
        float index = clamp(LIGHT_ATTEN_SCALE * light_distance + LIGHT_ATTEN_BIAS, 0.0, 1.0);
        dist_atten = LookupLightingLUTUnsigned(c, LIGHT_DA_PLACE, index);
        if (dist_atten == 0.0 && !has_fresnel) {
            return;
        }
    }

    l.light_vector = light_vector * to_unit;
    l.spot_dir = vec3(LIGHT_VEC(spot_direction));
    LightInputs(c, l);

#ifndef LIGHT_DIFFUSE_ONLY
    const bool has_spot = (flags & 2) != 0 && u_lut[LUT_SP].x != 0;
#else
    const bool has_spot = false;
#endif
#ifndef USUAL_INPUTS
    // Its table can also be read by one of the halfway inputs, which come later.
    const bool spot_first = has_spot && u_lut[LUT_SP].z >= 2 && u_lut[LUT_SP].z <= 4;
#else
    const bool spot_first = has_spot;
#endif
#define SPOT_ATTEN TABLE_AT(LUT_SP, LIGHT_SP_PLACE)
    float spot_atten = 1.0;
    if (spot_first) {
        spot_atten = SPOT_ATTEN;
        if (spot_atten == 0.0 && !has_fresnel) {
            return;
        }
    }

    HalfwayInputs(c, l);
    if (has_spot && !spot_first) {
        spot_atten = SPOT_ATTEN;
    }
#undef SPOT_ATTEN

#ifdef LIGHT_BY_NUMBERS
    dot_product = max(l.l_n, -l.l_n * slot.spot_direction.w); // Two-sided with 1
#else
    if (two_sided_diffuse) {
        dot_product = abs(l.l_n);
    } else {
        dot_product = max(l.l_n, 0.0);
    }
#endif

    if (u_light[1].y != 0) {
        clamp_highlights = sign(dot_product);
    }

#ifndef LIGHT_NO_FRESNEL
    if (has_fresnel) {
        float value = TABLE(LUT_FR, SAMPLER_FR);
        if (u_light[1].w != 0) {
            diffuse_sum.a = value;
        }
        if (u_light[2].x != 0) {
            specular_sum.a = value;
        }
    }
#endif

    if (dist_atten == 0.0 || spot_atten == 0.0) {
        return;
    }
    has_specular = has_specular && clamp_highlights != 0.0; // Facing away from the light

    if ((flags & 12) != 0) {
        geo_factor = l.half_square == 0.0 ? 0.0 : min(dot_product / l.half_square, 1.0);
    }

#ifndef LIGHT_NO_SHADOW // (Shadow is 1 there)
    bool shadow_enable = (flags & 16) != 0;
    vec3 shadow_primary = (u_light[2].z != 0 && shadow_enable) ? shadow.rgb : vec3(1.0);
    vec3 shadow_secondary = (u_light[2].w != 0 && shadow_enable) ? shadow.rgb : vec3(1.0);
#else
    const vec3 shadow_primary = vec3(1.0);
    const vec3 shadow_secondary = vec3(1.0);
#endif

    if (has_diffuse) {
        diffuse_sum.rgb += ((LIGHT_VEC(diffuse) * dot_product * shadow_primary) +
                            LIGHT_VEC(ambient)) * dist_atten * spot_atten;
    }

    if (has_specular) {
        float d0_lut_value = 1.0;
        if (u_lut[LUT_D0].x != 0) {
            d0_lut_value = TABLE(LUT_D0, SAMPLER_D0);
        }
        vec3 specular_0 = d0_lut_value * LIGHT_VEC(specular_0);
        if ((flags & 4) != 0) {
            specular_0 *= geo_factor;
        }

        // Branches, not selects: a select may do both sides' table reads.
        refl_value.r = 1.0;
        if (u_lut[LUT_RR].x != 0) {
            refl_value.r = TABLE(LUT_RR, SAMPLER_RR);
        }
        refl_value.g = refl_value.r;
        refl_value.b = refl_value.r;
#ifndef LIGHT_NO_RGB // (Only the red table there, which stands for all three)
        if (u_lut[LUT_RG].x != 0) {
            refl_value.g = TABLE(LUT_RG, SAMPLER_RG);
        }
        if (u_lut[LUT_RB].x != 0) {
            refl_value.b = TABLE(LUT_RB, SAMPLER_RB);
        }
#endif

        float d1_lut_value = 1.0;
        if (u_lut[LUT_D1].x != 0) {
            d1_lut_value = TABLE(LUT_D1, SAMPLER_D1);
        }
        vec3 specular_1 = d1_lut_value * refl_value * LIGHT_VEC(specular_1);
        if ((flags & 8) != 0) {
            specular_1 *= geo_factor;
        }
        specular_sum.rgb += (specular_0 + specular_1) * clamp_highlights * dist_atten *
                            spot_atten * shadow_secondary;
    }
#undef LIGHT_VEC
#undef LIGHT_ATTEN_BIAS
#undef LIGHT_ATTEN_SCALE
#undef LIGHT_SP_PLACE
#undef LIGHT_DA_PLACE
#undef LIGHT_TWO_SIDED
#undef LIGHT_BY_NUMBERS
#undef TABLE
#undef TABLE_AT
}

void ComputeLighting(thread const Ctx& c, thread St& s, vec4 bump_texel, vec4 shadow_texel) {
    vec4 diffuse_sum = vec4(0.0, 0.0, 0.0, 1.0);
    vec4 specular_sum = vec4(0.0, 0.0, 0.0, 1.0);
    float clamp_highlights = 1.0;
    float geo_factor = 1.0;
    Lv l;
#ifdef USE_CONSTANTS
    l.input_mask = LightingInputMask(c);
#else
    l.input_mask = u_light_count >> 8; // From PrepareUberDraw
#endif
    l.light_vector = vec3(0.0);
    l.spot_dir = vec3(0.0);

#ifndef LIGHT_NO_BUMP
    vec3 surface_normal = vec3(0.0, 0.0, 1.0);
    vec3 surface_tangent = vec3(1.0, 0.0, 0.0);
    int bump_mode = u_light[0].z;
    if (bump_mode == 1) {
        surface_normal = 2.0 * bump_texel.rgb - 1.0;
        if (u_light[1].x != 0) {
            float val = (1.0 - (surface_normal.x*surface_normal.x +
                                surface_normal.y*surface_normal.y));
            surface_normal.z = sqrt(max(val, 0.0));
        }
    } else if (bump_mode == 2) {
        surface_tangent = 2.0 * bump_texel.rgb - 1.0;
    }
#endif

    // As the specialized shaders: the quaternions of the triangle's corners, corrected from the
    // pixel's place in it.
    const vec4 quaternion =
        LightingQuaternion(normquat, c.m_first_quat, c.m_bary, (u_tex2.y & 512) != 0);
#ifndef LIGHT_NO_BUMP
    const vec4 normalized_normquat = normalize(quaternion);
    l.normal = vec3(quaternion_rotate(normalized_normquat, surface_normal));
    l.tangent = vec3(quaternion_rotate(normalized_normquat, surface_tangent));
#else
    l.normal = quaternion_normal(quaternion);
    l.tangent = vec3(0.0);
#endif

    vec4 shadow = vec4(1.0);
#ifndef LIGHT_NO_SHADOW
    if (u_light[2].y != 0) {
        shadow = shadow_texel;
        if (u_light[3].x != 0) {
            shadow = vec4(1.0) - shadow;
        }
    }
#endif

    l.view_direction = vec3(normalize(view));
    l.n_v = dot(l.normal, l.view_direction);
#ifndef LIGHT_NO_BUMP
    l.n_t = dot(l.normal, l.tangent);
#else
    l.n_t = 0.0;
#endif

    // Clamped so that garbage uniform data can never produce a runaway loop (GPU hang).
    int src_num = clamp(u_light_count & 0xFF, 0, NUM_LIGHTS);
    int first = 0;
#ifdef LIGHT_DIFFUSE_ONLY
    // The first one known by number: what its settings choose is worked out once per draw. Only
    // light this simple gains from it.
    if (src_num > 0) {
        ApplyLight(c, l, 0, src_num, shadow, diffuse_sum, specular_sum, clamp_highlights,
                   geo_factor);
    }
    first = 1;
#endif
    for (int light_index = first; light_index < src_num; ++light_index) {
        ApplyLight(c, l, light_index, src_num, shadow, diffuse_sum, specular_sum, clamp_highlights,
                   geo_factor);
    }

#ifndef LIGHT_NO_SHADOW
    if (u_light[3].y != 0) {
        if (u_light[1].w != 0) {
            diffuse_sum.a *= shadow.a;
        }
        if (u_light[2].x != 0) {
            specular_sum.a *= shadow.a;
        }
    }
#endif

    diffuse_sum.rgb += lighting_global_ambient;
    s.primary_fragment_color = clamp(diffuse_sum, vec4(0.0), vec4(1.0));
    s.secondary_fragment_color = clamp(specular_sum, vec4(0.0), vec4(1.0));
}
#endif

// ---------------------------------------------------------------------------------------------
// Texture combiners, from 0 to 1 in whole steps of 1/255 (Hive): limiting colors to that is free
// ---------------------------------------------------------------------------------------------

vec4 GetSource(thread const Ctx& c, thread const St& s, uint source, int stage) {
    switch (source) {
    case 0u: return s.primary;
    case 1u: return s.primary_fragment_color;
    case 2u: return s.secondary_fragment_color;
    case 3u: return s.texel0;
    case 4u: return s.texel1;
    case 5u: return s.texel2;
    case 6u: return s.texel3;
    case 13u: return s.combiner_buffer;
    case 14u: return byteround(const_color[stage]);
    case 15u: return s.combiner_output;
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
#ifndef SIMPLE_COMBINERS // (Only replace, modulate and add there)
    case 3u: return r1 + r2 - vec3(0.5);
    case 4u: return fma(r1 - r2, r3, r2);
    case 5u: return r1 - r2;
#ifndef NO_DOT3
    case 6u:
    case 7u: return vec3(dot(r1 - vec3(0.5), r2 - vec3(0.5)) * 4.0);
#endif
    case 8u: return fma(r1, r2, r3);
    case 9u: return saturate(r1 + r2) * r3;
#endif
    default: return vec3(0.0);
    }
}

float AlphaCombine(uint op, float r1, float r2, float r3) {
    switch (op) {
    case 0u: return r1;
    case 1u: return r1 * r2;
    case 2u: return r1 + r2;
#ifndef SIMPLE_COMBINERS
    case 3u: return r1 + r2 - 0.5;
    case 4u: return fma(r1 - r2, r3, r2);
    case 5u: return r1 - r2;
    case 8u: return fma(r1, r2, r3);
    case 9u: return saturate(r1 + r2) * r3;
#endif
    default: return 0.0;
    }
}

// Whether an operation can give parts of a step: all but textures and light have whole ones.
bool GivesParts(uint op, uint source1, uint source2) {
#ifdef USE_CONSTANTS
    const bool whole1 = source1 == 0u || source1 > 6u;
    const bool whole2 = source2 == 0u || source2 > 6u;
    return !(whole1 && (op == 0u || ((op == 2u || op == 5u) && whole2)));
#else
    return true; // Asking costs more than rounding.
#endif
}

// What a stage hands on: limited, rounded, multiplied and limited again
vec3 FinishStage(vec3 x, uint scale, bool rounds) {
    x = saturate(x);
    if (rounds) {
        const float step = float(scale) * (1.0 / 255.0);
        return saturate(fma(vec3(steps_of(x)), vec3(step), vec3(-HALF_STEPS * step)));
    }
    return scale == 1u ? x : saturate(x * float(scale));
}

float FinishStage(float x, uint scale, bool rounds) {
    x = saturate(x);
    if (rounds) {
        const float step = float(scale) * (1.0 / 255.0);
        return saturate(fma(float(steps_of(x)), step, -HALF_STEPS * step));
    }
    return scale == 1u ? x : saturate(x * float(scale));
}

uint Multiplier(uint scale) {
    return scale < 3u ? (1u << scale) : 1u;
}

#ifndef USE_CONSTANTS
// One of a source's parts for all of the color, or its own three, and one for the alpha
vec4 TakeParts(vec4 v, uint how) {
    const uint color = extract_bits(how, 4, 3);
    const uint alpha = extract_bits(how, 7, 2);
    vec3 rgb = v.rgb;
    rgb = color == 1u ? v.aaa : rgb;
    rgb = color == 2u ? v.rrr : rgb;
    rgb = color == 3u ? v.ggg : rgb;
    rgb = color == 4u ? v.bbb : rgb;
    float a = v.a;
    a = alpha == 1u ? v.r : a;
    a = alpha == 2u ? v.g : a;
    a = alpha == 3u ? v.b : a;
    return vec4(rgb, a);
}

// Stages that PrepareUberDraw could write as sums and products of up to four of their sources,
// with all the rest worked out once per draw
vec4 WithX(vec4 x, constant UberStage& stage) {
    return fma(x, stage.x, stage.start);
}

vec4 WithY(vec4 color, vec4 x, vec4 y, constant UberStage& stage) {
    return fma(y, fma(x, stage.xy, stage.y), color);
}

vec4 WithZ(vec4 color, vec4 x, vec4 y, vec4 z, constant UberStage& stage) {
    return fma(z, fma(y, stage.yz, fma(x, stage.xz, stage.z)), color);
}

vec4 Finished(vec4 color, constant UberStage& stage) {
    return saturate(fma(vec4(steps_of(saturate(color))), stage.scale, stage.shift));
}

// Two curves of a color added up, each two steps of numbers. The first only adds or takes away whole
// steps, so rounding the color once will do.
vec3 Curve(vec3 whole, constant UberStage& first, constant UberStage& then) {
    const vec3 x = saturate(fma(saturate(fma(whole, first.x.rgb, first.start.rgb)), first.y.rgb,
                                first.w.rgb));
    return saturate(fma(vec3(steps_of(saturate(fma(x, then.x.rgb, then.start.rgb)))),
                        then.scale.rgb, then.shift.rgb));
}

vec4 TwoCurves(vec3 color, constant UberStage* stages) {
    const vec3 whole = byteround(color);
    const vec3 sum = Curve(whole, stages[0], stages[1]) + Curve(whole, stages[2], stages[3]);
    return vec4(saturate(fma(sum, stages[4].x.rgb, stages[4].start.rgb)), stages[4].start.a);
}

#ifndef LAYER_SHAPE
vec4 ReadySource(thread const St& s, uint how) {
    vec4 v;
    switch (how & 0xFu) {
    case 0u: v = s.primary; break;
#ifndef UNLIT
    case 1u: v = s.primary_fragment_color; break;
    case 2u: v = s.secondary_fragment_color; break;
#endif
    case 3u: v = s.texel0; break;
    case 4u: v = s.texel1; break;
    case 5u: v = s.texel2; break;
#ifndef LEAN
    case 6u: v = s.texel3; break;
#endif
    case 13u: v = s.combiner_buffer; break;
    default: v = s.combiner_output; break;
    }
    if ((how & 0x200u) != 0u) {
        v = TakeParts(v, how);
    }
    return v;
}

// X is what the stage gets (the first one gets nothing, so there it's the vertices' color): nearly
// all stages use that, and only the others have to be picked.
void RunReadyStage(thread St& s, constant UberStage& stage, int index) {
    const uint how = stage.how.x;
    vec4 x = index == 0 ? s.primary : s.combiner_output;
    if ((how & 0x200u) != 0u) {
        x = TakeParts(x, how);
    }
    vec4 y = vec4(0.0);
    vec4 color = WithX(x, stage);
    if ((how & 0x400u) != 0u) {
        y = ReadySource(s, stage.how.y);
        color = WithY(color, x, y, stage);
        if ((how & 0x20000u) != 0u) {
            color = fma(ReadySource(s, stage.how.w), stage.w, color);
        }
    }
    if ((how & 0x10000u) != 0u) {
        const vec4 z = ReadySource(s, stage.how.z);
        if ((how & 0x40000u) != 0u) {
            color = saturate(color) * fma(z, stage.z, stage.xz);
        } else {
            color = WithZ(color, x, y, z, stage);
        }
    }
    s.combiner_output = Finished(color, stage);
}
#endif
#endif

void RunAnyStage(thread const Ctx& c, thread St& s, uvec4 stage, int index) {
    uint cs1 = extract_bits(stage.x, 0, 4);
    uint cs2 = extract_bits(stage.x, 4, 4);
    uint cs3 = extract_bits(stage.x, 8, 4);
    uint as1 = extract_bits(stage.x, 16, 4);
    uint as2 = extract_bits(stage.x, 20, 4);
    uint as3 = extract_bits(stage.x, 24, 4);
    uint cm1 = extract_bits(stage.y, 0, 4);
    uint cm2 = extract_bits(stage.y, 4, 4);
    uint cm3 = extract_bits(stage.y, 8, 4);
    uint am1 = extract_bits(stage.y, 12, 3);
    uint am2 = extract_bits(stage.y, 16, 3);
    uint am3 = extract_bits(stage.y, 20, 3);
    uint color_op = extract_bits(stage.z, 0, 4);
    uint alpha_op = extract_bits(stage.z, 16, 4);
    uint color_mul = Multiplier(extract_bits(stage.w, 0, 2));
    uint alpha_mul = Multiplier(extract_bits(stage.w, 16, 2));

    bool pass_through = color_op == 0u && alpha_op == 0u && cs1 == 15u && as1 == 15u &&
                        cm1 == 0u && am1 == 0u && color_mul == 1u && alpha_mul == 1u;
    if (!pass_through) {
        // On the first stage, "previous" means the third source (see AppendColorModifier).
        const bool first = index == 0;
        cs1 = first && cs1 == 15u ? cs3 : cs1;
        cs2 = first && cs2 == 15u ? cs3 : cs2;
        as1 = first && as1 == 15u ? as3 : as1;
        as2 = first && as2 == 15u ? as3 : as2;
        // Only a few operations use all three sources, so don't pay for the others.
        vec3 color_1 = ColorModifier(cm1, GetSource(c, s, cs1, index));
        vec3 color_2 = vec3(0.0);
        vec3 color_3 = vec3(0.0);
        if (color_op != 0u) {
            color_2 = ColorModifier(cm2, GetSource(c, s, cs2, index));
        }
#ifndef SIMPLE_COMBINERS
        if (color_op == 4u || color_op >= 8u) {
            color_3 = ColorModifier(cm3, GetSource(c, s, cs3, index));
        }
#endif
        const vec3 color = ColorCombine(color_op, color_1, color_2, color_3);
        const bool color_parts = GivesParts(color_op, cs1, cs2);

        float alpha;
        bool alpha_parts;
#if !defined(NO_DOT3) && !defined(SIMPLE_COMBINERS)
        if (color_op == 7u) {
            alpha = color.r;
            alpha_parts = true;
        } else
#endif
        {
            float alpha_1 = AlphaModifier(am1, GetSource(c, s, as1, index));
            float alpha_2 = 0.0;
            float alpha_3 = 0.0;
            if (alpha_op != 0u) {
                alpha_2 = AlphaModifier(am2, GetSource(c, s, as2, index));
            }
#ifndef SIMPLE_COMBINERS
            if (alpha_op == 4u || alpha_op >= 8u) {
                alpha_3 = AlphaModifier(am3, GetSource(c, s, as3, index));
            }
#endif
            alpha = AlphaCombine(alpha_op, alpha_1, alpha_2, alpha_3);
            alpha_parts = GivesParts(alpha_op, as1, as2);
        }
        s.combiner_output = vec4(FinishStage(color, color_mul, color_parts),
                                 FinishStage(alpha, alpha_mul, alpha_parts));
    }
}

#ifndef LAYER_SHAPE
void RunTevStage(thread const Ctx& c, thread St& s, int index) {
#ifdef USE_CONSTANTS
    RunAnyStage(c, s, u_tev[index], index);

    s.combiner_buffer = s.next_combiner_buffer;
    if (index < 4) {
        int update_mask = u_tex.z;
        if ((update_mask & (1 << index)) != 0) {
            s.next_combiner_buffer.rgb = s.combiner_output.rgb;
        }
        if (((update_mask >> 4) & (1 << index)) != 0) {
            s.next_combiner_buffer.a = s.combiner_output.a;
        }
    }
#else
    const uint how = c.stages[index].how.x;
    if ((how & 0x800u) != 0u) {
        RunReadyStage(s, c.stages[index], index);
    }
#ifndef READY_STAGES // It has only those
    else if ((how & 0x1000u) != 0u) {
        RunAnyStage(c, s, u_tev[index], index);
    }
#endif
    if ((how & 0x2000u) != 0u) { // A later stage reads the buffer.
        s.combiner_buffer = s.next_combiner_buffer;
        if ((how & 0x4000u) != 0u) {
            s.next_combiner_buffer.rgb = s.combiner_output.rgb;
        }
        if ((how & 0x8000u) != 0u) {
            s.next_combiner_buffer.a = s.combiner_output.a;
        }
    }
#endif
}
#endif

bool AlphaTestFails(thread const Ctx& c, thread const St& s, int func) {
    int alpha = int(s.combiner_output.a * 255.0 + 0.5);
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

#ifdef SELF_BLEND
vec4 GetBlendFactor(thread const Ctx& c, uint factor, vec4 src, vec4 dst) {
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

uvec4 ApplyLogicOp(uint op, uvec4 s, uvec4 d) {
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

// Does the output merger's work on the color. See GLSL::PackSelfBlendState for the layout.
vec4 ApplyBlendState(thread const Ctx& c, vec4 color, vec4 dst) {
    uint state = uint(u_fb2.z);
    uint write_mask = (state >> 26) & 0xFu;
    uint logic_op = (state >> 22) & 0xFu;
    bool blend_enable = (state & (1u << 30)) != 0u;
    if (!blend_enable && logic_op == 3u && write_mask == 0xFu) {
        return color;
    }
    vec4 src = color;
    vec4 result = src;
    if (blend_enable) {
        vec4 src_rgb = GetBlendFactor(c, state & 0xFu, src, dst);
        vec4 dst_rgb = GetBlendFactor(c, (state >> 4) & 0xFu, src, dst);
        vec4 src_a = GetBlendFactor(c, (state >> 11) & 0xFu, src, dst);
        vec4 dst_a = GetBlendFactor(c, (state >> 15) & 0xFu, src, dst);
        result.rgb = BlendEquation((state >> 8) & 7u, src, src_rgb, dst, dst_rgb).rgb;
        result.a = BlendEquation((state >> 19) & 7u, src, src_a, dst, dst_a).a;
    } else if (logic_op != 3u) {
        uvec4 s = uvec4(src * 255.0 + 0.5);
        uvec4 d = uvec4(dst * 255.0 + 0.5);
        result = vec4(ApplyLogicOp(logic_op, s, d) & 0xFFu) / 255.0;
    }
    bool4 mask = bool4((write_mask & 1u) != 0u, (write_mask & 2u) != 0u,
                       (write_mask & 4u) != 0u, (write_mask & 8u) != 0u);
    return select(dst, clamp(result, vec4(0.0), vec4(1.0)), mask);
}
#endif

struct FragIn {
    float4 i_position [[position]];
    float4 i_primary_color [[user(color)]];
    float2 i_texcoord0 [[user(tc0)]];
    float2 i_texcoord1 [[user(tc1)]];
    float2 i_texcoord2 [[user(tc2)]];
    float i_texcoord0_w [[user(tc0w)]];
    float4 i_normquat [[user(nq)]];
    half4 i_first_quat [[user(nqf), flat]];
    float3 i_view [[user(vw)]];
};

struct FragOut {
    float4 color [[color(0)]];
#ifdef DEPTH_OUTPUT
    float depth [[depth(any)]];
#endif
};

// Shadow rendering writes the shadow map in raster order instead of a color.
#ifdef SHADOW_RENDERING
#define RETURN_OUT return
fragment void fs_uber(FragIn in [[stage_in]]
#else
#define RETURN_OUT return frag_out
fragment FragOut fs_uber(FragIn in [[stage_in]]
#endif
#ifndef UNLIT
    , float3 bary [[barycentric_coord]]
#endif
    , constant FSData& fs_data [[buffer(BINDING_FS_UNIFORMS)]]
    , const device float2* lut_lf [[buffer(BINDING_LUT_LF)]]
    , const device float2* lut_rg [[buffer(BINDING_LUT_RG)]]
    , const device float4* lut_rgba [[buffer(BINDING_LUT_RGBA)]]
#if !defined(USE_CONSTANTS) || defined(MATERIAL_ONLY)
    , constant UberCfg& uber_cfg [[buffer(BINDING_UBER_CONFIG)]]
    , constant UberDraw& uber_draw [[buffer(BINDING_UBER_DRAW)]]
#endif
    , texture2d<float> tex0 [[texture(0)]], sampler tex0_s [[sampler(0)]]
    , texture2d<float> tex1 [[texture(1)]], sampler tex1_s [[sampler(1)]]
    , texture2d<float> tex2 [[texture(2)]], sampler tex2_s [[sampler(2)]]
    , texturecube<float> tex0_cube [[texture(BINDING_TEXTURE_CUBE)]]
    , texture2d<uint> shadow_texture_px [[texture(BINDING_SHADOW_TEXTURE)]]
#ifndef LEAN
    , texture2d<uint> face0 [[texture(BINDING_SHADOW_CUBE_FACES + 0)]]
    , texture2d<uint> face1 [[texture(BINDING_SHADOW_CUBE_FACES + 1)]]
    , texture2d<uint> face2 [[texture(BINDING_SHADOW_CUBE_FACES + 2)]]
    , texture2d<uint> face3 [[texture(BINDING_SHADOW_CUBE_FACES + 3)]]
    , texture2d<uint> face4 [[texture(BINDING_SHADOW_CUBE_FACES + 4)]]
    , texture2d<uint> face5 [[texture(BINDING_SHADOW_CUBE_FACES + 5)]]
#endif
#ifdef SELF_BLEND
    , float4 dest_color_in [[color(0)]]
#endif
#ifdef SHADOW_RENDERING
    , texture2d<uint, access::read_write> shadow_buffer
          [[texture(BINDING_SHADOW_BUFFER), raster_order_group(0)]]
#endif
    ) {
    Ctx c;
    c.fs = &fs_data;
#if !defined(USE_CONSTANTS) || defined(MATERIAL_ONLY)
    c.u = &uber_cfg;
    c.lights = uber_draw.lights;
    c.stages = uber_draw.stages;
    c.tables = uber_draw.tables;
#endif
    c.lut_lf = lut_lf;
    c.lut_rg = lut_rg;
    c.lut_rgba = lut_rgba;
    c.m_frag_coord = in.i_position;
    c.m_primary_color = in.i_primary_color;
    c.m_texcoord0 = in.i_texcoord0;
    c.m_texcoord1 = in.i_texcoord1;
    c.m_texcoord2 = in.i_texcoord2;
    c.m_texcoord0_w = in.i_texcoord0_w;
    c.m_normquat = in.i_normquat;
    c.m_first_quat = float4(in.i_first_quat);
    c.m_view = in.i_view;
#ifndef UNLIT
    c.m_bary = bary;
#else
    c.m_bary = float3(0.0);
#endif
    FragOut frag_out;

    St s;
    s.primary = byteround(primary_color);
    s.primary_fragment_color = vec4(0.0);
    s.secondary_fragment_color = vec4(0.0);
    s.combiner_buffer = vec4(0.0);
    s.combiner_output = vec4(0.0);

#ifndef OPAQUE
    int alpha_test_func = u_fb.x;
    if (alpha_test_func == 0) {
        discard_fragment();
    }

    int scissor_mode = u_fb.y;
    if (scissor_mode != 0) {
        bool inside = gl_FragCoord.x >= float(scissor_x1) && gl_FragCoord.y >= float(scissor_y1) &&
                      gl_FragCoord.x < float(scissor_x2) && gl_FragCoord.y < float(scissor_y2);
        if (scissor_mode == 3 ? !inside : inside) {
            discard_fragment();
        }
    }
#endif

#ifdef VERTEX_DEPTH_RANGE
    float depth = gl_FragCoord.z;
#else
    float depth = -gl_FragCoord.z * depth_scale + depth_offset;
#endif
#ifndef PLAIN_LAYER
    if (u_fb.z != 0) { // W-buffer (fog reads the depth too)
        depth = (-gl_FragCoord.z * depth_scale + depth_offset) / gl_FragCoord.w;
    }
#endif

    // Every texture unit the configuration uses, in uniform control flow.
    int texel_mask = u_tex2.w;
#ifdef LEAN
#define SAMPLE_UNIT0 SampleTexUnit0(c, tex0, tex0_s, tex0_cube, shadow_texture_px)
#define SAMPLE_UNIT3 vec4(0.0)
#else
#define SAMPLE_UNIT0 SampleTexUnit0(c, tex0, tex0_s, tex0_cube, shadow_texture_px, \
                                    face0, face1, face2, face3, face4, face5)
#define SAMPLE_UNIT3 (u_tex2.z != 0 ? ProcTex(c) : vec4(0.0))
#endif
#define SAMPLE_UNIT(unit) \
    ((unit) == 0 ? ((texel_mask & 1) != 0 ? SAMPLE_UNIT0 : vec4(0.0)) : \
     (unit) == 1 ? ((texel_mask & 2) != 0 ? SampleTexUnit1(c, tex1, tex1_s) : vec4(0.0)) : \
     (unit) == 2 ? ((texel_mask & 4) != 0 ? SampleTexUnit2(c, tex2, tex2_s) : vec4(0.0)) : \
                   ((texel_mask & 8) != 0 ? SAMPLE_UNIT3 : vec4(0.0)))

    // Lighting first, with only the bump map's and shadow's texels: texture colors held through
    // the light loop left the GPU fewer pixels in flight (a fifth of a lit draw's time).
#ifndef UNLIT
    if (u_light[0].x != 0) {
        vec4 bump_texel = vec4(0.0);
        vec4 shadow_texel = vec4(0.0);
#ifndef LIGHT_NO_BUMP
        if (u_light[0].z != 0) {
            const int unit = u_light[0].w & 3;
            bump_texel = SAMPLE_UNIT(unit);
        }
#endif
#ifndef LIGHT_NO_SHADOW
        if (u_light[2].y != 0) {
            const int unit = u_light[3].z & 3;
            shadow_texel = SAMPLE_UNIT(unit);
        }
#endif
        ComputeLighting(c, s, bump_texel, shadow_texel);
    }
#endif

#if defined(LAYER_SHAPE) || defined(PLAIN_LAYER)
    s.texel0 = vec4(0.0);
    if ((texel_mask & 1) != 0) {
        const ivec2 size = ivec2(tex0.get_width(), tex0.get_height());
        s.texel0 = tex0.sample(tex0_s, texcoord0, level(SizeStep(c, 0, texcoord0, size)));
    }
#else
    s.texel0 = SAMPLE_UNIT(0);
#endif
#ifdef LAYER_SHAPE
#ifdef SHAPE_TEXTURE1
    const vec4 texel1 = SAMPLE_UNIT(1);
#endif
#ifdef SHAPE_TEXTURE2
    const vec4 texel2 = SAMPLE_UNIT(2);
#endif
    const vec4 texel0 = s.texel0;
    const vec4 vertex_color = s.primary;
    vec4 previous = vec4(0.0);
    vec4 buffer_color = vec4(0.0); // (Its first color is a number to the stages.)
    LAYER_SHAPE
    s.combiner_output = previous;
#else
    s.texel1 = SAMPLE_UNIT(1);
    s.texel2 = SAMPLE_UNIT(2);
    s.texel3 = clamp(SAMPLE_UNIT(3), vec4(0.0), vec4(1.0));

    s.next_combiner_buffer = byteround(tev_combiner_buffer_color);
    int num_stages = min(u_fb2.w, NUM_TEV_STAGES);
#ifdef USE_CONSTANTS
    for (int i = 0; i < num_stages; ++i) {
        RunTevStage(c, s, i);
    }
#else
    // Each known by number: more of what its settings choose is worked out once per draw. One in the
    // other, so that draws with few stages don't ask about the rest.
    if (num_stages > 0) {
        RunTevStage(c, s, 0);
        if (num_stages > 1) {
            RunTevStage(c, s, 1);
            if (num_stages > 2) {
                RunTevStage(c, s, 2);
                if (num_stages > 3) {
                    RunTevStage(c, s, 3);
                    if (num_stages > 4) {
                        RunTevStage(c, s, 4);
                        if (num_stages > 5) {
                            RunTevStage(c, s, 5);
                        }
                    }
                }
            }
        }
    }
#endif
#endif // LAYER_SHAPE

#ifndef OPAQUE
    if (AlphaTestFails(c, s, alpha_test_func)) {
        discard_fragment();
    }
#endif

#if !defined(LAYER_SHAPE) && !defined(PLAIN_LAYER)
    int fog_mode = u_tex.w;
    if (fog_mode == FOG_FOG) {
        float fog_index = u_tex2.x != 0 ? (1.0 - float(depth)) * 128.0 : depth * 128.0;
        int fog_i = int(min(uint(max(fog_index, 0.0)), 127u));
        float fog_f = fog_index - float(fog_i);
        vec2 fog_lut_entry = texelFetch(texture_buffer_lut_lf, fog_i + fog_lut_offset).rg;
        float fog_factor = clamp(fma(fog_lut_entry.g, fog_f, fog_lut_entry.r), 0.0, 1.0);
        vec3 fog = fog_color.rgb;
        s.combiner_output.rgb = byteround(fma(s.combiner_output.rgb - fog, vec3(fog_factor), fog));
    }
#endif
#ifndef LEAN
    else if (fog_mode == FOG_GAS) {
        // Unimplemented gas mode: transparent pixel, fixed-function depth.
#ifdef DEPTH_OUTPUT
        frag_out.depth = gl_FragCoord.z;
#endif
        frag_out.color = vec4(0.0);
        RETURN_OUT;
    }

#ifdef SHADOW_RENDERING
    {
        uint d = uint(clamp(depth, 0.0, 1.0) * float(0xFFFFFF));
        uint sv = uint(s.combiner_output.g * float(0xFF) + 0.5);
        uint2 image_coord = uint2(gl_FragCoord.xy);
        uint old_shadow = shadow_buffer.read(image_coord).x;
        shadow_buffer.write(uint4(UpdateShadow(c, old_shadow, d, sv)), image_coord);
        return;
    }
#endif
#ifdef DEPTH_OUTPUT
    frag_out.depth = depth;
#endif
#elif defined(DEPTH_OUTPUT)
    frag_out.depth = depth; // A lean one for the W-buffer
#endif
    vec4 color = s.combiner_output;

#ifdef SELF_BLEND
    color = ApplyBlendState(c, color, dest_color_in);
#else
    int logic_op = u_fb.w;
    if (logic_op == 0) {
        color = vec4(0);
    } else if (logic_op == 4) {
        color = vec4(1);
    }
#endif
    frag_out.color = color;
    RETURN_OUT;
}
)";

/// Names for the configuration, as GLSL's fs_uber_config, in a buffer.
constexpr std::string_view BufferConfig = R"(
#define u_tev (c.u->tev)
#define u_fb (c.u->fb)
#define u_tex (c.u->tex)
#define u_tex2 (c.u->tex2)
#define u_light (c.u->light)
#define u_light_count (c.u->light[0].y)
#define u_lut (c.u->lut)
#define u_lut_scale (c.u->lut_scale)
#define u_lights (c.u->lights)
#define u_proctex (c.u->proctex)
#define u_proctex_lod (c.u->proctex_lod)
#define u_fb2 (c.u->fb2)
)";

/// The same names for the configuration in function constants: arrays become structs that a
/// switch indexes, so the compiler sees each value.
/// @param material_only What ClearSceneSettings clears comes from the buffer instead.
std::string ConstantConfig(bool material_only) {
    struct Member {
        std::string_view name;
        char type;
        u32 count; ///< 0: not an array
    };
    static constexpr std::array members = {
        Member{"u_tev", 'u', 6},         Member{"u_fb", 'i', 0},     Member{"u_tex", 'i', 0},
        Member{"u_tex2", 'i', 0},        Member{"u_light", 'i', 4},  Member{"u_lut", 'i', 7},
        Member{"u_lut_scale", 'f', 2},   Member{"u_lights", 'i', 8}, Member{"u_proctex", 'i', 4},
        Member{"u_proctex_lod", 'f', 0}, Member{"u_fb2", 'i', 0},
    };
    constexpr u32 words = sizeof(GLSL::UberFSConfigData) / sizeof(u32);
    std::string out;
    for (u32 i = 0; i < words; ++i) {
        out += fmt::format("constant uint uber_c{0} [[function_constant({0})]];\n", i);
    }
    u32 id = 0;
    const auto next_vector = [&](char type) {
        const std::string_view vector = type == 'u' ? "uint4" : type == 'i' ? "int4" : "float4";
        std::string value =
            fmt::format("as_type<{}>(uint4(uber_c{}, uber_c{}, uber_c{}, uber_c{}))", vector, id,
                        id + 1, id + 2, id + 3);
        id += 4;
        return value;
    };
    for (const auto& [name, type, count] : members) {
        const std::string_view vector = type == 'u' ? "uint4" : type == 'i' ? "int4" : "float4";
        if (material_only && name == "u_lights") {
            id += count * 4;
            out += "#define u_lights (c.u->lights)\n";
            continue;
        }
        if (material_only && name == "u_fb") {
            out += fmt::format("#define u_fb (int4(c.u->fb.xy, {}.z, c.u->fb.w))\n",
                               next_vector(type));
            continue;
        }
        if (material_only && name == "u_tex") {
            out += fmt::format("#define u_tex (int4(c.u->tex.xy, {}.z, c.u->tex.w))\n",
                               next_vector(type));
            continue;
        }
        if (material_only && name == "u_tex2") {
            out += fmt::format("#define u_tex2 (int4(c.u->tex2.xy, {}.zw))\n", next_vector(type));
            continue;
        }
        if (material_only && name == "u_fb2") {
            const std::string value = next_vector(type);
            out += fmt::format("#define u_fb2 (int4({0}.x, c.u->fb2.y, {0}.zw))\n", value);
            continue;
        }
        if (count == 0) {
            out += fmt::format("#define {} ({})\n", name, next_vector(type));
            continue;
        }
        out += fmt::format(
            "struct {}_t {{\n    {} operator[](int i) const {{\n        switch (i) {{\n", name,
            vector);
        for (u32 i = 0; i < count; ++i) {
            out +=
                fmt::format("        {} return {};\n",
                            i == count - 1 ? std::string{"default:"} : fmt::format("case {}:", i),
                            next_vector(type));
        }
        out += "        }\n    }\n};\n";
        if (material_only && name == "u_light") {
            // (One vector's component, so the rest stay constants)
            out += "#define u_light_count (c.u->light[0].y)\n";
        }
        out += fmt::format("#define {0} ({0}_t{{}})\n", name);
    }
    if (!material_only) {
        out += "#define u_light_count (u_light[0].y)\n";
    }
    ASSERT(id == words);
    return out;
}

} // Anonymous namespace

namespace {
u32 ActiveStages(const GLSL::UberFSConfigData& config) {
    return static_cast<u32>(std::clamp(config.fb2[3], 0, 6));
}
} // Anonymous namespace

bool UsesDot3(const GLSL::UberFSConfigData& config) {
    for (u32 i = 0; i < ActiveStages(config); ++i) {
        const u32 color_op = config.tev[i][2] & 0xF;
        if (color_op == 6 || color_op == 7) {
            return true;
        }
    }
    return false;
}

bool UsesSimpleCombiners(const GLSL::UberFSConfigData& config) {
    for (u32 i = 0; i < ActiveStages(config); ++i) {
        const u32 color_op = config.tev[i][2] & 0xF;
        const u32 alpha_op = (config.tev[i][2] >> 16) & 0xF;
        if (color_op > 2 || alpha_op > 2) {
            return false;
        }
    }
    return true;
}

bool ClearSceneSettings(GLSL::UberFSConfigData& config) {
    constexpr s32 FogDisabled = static_cast<s32>(TexturingRegs::FogMode::None);
    constexpr s32 Fog = static_cast<s32>(TexturingRegs::FogMode::Fog);
    if (config.tex[3] != FogDisabled && config.tex[3] != Fog) {
        return false; // Gas needs a shader that has it.
    }
    config.tex[3] = FogDisabled;
    config.tex2[0] = 0;
    config.light[0][1] = 0;
    config.lights = {};
    return true;
}

void ClearDrawSettings(GLSL::UberFSConfigData& config) {
    config.fb[0] = static_cast<s32>(FramebufferRegs::CompareFunc::Always);
    config.fb[1] = 0; // Scissor
    config.fb[3] = static_cast<s32>(FramebufferRegs::LogicOp::Copy);
    config.tex[0] = static_cast<s32>(TexturingRegs::TextureConfig::Texture2D);
    config.tex[1] = 0;  // Which coordinates texture 2 has
    config.tex2[1] = 0; // Borders, textures of one size
    config.fb2[1] = 0;  // How shadow textures are projected
}

u32 LightingTier(const GLSL::UberFSConfigData& config) {
    if (config.light[0][0] == 0 ||                            // Unlit
        config.light[0][2] != 0 || config.light[1][2] == 8 || // Bump/tangent map, tangent frame
        config.lut[5][0] != 0 || config.lut[6][0] != 0 ||     // Green or blue reflection table
        UsesDot3(config)) {
        return 0;
    }
    if (config.light[2][1] != 0 || config.lut[3][0] != 0) { // Shadow or fresnel
        return 2;
    }
    return 1;
}

namespace {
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

/// Its settings for the color or the alpha. Nothing if it's a dot product.
std::optional<Combine> ReadCombine(const std::array<u32, 4>& stage, bool alpha, bool first,
                                   bool lit, const Common::Vec4f& constant) {
    const u32 shift = alpha ? 16 : 0;
    Combine out;
    out.op = Bits(stage[2], shift, 4);
    if (out.op == 6 || out.op == 7 || Bits(stage[2], 0, 4) == 7) {
        return std::nullopt;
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
    const u32 scale = Bits(stage[3], shift, 2);
    out.times = scale < 3 ? static_cast<f32>(1u << scale) : 1.0f;
    return out;
}

/// Writes a stage as sums and products of its sources. Nothing if it can't be.
std::optional<StageForm> FormOf(const std::array<Combine, 2>& stage) {
    StageForm out;
    for (const bool alpha : {false, true}) {
        const Combine& combine = stage[alpha ? 1 : 0];
        const u32 op = combine.op;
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
bool PassesOn(const std::array<u32, 4>& stage) {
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
struct Recipe {
    boost::container::static_vector<StageForm, 6> steps;
    std::array<std::array<bool, 2>, 6> saves{}; ///< The color and the alpha go to the buffer.
    u32 last_read = 0; ///< The last step that reads the buffer
    u32 sources = 0;   ///< All that are read, a bit each
};

class RecipeMaker {
public:
    /// @param fs Without it any constants are used. What the steps are like doesn't depend on them.
    static std::optional<Recipe> Make(const GLSL::UberFSConfigData& config,
                                      const FSUniformData* fs) {
        RecipeMaker maker;
        if (!maker.Follow(config, fs)) {
            return std::nullopt;
        }
        if (maker.PlaceSteps(true) || maker.PlaceSteps(false)) {
            return maker.Write();
        }
        return std::nullopt;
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
                    auto combine = ReadCombine(config.tev[i], alpha, i == 0, lit, constant);
                    if (!combine) {
                        return false;
                    }
                    bool numbers = true;
                    for (u32 k = 0; k < 3; ++k) {
                        if (TakesSource(combine->op, k)) {
                            combine->operands[k] =
                                Resolve(combine->operands[k], alpha, previous, buffer);
                            numbers &= combine->operands[k].kind == Operand::Kind::Number;
                        }
                    }
                    Operand& out = now[alpha ? 1 : 0];
                    const Operand& only = combine->operands[0];
                    if (numbers) {
                        out.numbers = WorkOut(*combine);
                        for (u32 k = 0; k < 3 && !fs; ++k) {
                            out.numbers[k] = AnyNumber(7 + i * 2 + (alpha ? 1 : 0), k);
                        }
                    } else if (combine->op == 0 && only.IsOwn() && !only.inverted &&
                               combine->times == 1.0f &&
                               (IsStep(only) || only.source == PrimaryColor)) {
                        out = only; // Whole steps already
                    } else {
                        out.kind = Operand::Kind::Step;
                        out.step = static_cast<u8>(Add(*combine, i, alpha));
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

    std::optional<Recipe> Write() const {
        Recipe out;
        out.saves = saves;
        for (u32 place = 0; place < count; ++place) {
            std::array<Combine, 2> stage;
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
            const auto form = FormOf(stage);
            if (!form) {
                return std::nullopt;
            }
            out.steps.push_back(*form);
        }
        return out;
    }
};

constexpr u32 HasY = 0x400;
constexpr u32 IsReady = 0x800;
constexpr u32 HasZ = 0x10000;
constexpr u32 HasW = 0x20000;
constexpr u32 Multiplies = 0x40000;

/// The numbers of a stage for RunReadyStage. False if it can't be written like that.
bool ReadyStage(const StageForm& form, bool first, UberStage& out) {
    constexpr u32 None = StageForm::NoSlot;
    const u32 always_x = first ? PrimaryColor : Previous;
    const auto write = [&](u32 multiplier, bool multiply) {
        // X is what the stage gets, if it uses that: best in the parts it has already.
        u32 x = None;
        for (u32 slot = 0; slot < form.used.size(); ++slot) {
            if (slot != multiplier && form.used[slot].source == always_x &&
                (x == None || form.used[slot].Parts() == 0)) {
                x = slot;
            }
        }
        std::array<u32, 3> others = {None, None, None};
        u32 count = 0;
        for (u32 slot = 0; slot < form.used.size(); ++slot) {
            if (form.used[slot].source == NoSource || slot == x || slot == multiplier) {
                continue;
            }
            if (count == others.size()) {
                return false;
            }
            others[count++] = slot;
        }
        if (count > (multiply ? 2u : 3u)) {
            return false;
        }
        // W is only added, so it matters which one that is.
        for (u32 turn = 0; turn < std::max(count, 1u); ++turn) {
            std::array<u32, 4> order = {x, None, multiplier, None};
            const auto other = [&](u32 index) {
                return index < count ? others[(index + turn) % count] : None;
            };
            order[1] = other(0);
            order[multiply ? 3 : 2] = other(1);
            if (!multiply) {
                order[3] = other(2);
            }
            if (!form.Write(order, multiply, out)) {
                continue;
            }
            out.how = {};
            for (u32 place = 0; place < order.size(); ++place) {
                if (order[place] != None) {
                    const auto& used = form.used[order[place]];
                    out.how[place] = used.source | used.Parts();
                } else {
                    out.how[place] = always_x;
                }
            }
            out.how[0] |= IsReady | (order[1] != None ? HasY : 0) |
                          (order[2] != None || multiply ? HasZ : 0) |
                          (order[3] != None ? HasW : 0) | (multiply ? Multiplies : 0);
            return true;
        }
        return false;
    };
    if (!form.HasMultiplier() && write(None, false)) {
        return true;
    }
    for (u32 slot = 0; slot < form.used.size(); ++slot) {
        if (form.used[slot].source != NoSource && write(slot, true)) {
            return true;
        }
    }
    return write(None, true);
}

/// The sources the stages read, a bit each.
u32 ReadSources(const GLSL::UberFSConfigData& config) {
    u32 out = 0;
    for (u32 i = 0; i < ActiveStages(config); ++i) {
        const auto& stage = config.tev[i];
        for (u32 offset = 0; offset < 32 && !PassesOn(stage); offset += 16) {
            const u32 op = Bits(stage[2], offset, 4);
            for (u32 k = 0; k < 3; ++k) {
                // (The first stage's third source stands in for "previous".)
                if (TakesSource(op, k) || (i == 0 && k == 2)) {
                    out |= 1u << Bits(stage[0], offset + k * 4, 4);
                }
            }
        }
    }
    return out;
}

/// Whether a stage reads the combiner buffer.
bool ReadsBuffer(const std::array<u32, 4>& stage) {
    for (const u32 offset : {0u, 16u}) {
        const u32 op = Bits(stage[2], offset, 4);
        for (u32 i = 0; i < 3; ++i) {
            const u32 source = Bits(stage[0], offset + i * 4, 4);
            // (The first stage's third source stands in for "previous".)
            if (source == PreviousBuffer && (TakesSource(op, i) || i == 2)) {
                return true;
            }
        }
    }
    return false;
}

/// This shape's stages can take any parts of their sources.
constexpr u32 PartsShape = 3;
/// This one isn't made of stages, see RecipeMaker::MakeCurves.
constexpr u32 CurvesShape = 5;

/// The stages of a ready-made shader: the sources that each can take, with X first
struct LayerShape {
    std::vector<std::array<u32, 3>> stages;
};

/// Ready-made shaders for color stages that games use again and again: which sources they take is
/// fixed, and everything else is numbers. Adding, multiplying and blending are all the same to
/// them. A stage a layer doesn't need hands on what it gets, so a few stand for many.
const std::array<LayerShape, NumLayerShapes>& Shapes() {
    constexpr u32 V = PrimaryColor;
    constexpr u32 T0 = Texture0;
    constexpr u32 T1 = Texture1;
    constexpr u32 T2 = Texture2;
    constexpr u32 B = PreviousBuffer;
    constexpr u32 P = Previous;
    constexpr u32 N = NoSource;
    static const std::array<LayerShape, NumLayerShapes> shapes{{
        // A texture, a color, or both; then those with any of their parts
        {{{T0, N, N}}},
        {{{V, N, N}}},
        {{{V, T0, N}}},
        {{{V, T0, N}}},
        // Then another color
        {{{V, T0, N}, {P, N, N}}},
        // (CurvesShape)
        {},
        // Two more colors
        {{{V, T0, N}, {P, N, N}, {P, N, N}}},
        // A texture that's used twice, or two at once
        {{{V, T0, N}, {P, T0, N}, {P, V, N}}},
        {{{T0, T1, N}, {P, N, N}, {P, V, N}, {P, N, N}}},
        // Several, one by one or together
        {{{V, T0, N}, {P, T1, N}, {P, T2, N}, {P, V, N}}},
        {{{T0, T1, T2}, {P, T1, T2}, {P, T0, N}, {P, V, N}}},
        // Effects over what was drawn already
        {{{V, T0, N}, {P, N, N}, {P, B, N}, {P, T0, B}, {P, N, N}, {P, B, N}}},
    }};
    return shapes;
}

} // Anonymous namespace

namespace {
constexpr u32 SaveColor = 0x4000;
constexpr u32 SaveAlpha = 0x8000;

/// Fits a recipe's steps into a shape's stages and gives their numbers. False if they don't fit.
bool FitShape(const Recipe& recipe, u32 index, std::array<UberStage, 6>& out) {
    const LayerShape& shape = Shapes()[index];
    const bool any_parts = index == PartsShape;
    out = {};
    // What a stage of the shape does that nothing needs
    const auto hand_on = [&](u32 at) {
        UberStage& stage = out[at] = {};
        const auto& sources = shape.stages[at];
        for (u32 k = 0; k < 4; ++k) {
            stage.x[k] = sources[0] == Previous ? 1.0f : 0.0f;
            stage.scale[k] = 1.0f / 255.0f;
            stage.shift[k] = stage.scale[k] * -1024.0f;
        }
        return sources[0] == Previous;
    };
    s32 last = -1;
    for (u32 i = 0; i < recipe.steps.size(); ++i) {
        const StageForm& form = recipe.steps[i];
        bool found = false;
        for (u32 at = static_cast<u32>(last + 1); at < shape.stages.size() && !found; ++at) {
            const auto& sources = shape.stages[at];
            constexpr u32 None = StageForm::NoSlot;
            std::array<u32, 4> order = {None, None, None, None};
            u32 placed = 0, count = 0;
            for (u32 slot = 0; slot < form.used.size(); ++slot) {
                const auto& used = form.used[slot];
                if (used.source == NoSource) {
                    continue;
                }
                ++count;
                for (u32 k = 0; k < 3; ++k) {
                    if (order[k] == None && sources[k] == used.source &&
                        (used.Parts() == 0 || any_parts)) {
                        order[k] = slot;
                        ++placed;
                        break;
                    }
                }
            }
            if (placed == count) {
                found = form.Write(order, false, out[at]);
                for (u32 k = 0; found && k < 3; ++k) {
                    out[at].how[k] = order[k] == None ? 0 : form.used[order[k]].Parts();
                }
            }
            if (found) {
                last = static_cast<s32>(at);
                out[at].how[0] |= (recipe.saves[i][0] ? SaveColor : 0) |
                                  (recipe.saves[i][1] ? SaveAlpha : 0);
            } else if (!hand_on(at) && last >= 0) {
                return false;
            }
        }
        if (!found) {
            return false;
        }
    }
    for (u32 at = static_cast<u32>(last + 1); at < shape.stages.size(); ++at) {
        if (!hand_on(at)) {
            return false;
        }
    }
    return true;
}

/// The numbers of a recipe's steps for RunReadyStage. False if they can't be written like that.
bool ReadyRecipe(const Recipe& recipe, std::array<UberStage, 6>& out) {
    out = {};
    for (u32 i = 0; i < recipe.steps.size(); ++i) {
        if (!ReadyStage(recipe.steps[i], i == 0, out[i])) {
            return false;
        }
        if (i < recipe.last_read) {
            out[i].how[0] |= 0x2000 | (recipe.saves[i][0] ? SaveColor : 0) |
                             (recipe.saves[i][1] ? SaveAlpha : 0);
        }
    }
    return true;
}

/// A stage as its settings have it
std::optional<StageForm> FormOf(const GLSL::UberFSConfigData& config, u32 index, bool no_previous,
                                const Common::Vec4f& constant) {
    std::array<Combine, 2> stage;
    for (const bool alpha : {false, true}) {
        const auto combine = ReadCombine(config.tev[index], alpha, index == 0,
                                         config.light[0][0] != 0, constant);
        if (!combine) {
            return std::nullopt;
        }
        stage[alpha ? 1 : 0] = *combine;
        for (Operand& operand : stage[alpha ? 1 : 0].operands) {
            if (no_previous && operand.kind == Operand::Kind::Source &&
                operand.source == Previous) {
                const f32 number = operand.inverted ? 1.0f : 0.0f;
                operand = {.numbers = {number, number, number}};
            }
        }
    }
    return FormOf(stage);
}

/// The part of a shape's shader that runs its stages
std::string ShapeCode(u32 index) {
    if (index == CurvesShape) {
        return "#define LAYER_SHAPE previous = TwoCurves(texel0.rgb, uber_draw.stages);\n";
    }
    const LayerShape& shape = Shapes()[index];
    const auto name = [](u32 source) -> std::string_view {
        switch (source) {
        case PrimaryColor:
            return "vertex_color";
        case Texture0:
            return "texel0";
        case Texture1:
            return "texel1";
        case Texture2:
            return "texel2";
        case PreviousBuffer:
            return "buffer_color";
        default:
            return "previous";
        }
    };
    const auto takes = [&](u32 source) {
        return std::ranges::any_of(shape.stages, [source](const auto& sources) {
            return std::ranges::find(sources, source) != sources.end();
        });
    };
    std::string out;
    if (takes(Texture1)) {
        out += "#define SHAPE_TEXTURE1\n";
    }
    if (takes(Texture2)) {
        out += "#define SHAPE_TEXTURE2\n";
    }
    out += "#define LAYER_SHAPE";
    for (u32 at = 0; at < shape.stages.size(); ++at) {
        const auto& sources = shape.stages[at];
        const std::string stage = fmt::format("uber_draw.stages[{}]", at);
        std::array<std::string, 3> values;
        out += " { ";
        for (u32 k = 0; k < 3 && sources[k] != NoSource; ++k) {
            values[k] = fmt::format("s{}", k);
            out += fmt::format("vec4 s{} = {}; ", k, name(sources[k]));
            if (index == PartsShape) {
                out += fmt::format("if (({0}.how[{1}] & 0x200u) != 0u) {{ s{1} = TakeParts(s{1}, "
                                   "{0}.how[{1}]); }} ",
                                   stage, k);
            }
        }
        out += fmt::format("vec4 color = WithX(s0, {}); ", stage);
        if (!values[1].empty()) {
            out += fmt::format("color = WithY(color, s0, s1, {}); ", stage);
        }
        if (!values[2].empty()) {
            out += fmt::format("color = WithZ(color, s0, s1, s2, {}); ", stage);
        }
        out += fmt::format("previous = Finished(color, {}); ", stage);
        const bool read_later =
            std::any_of(shape.stages.begin() + at + 1, shape.stages.end(), [](const auto& later) {
                return std::ranges::find(later, PreviousBuffer) != later.end();
            });
        if (read_later) {
            out += fmt::format(
                "if (({0}.how.x & {1}u) != 0u) {{ buffer_color.rgb = previous.rgb; }} "
                "if (({0}.how.x & {2}u) != 0u) {{ buffer_color.a = previous.a; }} ",
                stage, SaveColor, SaveAlpha);
        }
        out += "}";
    }
    return out + "\n";
}
} // Anonymous namespace

bool StagesReady(const GLSL::UberFSConfigData& config) {
    std::array<UberStage, 6> stages;
    if (const auto recipe = RecipeMaker::Make(config, nullptr);
        recipe && ReadyRecipe(*recipe, stages)) {
        return true;
    }
    bool any_before = false;
    for (u32 i = 0; i < ActiveStages(config); ++i) {
        if (PassesOn(config.tev[i])) {
            continue;
        }
        // Any constant color would do whose parts differ, so that none of the terms cancel out.
        const auto form = FormOf(config, i, !any_before, {0.41f, 0.32f, 0.23f, 0.17f});
        UberStage stage{};
        if (!form || !ReadyStage(*form, i == 0, stage)) {
            return false;
        }
        any_before = true;
    }
    return true;
}

u32 UberLightingTier(const GLSL::UberFSConfigData& config) {
    if (LightingTier(config) == 0) {
        return 0;
    }
    const bool specular = (ReadSources(config) & (1 << SecondaryFragmentColor)) != 0;
    bool spot = false;
    for (s32 slot = 0; slot < std::clamp(config.light[0][1], 0, 8); ++slot) {
        spot |= (config.lights[slot][3] & 2) != 0;
    }
    spot &= config.lut[2][0] != 0;
    const bool fresnel = config.lut[3][0] != 0;
    // The usual inputs: 0 n_h, 1 v_h, 2 n_v, 3 l_n, 4 l_s
    const auto usual = [&config](u32 lut, std::initializer_list<s32> inputs) {
        return config.lut[lut][0] == 0 ||
               std::ranges::find(inputs, config.lut[lut][2]) != inputs.end();
    };
    if ((specular && (!usual(0, {0, 1, 2, 3}) || !usual(1, {0, 1, 2, 3}) || !usual(4, {0}))) ||
        (spot && !usual(2, {4})) || !usual(3, {0, 1, 2, 3}) || !StagesReady(config)) {
        return 0;
    }
    if (config.light[2][1] != 0 || fresnel) {
        return 3;
    }
    return specular || spot ? 2 : 1;
}

Layer GetLayer(const GLSL::UberFSConfigData& config) {
    constexpr s32 NoFog = static_cast<s32>(TexturingRegs::FogMode::None);
    constexpr s32 Texture2D = static_cast<s32>(TexturingRegs::TextureConfig::Texture2D);
    constexpr s32 Always = static_cast<s32>(FramebufferRegs::CompareFunc::Always);
    constexpr s32 Border0 = 3; // Outside of texture 0 there's a border color.
    constexpr s32 ProcTex = 8;
    Layer out;
    if (config.fb[2] != 0 || config.fb2[0] != 0 || config.tex[3] != NoFog ||
        config.light[0][0] != 0 || (config.tex2[3] & ProcTex) != 0 ||
        ((config.tex2[3] & 1) != 0 &&
         (config.tex[0] != Texture2D || (config.tex2[1] & Border0) != 0))) {
        return out;
    }
    out.opaque = config.fb[0] == Always && config.fb[1] == 0;
    if (!StagesReady(config)) {
        return Layer{};
    }
    out.plain = out.opaque;
    out.kind = out.plain ? LayerKind::Plain : LayerKind::Any;
    std::array<UberStage, 6> stages;
    const auto recipe = RecipeMaker::Make(config, nullptr);
    for (u32 i = 0; i < NumLayerShapes && recipe; ++i) {
        if (i == CurvesShape ? RecipeMaker::MakeCurves(config, nullptr, stages)
                             : FitShape(*recipe, i, stages)) {
            out.kind = LayerKind::Shape;
            out.shape = i;
            break;
        }
    }
    return out;
}

UberDraw PrepareUberDraw(GLSL::UberFSConfigData& config, const FSUniformData& fs,
                         std::optional<u32> shape) {
    UberDraw out{};
    if (shape == CurvesShape) {
        RecipeMaker::MakeCurves(config, &fs, out.stages);
        config.tex2[3] &= 1;
        return out;
    }
    const auto recipe = RecipeMaker::Make(config, &fs);
    const auto leave_out_textures = [&] {
        if (config.light[0][0] == 0) { // (Lighting has its own.)
            config.tex2[3] &= static_cast<s32>(recipe->sources >> Texture0 & 0xF);
        }
    };
    if (shape) {
        if (recipe && FitShape(*recipe, *shape, out.stages)) {
            leave_out_textures();
        }
        return out;
    }
    const u32 read = ReadSources(config);
    if (recipe && ReadyRecipe(*recipe, out.stages)) {
        leave_out_textures();
        config.fb2[3] = static_cast<s32>(recipe->steps.size());
    } else {
        out.stages = {};
        u32 last_read = 0;
        for (u32 i = 0; i < ActiveStages(config); ++i) {
            if (!PassesOn(config.tev[i]) && ReadsBuffer(config.tev[i])) {
                last_read = i;
            }
        }
        bool any_before = false;
        for (u32 i = 0; i < ActiveStages(config); ++i) {
            UberStage& stage = out.stages[i];
            if (!PassesOn(config.tev[i])) {
                const auto form = FormOf(config, i, !any_before, fs.const_color[i]);
                if (!form || !ReadyStage(*form, i == 0, stage)) {
                    stage = {};
                    stage.how[0] = 0x1000; // As its settings say (RunAnyStage)
                }
                any_before = true;
            }
            if (i < last_read) {
                stage.how[0] |= 0x2000;
                if (i < 4) {
                    stage.how[0] |= ((config.tex[2] >> i) & 1) != 0 ? SaveColor : 0;
                    stage.how[0] |= ((config.tex[2] >> (i + 4)) & 1) != 0 ? SaveAlpha : 0;
                }
            }
        }
    }
    if (config.light[0][0] == 0) {
        return out;
    }
    const auto vec = [](const Common::Vec3f& v, bool w = false) {
        return std::array<f32, 4>{v.x, v.y, v.z, w ? 1.0f : 0.0f};
    };
    const auto any = [](const Common::Vec3f& v) {
        return v.x != 0.0f || v.y != 0.0f || v.z != 0.0f;
    };
    const auto place = [&](u32 sampler) {
        return fs.lighting_lut_offset[sampler / 4][sampler % 4];
    };
    const u32 slots = static_cast<u32>(std::clamp(config.light[0][1], 0, 8));
    u32 count = 0;
    for (u32 slot = 0; slot < slots; ++slot) {
        const auto& light = config.lights[slot];
        const u32 num = static_cast<u32>(light[0]) & 7;
        const auto& src = fs.light_src[num];
        const bool diffuse = (read & (1 << PrimaryFragmentColor)) != 0 &&
                             (any(src.diffuse) || any(src.ambient));
        const bool specular = (read & (1 << SecondaryFragmentColor)) != 0 &&
                              (any(src.specular_0) || any(src.specular_1));
        const bool last = slot == slots - 1; // Its fresnel counts whatever its colors are.
        if (!diffuse && !specular && !(last && config.lut[3][0] != 0)) {
            continue; // Adds exactly nothing.
        }
        const s32 flags = (light[3] & 0x1F) | (light[1] != 0 ? 0x20 : 0) |
                          (light[2] != 0 ? 0x40 : 0) | (diffuse ? 0x80 : 0) |
                          (specular ? 0x100 : 0) | (last ? 0x200 : 0);
        out.lights[count++] = {vec(src.position, light[1] == 0),
                               vec(src.spot_direction, light[2] != 0),
                               vec(src.specular_0),
                               vec(src.specular_1),
                               vec(src.diffuse, config.lights[num][2] != 0),
                               vec(src.ambient),
                               {src.dist_atten_bias, src.dist_atten_scale, 0.0f, 0.0f},
                               {place(8 + num), place(16 + num), config.lights[num][2], flags}};
    }
    s32 inputs = 0;
    for (const auto& lut : config.lut) {
        if (lut[0] != 0) {
            inputs |= 1 << (lut[2] & 7);
        }
    }
    config.light[0][1] = static_cast<s32>(count) | inputs << 8;
    for (u32 i = 0; i < out.tables.size(); ++i) {
        const auto& lut = config.lut[i];
        const bool sides = lut[1] == 0; // Negative inputs have entries of their own.
        out.tables[i] = {.scale = config.lut_scale[i / 4][i % 4],
                         .steps = sides ? 128.0f : 256.0f,
                         .offset = sides ? 128.0f : 0.0f,
                         .sided = sides ? -1.0f : 0.0f,
                         .usual_input = {lut[2] == 0 ? 1.0f : 0.0f, lut[2] == 1 ? 1.0f : 0.0f,
                                         lut[2] == 2 ? 1.0f : 0.0f, lut[2] == 3 ? 1.0f : 0.0f}};
    }
    return out;
}

std::string GenerateUberFragmentShader(const Profile& profile, GLSL::UberVariant variant,
                                       bool self_blend, bool use_constants, bool depth_output,
                                       bool shadow, u32 light_tier, bool simple_combiners,
                                       bool material_only, const Layer& layer) {
    using GLSL::UberVariant;
    std::string out;
    out.reserve(64 * 1024);
    out += Prelude;
    out += fmt::format("#define BINDING_FS_UNIFORMS {}\n#define BINDING_LUT_LF {}\n"
                       "#define BINDING_LUT_RG {}\n#define BINDING_LUT_RGBA {}\n"
                       "#define BINDING_UBER_CONFIG {}\n#define BINDING_UBER_DRAW {}\n"
                       "#define BINDING_TEXTURE_CUBE {}\n#define BINDING_SHADOW_TEXTURE {}\n"
                       "#define BINDING_SHADOW_CUBE_FACES {}\n",
                       Binding::FSUniforms, Binding::LutLF, Binding::LutRG, Binding::LutRGBA,
                       Binding::UberConfig, Binding::UberDraw, Binding::TextureCube,
                       Binding::ShadowTexture, Binding::ShadowCubeFaces);
    if (shadow) {
        out += fmt::format("#define SHADOW_RENDERING\n#define BINDING_SHADOW_BUFFER {}\n",
                           Binding::ShadowBuffer);
        variant = UberVariant::General;
        self_blend = false;
        depth_output = false;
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
    if (depth_output) {
        out += "#define DEPTH_OUTPUT\n";
    }
    if (light_tier != 0) {
        out += "#define LIGHT_NO_BUMP\n#define LIGHT_NO_RGB\n#define NO_DOT3\n";
    }
    if (light_tier != 0 && !use_constants) {
        out += "#define READY_STAGES\n#define USUAL_INPUTS\n";
    }
    if (light_tier == 1 && !use_constants) {
        out += "#define LIGHT_DIFFUSE_ONLY\n";
    }
    if (light_tier == 1 || (light_tier == 2 && !use_constants)) {
        out += "#define LIGHT_NO_SHADOW\n#define LIGHT_NO_FRESNEL\n";
    }
    if (simple_combiners) {
        out += use_constants ? "#define SIMPLE_COMBINERS\n#define NO_DOT3\n"
                             : "#define READY_STAGES\n#define NO_DOT3\n";
    }
    if (variant == UberVariant::LeanUnlit || variant == UberVariant::OpaqueUnlit) {
        out += "#define UNLIT\n";
    }
    if (variant == UberVariant::Opaque || variant == UberVariant::OpaqueUnlit) {
        out += "#define OPAQUE\n";
    }
    if (use_constants) {
        out += "#define USE_CONSTANTS\n";
    }
    if (material_only) {
        out += "#define MATERIAL_ONLY\n";
    }
    if (layer.kind == LayerKind::Shape) {
        out += ShapeCode(layer.shape);
    } else if (layer.kind == LayerKind::Plain) {
        out += "#define PLAIN_LAYER\n#define READY_STAGES\n";
    }
    if (layer.kind != LayerKind::Any && layer.opaque) {
        out += "#define OPAQUE\n";
    }
    out += FSUniformsDef;
    out += HelpersDef;
    out += QuaternionDerivativesDef;
    out += use_constants ? ConstantConfig(material_only) : std::string{BufferConfig};
    out += UberBody;
    return out;
}

namespace {
/// The code of a mini shader's steps, with the numbers from the array called stages.
std::string MiniSteps(const std::vector<std::string>& steps, std::string_view stages, bool saves) {
    const auto name = [](char source) -> std::string_view {
        switch (source) {
        case '0':
            return "texel0";
        case '1':
            return "texel1";
        case '2':
            return "texel2";
        case 'V':
            return "vertex_color";
        case 'B':
            return "buffer_color";
        default:
            return "previous";
        }
    };
    std::string out;
    for (std::size_t at = 0; at < steps.size(); ++at) {
        const std::string& step = steps[at];
        const std::string stage = fmt::format("{}[{}]", stages, at);
        out += " { ";
        for (std::size_t k = 0; k < step.size(); ++k) {
            out += fmt::format("const vec4 s{} = {}; ", k, name(step[k]));
        }
        out += step.empty() ? fmt::format("vec4 color = {}.start; ", stage)
                            : fmt::format("vec4 color = WithX(s0, {}); ", stage);
        if (step.size() > 1) {
            out += fmt::format("color = WithY(color, s0, s1, {}); ", stage);
        }
        if (step.size() > 2) {
            out += fmt::format("color = WithZ(color, s0, s1, s2, {}); ", stage);
        }
        out += fmt::format("previous = Finished(color, {}); ", stage);
        const bool read_later =
            std::any_of(steps.begin() + at + 1, steps.end(), [](const std::string& later) {
                return later.find('B') != std::string::npos;
            });
        if (saves || read_later) {
            out += fmt::format(
                "if (({0}.how.x & {1}u) != 0u) {{ buffer_color.rgb = previous.rgb; }} "
                "if (({0}.how.x & {2}u) != 0u) {{ buffer_color.a = previous.a; }} ",
                stage, SaveColor, SaveAlpha);
        }
        out += "}";
    }
    return out;
}
} // Anonymous namespace

std::string GenerateMiniShaders(const Profile& profile, const std::vector<MiniShader>& shaders) {
    using Join = MiniShader::Join;
    const std::string whole =
        GenerateUberFragmentShader(profile, GLSL::UberVariant::OpaqueUnlit, false, false, false,
                                   false, 0, false, false, {.kind = LayerKind::Shape});
    // The shader itself comes after everything it uses, so only that is there several times.
    const std::size_t body = whole.find("// Shadow rendering writes the shadow map");
    const std::string shader = whole.substr(body);
    constexpr std::string_view BlockArguments =
        "vec4 previous, vec4 buffer_color, vec4 vertex_color, vec4 texel0, vec4 texel1, "
        "vec4 texel2, constant UberStage* stages";
    std::string out = whole.substr(0, body);
    out += "struct MiniState {\n    vec4 previous;\n    vec4 saved;\n};\n";
    const auto replace = [](std::string& text, std::string_view from, std::string_view to) {
        for (std::size_t at = 0; (at = text.find(from, at)) != std::string::npos; at += to.size()) {
            text.replace(at, from.size(), to);
        }
    };
    for (const MiniShader& mini : shaders) {
        if (mini.join == Join::Block) {
            out += fmt::format("[[stitchable]] MiniState {}({}) {{\n   {}\n"
                               "    return {{previous, buffer_color}};\n}}\n",
                               mini.name, BlockArguments, MiniSteps(mini.steps, "stages", true));
            continue;
        }
        std::string code;
        bool textures[2] = {};
        std::string own = shader;
        if (mini.join == Join::Inside) {
            const std::string numbers = mini.name + "_numbers";
            if (!mini.numbers.empty()) {
                out += fmt::format("constant UberStage {}[] = {};\n", numbers, mini.numbers);
            }
            code = MiniSteps(mini.steps, mini.numbers.empty() ? "uber_draw.stages" : numbers, false);
            for (const std::string& step : mini.steps) {
                textures[0] |= step.find('1') != std::string::npos;
                textures[1] |= step.find('2') != std::string::npos;
            }
        } else {
            textures[0] = textures[1] = true;
            const bool table = mini.join == Join::Table;
            const std::size_t each = mini.steps.size() / mini.calls;
            for (u32 i = 0; i < mini.calls; ++i) {
                const std::string block =
                    table ? fmt::format("mini_blocks[mini_calls[{}]]", i)
                          : fmt::format("{}_block{}", mini.name, i);
                if (!table) {
                    out += fmt::format("extern MiniState {}({});\n", block, BlockArguments);
                }
                code += fmt::format(" {{ const MiniState state = {}(previous, buffer_color, "
                                    "vertex_color, texel0, texel1, texel2, uber_draw.stages + {}); "
                                    "previous = state.previous; buffer_color = state.saved; }}",
                                    block, i * each);
            }
            if (table) {
                out += fmt::format("using MiniBlock = MiniState({});\n", BlockArguments);
                replace(own, ") {\n    Ctx c;",
                        fmt::format("    , visible_function_table<MiniBlock> mini_blocks "
                                    "[[buffer({})]]\n    , constant uint* mini_calls "
                                    "[[buffer({})]]\n    ) {{\n    Ctx c;",
                                    MiniTableBinding, MiniCallsBinding));
            }
        }
        replace(own, "fs_uber", mini.name);
        out += "#undef LAYER_SHAPE\n#undef SHAPE_TEXTURE1\n#undef SHAPE_TEXTURE2\n";
        out += textures[0] ? "#define SHAPE_TEXTURE1\n" : "";
        out += textures[1] ? "#define SHAPE_TEXTURE2\n" : "";
        out += "#define LAYER_SHAPE" + code + "\n" + own;
    }
    return out;
}

} // namespace Pica::Shader::Generator::MSL
