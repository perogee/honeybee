#pragma clang diagnostic ignored "-Wmissing-prototypes"
#pragma clang diagnostic ignored "-Wmissing-braces"

#include <metal_stdlib>
#include <simd/simd.h>

using namespace metal;

template<typename T, size_t Num>
struct spvUnsafeArray
{
    T elements[Num ? Num : 1];
    
    thread T& operator [] (size_t pos) thread
    {
        return elements[pos];
    }
    constexpr const thread T& operator [] (size_t pos) const thread
    {
        return elements[pos];
    }
    
    device T& operator [] (size_t pos) device
    {
        return elements[pos];
    }
    constexpr const device T& operator [] (size_t pos) const device
    {
        return elements[pos];
    }
    
    constexpr const constant T& operator [] (size_t pos) const constant
    {
        return elements[pos];
    }
    
    threadgroup T& operator [] (size_t pos) threadgroup
    {
        return elements[pos];
    }
    constexpr const threadgroup T& operator [] (size_t pos) const threadgroup
    {
        return elements[pos];
    }
};

// Returns 2D texture coords corresponding to 1D texel buffer coords
static inline __attribute__((always_inline))
uint2 spvTexelBufferCoord(uint tc)
{
    return uint2(tc % 4096, tc / 4096);
}

struct fs_uber_config
{
    uint4 u_tev[6];
    int4 u_fb;
    int4 u_tex;
    int4 u_tex2;
    int4 u_light[4];
    int4 u_lut[7];
    float4 u_lut_scale[2];
    int4 u_lights[8];
    int4 u_proctex[4];
    float4 u_proctex_lod;
    int4 u_fb2;
};

struct LightSrc
{
    float3 specular_0;
    float3 specular_1;
    float3 diffuse;
    float3 ambient;
    float3 position;
    packed_float3 spot_direction;
    float dist_atten_bias;
    float dist_atten_scale;
    char _m0_final_padding[12];
};

struct fs_data
{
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
    int4 lighting_lut_offset[6];
    float3 fog_color;
    float2 proctex_noise_f;
    float2 proctex_noise_a;
    float2 proctex_noise_p;
    float3 lighting_global_ambient;
    LightSrc light_src[8];
    float4 const_color[6];
    float4 tev_combiner_buffer_color;
    float3 tex_lod_bias;
    float4 tex_border_color[3];
    float4 blend_color;
};

struct spvDescriptorSetBuffer0
{
    constant fs_uber_config* m_177 [[id(0)]];
    constant fs_data* m_354 [[id(1)]];
    texture2d<float> texture_buffer_lut_lf [[id(2)]];
};

struct spvDescriptorSetBuffer1
{
    texture2d<float> tex0 [[id(0)]];
    sampler tex0Smplr [[id(1)]];
    texturecube<float> tex0_cube [[id(2)]];
    sampler tex0_cubeSmplr [[id(3)]];
    texture2d<float> tex1 [[id(4)]];
    sampler tex1Smplr [[id(5)]];
    texture2d<float> tex2 [[id(6)]];
    sampler tex2Smplr [[id(7)]];
};

struct spvDescriptorSetBuffer2
{
    texture2d<uint> shadow_buffer [[id(0)]];
};

struct main0_out
{
    float4 color [[color(0)]];
};

struct main0_in
{
    float4 primary_color [[user(locn1)]];
    float2 texcoord0 [[user(locn2)]];
    float2 texcoord1 [[user(locn3)]];
    float2 texcoord2 [[user(locn4)]];
    float texcoord0_w [[user(locn5)]];
};

static inline __attribute__((always_inline))
float4 byteround(thread const float4& x)
{
    return round(x * 255.0) * 0.0039215688593685626983642578125;
}

static inline __attribute__((always_inline))
float LodFromDerivatives(thread const float2& duv, thread const int2& size)
{
    float2 d = duv * float2(size);
    return log2(fast::max(d.x, d.y));
}

static inline __attribute__((always_inline))
uint2 DecodeShadow(thread const uint& pixel)
{
    return uint2(pixel >> uint(8), pixel & 255u);
}

static inline __attribute__((always_inline))
float CompareShadow(thread const uint& pixel, thread const uint& z)
{
    uint param = pixel;
    uint2 p = DecodeShadow(param);
    return (p.x <= z) ? 0.0 : (float(p.y) * 0.0039215688593685626983642578125);
}

