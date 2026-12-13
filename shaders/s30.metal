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
    texture2d<float> m_55 [[id(4)]];
    sampler m_55Smplr [[id(5)]];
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
    float2 m_34 [[user(locn4)]];
    float4 m_37 [[user(locn6)]];
    float3 m_39 [[user(locn7)]];
    float3 gl_BaryCoordEXT [[barycentric_coord, center_perspective]];
};

static inline __attribute__((always_inline))
float4 _91(constant _26& _28, thread float2& _33, texture2d<float> _54, sampler _54Smplr)
{
    float2 _100 = _33 * float2(int2(_54.get_width(), _54.get_height()));
    float2 _105 = fast::max(abs(dfdx(_100)), abs(dfdy(_100)));
    return _54.sample(_54Smplr, _33, level(log2(fast::max(_105.x, _105.y)) + _28._m27.y));
}

static inline __attribute__((always_inline))
float4 _115(constant _26& _28, thread float2& _34, texture2d<float> _55, sampler _55Smplr)
{
    float2 _124 = _34 * float2(int2(_55.get_width(), _55.get_height()));
    float2 _129 = fast::max(abs(dfdx(_124)), abs(dfdy(_124)));
    return _55.sample(_55Smplr, _34, level(log2(fast::max(_129.x, _129.y)) + _28._m27.z));
}

static inline __attribute__((always_inline))
float4 _61(constant _26& _28, thread float2& _32, texture2d<float> _53, sampler _53Smplr)
{
    float2 _73 = _32 * float2(int2(_53.get_width(), _53.get_height()));
    float2 _79 = fast::max(abs(dfdx(_73)), abs(dfdy(_73)));
    return _53.sample(_53Smplr, _32, level(log2(fast::max(_79.x, _79.y)) + _28._m27.x));
}

