#define LIGHT_BLOCKS
#include <metal_stdlib>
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
#define BINDING_FS_UNIFORMS 0
#define BINDING_LUT_LF 1
#define BINDING_LUT_RG 2
#define BINDING_LUT_RGBA 3
#define BINDING_UBER_CONFIG 4
#define BINDING_UBER_DRAW 5
#define BINDING_TEXTURE_CUBE 3
#define BINDING_SHADOW_TEXTURE 10
#define BINDING_SHADOW_CUBE_FACES 4
#define VERTEX_DEPTH_RANGE
#define LEAN
#define OPAQUE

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
    float4 usual_input; // How much of n_h, v_h, n_v and l_n it takes (USUAL_INPUTS)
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
// What a draw's lights use. Pollen's blocks for each kind of lights know it (LIGHT_BLOCKS,
// Pollen::LightPart), and shaders that have only one kind (LIGHT_ONLY). Others ask.
#define LIGHT_GREEN (u_lut[LUT_RG].x != 0)
#define LIGHT_BLUE (u_lut[LUT_RB].x != 0)
#define LIGHT_TANGENT (u_light[1].z == LIGHTING_CONFIG7)
#define LIGHT_GEO(flags) (((flags) & 12) != 0)
#define FOR_KINDS
#define OF_KIND
#define OF_ONLY_KIND
#ifdef LIGHT_BLOCKS
#undef LIGHT_GREEN
#undef LIGHT_BLUE
#undef LIGHT_TANGENT
#undef LIGHT_GEO
#undef FOR_KINDS
#undef OF_KIND
#define FOR_KINDS template <uint Kind>
#define OF_KIND <Kind>
#define LIGHT_ASKS ((Kind & 0x100u) != 0u)
#define LIGHT_PART(part, asked) (LIGHT_ASKS ? (asked) : (Kind & (part)) != 0u)
// (Only asked where some lights have it and others don't)
#define LIGHT_EACH(some, asked) ((!LIGHT_ASKS && (Kind & (some)) == 0u) || (asked))
#define LIGHT_DISTANCE(flags) (LIGHT_PART(1u, true) && LIGHT_EACH(0x200u, ((flags) & 1) != 0))
#define LIGHT_SPOT(flags) \
    (LIGHT_PART(2u, u_lut[LUT_SP].x != 0) && LIGHT_EACH(0x400u, ((flags) & 2) != 0))
#define LIGHT_FRESNEL LIGHT_PART(4u, u_lut[LUT_FR].x != 0)
#define LIGHT_SPECULAR(flags) LIGHT_PART(8u, ((flags) & 0x100) != 0)
#define LIGHT_D0 LIGHT_PART(0x10u, u_lut[LUT_D0].x != 0)
#define LIGHT_D1 LIGHT_PART(0x20u, u_lut[LUT_D1].x != 0)
#define LIGHT_COLORS LIGHT_PART(0x80u, true)
#define LIGHT_RED (LIGHT_COLORS ? u_lut[LUT_RR].x != 0 : (Kind & 0x40u) != 0u)
#define LIGHT_GREEN (LIGHT_COLORS && u_lut[LUT_RG].x != 0)
#define LIGHT_BLUE (LIGHT_COLORS && u_lut[LUT_RB].x != 0)
#define LIGHT_TANGENT (LIGHT_ASKS && u_light[1].z == LIGHTING_CONFIG7)
#define LIGHT_CLAMP (u_light[1].y != 0)
#define LIGHT_GEO(flags) (LIGHT_PART(0x800u, true) && ((flags) & 12) != 0)
#define LIGHT_GEO0(flags) (LIGHT_PART(0x800u, true) && ((flags) & 4) != 0)
#define LIGHT_GEO1(flags) (LIGHT_PART(0x800u, true) && ((flags) & 8) != 0)
#define LIGHT_DIFFUSE(flags) (!LIGHT_ASKS || ((flags) & 0x80) != 0) // (Without, it adds 0.)
#ifdef LIGHT_ONLY
#undef OF_ONLY_KIND
#define OF_ONLY_KIND <LIGHT_ONLY>
#endif
#else
#define LIGHT_D0 (u_lut[LUT_D0].x != 0)
#define LIGHT_D1 (u_lut[LUT_D1].x != 0)
#define LIGHT_RED (u_lut[LUT_RR].x != 0)
#define LIGHT_FRESNEL (u_lut[LUT_FR].x != 0)
#define LIGHT_CLAMP (u_light[1].y != 0)
#define LIGHT_DISTANCE(flags) (((flags) & 1) != 0)
#define LIGHT_SPOT(flags) (((flags) & 2) != 0 && u_lut[LUT_SP].x != 0)
#define LIGHT_GEO0(flags) (((flags) & 4) != 0)
#define LIGHT_GEO1(flags) (((flags) & 8) != 0)
#define LIGHT_DIFFUSE(flags) (((flags) & 0x80) != 0)
#define LIGHT_SPECULAR(flags) (((flags) & 0x100) != 0)
#endif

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
#ifdef LIGHT_BLOCKS
#define NEEDS_INPUT(n) LIGHT_PART(2u, (l.input_mask & (1 << (n))) != 0)
#else
#define NEEDS_INPUT(n) ((l.input_mask & (1 << (n))) != 0)
#endif

// The inputs that only need the light's own direction. The one between the viewer and the normal is
// the same for every light (ComputeLighting).
FOR_KINDS
void LightInputs(thread const Ctx& c, thread Lv& l) {
    l.l_n = dot(l.light_vector, l.normal);
    l.l_s = 0.0;
    if (NEEDS_INPUT(4)) {
        l.l_s = dot(l.light_vector, l.spot_dir);
    }
}