static inline __attribute__((always_inline))
float SampleShadow2D(thread const int2& uv, thread const uint& z, texture2d<uint> shadow_buffer)
{
    if (any(bool4(uv < int2(0), uv >= int2(shadow_buffer.get_width(), shadow_buffer.get_height()))))
    {
        return 1.0;
    }
    uint param = shadow_buffer.read(uint2(uv)).x;
    uint param_1 = z;
    return CompareShadow(param, param_1);
}

static inline __attribute__((always_inline))
float mix2(thread const float4& s, thread const float2& a)
{
    float2 t = mix(s.xy, s.zw, a.yy);
    return mix(t.x, t.y, a.x);
}

static inline __attribute__((always_inline))
float4 shadowTexture(thread float2& uv, thread const float& w, constant fs_uber_config& _177, texture2d<uint> shadow_buffer, constant fs_data& _354)
{
    if (_177.u_fb2.y == 0)
    {
        uv /= float2(w);
    }
    uint z = uint(max(0, (int(fast::min(abs(w), 1.0) * 16777215.0) - _354.shadow_texture_bias)));
    float2 coord = (float2(int2(shadow_buffer.get_width(), shadow_buffer.get_height())) * uv) - float2(0.5);
    float2 coord_floor = floor(coord);
    float2 f = coord - coord_floor;
    int2 i = int2(coord_floor);
    int2 param = i;
    uint param_1 = z;
    int2 param_2 = i + int2(1, 0);
    uint param_3 = z;
    int2 param_4 = i + int2(0, 1);
    uint param_5 = z;
    int2 param_6 = i + int2(1);
    uint param_7 = z;
    float4 s = float4(SampleShadow2D(param, param_1, shadow_buffer), SampleShadow2D(param_2, param_3, shadow_buffer), SampleShadow2D(param_4, param_5, shadow_buffer), SampleShadow2D(param_6, param_7, shadow_buffer));
    float4 param_8 = s;
    float2 param_9 = f;
    return float4(mix2(param_8, param_9));
}

static inline __attribute__((always_inline))
bool BorderS(thread const int& unit, constant fs_uber_config& _177)
{
    return (_177.u_tex2.y & (1 << (unit * 2))) != 0;
}

static inline __attribute__((always_inline))
bool BorderT(thread const int& unit, constant fs_uber_config& _177)
{
    return (_177.u_tex2.y & (1 << ((unit * 2) + 1))) != 0;
}

static inline __attribute__((always_inline))
bool OutsideBorder(thread const int& unit, thread const float2& uv, constant fs_uber_config& _177)
{
    int param = unit;
    bool _205 = BorderS(param, _177);
    bool _220;
    if (_205)
    {
        bool _211 = uv.x < 0.0;
        bool _219;
        if (!_211)
        {
            _219 = uv.x > 1.0;
        }
        else
        {
            _219 = _211;
        }
        _220 = _219;
    }
    else
    {
        _220 = _205;
    }
    bool _240;
    if (!_220)
    {
        int param_1 = unit;
        bool _226 = BorderT(param_1, _177);
        bool _239;
        if (_226)
        {
            bool _231 = uv.y < 0.0;
            bool _238;
            if (!_231)
            {
                _238 = uv.y > 1.0;
            }
            else
            {
                _238 = _231;
            }
            _239 = _238;
        }
        else
        {
            _239 = _226;
        }
        _240 = _239;
    }
    else
    {
        _240 = _220;
    }
    return _240;
}

