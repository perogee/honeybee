#pragma clang diagnostic ignored "-Wmissing-prototypes"

#include <metal_stdlib>
#include <simd/simd.h>

using namespace metal;

// Returns 2D texture coords corresponding to 1D texel buffer coords
static inline __attribute__((always_inline))
uint2 spvTexelBufferCoord(uint tc)
{
    return uint2(tc % 4096, tc / 4096);
}

struct _18
{
    float3 _m0;
    float3 _m1;
    float3 _m2;
    float3 _m3;
    float3 _m4;
    packed_float3 _m5;
    float _m6;
    float _m7;
    char _m0_final_padding[12];
};

struct _26
{
    int _m0;
    int _m1;
    float _m2;
    float _m3;
    float _m4;
    float _m5;
    int _m6;
    int _m7;
    int _m8;
    int _m9;
    int _m10;
    int _m11;
    int _m12;
    int _m13;
    int _m14;
    int _m15;
    float _m16;
    int _m17;
    int4 _m18[6];
    float3 _m19;
    float2 _m20;
    float2 _m21;
    float2 _m22;
    float3 _m23;
    _18 _m24[8];
    float4 _m25[6];
    float4 _m26;
    float3 _m27;
    float4 _m28[3];
    float4 _m29;
};

struct spvDescriptorSetBuffer0
{
    constant _26* m_28 [[id(0)]];
    texture2d<float> m_48 [[id(1)]];
};

struct spvDescriptorSetBuffer1
{
    texture2d<float> m_53 [[id(0)]];
    sampler m_53Smplr [[id(1)]];
    texture2d<float> m_55 [[id(2)]];
    sampler m_55Smplr [[id(3)]];
};

struct main0_out
{
    float4 m_41 [[color(0)]];
};

struct main0_in
{
    float4 m_30 [[user(locn1)]];
    float2 m_32 [[user(locn2)]];
    float2 m_34 [[user(locn4)]];
};

static inline __attribute__((always_inline))
float4 _60(constant _26& _28, thread float2& _32, texture2d<float> _53, sampler _53Smplr)
{
    float2 _72 = _32 * float2(int2(_53.get_width(), _53.get_height()));
    float2 _78 = fast::max(abs(dfdx(_72)), abs(dfdy(_72)));
    return _53.sample(_53Smplr, _32, level(log2(fast::max(_78.x, _78.y)) + _28._m27.x));
}

static inline __attribute__((always_inline))
float4 _114(constant _26& _28, thread float2& _34, texture2d<float> _55, sampler _55Smplr)
{
    float2 _123 = _34 * float2(int2(_55.get_width(), _55.get_height()));
    float2 _128 = fast::max(abs(dfdx(_123)), abs(dfdy(_123)));
    return _55.sample(_55Smplr, _34, level(log2(fast::max(_128.x, _128.y)) + _28._m27.z));
}

