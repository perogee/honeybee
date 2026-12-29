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
    float4 position;
    float4 spot_direction;
    float4 specular_0;
    float4 specular_1;
    float4 diffuse;
    float4 ambient;
    float4 atten; // x: distance attenuation bias, y: scale
    int4 info;    // x: spot table place, y: distance table place, z: the tables' two-sided flag,
                  // w: flags (PrepareUberDraw)
};

/// What the GLSL shader has as globals: the uniforms, the tables and the inputs.
struct Ctx {
    constant FSData* fs;
    constant UberCfg* u;          // Ubershader only
    constant UberLight* lights;   // Ubershader only, without function constants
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

// floor(x + 0.5) is several times as fast as round(x) on Apple's GPUs, and the same for colors.
float byteround(float x) {
    return floor(x * 255.0 + 0.5) * (1.0 / 255.0);
}

vec2 byteround(vec2 x) {
    return floor(x * 255.0 + 0.5) * (1.0 / 255.0);
}

vec3 byteround(vec3 x) {
    return floor(x * 255.0 + 0.5) * (1.0 / 255.0);
}

vec4 byteround(vec4 x) {
    return floor(x * 255.0 + 0.5) * (1.0 / 255.0);
}

// Hive: the color stages count in whole steps from 0 to 255, as the PICA200 does.
float whole_step(float x) {
    return floor(x + 0.5);
}

vec3 whole_step(vec3 x) {
    return floor(x + 0.5);
}

vec4 whole_steps(vec4 x) {
    return floor(x * 255.0 + 0.5);
}

float getLod(vec2 coord) {
    vec2 d = max(abs(dfdx(coord)), abs(dfdy(coord)));
    return log2(max(d.x, d.y));
}

uvec2 DecodeShadow(uint pixel) {
    return uvec2(pixel >> 8, pixel & 0xFFu);
}

float LookupLightingLUT(thread const Ctx& c, int lut_index, int index, float delta) {
    vec2 entry = texelFetch(texture_buffer_lut_lf, lighting_lut_offset[lut_index >> 2][lut_index & 3] + index).rg;
    return entry.r + entry.g * delta;
}

float LookupLightingLUTUnsigned(thread const Ctx& c, int lut_index, float pos) {
    int index = int(clamp(floor(pos * 256.0), 0.f, 255.f));
    float delta = pos * 256.0 - float(index);
    return LookupLightingLUT(c, lut_index, index, delta);
}

float LookupLightingLUTSigned(thread const Ctx& c, int lut_index, float pos) {
    int index = int(clamp(floor(pos * 128.0), -128.f, 127.f));
    float delta = pos * 128.0 - float(index);
    if (index < 0) index += 256;
    return LookupLightingLUT(c, lut_index, index, delta);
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

// Whether a corner's quaternion points away from the first one's: only its sign matters, so one
// number per corner does, without dividing.
bool TurnsAway(vec4 quat, vec4 first, vec3 bary) {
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
vec4 sampleTexUnit0(thread const Ctx& c, texture2d<float> tex0, sampler tex0_s) {
return tex0.sample(tex0_s, texcoord0, level(getLod(texcoord0 * vec2(tex0.get_width(), tex0.get_height())) + tex_lod_bias[0]));
}
vec4 sampleTexUnit1(thread const Ctx& c, texture2d<float> tex1, sampler tex1_s) {
return tex1.sample(tex1_s, texcoord1, level(getLod(texcoord1 * vec2(tex1.get_width(), tex1.get_height())) + tex_lod_bias[1]));
}
vec4 sampleTexUnit2(thread const Ctx& c, texture2d<float> tex2, sampler tex2_s) {
return tex2.sample(tex2_s, texcoord2, level(getLod(texcoord2 * vec2(tex2.get_width(), tex2.get_height())) + tex_lod_bias[2]));
}
vec4 sampleTexUnit3(thread const Ctx& c) {
return vec4(0.0);
}

struct FragIn {
    float4 i_position [[position]];
    float4 i_primary_color [[user(color)]];
    float2 i_texcoord0 [[user(tc0)]];
    float2 i_texcoord1 [[user(tc1)]];
    float2 i_texcoord2 [[user(tc2)]];
    float i_texcoord0_w [[user(tc0w)]];
    float4 i_normquat [[user(nq)]];
    float4 first_quat [[user(nqf), flat]];
    float3 i_view [[user(vw)]];
};
struct FragOut {
    float4 color [[color(0)]];
    float depth [[depth(any)]];
};
fragment FragOut fs_main(FragIn in [[stage_in]], float3 bary [[barycentric_coord]], constant FSData& fs_data [[buffer(0)]], const device float2* lut_lf [[buffer(1)]], const device float2* lut_rg [[buffer(2)]], const device float4* lut_rgba [[buffer(3)]], texture2d<float> tex0 [[texture(0)]], sampler tex0_s [[sampler(0)]], texture2d<float> tex1 [[texture(1)]], sampler tex1_s [[sampler(1)]], texture2d<float> tex2 [[texture(2)]], sampler tex2_s [[sampler(2)]]) {
Ctx c;
c.fs = &fs_data;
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
c.m_view = in.i_view;
c.m_bary = bary;
vec4 color = vec4(0.0);
float frag_depth = 0.0;

vec4 primary_steps = whole_steps(primary_color);
vec4 primary_fragment_color = vec4(0.0);
vec4 secondary_fragment_color = vec4(0.0);
float z_over_w = -gl_FragCoord.z;
float depth = z_over_w * depth_scale + depth_offset;
depth /= gl_FragCoord.w;
vec4 diffuse_sum = vec4(0.0, 0.0, 0.0, 1.0);
vec4 specular_sum = vec4(0.0, 0.0, 0.0, 1.0);
vec3 light_vector = vec3(0.0);
float light_distance = 0.0;
float dist_atten = 1.0;
float spot_atten = 1.0;
vec3 refl_value = vec3(0.0);
vec3 spot_dir = vec3(0.0);
vec3 half_vector = vec3(0.0);
float dot_product = 0.0;
float clamp_highlights = 1.0;
float geo_factor = 1.0;
vec3 surface_normal = vec3(0.0, 0.0, 1.0);
vec3 surface_tangent = vec3(1.0, 0.0, 0.0);
vec4 normalized_normquat = normalize((TurnsAway(normquat, in.first_quat, c.m_bary) ? CorrectQuaternion(normquat, c.m_bary) : normquat));
vec3 normal = quaternion_rotate(normalized_normquat, surface_normal);
vec3 tangent = quaternion_rotate(normalized_normquat, surface_tangent);
vec4 shadow = vec4(1.0);
light_vector = vec3(light_src[0].position) + view;
light_distance = length(light_vector);
light_vector = normalize(light_vector);
spot_dir = vec3(light_src[0].spot_direction);
half_vector = normalize(view) + light_vector;
dot_product = max(dot(light_vector, normal), 0.0);
dist_atten = LookupLightingLUTUnsigned(c, 16, clamp(light_src[0].dist_atten_scale * light_distance + light_src[0].dist_atten_bias, 0.0, 1.0));
spot_atten = dist_atten == 0.0 ? 0.0 : (1. * LookupLightingLUTUnsigned(c, 8, max(dot(normal, normalize(half_vector)), 0.0)));
if (spot_atten != 0.0) {
refl_value.r = (1. * LookupLightingLUTUnsigned(c, 6, max(dot(normal, normalize(view)), 0.0)));
refl_value.g = refl_value.r;
refl_value.b = refl_value.r;
diffuse_sum.rgb += ((vec3(light_src[0].diffuse) * dot_product) + vec3(light_src[0].ambient)) * dist_atten * spot_atten;
specular_sum.rgb += (((1. * LookupLightingLUTUnsigned(c, 0, max(dot(normal, normalize(half_vector)), 0.0))) * vec3(light_src[0].specular_0)) + (1.0 * refl_value * vec3(light_src[0].specular_1))) * clamp_highlights * dist_atten * spot_atten;
}
light_vector = vec3(light_src[1].position) + view;
light_distance = length(light_vector);
light_vector = normalize(light_vector);
spot_dir = vec3(light_src[1].spot_direction);
half_vector = normalize(view) + light_vector;
dot_product = max(dot(light_vector, normal), 0.0);
dist_atten = 1.0;
spot_atten = dist_atten == 0.0 ? 0.0 : 1.0;
if (spot_atten != 0.0) {
refl_value.r = (1. * LookupLightingLUTUnsigned(c, 6, max(dot(normal, normalize(view)), 0.0)));
refl_value.g = refl_value.r;
refl_value.b = refl_value.r;
diffuse_sum.rgb += ((vec3(light_src[1].diffuse) * dot_product) + vec3(light_src[1].ambient)) * dist_atten * spot_atten;
specular_sum.rgb += (((1. * LookupLightingLUTUnsigned(c, 0, max(dot(normal, normalize(half_vector)), 0.0))) * vec3(light_src[1].specular_0)) + (1.0 * refl_value * vec3(light_src[1].specular_1))) * clamp_highlights * dist_atten * spot_atten;
}
light_vector = vec3(light_src[2].position) + view;
light_distance = length(light_vector);
light_vector = normalize(light_vector);
spot_dir = vec3(light_src[2].spot_direction);
half_vector = normalize(view) + light_vector;
dot_product = max(dot(light_vector, normal), 0.0);
dist_atten = 1.0;
spot_atten = dist_atten == 0.0 ? 0.0 : 1.0;
if (spot_atten != 0.0) {
refl_value.r = (1. * LookupLightingLUTUnsigned(c, 6, max(dot(normal, normalize(view)), 0.0)));
refl_value.g = refl_value.r;
refl_value.b = refl_value.r;
diffuse_sum.rgb += ((vec3(light_src[2].diffuse) * dot_product) + vec3(light_src[2].ambient)) * dist_atten * spot_atten;
specular_sum.rgb += (((1. * LookupLightingLUTUnsigned(c, 0, max(dot(normal, normalize(half_vector)), 0.0))) * vec3(light_src[2].specular_0)) + (1.0 * refl_value * vec3(light_src[2].specular_1))) * clamp_highlights * dist_atten * spot_atten;
}
light_vector = vec3(light_src[3].position) + view;
light_distance = length(light_vector);
light_vector = normalize(light_vector);
spot_dir = vec3(light_src[3].spot_direction);
half_vector = normalize(view) + light_vector;
dot_product = max(dot(light_vector, normal), 0.0);
dist_atten = 1.0;
spot_atten = dist_atten == 0.0 ? 0.0 : 1.0;
if (spot_atten != 0.0) {
refl_value.r = (1. * LookupLightingLUTUnsigned(c, 6, max(dot(normal, normalize(view)), 0.0)));
refl_value.g = refl_value.r;
refl_value.b = refl_value.r;
diffuse_sum.rgb += ((vec3(light_src[3].diffuse) * dot_product) + vec3(light_src[3].ambient)) * dist_atten * spot_atten;
specular_sum.rgb += (((1. * LookupLightingLUTUnsigned(c, 0, max(dot(normal, normalize(half_vector)), 0.0))) * vec3(light_src[3].specular_0)) + (1.0 * refl_value * vec3(light_src[3].specular_1))) * clamp_highlights * dist_atten * spot_atten;
}
light_vector = vec3(light_src[4].position) + view;
light_distance = length(light_vector);
light_vector = normalize(light_vector);
spot_dir = vec3(light_src[4].spot_direction);
half_vector = normalize(view) + light_vector;
dot_product = max(dot(light_vector, normal), 0.0);
dist_atten = 1.0;
spot_atten = dist_atten == 0.0 ? 0.0 : 1.0;
if (spot_atten != 0.0) {
refl_value.r = (1. * LookupLightingLUTUnsigned(c, 6, max(dot(normal, normalize(view)), 0.0)));
refl_value.g = refl_value.r;
refl_value.b = refl_value.r;
diffuse_sum.rgb += ((vec3(light_src[4].diffuse) * dot_product) + vec3(light_src[4].ambient)) * dist_atten * spot_atten;
specular_sum.rgb += (((1. * LookupLightingLUTUnsigned(c, 0, max(dot(normal, normalize(half_vector)), 0.0))) * vec3(light_src[4].specular_0)) + (1.0 * refl_value * vec3(light_src[4].specular_1))) * clamp_highlights * dist_atten * spot_atten;
}
light_vector = vec3(light_src[5].position) + view;
light_distance = length(light_vector);
light_vector = normalize(light_vector);
spot_dir = vec3(light_src[5].spot_direction);
half_vector = normalize(view) + light_vector;
dot_product = max(dot(light_vector, normal), 0.0);
dist_atten = 1.0;
spot_atten = dist_atten == 0.0 ? 0.0 : 1.0;
if (spot_atten != 0.0) {
refl_value.r = (1. * LookupLightingLUTUnsigned(c, 6, max(dot(normal, normalize(view)), 0.0)));
refl_value.g = refl_value.r;
refl_value.b = refl_value.r;
diffuse_sum.rgb += ((vec3(light_src[5].diffuse) * dot_product) + vec3(light_src[5].ambient)) * dist_atten * spot_atten;
specular_sum.rgb += (((1. * LookupLightingLUTUnsigned(c, 0, max(dot(normal, normalize(half_vector)), 0.0))) * vec3(light_src[5].specular_0)) + (1.0 * refl_value * vec3(light_src[5].specular_1))) * clamp_highlights * dist_atten * spot_atten;
}
light_vector = vec3(light_src[6].position) + view;
light_distance = length(light_vector);
light_vector = normalize(light_vector);
spot_dir = vec3(light_src[6].spot_direction);
half_vector = normalize(view) + light_vector;
dot_product = max(dot(light_vector, normal), 0.0);
dist_atten = 1.0;
spot_atten = dist_atten == 0.0 ? 0.0 : 1.0;
if (spot_atten != 0.0) {
refl_value.r = (1. * LookupLightingLUTUnsigned(c, 6, max(dot(normal, normalize(view)), 0.0)));
refl_value.g = refl_value.r;
refl_value.b = refl_value.r;
diffuse_sum.rgb += ((vec3(light_src[6].diffuse) * dot_product) + vec3(light_src[6].ambient)) * dist_atten * spot_atten;
specular_sum.rgb += (((1. * LookupLightingLUTUnsigned(c, 0, max(dot(normal, normalize(half_vector)), 0.0))) * vec3(light_src[6].specular_0)) + (1.0 * refl_value * vec3(light_src[6].specular_1))) * clamp_highlights * dist_atten * spot_atten;
}
light_vector = vec3(light_src[7].position) + view;
light_distance = length(light_vector);
light_vector = normalize(light_vector);
spot_dir = vec3(light_src[7].spot_direction);
half_vector = normalize(view) + light_vector;
dot_product = max(dot(light_vector, normal), 0.0);
dist_atten = 1.0;
spot_atten = dist_atten == 0.0 ? 0.0 : 1.0;
if (spot_atten != 0.0) {
refl_value.r = (1. * LookupLightingLUTUnsigned(c, 6, max(dot(normal, normalize(view)), 0.0)));
refl_value.g = refl_value.r;
refl_value.b = refl_value.r;
diffuse_sum.rgb += ((vec3(light_src[7].diffuse) * dot_product) + vec3(light_src[7].ambient)) * dist_atten * spot_atten;
specular_sum.rgb += (((1. * LookupLightingLUTUnsigned(c, 0, max(dot(normal, normalize(half_vector)), 0.0))) * vec3(light_src[7].specular_0)) + (1.0 * refl_value * vec3(light_src[7].specular_1))) * clamp_highlights * dist_atten * spot_atten;
}
diffuse_sum.rgb += lighting_global_ambient;
primary_fragment_color = clamp(diffuse_sum, vec4(0.0), vec4(1.0));
secondary_fragment_color = clamp(specular_sum, vec4(0.0), vec4(1.0));
vec4 combiner_buffer = vec4(0.0);
vec4 next_combiner_buffer = whole_steps(tev_combiner_buffer_color);
vec4 combiner_output = vec4(0.0);
vec3 color_output_0 = whole_step(secondary_fragment_color.rgb * (sampleTexUnit0(c, tex0, tex0_s) * 255.0).rgb);
float alpha_output_0 = whole_step((primary_fragment_color * 255.0).a);
combiner_output = vec4(color_output_0, alpha_output_0);
combiner_buffer = next_combiner_buffer;
combiner_buffer = next_combiner_buffer;
combiner_buffer = next_combiner_buffer;
combiner_buffer = next_combiner_buffer;
combiner_buffer = next_combiner_buffer;
combiner_buffer = next_combiner_buffer;
combiner_output = combiner_output * (1.0 / 255.0);
frag_depth = depth;
color = combiner_output;
FragOut frag_out;
frag_out.color = color;
frag_out.depth = frag_depth;
return frag_out;
}