fragment main0_out main0(main0_in in [[stage_in]], constant spvDescriptorSetBuffer0& spvDescriptorSet0 [[buffer(0)]], constant spvDescriptorSetBuffer1& spvDescriptorSet1 [[buffer(1)]], float4 gl_FragCoord [[position]])
{
    main0_out out = {};
    float4 _162 = dfdx(in.m_37);
    float4 _163 = dfdy(in.m_37);
    float _164 = dfdx(in.gl_BaryCoordEXT.x);
    float _165 = dfdy(in.gl_BaryCoordEXT.x);
    float _166 = dfdx(in.gl_BaryCoordEXT.y);
    float _167 = dfdy(in.gl_BaryCoordEXT.y);
    float _171 = 1.0 / ((_164 * _167) - (_166 * _165));
    float4 _175 = ((_162 * _167) - (_163 * _166)) * _171;
    float4 _179 = ((_163 * _164) - (_162 * _165)) * _171;
    float4 _183 = (in.m_37 - (_175 * in.gl_BaryCoordEXT.x)) - (_179 * in.gl_BaryCoordEXT.y);
    float4 _184 = _183 + _175;
    float4 _185 = _183 + _179;
    float4 _193 = select(in.m_37, in.m_37 - (_185 * (in.gl_BaryCoordEXT.y * 2.0)), bool4(dot(_184, _185) < 0.0));
    float4 _201 = fast::normalize(select(_193, _193 - (_183 * (in.gl_BaryCoordEXT.z * 2.0)), bool4(dot(_184, _183) < 0.0)));
    float3 _202 = _201.xyz;
    float3 _209 = float3(0.0, 0.0, 1.0) + (cross(_202, cross(_202, float3(0.0, 0.0, 1.0)) + (float3(0.0, 0.0, 1.0) * _201.w)) * 2.0);
    float3 _210 = _201.xyz;
    float3 _225 = (*spvDescriptorSet0.m_28)._m24[0]._m4 + in.m_39;
    float3 _227 = fast::normalize(_225);
    float3 _232 = fast::normalize(in.m_39) + _227;
    float _234 = abs(dot(_227, _209));
    float _238 = abs(dot(_209, fast::normalize(in.m_39)));
    int _243 = int(fast::clamp(floor(_238 * 256.0), 0.0, 255.0));
    float4 _257 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[int(8u) >> 2][int(8u) & 3] + _243)));
    float _261 = 1.0 * fma(_257.y, fma(_238, 256.0, -float(_243)), _257.x);
    float _262 = dot(_232, _232);
    float _270 = abs(dot(fast::normalize(in.m_39), fast::normalize(_232)));
    int _274 = int(fast::clamp(floor(_270 * 256.0), 0.0, 255.0));
    float4 _283 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[int(0u) >> 2][int(0u) & 3] + _274)));
    float _292 = abs(dot(_227, _209));
    int _296 = int(fast::clamp(floor(_292 * 256.0), 0.0, 255.0));
    float4 _305 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[int(6u) >> 2][int(6u) & 3] + _296)));
    float3 _337 = fast::normalize((*spvDescriptorSet0.m_28)._m24[1]._m4);
    float3 _341 = fast::normalize(in.m_39) + _337;
    float _343 = fast::max(dot(_337, _209), 0.0);
    float _348 = fast::max(dot(_209, fast::normalize(in.m_39)), 0.0);
    int _352 = int(fast::clamp(floor(_348 * 256.0), 0.0, 255.0));
    float4 _361 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[int(9u) >> 2][int(9u) & 3] + _352)));
    float _365 = 1.0 * fma(_361.y, fma(_348, 256.0, -float(_352)), _361.x);
    float _373 = fast::clamp(fma((*spvDescriptorSet0.m_28)._m24[1]._m7, length((*spvDescriptorSet0.m_28)._m24[1]._m4), (*spvDescriptorSet0.m_28)._m24[1]._m6), 0.0, 1.0);
    int _378 = int(fast::clamp(floor(_373 * 256.0), 0.0, 255.0));
    float4 _387 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[17 >> 2][17 & 3] + _378)));
    float _390 = fma(_387.y, fma(_373, 256.0, -float(_378)), _387.x);
    float _391 = dot(_341, _341);
    float _399 = fast::max(dot(fast::normalize(in.m_39), fast::normalize(_341)), 0.0);
    int _403 = int(fast::clamp(floor(_399 * 256.0), 0.0, 255.0));
    float4 _412 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[int(0u) >> 2][int(0u) & 3] + _403)));
    float _422 = fast::max(dot(_337, _209), 0.0);
    int _426 = int(fast::clamp(floor(_422 * 256.0), 0.0, 255.0));
    float4 _435 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[int(6u) >> 2][int(6u) & 3] + _426)));
    float4 _467 = fast::clamp(((float4(0.0, 0.0, 0.0, 1.0) + float4(((((*spvDescriptorSet0.m_28)._m24[0]._m2 * _234) + (*spvDescriptorSet0.m_28)._m24[0]._m3) * 1.0) * _261, 0.0)) + float4(((((*spvDescriptorSet0.m_28)._m24[1]._m2 * _343) + (*spvDescriptorSet0.m_28)._m24[1]._m3) * _390) * _365, 0.0)) + float4((*spvDescriptorSet0.m_28)._m23, 0.0), float4(0.0), float4(1.0));
    float4 _468 = fast::clamp((float4(0.0, 0.0, 0.0, 1.0) + float4((((((*spvDescriptorSet0.m_28)._m24[0]._m0 * (1.0 * fma(_283.y, fma(_270, 256.0, -float(_274)), _283.x))) + (((float3(1.0 * fma(_305.y, fma(_292, 256.0, -float(_296)), _305.x)) * 1.0) * (*spvDescriptorSet0.m_28)._m24[0]._m1) * ((_262 == 0.0) ? 0.0 : fast::min(_234 / _262, 1.0)))) * sign(_234)) * 1.0) * _261, 0.0)) + float4(((((((*spvDescriptorSet0.m_28)._m24[1]._m0 * (1.0 * fma(_412.y, fma(_399, 256.0, -float(_403)), _412.x))) * ((_391 == 0.0) ? 0.0 : fast::min(_343 / _391, 1.0))) + ((float3(1.0 * fma(_435.y, fma(_422, 256.0, -float(_426)), _435.x)) * 1.0) * (*spvDescriptorSet0.m_28)._m24[1]._m1)) * sign(_343)) * _390) * _365, 0.0), float4(0.0), float4(1.0));
    out.m_41 = round(float4(fast::clamp((round(fast::clamp(mix(float3(1.0) - _115((*spvDescriptorSet0.m_28), in.m_34, spvDescriptorSet1.m_55, spvDescriptorSet1.m_55Smplr).www, float3(1.0) - _91((*spvDescriptorSet0.m_28), in.m_33, spvDescriptorSet1.m_54, spvDescriptorSet1.m_54Smplr).xyz, _467.xyz), float3(0.0), float3(1.0)) * 255.0) * 0.0039215688593685626983642578125) * 1.0, float3(0.0), float3(1.0)), fast::clamp((round(fast::clamp(mix(_115((*spvDescriptorSet0.m_28), in.m_34, spvDescriptorSet1.m_55, spvDescriptorSet1.m_55Smplr).w, _467.w, _61((*spvDescriptorSet0.m_28), in.m_32, spvDescriptorSet1.m_53, spvDescriptorSet1.m_53Smplr).w), 0.0, 1.0) * 255.0) * 0.0039215688593685626983642578125) * 1.0, 0.0, 1.0)) * 255.0) * 0.0039215688593685626983642578125;
    return out;
}