fragment main0_out main0(main0_in in [[stage_in]], constant spvDescriptorSetBuffer0& spvDescriptorSet0 [[buffer(0)]], constant spvDescriptorSetBuffer1& spvDescriptorSet1 [[buffer(1)]], float4 gl_FragCoord [[position]])
{
    main0_out out = {};
    float4 _148 = round(in.m_30 * 255.0) * 0.0039215688593685626983642578125;
    float4 _192 = float4(fast::clamp((round(fast::clamp(fma(float3(1.0) - _60((*spvDescriptorSet0.m_28), in.m_32, spvDescriptorSet1.m_53, spvDescriptorSet1.m_53Smplr).xyz, float3(1.0) - _60((*spvDescriptorSet0.m_28), in.m_32, spvDescriptorSet1.m_53, spvDescriptorSet1.m_53Smplr).xyz, (*spvDescriptorSet0.m_28)._m25[0].xyz), float3(0.0), float3(1.0)) * 255.0) * 0.0039215688593685626983642578125) * 2.0, float3(0.0), float3(1.0)), fast::clamp((round(fast::clamp(fma((*spvDescriptorSet0.m_28)._m25[0].w, _60((*spvDescriptorSet0.m_28), in.m_32, spvDescriptorSet1.m_53, spvDescriptorSet1.m_53Smplr).w, _60((*spvDescriptorSet0.m_28), in.m_32, spvDescriptorSet1.m_53, spvDescriptorSet1.m_53Smplr).w), 0.0, 1.0) * 255.0) * 0.0039215688593685626983642578125) * 1.0, 0.0, 1.0));
    float3 _276 = float4(fast::clamp((round(fast::clamp((*spvDescriptorSet0.m_28)._m25[3].xyz * _148.xyz, float3(0.0), float3(1.0)) * 255.0) * 0.0039215688593685626983642578125) * 1.0, float3(0.0), float3(1.0)), fast::clamp((round(fast::clamp(fma(_148.w, float4(fast::clamp((round(fast::clamp((float3(1.0) - _114((*spvDescriptorSet0.m_28), in.m_34, spvDescriptorSet1.m_55, spvDescriptorSet1.m_55Smplr).www) * float4(fast::clamp((round(fast::clamp(_192.www, float3(0.0), float3(1.0)) * 255.0) * 0.0039215688593685626983642578125) * 2.0, float3(0.0), float3(1.0)), fast::clamp((round(fast::clamp(_148.w * (*spvDescriptorSet0.m_28)._m25[1].w, 0.0, 1.0) * 255.0) * 0.0039215688593685626983642578125) * 1.0, 0.0, 1.0)).xyz, float3(0.0), float3(1.0)) * 255.0) * 0.0039215688593685626983642578125) * 1.0, float3(0.0), float3(1.0)), fast::clamp((round(fast::clamp(_60((*spvDescriptorSet0.m_28), in.m_32, spvDescriptorSet1.m_53, spvDescriptorSet1.m_53Smplr).w * _60((*spvDescriptorSet0.m_28), in.m_32, spvDescriptorSet1.m_53, spvDescriptorSet1.m_53Smplr).w, 0.0, 1.0) * 255.0) * 0.0039215688593685626983642578125) * 1.0, 0.0, 1.0)).w, (*spvDescriptorSet0.m_28)._m25[3].w), 0.0, 1.0) * 255.0) * 0.0039215688593685626983642578125) * 1.0, 0.0, 1.0)).xyz;
    float4 _284 = _114((*spvDescriptorSet0.m_28), in.m_34, spvDescriptorSet1.m_55, spvDescriptorSet1.m_55Smplr);
    float4 _286 = _60((*spvDescriptorSet0.m_28), in.m_32, spvDescriptorSet1.m_53, spvDescriptorSet1.m_53Smplr);
    float4 _299 = float4(fast::clamp((round(fast::clamp(_148.xyz - _276, float3(0.0), float3(1.0)) * 255.0) * 0.0039215688593685626983642578125) * 2.0, float3(0.0), float3(1.0)), fast::clamp((round(fast::clamp(_284.w - _286.w, 0.0, 1.0) * 255.0) * 0.0039215688593685626983642578125) * 1.0, 0.0, 1.0));
    if (int(_299.w * 255.0) <= (*spvDescriptorSet0.m_28)._m1)
    {
        discard_fragment();
    }
    float _310 = gl_FragCoord.z * 128.0;
    float _313 = fast::clamp(floor(_310), 0.0, 127.0);
    float4 _321 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord((int(_313) + (*spvDescriptorSet0.m_28)._m10)));
    float3 _332 = mix((*spvDescriptorSet0.m_28)._m19, _299.xyz, float3(fast::clamp(fma(_310 - _313, _321.y, _321.x), 0.0, 1.0)));
    out.m_41 = round(float4(_332.x, _332.y, _332.z, _299.w) * 255.0) * 0.0039215688593685626983642578125;
    return out;
}

