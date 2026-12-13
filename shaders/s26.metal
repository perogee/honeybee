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
    texture2d<float> m_54 [[id(2)]];
    sampler m_54Smplr [[id(3)]];
};

struct main0_out
{
    float4 m_41 [[color(0)]];
};

struct main0_in
{
    float4 m_30 [[user(locn1)]];
    float2 m_32 [[user(locn2)]];
    float2 m_33 [[user(locn3)]];
};

static inline __attribute__((always_inline))
float4 _60(constant _26& _28, thread float2& _32, texture2d<float> _53, sampler _53Smplr)
{
    float2 _72 = _32 * float2(int2(_53.get_width(), _53.get_height()));
    float2 _78 = fast::max(abs(dfdx(_72)), abs(dfdy(_72)));
    return _53.sample(_53Smplr, _32, level(log2(fast::max(_78.x, _78.y)) + _28._m27.x));
}

static inline __attribute__((always_inline))
float4 _90(constant _26& _28, thread float2& _33, texture2d<float> _54, sampler _54Smplr)
{
    float2 _99 = _33 * float2(int2(_54.get_width(), _54.get_height()));
    float2 _104 = fast::max(abs(dfdx(_99)), abs(dfdy(_99)));
    return _54.sample(_54Smplr, _33, level(log2(fast::max(_104.x, _104.y)) + _28._m27.y));
}

fragment main0_out main0(main0_in in [[stage_in]], constant spvDescriptorSetBuffer0& spvDescriptorSet0 [[buffer(0)]], constant spvDescriptorSetBuffer1& spvDescriptorSet1 [[buffer(1)]], float4 gl_FragCoord [[position]])
{
    main0_out out = {};
    float4 _189 = float4(fast::clamp((round(fast::clamp(_60((*spvDescriptorSet0.m_28), in.m_32, spvDescriptorSet1.m_53, spvDescriptorSet1.m_53Smplr).www * (*spvDescriptorSet0.m_28)._m25[0].xyz, float3(0.0), float3(1.0)) * 255.0) * 0.0039215688593685626983642578125) * 1.0, float3(0.0), float3(1.0)), fast::clamp((round(fast::clamp(mix((*spvDescriptorSet0.m_28)._m25[0].w, _90((*spvDescriptorSet0.m_28), in.m_33, spvDescriptorSet1.m_54, spvDescriptorSet1.m_54Smplr).w, (*spvDescriptorSet0.m_28)._m25[0].w), 0.0, 1.0) * 255.0) * 0.0039215688593685626983642578125) * 1.0, 0.0, 1.0));
    float _191 = gl_FragCoord.z * 128.0;
    float _194 = fast::clamp(floor(_191), 0.0, 127.0);
    float4 _203 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord((int(_194) + (*spvDescriptorSet0.m_28)._m10)));
    float3 _214 = mix((*spvDescriptorSet0.m_28)._m19, _189.xyz, float3(fast::clamp(fma(_191 - _194, _203.y, _203.x), 0.0, 1.0)));
    out.m_41 = round(float4(_214.x, _214.y, _214.z, _189.w) * 255.0) * 0.0039215688593685626983642578125;
    return out;
}