// The inputs from the direction halfway between the light and the viewer. Both have length 1, so the
// viewer's part of their sum is half of its square.
FOR_KINDS
void HalfwayInputs(thread const Ctx& c, thread Lv& l) {
    const vec3 sum = l.view_direction + l.light_vector;
    l.half_square = dot(sum, sum);
    const float to_unit = rsqrt(max(l.half_square, 1e-20));
    l.n_h = dot(l.normal, sum) * to_unit;
    l.v_h = 0.5 * l.half_square * to_unit;
    l.t_h = 0.0;
#ifndef LIGHT_NO_BUMP // (No tangent frame there)
    if (LIGHT_TANGENT) {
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

FOR_KINDS
float TableInput(thread const Ctx& c, thread const Lv& l, int lut) {
#ifdef USUAL_INPUTS
    if (lut == LUT_SP) {
        return l.l_s;
    }
    if (lut == LUT_RR) {
        return l.n_h;
    }
    return dot(vec4(l.n_h, l.v_h, l.n_v, l.l_n), c.tables[lut].usual_input);
#elif defined(LIGHT_BLOCKS)
    if (LIGHT_ASKS) {
        return LightingLutInput(c, l, u_lut[lut].z);
    }
    if (lut == LUT_SP) {
        return l.l_s;
    }
    return dot(vec4(l.n_h, l.v_h, l.n_v, l.l_n), c.tables[lut].usual_input);
#else
    return LightingLutInput(c, l, u_lut[lut].z);
#endif
}
#endif

// One light's share of the lighting, for the light in slot light_index.
FOR_KINDS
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
    TableValue(c, place, TableInput OF_KIND(c, l, lut), c.tables[lut], slot.diffuse.w)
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
    bool has_specular = LIGHT_SPECULAR(flags);
#else
    bool has_specular = false;
#endif
    const bool has_diffuse = LIGHT_DIFFUSE(flags);
#ifndef LIGHT_NO_FRESNEL
    const bool has_fresnel = (flags & 0x200) != 0 && LIGHT_FRESNEL;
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
    if (LIGHT_DISTANCE(flags)) {
        float index = clamp(LIGHT_ATTEN_SCALE * light_distance + LIGHT_ATTEN_BIAS, 0.0, 1.0);
        dist_atten = LookupLightingLUTUnsigned(c, LIGHT_DA_PLACE, index);
        if (dist_atten == 0.0 && !has_fresnel) {
            return;
        }
    }

    l.light_vector = light_vector * to_unit;
    l.spot_dir = vec3(LIGHT_VEC(spot_direction));
    LightInputs OF_KIND(c, l);

#ifndef LIGHT_DIFFUSE_ONLY
    const bool has_spot = LIGHT_SPOT(flags);
#else
    const bool has_spot = false;
#endif
#ifdef LIGHT_BLOCKS
    const bool spot_first =
        has_spot && (!LIGHT_ASKS || (u_lut[LUT_SP].z >= 2 && u_lut[LUT_SP].z <= 4));
#elif !defined(USUAL_INPUTS)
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

    HalfwayInputs OF_KIND(c, l);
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

    if (LIGHT_CLAMP) {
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

    if (LIGHT_GEO(flags)) {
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
        if (LIGHT_D0) {
            d0_lut_value = TABLE(LUT_D0, SAMPLER_D0);
        }
        vec3 specular_0 = d0_lut_value * LIGHT_VEC(specular_0);
        if (LIGHT_GEO0(flags)) {
            specular_0 *= geo_factor;
        }

        // Branches, not selects: a select may do both sides' table reads.
        refl_value.r = 1.0;
        if (LIGHT_RED) {
            refl_value.r = TABLE(LUT_RR, SAMPLER_RR);
        }
        refl_value.g = refl_value.r;
        refl_value.b = refl_value.r;
#ifndef LIGHT_NO_RGB // (Only the red table there, which stands for all three)
        if (LIGHT_GREEN) {
            refl_value.g = TABLE(LUT_RG, SAMPLER_RG);
        }
        if (LIGHT_BLUE) {
            refl_value.b = TABLE(LUT_RB, SAMPLER_RB);
        }
#endif

        float d1_lut_value = 1.0;
        if (LIGHT_D1) {
            d1_lut_value = TABLE(LUT_D1, SAMPLER_D1);
        }
        vec3 specular_1 = d1_lut_value * refl_value * LIGHT_VEC(specular_1);
        if (LIGHT_GEO1(flags)) {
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

#ifdef LIGHT_BLOCKS
struct LightSums {
    vec4 diffuse;
    vec4 specular;
};

// A draw's lights as a function of its own, called from any shader. All of them in one: a call
// costs about as much as a simple light. It's given only what isn't quicker to work out again.
#define LIGHT_ARGUMENTS \
    vec3 normal, vec3 tangent, vec3 to_view, vec3 shadow, constant UberDraw* draw, \
        constant UberCfg* settings, constant FSData* uniforms, const device float2* table_entries
using LightBlock = LightSums(LIGHT_ARGUMENTS);

template <uint Kind>
LightSums AllLights(LIGHT_ARGUMENTS) {
    Ctx c;
    c.fs = uniforms;
    c.u = settings;
    c.lights = draw->lights;
    c.tables = draw->tables;
    c.lut_lf = table_entries;
    c.m_view = to_view;
    Lv l;
    l.input_mask = u_light_count >> 8;
    l.normal = normal;
    l.tangent = tangent;
    l.view_direction = vec3(normalize(to_view));
    l.n_v = dot(normal, l.view_direction);
    l.n_t = dot(normal, tangent);
    LightSums sums = {vec4(0.0, 0.0, 0.0, 1.0), vec4(0.0, 0.0, 0.0, 1.0)};
    float clamp_highlights = 1.0;
    float geo_factor = 1.0;
    const int count = clamp(u_light_count & 0xFF, 0, NUM_LIGHTS);
    for (int i = 0; i < count; ++i) {
        ApplyLight<Kind>(c, l, i, count, vec4(shadow, 1.0), sums.diffuse, sums.specular,
                         clamp_highlights, geo_factor);
    }
    return sums;
}
#endif

#if defined(LIGHT_BLOCKS) && !defined(LIGHT_ONLY)
#define LIGHT_TABLE , visible_function_table<LightBlock> light_blocks
#define PASS_LIGHT_TABLE , light_blocks
#else
#define LIGHT_TABLE
#define PASS_LIGHT_TABLE
#endif

void ComputeLighting(thread const Ctx& c, thread St& s, vec4 bump_texel, vec4 shadow_texel
                     LIGHT_TABLE) {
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
#if defined(LIGHT_BLOCKS) && !defined(LIGHT_ONLY) // In a block for their kind
    // (Its lights start the draw's numbers.)
    const LightSums sums = light_blocks[u_light[3].w](
        l.normal, l.tangent, view, shadow.rgb, (constant UberDraw*)c.lights, c.u, c.fs, c.lut_lf);
    diffuse_sum = sums.diffuse;
    specular_sum = sums.specular;
#else
#if defined(LIGHT_DIFFUSE_ONLY) && !defined(LIGHT_ONLY)
    // The first one known by number: what its settings choose is worked out once per draw. Only
    // light this simple gains from it.
    if (src_num > 0) {
        ApplyLight(c, l, 0, src_num, shadow, diffuse_sum, specular_sum, clamp_highlights,
                   geo_factor);
    }
    first = 1;
#endif
    for (int light_index = first; light_index < src_num; ++light_index) {
        ApplyLight OF_ONLY_KIND(c, l, light_index, src_num, shadow, diffuse_sum, specular_sum,
                                clamp_highlights, geo_factor);
    }
#endif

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

[[visible]] LightSums light(LIGHT_ARGUMENTS) {
    return AllLights<0u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance(LIGHT_ARGUMENTS) {
    return AllLights<1u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_spot(LIGHT_ARGUMENTS) {
    return AllLights<2u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot(LIGHT_ARGUMENTS) {
    return AllLights<3u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_fresnel(LIGHT_ARGUMENTS) {
    return AllLights<4u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_fresnel(LIGHT_ARGUMENTS) {
    return AllLights<5u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_spot_fresnel(LIGHT_ARGUMENTS) {
    return AllLights<6u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_fresnel(LIGHT_ARGUMENTS) {
    return AllLights<7u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_specular(LIGHT_ARGUMENTS) {
    return AllLights<8u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_specular(LIGHT_ARGUMENTS) {
    return AllLights<9u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_spot_specular(LIGHT_ARGUMENTS) {
    return AllLights<10u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_specular(LIGHT_ARGUMENTS) {
    return AllLights<11u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_fresnel_specular(LIGHT_ARGUMENTS) {
    return AllLights<12u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_fresnel_specular(LIGHT_ARGUMENTS) {
    return AllLights<13u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_spot_fresnel_specular(LIGHT_ARGUMENTS) {
    return AllLights<14u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_fresnel_specular(LIGHT_ARGUMENTS) {
    return AllLights<15u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_specular_d0(LIGHT_ARGUMENTS) {
    return AllLights<24u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_specular_d0(LIGHT_ARGUMENTS) {
    return AllLights<25u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_spot_specular_d0(LIGHT_ARGUMENTS) {
    return AllLights<26u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_specular_d0(LIGHT_ARGUMENTS) {
    return AllLights<27u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_fresnel_specular_d0(LIGHT_ARGUMENTS) {
    return AllLights<28u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_fresnel_specular_d0(LIGHT_ARGUMENTS) {
    return AllLights<29u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_spot_fresnel_specular_d0(LIGHT_ARGUMENTS) {
    return AllLights<30u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_fresnel_specular_d0(LIGHT_ARGUMENTS) {
    return AllLights<31u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_specular_d1(LIGHT_ARGUMENTS) {
    return AllLights<40u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_specular_d1(LIGHT_ARGUMENTS) {
    return AllLights<41u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_spot_specular_d1(LIGHT_ARGUMENTS) {
    return AllLights<42u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_specular_d1(LIGHT_ARGUMENTS) {
    return AllLights<43u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_fresnel_specular_d1(LIGHT_ARGUMENTS) {
    return AllLights<44u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_fresnel_specular_d1(LIGHT_ARGUMENTS) {
    return AllLights<45u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_spot_fresnel_specular_d1(LIGHT_ARGUMENTS) {
    return AllLights<46u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_fresnel_specular_d1(LIGHT_ARGUMENTS) {
    return AllLights<47u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_specular_d0_d1(LIGHT_ARGUMENTS) {
    return AllLights<56u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_specular_d0_d1(LIGHT_ARGUMENTS) {
    return AllLights<57u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_spot_specular_d0_d1(LIGHT_ARGUMENTS) {
    return AllLights<58u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_specular_d0_d1(LIGHT_ARGUMENTS) {
    return AllLights<59u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_fresnel_specular_d0_d1(LIGHT_ARGUMENTS) {
    return AllLights<60u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_fresnel_specular_d0_d1(LIGHT_ARGUMENTS) {
    return AllLights<61u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_spot_fresnel_specular_d0_d1(LIGHT_ARGUMENTS) {
    return AllLights<62u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_fresnel_specular_d0_d1(LIGHT_ARGUMENTS) {
    return AllLights<63u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_specular_red(LIGHT_ARGUMENTS) {
    return AllLights<72u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_specular_red(LIGHT_ARGUMENTS) {
    return AllLights<73u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_spot_specular_red(LIGHT_ARGUMENTS) {
    return AllLights<74u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_specular_red(LIGHT_ARGUMENTS) {
    return AllLights<75u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_fresnel_specular_red(LIGHT_ARGUMENTS) {
    return AllLights<76u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_fresnel_specular_red(LIGHT_ARGUMENTS) {
    return AllLights<77u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_spot_fresnel_specular_red(LIGHT_ARGUMENTS) {
    return AllLights<78u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_fresnel_specular_red(LIGHT_ARGUMENTS) {
    return AllLights<79u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_specular_d0_red(LIGHT_ARGUMENTS) {
    return AllLights<88u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_specular_d0_red(LIGHT_ARGUMENTS) {
    return AllLights<89u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_spot_specular_d0_red(LIGHT_ARGUMENTS) {
    return AllLights<90u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_specular_d0_red(LIGHT_ARGUMENTS) {
    return AllLights<91u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_fresnel_specular_d0_red(LIGHT_ARGUMENTS) {
    return AllLights<92u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_fresnel_specular_d0_red(LIGHT_ARGUMENTS) {
    return AllLights<93u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_spot_fresnel_specular_d0_red(LIGHT_ARGUMENTS) {
    return AllLights<94u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_fresnel_specular_d0_red(LIGHT_ARGUMENTS) {
    return AllLights<95u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_specular_d1_red(LIGHT_ARGUMENTS) {
    return AllLights<104u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_specular_d1_red(LIGHT_ARGUMENTS) {
    return AllLights<105u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_spot_specular_d1_red(LIGHT_ARGUMENTS) {
    return AllLights<106u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_specular_d1_red(LIGHT_ARGUMENTS) {
    return AllLights<107u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_fresnel_specular_d1_red(LIGHT_ARGUMENTS) {
    return AllLights<108u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_fresnel_specular_d1_red(LIGHT_ARGUMENTS) {
    return AllLights<109u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_spot_fresnel_specular_d1_red(LIGHT_ARGUMENTS) {
    return AllLights<110u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_fresnel_specular_d1_red(LIGHT_ARGUMENTS) {
    return AllLights<111u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_specular_d0_d1_red(LIGHT_ARGUMENTS) {
    return AllLights<120u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_specular_d0_d1_red(LIGHT_ARGUMENTS) {
    return AllLights<121u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_spot_specular_d0_d1_red(LIGHT_ARGUMENTS) {
    return AllLights<122u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_specular_d0_d1_red(LIGHT_ARGUMENTS) {
    return AllLights<123u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_fresnel_specular_d0_d1_red(LIGHT_ARGUMENTS) {
    return AllLights<124u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_fresnel_specular_d0_d1_red(LIGHT_ARGUMENTS) {
    return AllLights<125u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_spot_fresnel_specular_d0_d1_red(LIGHT_ARGUMENTS) {
    return AllLights<126u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_fresnel_specular_d0_d1_red(LIGHT_ARGUMENTS) {
    return AllLights<127u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_specular_colors(LIGHT_ARGUMENTS) {
    return AllLights<136u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_specular_colors(LIGHT_ARGUMENTS) {
    return AllLights<137u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_spot_specular_colors(LIGHT_ARGUMENTS) {
    return AllLights<138u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_specular_colors(LIGHT_ARGUMENTS) {
    return AllLights<139u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_fresnel_specular_colors(LIGHT_ARGUMENTS) {
    return AllLights<140u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_fresnel_specular_colors(LIGHT_ARGUMENTS) {
    return AllLights<141u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_spot_fresnel_specular_colors(LIGHT_ARGUMENTS) {
    return AllLights<142u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_fresnel_specular_colors(LIGHT_ARGUMENTS) {
    return AllLights<143u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_specular_d0_colors(LIGHT_ARGUMENTS) {
    return AllLights<152u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_specular_d0_colors(LIGHT_ARGUMENTS) {
    return AllLights<153u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_spot_specular_d0_colors(LIGHT_ARGUMENTS) {
    return AllLights<154u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_specular_d0_colors(LIGHT_ARGUMENTS) {
    return AllLights<155u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_fresnel_specular_d0_colors(LIGHT_ARGUMENTS) {
    return AllLights<156u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_fresnel_specular_d0_colors(LIGHT_ARGUMENTS) {
    return AllLights<157u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_spot_fresnel_specular_d0_colors(LIGHT_ARGUMENTS) {
    return AllLights<158u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_fresnel_specular_d0_colors(LIGHT_ARGUMENTS) {
    return AllLights<159u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_specular_d1_colors(LIGHT_ARGUMENTS) {
    return AllLights<168u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_specular_d1_colors(LIGHT_ARGUMENTS) {
    return AllLights<169u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_spot_specular_d1_colors(LIGHT_ARGUMENTS) {
    return AllLights<170u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_specular_d1_colors(LIGHT_ARGUMENTS) {
    return AllLights<171u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_fresnel_specular_d1_colors(LIGHT_ARGUMENTS) {
    return AllLights<172u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_fresnel_specular_d1_colors(LIGHT_ARGUMENTS) {
    return AllLights<173u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_spot_fresnel_specular_d1_colors(LIGHT_ARGUMENTS) {
    return AllLights<174u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_fresnel_specular_d1_colors(LIGHT_ARGUMENTS) {
    return AllLights<175u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_specular_d0_d1_colors(LIGHT_ARGUMENTS) {
    return AllLights<184u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_specular_d0_d1_colors(LIGHT_ARGUMENTS) {
    return AllLights<185u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_spot_specular_d0_d1_colors(LIGHT_ARGUMENTS) {
    return AllLights<186u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_specular_d0_d1_colors(LIGHT_ARGUMENTS) {
    return AllLights<187u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_fresnel_specular_d0_d1_colors(LIGHT_ARGUMENTS) {
    return AllLights<188u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_fresnel_specular_d0_d1_colors(LIGHT_ARGUMENTS) {
    return AllLights<189u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_spot_fresnel_specular_d0_d1_colors(LIGHT_ARGUMENTS) {
    return AllLights<190u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_fresnel_specular_d0_d1_colors(LIGHT_ARGUMENTS) {
    return AllLights<191u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_asks(LIGHT_ARGUMENTS) {
    return AllLights<256u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_some_distance(LIGHT_ARGUMENTS) {
    return AllLights<513u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_some_distance(LIGHT_ARGUMENTS) {
    return AllLights<515u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_fresnel_some_distance(LIGHT_ARGUMENTS) {
    return AllLights<517u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_fresnel_some_distance(LIGHT_ARGUMENTS) {
    return AllLights<519u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_specular_some_distance(LIGHT_ARGUMENTS) {
    return AllLights<521u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_specular_some_distance(LIGHT_ARGUMENTS) {
    return AllLights<523u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_fresnel_specular_some_distance(LIGHT_ARGUMENTS) {
    return AllLights<525u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_fresnel_specular_some_distance(LIGHT_ARGUMENTS) {
    return AllLights<527u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_specular_d0_some_distance(LIGHT_ARGUMENTS) {
    return AllLights<537u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_specular_d0_some_distance(LIGHT_ARGUMENTS) {
    return AllLights<539u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_fresnel_specular_d0_some_distance(LIGHT_ARGUMENTS) {
    return AllLights<541u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_fresnel_specular_d0_some_distance(LIGHT_ARGUMENTS) {
    return AllLights<543u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_specular_d1_some_distance(LIGHT_ARGUMENTS) {
    return AllLights<553u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_specular_d1_some_distance(LIGHT_ARGUMENTS) {
    return AllLights<555u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_fresnel_specular_d1_some_distance(LIGHT_ARGUMENTS) {
    return AllLights<557u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_fresnel_specular_d1_some_distance(LIGHT_ARGUMENTS) {
    return AllLights<559u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_specular_d0_d1_some_distance(LIGHT_ARGUMENTS) {
    return AllLights<569u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_specular_d0_d1_some_distance(LIGHT_ARGUMENTS) {
    return AllLights<571u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_fresnel_specular_d0_d1_some_distance(LIGHT_ARGUMENTS) {
    return AllLights<573u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_fresnel_specular_d0_d1_some_distance(LIGHT_ARGUMENTS) {
    return AllLights<575u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_specular_red_some_distance(LIGHT_ARGUMENTS) {
    return AllLights<585u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_specular_red_some_distance(LIGHT_ARGUMENTS) {
    return AllLights<587u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_fresnel_specular_red_some_distance(LIGHT_ARGUMENTS) {
    return AllLights<589u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_fresnel_specular_red_some_distance(LIGHT_ARGUMENTS) {
    return AllLights<591u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_specular_d0_red_some_distance(LIGHT_ARGUMENTS) {
    return AllLights<601u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_specular_d0_red_some_distance(LIGHT_ARGUMENTS) {
    return AllLights<603u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_fresnel_specular_d0_red_some_distance(LIGHT_ARGUMENTS) {
    return AllLights<605u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_fresnel_specular_d0_red_some_distance(LIGHT_ARGUMENTS) {
    return AllLights<607u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_specular_d1_red_some_distance(LIGHT_ARGUMENTS) {
    return AllLights<617u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_specular_d1_red_some_distance(LIGHT_ARGUMENTS) {
    return AllLights<619u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_fresnel_specular_d1_red_some_distance(LIGHT_ARGUMENTS) {
    return AllLights<621u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_fresnel_specular_d1_red_some_distance(LIGHT_ARGUMENTS) {
    return AllLights<623u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_specular_d0_d1_red_some_distance(LIGHT_ARGUMENTS) {
    return AllLights<633u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_specular_d0_d1_red_some_distance(LIGHT_ARGUMENTS) {
    return AllLights<635u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_fresnel_specular_d0_d1_red_some_distance(LIGHT_ARGUMENTS) {
    return AllLights<637u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_fresnel_specular_d0_d1_red_some_distance(LIGHT_ARGUMENTS) {
    return AllLights<639u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_specular_colors_some_distance(LIGHT_ARGUMENTS) {
    return AllLights<649u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_specular_colors_some_distance(LIGHT_ARGUMENTS) {
    return AllLights<651u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_fresnel_specular_colors_some_distance(LIGHT_ARGUMENTS) {
    return AllLights<653u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_fresnel_specular_colors_some_distance(LIGHT_ARGUMENTS) {
    return AllLights<655u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_specular_d0_colors_some_distance(LIGHT_ARGUMENTS) {
    return AllLights<665u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_specular_d0_colors_some_distance(LIGHT_ARGUMENTS) {
    return AllLights<667u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_fresnel_specular_d0_colors_some_distance(LIGHT_ARGUMENTS) {
    return AllLights<669u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_fresnel_specular_d0_colors_some_distance(LIGHT_ARGUMENTS) {
    return AllLights<671u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_specular_d1_colors_some_distance(LIGHT_ARGUMENTS) {
    return AllLights<681u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_specular_d1_colors_some_distance(LIGHT_ARGUMENTS) {
    return AllLights<683u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_fresnel_specular_d1_colors_some_distance(LIGHT_ARGUMENTS) {
    return AllLights<685u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_fresnel_specular_d1_colors_some_distance(LIGHT_ARGUMENTS) {
    return AllLights<687u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_specular_d0_d1_colors_some_distance(LIGHT_ARGUMENTS) {
    return AllLights<697u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_specular_d0_d1_colors_some_distance(LIGHT_ARGUMENTS) {
    return AllLights<699u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_fresnel_specular_d0_d1_colors_some_distance(LIGHT_ARGUMENTS) {
    return AllLights<701u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_fresnel_specular_d0_d1_colors_some_distance(LIGHT_ARGUMENTS) {
    return AllLights<703u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_spot_some_spot(LIGHT_ARGUMENTS) {
    return AllLights<1026u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_some_spot(LIGHT_ARGUMENTS) {
    return AllLights<1027u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_spot_fresnel_some_spot(LIGHT_ARGUMENTS) {
    return AllLights<1030u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_fresnel_some_spot(LIGHT_ARGUMENTS) {
    return AllLights<1031u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_spot_specular_some_spot(LIGHT_ARGUMENTS) {
    return AllLights<1034u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_specular_some_spot(LIGHT_ARGUMENTS) {
    return AllLights<1035u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_spot_fresnel_specular_some_spot(LIGHT_ARGUMENTS) {
    return AllLights<1038u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_fresnel_specular_some_spot(LIGHT_ARGUMENTS) {
    return AllLights<1039u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_spot_specular_d0_some_spot(LIGHT_ARGUMENTS) {
    return AllLights<1050u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_specular_d0_some_spot(LIGHT_ARGUMENTS) {
    return AllLights<1051u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_spot_fresnel_specular_d0_some_spot(LIGHT_ARGUMENTS) {
    return AllLights<1054u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_fresnel_specular_d0_some_spot(LIGHT_ARGUMENTS) {
    return AllLights<1055u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_spot_specular_d1_some_spot(LIGHT_ARGUMENTS) {
    return AllLights<1066u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_specular_d1_some_spot(LIGHT_ARGUMENTS) {
    return AllLights<1067u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_spot_fresnel_specular_d1_some_spot(LIGHT_ARGUMENTS) {
    return AllLights<1070u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_fresnel_specular_d1_some_spot(LIGHT_ARGUMENTS) {
    return AllLights<1071u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_spot_specular_d0_d1_some_spot(LIGHT_ARGUMENTS) {
    return AllLights<1082u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_specular_d0_d1_some_spot(LIGHT_ARGUMENTS) {
    return AllLights<1083u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_spot_fresnel_specular_d0_d1_some_spot(LIGHT_ARGUMENTS) {
    return AllLights<1086u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_fresnel_specular_d0_d1_some_spot(LIGHT_ARGUMENTS) {
    return AllLights<1087u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_spot_specular_red_some_spot(LIGHT_ARGUMENTS) {
    return AllLights<1098u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_specular_red_some_spot(LIGHT_ARGUMENTS) {
    return AllLights<1099u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_spot_fresnel_specular_red_some_spot(LIGHT_ARGUMENTS) {
    return AllLights<1102u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_fresnel_specular_red_some_spot(LIGHT_ARGUMENTS) {
    return AllLights<1103u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_spot_specular_d0_red_some_spot(LIGHT_ARGUMENTS) {
    return AllLights<1114u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_specular_d0_red_some_spot(LIGHT_ARGUMENTS) {
    return AllLights<1115u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_spot_fresnel_specular_d0_red_some_spot(LIGHT_ARGUMENTS) {
    return AllLights<1118u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_fresnel_specular_d0_red_some_spot(LIGHT_ARGUMENTS) {
    return AllLights<1119u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_spot_specular_d1_red_some_spot(LIGHT_ARGUMENTS) {
    return AllLights<1130u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_specular_d1_red_some_spot(LIGHT_ARGUMENTS) {
    return AllLights<1131u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_spot_fresnel_specular_d1_red_some_spot(LIGHT_ARGUMENTS) {
    return AllLights<1134u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_fresnel_specular_d1_red_some_spot(LIGHT_ARGUMENTS) {
    return AllLights<1135u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_spot_specular_d0_d1_red_some_spot(LIGHT_ARGUMENTS) {
    return AllLights<1146u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_specular_d0_d1_red_some_spot(LIGHT_ARGUMENTS) {
    return AllLights<1147u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_spot_fresnel_specular_d0_d1_red_some_spot(LIGHT_ARGUMENTS) {
    return AllLights<1150u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_fresnel_specular_d0_d1_red_some_spot(LIGHT_ARGUMENTS) {
    return AllLights<1151u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_spot_specular_colors_some_spot(LIGHT_ARGUMENTS) {
    return AllLights<1162u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_specular_colors_some_spot(LIGHT_ARGUMENTS) {
    return AllLights<1163u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_spot_fresnel_specular_colors_some_spot(LIGHT_ARGUMENTS) {
    return AllLights<1166u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_fresnel_specular_colors_some_spot(LIGHT_ARGUMENTS) {
    return AllLights<1167u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_spot_specular_d0_colors_some_spot(LIGHT_ARGUMENTS) {
    return AllLights<1178u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_specular_d0_colors_some_spot(LIGHT_ARGUMENTS) {
    return AllLights<1179u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_spot_fresnel_specular_d0_colors_some_spot(LIGHT_ARGUMENTS) {
    return AllLights<1182u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_fresnel_specular_d0_colors_some_spot(LIGHT_ARGUMENTS) {
    return AllLights<1183u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_spot_specular_d1_colors_some_spot(LIGHT_ARGUMENTS) {
    return AllLights<1194u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_specular_d1_colors_some_spot(LIGHT_ARGUMENTS) {
    return AllLights<1195u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_spot_fresnel_specular_d1_colors_some_spot(LIGHT_ARGUMENTS) {
    return AllLights<1198u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_fresnel_specular_d1_colors_some_spot(LIGHT_ARGUMENTS) {
    return AllLights<1199u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_spot_specular_d0_d1_colors_some_spot(LIGHT_ARGUMENTS) {
    return AllLights<1210u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_specular_d0_d1_colors_some_spot(LIGHT_ARGUMENTS) {
    return AllLights<1211u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_spot_fresnel_specular_d0_d1_colors_some_spot(LIGHT_ARGUMENTS) {
    return AllLights<1214u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_fresnel_specular_d0_d1_colors_some_spot(LIGHT_ARGUMENTS) {
    return AllLights<1215u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_some_distance_some_spot(LIGHT_ARGUMENTS) {
    return AllLights<1539u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_fresnel_some_distance_some_spot(LIGHT_ARGUMENTS) {
    return AllLights<1543u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_specular_some_distance_some_spot(LIGHT_ARGUMENTS) {
    return AllLights<1547u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_fresnel_specular_some_distance_some_spot(LIGHT_ARGUMENTS) {
    return AllLights<1551u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_specular_d0_some_distance_some_spot(LIGHT_ARGUMENTS) {
    return AllLights<1563u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_fresnel_specular_d0_some_distance_some_spot(LIGHT_ARGUMENTS) {
    return AllLights<1567u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_specular_d1_some_distance_some_spot(LIGHT_ARGUMENTS) {
    return AllLights<1579u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_fresnel_specular_d1_some_distance_some_spot(LIGHT_ARGUMENTS) {
    return AllLights<1583u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_specular_d0_d1_some_distance_some_spot(LIGHT_ARGUMENTS) {
    return AllLights<1595u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_fresnel_specular_d0_d1_some_distance_some_spot(LIGHT_ARGUMENTS) {
    return AllLights<1599u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_specular_red_some_distance_some_spot(LIGHT_ARGUMENTS) {
    return AllLights<1611u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_fresnel_specular_red_some_distance_some_spot(LIGHT_ARGUMENTS) {
    return AllLights<1615u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_specular_d0_red_some_distance_some_spot(LIGHT_ARGUMENTS) {
    return AllLights<1627u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_fresnel_specular_d0_red_some_distance_some_spot(LIGHT_ARGUMENTS) {
    return AllLights<1631u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_specular_d1_red_some_distance_some_spot(LIGHT_ARGUMENTS) {
    return AllLights<1643u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_fresnel_specular_d1_red_some_distance_some_spot(LIGHT_ARGUMENTS) {
    return AllLights<1647u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_specular_d0_d1_red_some_distance_some_spot(LIGHT_ARGUMENTS) {
    return AllLights<1659u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_fresnel_specular_d0_d1_red_some_distance_some_spot(LIGHT_ARGUMENTS) {
    return AllLights<1663u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_specular_colors_some_distance_some_spot(LIGHT_ARGUMENTS) {
    return AllLights<1675u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_fresnel_specular_colors_some_distance_some_spot(LIGHT_ARGUMENTS) {
    return AllLights<1679u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_specular_d0_colors_some_distance_some_spot(LIGHT_ARGUMENTS) {
    return AllLights<1691u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_fresnel_specular_d0_colors_some_distance_some_spot(LIGHT_ARGUMENTS) {
    return AllLights<1695u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_specular_d1_colors_some_distance_some_spot(LIGHT_ARGUMENTS) {
    return AllLights<1707u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_fresnel_specular_d1_colors_some_distance_some_spot(LIGHT_ARGUMENTS) {
    return AllLights<1711u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_specular_d0_d1_colors_some_distance_some_spot(LIGHT_ARGUMENTS) {
    return AllLights<1723u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_fresnel_specular_d0_d1_colors_some_distance_some_spot(LIGHT_ARGUMENTS) {
    return AllLights<1727u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_specular_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2056u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_specular_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2057u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_spot_specular_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2058u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_specular_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2059u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_fresnel_specular_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2060u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_fresnel_specular_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2061u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_spot_fresnel_specular_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2062u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_fresnel_specular_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2063u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_specular_d0_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2072u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_specular_d0_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2073u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_spot_specular_d0_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2074u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_specular_d0_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2075u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_fresnel_specular_d0_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2076u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_fresnel_specular_d0_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2077u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_spot_fresnel_specular_d0_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2078u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_fresnel_specular_d0_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2079u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_specular_d1_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2088u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_specular_d1_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2089u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_spot_specular_d1_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2090u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_specular_d1_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2091u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_fresnel_specular_d1_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2092u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_fresnel_specular_d1_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2093u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_spot_fresnel_specular_d1_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2094u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_fresnel_specular_d1_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2095u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_specular_d0_d1_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2104u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_specular_d0_d1_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2105u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_spot_specular_d0_d1_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2106u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_specular_d0_d1_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2107u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_fresnel_specular_d0_d1_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2108u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_fresnel_specular_d0_d1_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2109u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_spot_fresnel_specular_d0_d1_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2110u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_fresnel_specular_d0_d1_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2111u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_specular_red_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2120u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_specular_red_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2121u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_spot_specular_red_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2122u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_specular_red_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2123u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_fresnel_specular_red_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2124u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_fresnel_specular_red_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2125u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_spot_fresnel_specular_red_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2126u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_fresnel_specular_red_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2127u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_specular_d0_red_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2136u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_specular_d0_red_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2137u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_spot_specular_d0_red_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2138u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_specular_d0_red_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2139u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_fresnel_specular_d0_red_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2140u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_fresnel_specular_d0_red_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2141u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_spot_fresnel_specular_d0_red_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2142u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_fresnel_specular_d0_red_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2143u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_specular_d1_red_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2152u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_specular_d1_red_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2153u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_spot_specular_d1_red_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2154u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_specular_d1_red_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2155u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_fresnel_specular_d1_red_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2156u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_fresnel_specular_d1_red_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2157u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_spot_fresnel_specular_d1_red_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2158u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_fresnel_specular_d1_red_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2159u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_specular_d0_d1_red_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2168u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_specular_d0_d1_red_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2169u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_spot_specular_d0_d1_red_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2170u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_specular_d0_d1_red_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2171u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_fresnel_specular_d0_d1_red_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2172u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_fresnel_specular_d0_d1_red_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2173u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_spot_fresnel_specular_d0_d1_red_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2174u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_fresnel_specular_d0_d1_red_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2175u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_specular_colors_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2184u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_specular_colors_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2185u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_spot_specular_colors_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2186u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_specular_colors_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2187u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_fresnel_specular_colors_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2188u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_fresnel_specular_colors_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2189u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_spot_fresnel_specular_colors_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2190u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_fresnel_specular_colors_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2191u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_specular_d0_colors_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2200u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_specular_d0_colors_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2201u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_spot_specular_d0_colors_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2202u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_specular_d0_colors_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2203u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_fresnel_specular_d0_colors_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2204u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_fresnel_specular_d0_colors_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2205u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_spot_fresnel_specular_d0_colors_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2206u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_fresnel_specular_d0_colors_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2207u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_specular_d1_colors_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2216u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_specular_d1_colors_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2217u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_spot_specular_d1_colors_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2218u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_specular_d1_colors_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2219u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_fresnel_specular_d1_colors_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2220u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_fresnel_specular_d1_colors_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2221u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_spot_fresnel_specular_d1_colors_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2222u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_fresnel_specular_d1_colors_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2223u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_specular_d0_d1_colors_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2232u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_specular_d0_d1_colors_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2233u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_spot_specular_d0_d1_colors_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2234u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_specular_d0_d1_colors_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2235u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_fresnel_specular_d0_d1_colors_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2236u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_fresnel_specular_d0_d1_colors_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2237u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_spot_fresnel_specular_d0_d1_colors_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2238u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_fresnel_specular_d0_d1_colors_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2239u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_specular_some_distance_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2569u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_specular_some_distance_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2571u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_fresnel_specular_some_distance_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2573u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_fresnel_specular_some_distance_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2575u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_specular_d0_some_distance_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2585u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_specular_d0_some_distance_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2587u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_fresnel_specular_d0_some_distance_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2589u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_fresnel_specular_d0_some_distance_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2591u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_specular_d1_some_distance_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2601u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_specular_d1_some_distance_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2603u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_fresnel_specular_d1_some_distance_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2605u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_fresnel_specular_d1_some_distance_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2607u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_specular_d0_d1_some_distance_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2617u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_specular_d0_d1_some_distance_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2619u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_fresnel_specular_d0_d1_some_distance_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2621u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_fresnel_specular_d0_d1_some_distance_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2623u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_specular_red_some_distance_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2633u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_specular_red_some_distance_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2635u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_fresnel_specular_red_some_distance_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2637u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_fresnel_specular_red_some_distance_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2639u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_specular_d0_red_some_distance_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2649u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_specular_d0_red_some_distance_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2651u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_fresnel_specular_d0_red_some_distance_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2653u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_fresnel_specular_d0_red_some_distance_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2655u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_specular_d1_red_some_distance_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2665u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_specular_d1_red_some_distance_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2667u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_fresnel_specular_d1_red_some_distance_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2669u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_fresnel_specular_d1_red_some_distance_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2671u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_specular_d0_d1_red_some_distance_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2681u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_specular_d0_d1_red_some_distance_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2683u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_fresnel_specular_d0_d1_red_some_distance_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2685u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_fresnel_specular_d0_d1_red_some_distance_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2687u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_specular_colors_some_distance_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2697u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_specular_colors_some_distance_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2699u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_fresnel_specular_colors_some_distance_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2701u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_fresnel_specular_colors_some_distance_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2703u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_specular_d0_colors_some_distance_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2713u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_specular_d0_colors_some_distance_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2715u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_fresnel_specular_d0_colors_some_distance_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2717u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_fresnel_specular_d0_colors_some_distance_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2719u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_specular_d1_colors_some_distance_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2729u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_specular_d1_colors_some_distance_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2731u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_fresnel_specular_d1_colors_some_distance_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2733u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_fresnel_specular_d1_colors_some_distance_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2735u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_specular_d0_d1_colors_some_distance_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2745u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_specular_d0_d1_colors_some_distance_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2747u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_fresnel_specular_d0_d1_colors_some_distance_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2749u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_fresnel_specular_d0_d1_colors_some_distance_geometry(LIGHT_ARGUMENTS) {
    return AllLights<2751u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_spot_specular_some_spot_geometry(LIGHT_ARGUMENTS) {
    return AllLights<3082u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_specular_some_spot_geometry(LIGHT_ARGUMENTS) {
    return AllLights<3083u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_spot_fresnel_specular_some_spot_geometry(LIGHT_ARGUMENTS) {
    return AllLights<3086u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_fresnel_specular_some_spot_geometry(LIGHT_ARGUMENTS) {
    return AllLights<3087u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_spot_specular_d0_some_spot_geometry(LIGHT_ARGUMENTS) {
    return AllLights<3098u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_specular_d0_some_spot_geometry(LIGHT_ARGUMENTS) {
    return AllLights<3099u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_spot_fresnel_specular_d0_some_spot_geometry(LIGHT_ARGUMENTS) {
    return AllLights<3102u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_fresnel_specular_d0_some_spot_geometry(LIGHT_ARGUMENTS) {
    return AllLights<3103u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_spot_specular_d1_some_spot_geometry(LIGHT_ARGUMENTS) {
    return AllLights<3114u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_specular_d1_some_spot_geometry(LIGHT_ARGUMENTS) {
    return AllLights<3115u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_spot_fresnel_specular_d1_some_spot_geometry(LIGHT_ARGUMENTS) {
    return AllLights<3118u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_fresnel_specular_d1_some_spot_geometry(LIGHT_ARGUMENTS) {
    return AllLights<3119u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_spot_specular_d0_d1_some_spot_geometry(LIGHT_ARGUMENTS) {
    return AllLights<3130u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_specular_d0_d1_some_spot_geometry(LIGHT_ARGUMENTS) {
    return AllLights<3131u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_spot_fresnel_specular_d0_d1_some_spot_geometry(LIGHT_ARGUMENTS) {
    return AllLights<3134u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_fresnel_specular_d0_d1_some_spot_geometry(LIGHT_ARGUMENTS) {
    return AllLights<3135u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_spot_specular_red_some_spot_geometry(LIGHT_ARGUMENTS) {
    return AllLights<3146u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_specular_red_some_spot_geometry(LIGHT_ARGUMENTS) {
    return AllLights<3147u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_spot_fresnel_specular_red_some_spot_geometry(LIGHT_ARGUMENTS) {
    return AllLights<3150u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_fresnel_specular_red_some_spot_geometry(LIGHT_ARGUMENTS) {
    return AllLights<3151u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_spot_specular_d0_red_some_spot_geometry(LIGHT_ARGUMENTS) {
    return AllLights<3162u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_specular_d0_red_some_spot_geometry(LIGHT_ARGUMENTS) {
    return AllLights<3163u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_spot_fresnel_specular_d0_red_some_spot_geometry(LIGHT_ARGUMENTS) {
    return AllLights<3166u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_fresnel_specular_d0_red_some_spot_geometry(LIGHT_ARGUMENTS) {
    return AllLights<3167u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_spot_specular_d1_red_some_spot_geometry(LIGHT_ARGUMENTS) {
    return AllLights<3178u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_specular_d1_red_some_spot_geometry(LIGHT_ARGUMENTS) {
    return AllLights<3179u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_spot_fresnel_specular_d1_red_some_spot_geometry(LIGHT_ARGUMENTS) {
    return AllLights<3182u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_fresnel_specular_d1_red_some_spot_geometry(LIGHT_ARGUMENTS) {
    return AllLights<3183u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_spot_specular_d0_d1_red_some_spot_geometry(LIGHT_ARGUMENTS) {
    return AllLights<3194u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_specular_d0_d1_red_some_spot_geometry(LIGHT_ARGUMENTS) {
    return AllLights<3195u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_spot_fresnel_specular_d0_d1_red_some_spot_geometry(LIGHT_ARGUMENTS) {
    return AllLights<3198u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_fresnel_specular_d0_d1_red_some_spot_geometry(LIGHT_ARGUMENTS) {
    return AllLights<3199u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_spot_specular_colors_some_spot_geometry(LIGHT_ARGUMENTS) {
    return AllLights<3210u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_specular_colors_some_spot_geometry(LIGHT_ARGUMENTS) {
    return AllLights<3211u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_spot_fresnel_specular_colors_some_spot_geometry(LIGHT_ARGUMENTS) {
    return AllLights<3214u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_fresnel_specular_colors_some_spot_geometry(LIGHT_ARGUMENTS) {
    return AllLights<3215u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_spot_specular_d0_colors_some_spot_geometry(LIGHT_ARGUMENTS) {
    return AllLights<3226u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_specular_d0_colors_some_spot_geometry(LIGHT_ARGUMENTS) {
    return AllLights<3227u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_spot_fresnel_specular_d0_colors_some_spot_geometry(LIGHT_ARGUMENTS) {
    return AllLights<3230u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_fresnel_specular_d0_colors_some_spot_geometry(LIGHT_ARGUMENTS) {
    return AllLights<3231u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_spot_specular_d1_colors_some_spot_geometry(LIGHT_ARGUMENTS) {
    return AllLights<3242u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_specular_d1_colors_some_spot_geometry(LIGHT_ARGUMENTS) {
    return AllLights<3243u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_spot_fresnel_specular_d1_colors_some_spot_geometry(LIGHT_ARGUMENTS) {
    return AllLights<3246u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_fresnel_specular_d1_colors_some_spot_geometry(LIGHT_ARGUMENTS) {
    return AllLights<3247u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_spot_specular_d0_d1_colors_some_spot_geometry(LIGHT_ARGUMENTS) {
    return AllLights<3258u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_specular_d0_d1_colors_some_spot_geometry(LIGHT_ARGUMENTS) {
    return AllLights<3259u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_spot_fresnel_specular_d0_d1_colors_some_spot_geometry(LIGHT_ARGUMENTS) {
    return AllLights<3262u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_fresnel_specular_d0_d1_colors_some_spot_geometry(LIGHT_ARGUMENTS) {
    return AllLights<3263u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_specular_some_distance_some_spot_geometry(LIGHT_ARGUMENTS) {
    return AllLights<3595u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_fresnel_specular_some_distance_some_spot_geometry(LIGHT_ARGUMENTS) {
    return AllLights<3599u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_specular_d0_some_distance_some_spot_geometry(LIGHT_ARGUMENTS) {
    return AllLights<3611u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_fresnel_specular_d0_some_distance_some_spot_geometry(LIGHT_ARGUMENTS) {
    return AllLights<3615u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_specular_d1_some_distance_some_spot_geometry(LIGHT_ARGUMENTS) {
    return AllLights<3627u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_fresnel_specular_d1_some_distance_some_spot_geometry(LIGHT_ARGUMENTS) {
    return AllLights<3631u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_specular_d0_d1_some_distance_some_spot_geometry(LIGHT_ARGUMENTS) {
    return AllLights<3643u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_fresnel_specular_d0_d1_some_distance_some_spot_geometry(LIGHT_ARGUMENTS) {
    return AllLights<3647u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_specular_red_some_distance_some_spot_geometry(LIGHT_ARGUMENTS) {
    return AllLights<3659u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_fresnel_specular_red_some_distance_some_spot_geometry(LIGHT_ARGUMENTS) {
    return AllLights<3663u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_specular_d0_red_some_distance_some_spot_geometry(LIGHT_ARGUMENTS) {
    return AllLights<3675u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_fresnel_specular_d0_red_some_distance_some_spot_geometry(LIGHT_ARGUMENTS) {
    return AllLights<3679u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_specular_d1_red_some_distance_some_spot_geometry(LIGHT_ARGUMENTS) {
    return AllLights<3691u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_fresnel_specular_d1_red_some_distance_some_spot_geometry(LIGHT_ARGUMENTS) {
    return AllLights<3695u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_specular_d0_d1_red_some_distance_some_spot_geometry(LIGHT_ARGUMENTS) {
    return AllLights<3707u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_fresnel_specular_d0_d1_red_some_distance_some_spot_geometry(LIGHT_ARGUMENTS) {
    return AllLights<3711u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_specular_colors_some_distance_some_spot_geometry(LIGHT_ARGUMENTS) {
    return AllLights<3723u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_fresnel_specular_colors_some_distance_some_spot_geometry(LIGHT_ARGUMENTS) {
    return AllLights<3727u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_specular_d0_colors_some_distance_some_spot_geometry(LIGHT_ARGUMENTS) {
    return AllLights<3739u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_fresnel_specular_d0_colors_some_distance_some_spot_geometry(LIGHT_ARGUMENTS) {
    return AllLights<3743u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_specular_d1_colors_some_distance_some_spot_geometry(LIGHT_ARGUMENTS) {
    return AllLights<3755u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_fresnel_specular_d1_colors_some_distance_some_spot_geometry(LIGHT_ARGUMENTS) {
    return AllLights<3759u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_specular_d0_d1_colors_some_distance_some_spot_geometry(LIGHT_ARGUMENTS) {
    return AllLights<3771u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
[[visible]] LightSums light_distance_spot_fresnel_specular_d0_d1_colors_some_distance_some_spot_geometry(LIGHT_ARGUMENTS) {
    return AllLights<3775u>(normal, tangent, to_view, shadow, draw, settings, uniforms,
                          table_entries);
}