static inline __attribute__((always_inline))
float4 SampleTexUnit0(thread const float2& duv, constant fs_uber_config& _177, texture2d<uint> shadow_buffer, constant fs_data& _354, texture2d<float> tex0, sampler tex0Smplr, thread float2& texcoord0, thread float& texcoord0_w, texturecube<float> tex0_cube, sampler tex0_cubeSmplr)
{
    int type = _177.u_tex.x;
    float4 result;
    if (type == 0)
    {
        float2 param = duv;
        int2 param_1 = int2(tex0.get_width(), tex0.get_height());
        result = tex0.sample(tex0Smplr, texcoord0, level(LodFromDerivatives(param, param_1) + _354.tex_lod_bias.x));
    }
    else
    {
        if (type == 3)
        {
            float3 _457 = float3(texcoord0, texcoord0_w);
            result = tex0.sample(tex0Smplr, _457.xy / _457.z);
        }
        else
        {
            if (type == 1)
            {
                result = tex0_cube.sample(tex0_cubeSmplr, float3(texcoord0, texcoord0_w));
            }
            else
            {
                if (type == 2)
                {
                    float2 param_2 = texcoord0;
                    float param_3 = texcoord0_w;
                    float4 _484 = shadowTexture(param_2, param_3, _177, shadow_buffer, _354);
                    result = _484;
                }
                else
                {
                    return float4(0.0);
                }
            }
        }
    }
    int param_4 = 0;
    float2 param_5 = texcoord0;
    float4 _491;
    if (OutsideBorder(param_4, param_5, _177))
    {
        _491 = _354.tex_border_color[0];
    }
    else
    {
        _491 = result;
    }
    return _491;
}

static inline __attribute__((always_inline))
float4 SampleTexUnit1(thread const float2& duv, constant fs_uber_config& _177, constant fs_data& _354, texture2d<float> tex1, sampler tex1Smplr, thread float2& texcoord1)
{
    float2 param = duv;
    int2 param_1 = int2(tex1.get_width(), tex1.get_height());
    float4 result = tex1.sample(tex1Smplr, texcoord1, level(LodFromDerivatives(param, param_1) + _354.tex_lod_bias.y));
    int param_2 = 1;
    float2 param_3 = texcoord1;
    float4 _523;
    if (OutsideBorder(param_2, param_3, _177))
    {
        _523 = _354.tex_border_color[1];
    }
    else
    {
        _523 = result;
    }
    return _523;
}

static inline __attribute__((always_inline))
float4 SampleTexUnit2(thread const float2& uv, thread const float2& duv, constant fs_uber_config& _177, constant fs_data& _354, texture2d<float> tex2, sampler tex2Smplr)
{
    float2 param = duv;
    int2 param_1 = int2(tex2.get_width(), tex2.get_height());
    float4 result = tex2.sample(tex2Smplr, uv, level(LodFromDerivatives(param, param_1) + _354.tex_lod_bias.z));
    int param_2 = 2;
    float2 param_3 = uv;
    float4 _552;
    if (OutsideBorder(param_2, param_3, _177))
    {
        _552 = _354.tex_border_color[2];
    }
    else
    {
        _552 = result;
    }
    return _552;
}

static inline __attribute__((always_inline))
uint Multiplier(thread const uint& scale)
{
    uint _816;
    if (scale < 3u)
    {
        _816 = 1u << scale;
    }
    else
    {
        _816 = 1u;
    }
    return _816;
}

static inline __attribute__((always_inline))
float4 GetSource(thread const uint& source, thread const int& stage, thread float4& primary_fragment_color, thread float4& secondary_fragment_color, thread float4& combiner_buffer, thread float4& combiner_output, constant fs_data& _354, thread float4& rounded_primary_color, thread spvUnsafeArray<float4, 4>& texel)
{
    switch (source)
    {
        case 0u:
        {
            return rounded_primary_color;
        }
        case 1u:
        {
            return primary_fragment_color;
        }
        case 2u:
        {
            return secondary_fragment_color;
        }
        case 3u:
        {
            return texel[0];
        }
        case 4u:
        {
            return texel[1];
        }
        case 5u:
        {
            return texel[2];
        }
        case 6u:
        {
            return texel[3];
        }
        case 13u:
        {
            return combiner_buffer;
        }
        case 14u:
        {
            return _354.const_color[stage];
        }
        case 15u:
        {
            return combiner_output;
        }
        default:
        {
            return float4(0.0);
        }
    }
}

static inline __attribute__((always_inline))
float3 ColorModifier(thread const uint& modifier, thread const float4& v)
{
    switch (modifier)
    {
        case 0u:
        {
            return v.xyz;
        }
        case 1u:
        {
            return float3(1.0) - v.xyz;
        }
        case 2u:
        {
            return v.www;
        }
        case 3u:
        {
            return float3(1.0) - v.www;
        }
        case 4u:
        {
            return v.xxx;
        }
        case 5u:
        {
            return float3(1.0) - v.xxx;
        }
        case 8u:
        {
            return v.yyy;
        }
        case 9u:
        {
            return float3(1.0) - v.yyy;
        }
        case 12u:
        {
            return v.zzz;
        }
        case 13u:
        {
            return float3(1.0) - v.zzz;
        }
        default:
        {
            return float3(0.0);
        }
    }
}

