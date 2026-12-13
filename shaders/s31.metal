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
float4 _61(constant _26& _28, thread float2& _32, texture2d<float> _53, sampler _53Smplr)
{
    float2 _73 = _32 * float2(int2(_53.get_width(), _53.get_height()));
    float2 _79 = fast::max(abs(dfdx(_73)), abs(dfdy(_73)));
    return _53.sample(_53Smplr, _32, level(log2(fast::max(_79.x, _79.y)) + _28._m27.x));
}

static inline __attribute__((always_inline))
float4 _115(constant _26& _28, thread float2& _34, texture2d<float> _55, sampler _55Smplr)
{
    float2 _124 = _34 * float2(int2(_55.get_width(), _55.get_height()));
    float2 _129 = fast::max(abs(dfdx(_124)), abs(dfdy(_124)));
    return _55.sample(_55Smplr, _34, level(log2(fast::max(_129.x, _129.y)) + _28._m27.z));
}

fragment main0_out main0(main0_in in [[stage_in]], constant spvDescriptorSetBuffer0& spvDescriptorSet0 [[buffer(0)]], constant spvDescriptorSetBuffer1& spvDescriptorSet1 [[buffer(1)]], float4 gl_FragCoord [[position]])
{
    main0_out out = {};
    float4 _149 = round(in.m_30 * 255.0) * 0.0039215688593685626983642578125;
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
    float _234 = fast::max(dot(_227, _209), 0.0);
    float _237 = fast::max(dot(_227, _209), 0.0);
    int _242 = int(fast::clamp(floor(_237 * 256.0), 0.0, 255.0));
    float4 _256 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[int(8u) >> 2][int(8u) & 3] + _242)));
    float _260 = 1.0 * fma(_256.y, fma(_237, 256.0, -float(_242)), _256.x);
    float _268 = fast::clamp(fma((*spvDescriptorSet0.m_28)._m24[0]._m7, length(_225), (*spvDescriptorSet0.m_28)._m24[0]._m6), 0.0, 1.0);
    int _273 = int(fast::clamp(floor(_268 * 256.0), 0.0, 255.0));
    float4 _282 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[16 >> 2][16 & 3] + _273)));
    float _285 = fma(_282.y, fma(_268, 256.0, -float(_273)), _282.x);
    float3 _314 = (*spvDescriptorSet0.m_28)._m24[1]._m4 + in.m_39;
    float3 _316 = fast::normalize(_314);
    float3 _320 = fast::normalize(in.m_39) + _316;
    float _322 = fast::max(dot(_316, _209), 0.0);
    float _326 = fast::max(dot(_316, _209), 0.0);
    int _330 = int(fast::clamp(floor(_326 * 256.0), 0.0, 255.0));
    float4 _339 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[int(9u) >> 2][int(9u) & 3] + _330)));
    float _343 = 1.0 * fma(_339.y, fma(_326, 256.0, -float(_330)), _339.x);
    float _344 = dot(_320, _320);
    float3 _377 = (*spvDescriptorSet0.m_28)._m24[2]._m4 + in.m_39;
    float3 _379 = fast::normalize(_377);
    float3 _383 = fast::normalize(in.m_39) + _379;
    float _385 = fast::max(dot(_379, _209), 0.0);
    float _387 = dot(_383, _383);
    float _391 = (_387 == 0.0) ? 0.0 : fast::min(_385 / _387, 1.0);
    float4 _463 = float4(fast::clamp((round(fast::clamp(fast::min((float3(1.0) - (*spvDescriptorSet0.m_28)._m25[0].www) + _91((*spvDescriptorSet0.m_28), in.m_33, spvDescriptorSet1.m_54, spvDescriptorSet1.m_54Smplr).xyz, float3(1.0)) * _61((*spvDescriptorSet0.m_28), in.m_32, spvDescriptorSet1.m_53, spvDescriptorSet1.m_53Smplr).xyz, float3(0.0), float3(1.0)) * 255.0) * 0.0039215688593685626983642578125) * 1.0, float3(0.0), float3(1.0)), fast::clamp((round(fast::clamp(_91((*spvDescriptorSet0.m_28), in.m_33, spvDescriptorSet1.m_54, spvDescriptorSet1.m_54Smplr).w, 0.0, 1.0) * 255.0) * 0.0039215688593685626983642578125) * 1.0, 0.0, 1.0));
    float _501 = float4(fast::clamp((round(fast::clamp(mix(float3(1.0) - _149.xyz, _463.xyz, _91((*spvDescriptorSet0.m_28), in.m_33, spvDescriptorSet1.m_54, spvDescriptorSet1.m_54Smplr).xyz), float3(0.0), float3(1.0)) * 255.0) * 0.0039215688593685626983642578125) * 2.0, float3(0.0), float3(1.0)), fast::clamp((round(fast::clamp(mix(fast::clamp((((float4(0.0, 0.0, 0.0, 1.0) + float4(((((*spvDescriptorSet0.m_28)._m24[0]._m2 * _234) + (*spvDescriptorSet0.m_28)._m24[0]._m3) * _285) * _260, 0.0)) + float4(((((*spvDescriptorSet0.m_28)._m24[1]._m2 * _322) + (*spvDescriptorSet0.m_28)._m24[1]._m3) * 1.0) * _343, 0.0)) + float4(((((*spvDescriptorSet0.m_28)._m24[2]._m2 * _385) + (*spvDescriptorSet0.m_28)._m24[2]._m3) * 1.0) * 1.0, 0.0)) + float4((*spvDescriptorSet0.m_28)._m23, 0.0), float4(0.0), float4(1.0)).w, _463.w, _115((*spvDescriptorSet0.m_28), in.m_34, spvDescriptorSet1.m_55, spvDescriptorSet1.m_55Smplr).w), 0.0, 1.0) * 255.0) * 0.0039215688593685626983642578125) * 1.0, 0.0, 1.0)).w;
    out.m_41 = round(float4(fast::clamp((round(fast::clamp(_115((*spvDescriptorSet0.m_28), in.m_34, spvDescriptorSet1.m_55, spvDescriptorSet1.m_55Smplr).www + (*spvDescriptorSet0.m_28)._m25[2].xyz, float3(0.0), float3(1.0)) * 255.0) * 0.0039215688593685626983642578125) * 1.0, float3(0.0), float3(1.0)), fast::clamp((round(fast::clamp(fma(_61((*spvDescriptorSet0.m_28), in.m_32, spvDescriptorSet1.m_53, spvDescriptorSet1.m_53Smplr).w, _501, _149.w), 0.0, 1.0) * 255.0) * 0.0039215688593685626983642578125) * 1.0, 0.0, 1.0)) * 255.0) * 0.0039215688593685626983642578125;
    return out;
}