static inline __attribute__((always_inline))
float3 ColorCombine(thread const uint& op, thread const float3& r1, thread const float3& r2, thread const float3& r3)
{
    switch (op)
    {
        case 0u:
        {
            return r1;
        }
        case 1u:
        {
            return r1 * r2;
        }
        case 2u:
        {
            return r1 + r2;
        }
        case 3u:
        {
            return (r1 + r2) - float3(0.5);
        }
        case 4u:
        {
            return mix(r2, r1, r3);
        }
        case 5u:
        {
            return r1 - r2;
        }
        case 6u:
        case 7u:
        {
            return float3(dot(r1 - float3(0.5), r2 - float3(0.5)) * 4.0);
        }
        case 8u:
        {
            return fma(r1, r2, r3);
        }
        case 9u:
        {
            return fast::min(r1 + r2, float3(1.0)) * r3;
        }
        default:
        {
            return float3(0.0);
        }
    }
}

static inline __attribute__((always_inline))
float3 byteround(thread const float3& x)
{
    return round(x * 255.0) * 0.0039215688593685626983642578125;
}

static inline __attribute__((always_inline))
float AlphaModifier(thread const uint& modifier, thread const float4& v)
{
    switch (modifier)
    {
        case 0u:
        {
            return v.w;
        }
        case 1u:
        {
            return 1.0 - v.w;
        }
        case 2u:
        {
            return v.x;
        }
        case 3u:
        {
            return 1.0 - v.x;
        }
        case 4u:
        {
            return v.y;
        }
        case 5u:
        {
            return 1.0 - v.y;
        }
        case 6u:
        {
            return v.z;
        }
        case 7u:
        {
            return 1.0 - v.z;
        }
        default:
        {
            return 0.0;
        }
    }
}

static inline __attribute__((always_inline))
float AlphaCombine(thread const uint& op, thread const float& r1, thread const float& r2, thread const float& r3)
{
    switch (op)
    {
        case 0u:
        {
            return r1;
        }
        case 1u:
        {
            return r1 * r2;
        }
        case 2u:
        {
            return r1 + r2;
        }
        case 3u:
        {
            return (r1 + r2) - 0.5;
        }
        case 4u:
        {
            return mix(r2, r1, r3);
        }
        case 5u:
        {
            return r1 - r2;
        }
        case 8u:
        {
            return fma(r1, r2, r3);
        }
        case 9u:
        {
            return fast::min(r1 + r2, 1.0) * r3;
        }
        default:
        {
            return 0.0;
        }
    }
}

static inline __attribute__((always_inline))
float byteround(thread const float& x)
{
    return round(x * 255.0) * 0.0039215688593685626983642578125;
}

static inline __attribute__((always_inline))
void RunTevStage(thread const int& index, thread float4& primary_fragment_color, thread float4& secondary_fragment_color, thread float4& combiner_buffer, thread float4& combiner_output, constant fs_uber_config& _177, constant fs_data& _354, thread float4& rounded_primary_color, thread spvUnsafeArray<float4, 4>& texel, thread float4& next_combiner_buffer)
{
    uint4 stage = _177.u_tev[index];
    uint cs1 = extract_bits(stage.x, uint(0), uint(4));
    uint cs2 = extract_bits(stage.x, uint(4), uint(4));
    uint cs3 = extract_bits(stage.x, uint(8), uint(4));
    uint as1 = extract_bits(stage.x, uint(16), uint(4));
    uint as2 = extract_bits(stage.x, uint(20), uint(4));
    uint as3 = extract_bits(stage.x, uint(24), uint(4));
    uint cm1 = extract_bits(stage.y, uint(0), uint(4));
    uint cm2 = extract_bits(stage.y, uint(4), uint(4));
    uint cm3 = extract_bits(stage.y, uint(8), uint(4));
    uint am1 = extract_bits(stage.y, uint(12), uint(3));
    uint am2 = extract_bits(stage.y, uint(16), uint(3));
    uint am3 = extract_bits(stage.y, uint(20), uint(3));
    uint color_op = extract_bits(stage.z, uint(0), uint(4));
    uint alpha_op = extract_bits(stage.z, uint(16), uint(4));
    uint param = extract_bits(stage.w, uint(0), uint(2));
    uint color_mul = Multiplier(param);
    uint param_1 = extract_bits(stage.w, uint(16), uint(2));
    uint alpha_mul = Multiplier(param_1);
    bool pass_through = (((((((color_op == 0u) && (alpha_op == 0u)) && (cs1 == 15u)) && (as1 == 15u)) && (cm1 == 0u)) && (am1 == 0u)) && (color_mul == 1u)) && (alpha_mul == 1u);
    if (!pass_through)
    {
        bool first = index == 0;
        uint param_2 = (first && (cs1 == 15u)) ? cs3 : cs1;
        int param_3 = index;
        uint param_4 = cm1;
        float4 param_5 = GetSource(param_2, param_3, primary_fragment_color, secondary_fragment_color, combiner_buffer, combiner_output, _354, rounded_primary_color, texel);
        float3 color_results_1 = ColorModifier(param_4, param_5);
        float3 color_results_2 = float3(0.0);
        float3 color_results_3 = float3(0.0);
        if (color_op != 0u)
        {
            uint param_6 = (first && (cs2 == 15u)) ? cs3 : cs2;
            int param_7 = index;
            uint param_8 = cm2;
            float4 param_9 = GetSource(param_6, param_7, primary_fragment_color, secondary_fragment_color, combiner_buffer, combiner_output, _354, rounded_primary_color, texel);
            color_results_2 = ColorModifier(param_8, param_9);
        }
        if ((color_op == 4u) || (color_op >= 8u))
        {
            uint param_10 = cs3;
            int param_11 = index;
            uint param_12 = cm3;
            float4 param_13 = GetSource(param_10, param_11, primary_fragment_color, secondary_fragment_color, combiner_buffer, combiner_output, _354, rounded_primary_color, texel);
            color_results_3 = ColorModifier(param_12, param_13);
        }
        uint param_14 = color_op;
        float3 param_15 = color_results_1;
        float3 param_16 = color_results_2;
        float3 param_17 = color_results_3;
        float3 param_18 = fast::clamp(ColorCombine(param_14, param_15, param_16, param_17), float3(0.0), float3(1.0));
        float3 color_output = byteround(param_18);
        float alpha_output;
        if (color_op == 7u)
        {
            alpha_output = color_output.x;
        }
        else
        {
            uint param_19 = (first && (as1 == 15u)) ? as3 : as1;
            int param_20 = index;
            uint param_21 = am1;
            float4 param_22 = GetSource(param_19, param_20, primary_fragment_color, secondary_fragment_color, combiner_buffer, combiner_output, _354, rounded_primary_color, texel);
            float alpha_results_1 = AlphaModifier(param_21, param_22);
            float alpha_results_2 = 0.0;
            float alpha_results_3 = 0.0;
            if (alpha_op != 0u)
            {
                uint param_23 = (first && (as2 == 15u)) ? as3 : as2;
                int param_24 = index;
                uint param_25 = am2;
                float4 param_26 = GetSource(param_23, param_24, primary_fragment_color, secondary_fragment_color, combiner_buffer, combiner_output, _354, rounded_primary_color, texel);
                alpha_results_2 = AlphaModifier(param_25, param_26);
            }
            if ((alpha_op == 4u) || (alpha_op >= 8u))
            {
                uint param_27 = as3;
                int param_28 = index;
                uint param_29 = am3;
                float4 param_30 = GetSource(param_27, param_28, primary_fragment_color, secondary_fragment_color, combiner_buffer, combiner_output, _354, rounded_primary_color, texel);
                alpha_results_3 = AlphaModifier(param_29, param_30);
            }
            uint param_31 = alpha_op;
            float param_32 = alpha_results_1;
            float param_33 = alpha_results_2;
            float param_34 = alpha_results_3;
            float param_35 = fast::clamp(AlphaCombine(param_31, param_32, param_33, param_34), 0.0, 1.0);
            alpha_output = byteround(param_35);
        }
        combiner_output = float4(fast::clamp(color_output * float(color_mul), float3(0.0), float3(1.0)), fast::clamp(alpha_output * float(alpha_mul), 0.0, 1.0));
    }
    combiner_buffer = next_combiner_buffer;
    if (index < 4)
    {
        int update_mask = _177.u_tex.z;
        if ((update_mask & (1 << index)) != 0)
        {
            next_combiner_buffer.x = combiner_output.xyz.x;
            next_combiner_buffer.y = combiner_output.xyz.y;
            next_combiner_buffer.z = combiner_output.xyz.z;
        }
        if (((update_mask >> 4) & (1 << index)) != 0)
        {
            next_combiner_buffer.w = combiner_output.w;
        }
    }
}

static inline __attribute__((always_inline))
bool AlphaTestFails(thread const int& func, thread float4& combiner_output, constant fs_data& _354)
{
    int alpha = int(combiner_output.w * 255.0);
    switch (func)
    {
        case 0:
        {
            return true;
        }
        case 2:
        {
            return alpha != _354.alphatest_ref;
        }
        case 3:
        {
            return alpha == _354.alphatest_ref;
        }
        case 4:
        {
            return alpha >= _354.alphatest_ref;
        }
        case 5:
        {
            return alpha > _354.alphatest_ref;
        }
        case 6:
        {
            return alpha <= _354.alphatest_ref;
        }
        case 7:
        {
            return alpha < _354.alphatest_ref;
        }
        default:
        {
            return false;
        }
    }
}

static inline __attribute__((always_inline))
void ShadeFragment(thread float4& primary_fragment_color, thread float4& secondary_fragment_color, thread float4& combiner_buffer, thread float4& combiner_output, constant fs_uber_config& _177, texture2d<uint> shadow_buffer, constant fs_data& _354, texture2d<float> tex0, sampler tex0Smplr, thread float2& texcoord0, thread float& texcoord0_w, texturecube<float> tex0_cube, sampler tex0_cubeSmplr, texture2d<float> tex1, sampler tex1Smplr, thread float2& texcoord1, texture2d<float> tex2, sampler tex2Smplr, thread float4& rounded_primary_color, thread spvUnsafeArray<float4, 4>& texel, thread float4& next_combiner_buffer, thread float4& primary_color, thread float4& gl_FragCoord, thread float2& texcoord2, texture2d<float> texture_buffer_lut_lf, thread float4& color)
{
    float4 param = primary_color;
    rounded_primary_color = byteround(param);
    int alpha_test_func = _177.u_fb.x;
    if (alpha_test_func == 0)
    {
        discard_fragment();
    }
    int scissor_mode = _177.u_fb.y;
    if (scissor_mode != 0)
    {
        bool _1205 = gl_FragCoord.x >= float(_354.scissor_x1);
        bool _1215;
        if (_1205)
        {
            _1215 = gl_FragCoord.y >= float(_354.scissor_y1);
        }
        else
        {
            _1215 = _1205;
        }
        bool _1224;
        if (_1215)
        {
            _1224 = gl_FragCoord.x < float(_354.scissor_x2);
        }
        else
        {
            _1224 = _1215;
        }
        bool _1234;
        if (_1224)
        {
            _1234 = gl_FragCoord.y < float(_354.scissor_y2);
        }
        else
        {
            _1234 = _1224;
        }
        bool inside = _1234;
        bool _1237;
        if (scissor_mode == 3)
        {
            _1237 = !inside;
        }
        else
        {
            _1237 = inside;
        }
        if (_1237)
        {
            discard_fragment();
        }
    }
    float depth = gl_FragCoord.z;
    int texel_mask = _177.u_tex2.w;
    float2 duv0 = fast::max(abs(dfdx(texcoord0)), abs(dfdy(texcoord0)));
    float2 duv1 = fast::max(abs(dfdx(texcoord1)), abs(dfdy(texcoord1)));
    float2 uv2 = select(texcoord2, texcoord1, bool2(_177.u_tex.y != 0));
    float2 duv2 = fast::max(abs(dfdx(uv2)), abs(dfdy(uv2)));
    float4 _1290;
    if ((texel_mask & 1) != 0)
    {
        float2 param_1 = duv0;
        _1290 = SampleTexUnit0(param_1, _177, shadow_buffer, _354, tex0, tex0Smplr, texcoord0, texcoord0_w, tex0_cube, tex0_cubeSmplr);
    }
    else
    {
        _1290 = float4(0.0);
    }
    texel[0] = _1290;
    float4 _1302;
    if ((texel_mask & 2) != 0)
    {
        float2 param_2 = duv1;
        _1302 = SampleTexUnit1(param_2, _177, _354, tex1, tex1Smplr, texcoord1);
    }
    else
    {
        _1302 = float4(0.0);
    }
    texel[1] = _1302;
    float4 _1314;
    if ((texel_mask & 4) != 0)
    {
        float2 param_3 = uv2;
        float2 param_4 = duv2;
        _1314 = SampleTexUnit2(param_3, param_4, _177, _354, tex2, tex2Smplr);
    }
    else
    {
        _1314 = float4(0.0);
    }
    texel[2] = _1314;
    texel[3] = float4(0.0);
    next_combiner_buffer = _354.tev_combiner_buffer_color;
    int num_stages = min(_177.u_fb2.w, 6);
    for (int i = 0; i < num_stages; i++)
    {
        int param_5 = i;
        RunTevStage(param_5, primary_fragment_color, secondary_fragment_color, combiner_buffer, combiner_output, _177, _354, rounded_primary_color, texel, next_combiner_buffer);
    }
    int param_6 = alpha_test_func;
    if (AlphaTestFails(param_6, combiner_output, _354))
    {
        discard_fragment();
    }
    int fog_mode = _177.u_tex.w;
    if (fog_mode == 5)
    {
        float _1365;
        if (_177.u_tex2.x != 0)
        {
            _1365 = (1.0 - depth) * 128.0;
        }
        else
        {
            _1365 = depth * 128.0;
        }
        float fog_index = _1365;
        float fog_i = fast::clamp(floor(fog_index), 0.0, 127.0);
        float fog_f = fog_index - fog_i;
        float2 fog_lut_entry = texture_buffer_lut_lf.read(spvTexelBufferCoord((int(fog_i) + _354.fog_lut_offset))).xy;
        float fog_factor = fast::clamp(fog_lut_entry.x + (fog_lut_entry.y * fog_f), 0.0, 1.0);
        float4 _1412 = combiner_output;
        float3 _1416 = mix(_354.fog_color, _1412.xyz, float3(fog_factor));
        combiner_output.x = _1416.x;
        combiner_output.y = _1416.y;
        combiner_output.z = _1416.z;
    }
    float4 param_7 = combiner_output;
    combiner_output = byteround(param_7);
    color = combiner_output;
    int logic_op = _177.u_fb.w;
    if (logic_op == 0)
    {
        color = float4(0.0);
    }
    else
    {
        if (logic_op == 4)
        {
            color = float4(1.0);
        }
    }
}

fragment main0_out main0(main0_in in [[stage_in]], constant spvDescriptorSetBuffer0& spvDescriptorSet0 [[buffer(0)]], constant spvDescriptorSetBuffer1& spvDescriptorSet1 [[buffer(1)]], constant spvDescriptorSetBuffer2& spvDescriptorSet2 [[buffer(2)]], float4 gl_FragCoord [[position]])
{
    main0_out out = {};
    float4 primary_fragment_color = float4(0.0);
    float4 secondary_fragment_color = float4(0.0);
    float4 combiner_buffer = float4(0.0);
    float4 combiner_output = float4(0.0);
    float3 light_vector = float3(0.0);
    float3 spot_dir = float3(0.0);
    float3 view_direction = float3(0.0);
    float3 half_direction = float3(0.0);
    float4 rounded_primary_color;
    spvUnsafeArray<float4, 4> texel;
    float4 next_combiner_buffer;
    ShadeFragment(primary_fragment_color, secondary_fragment_color, combiner_buffer, combiner_output, (*spvDescriptorSet0.m_177), spvDescriptorSet2.shadow_buffer, (*spvDescriptorSet0.m_354), spvDescriptorSet1.tex0, spvDescriptorSet1.tex0Smplr, in.texcoord0, in.texcoord0_w, spvDescriptorSet1.tex0_cube, spvDescriptorSet1.tex0_cubeSmplr, spvDescriptorSet1.tex1, spvDescriptorSet1.tex1Smplr, in.texcoord1, spvDescriptorSet1.tex2, spvDescriptorSet1.tex2Smplr, rounded_primary_color, texel, next_combiner_buffer, in.primary_color, gl_FragCoord, in.texcoord2, spvDescriptorSet0.texture_buffer_lut_lf, out.color);
    float3 normal;
    float3 tangent;
    return out;
}

