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

static inline __attribute__((always_inline))
float4 _91(constant _26& _28, thread float2& _33, texture2d<float> _54, sampler _54Smplr)
{
    float2 _100 = _33 * float2(int2(_54.get_width(), _54.get_height()));
    float2 _105 = fast::max(abs(dfdx(_100)), abs(dfdy(_100)));
    return _54.sample(_54Smplr, _33, level(log2(fast::max(_105.x, _105.y)) + _28._m27.y));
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
    float3 _226 = fast::normalize((*spvDescriptorSet0.m_28)._m24[0]._m4);
    float _236 = fast::max(dot(_209, fast::normalize(fast::normalize(in.m_39) + _226)), 0.0);
    int _241 = int(fast::clamp(floor(_236 * 256.0), 0.0, 255.0));
    float4 _255 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[int(0u) >> 2][int(0u) & 3] + _241)));
    float _265 = fast::max(dot(_209, fast::normalize(in.m_39)), 0.0);
    int _269 = int(fast::clamp(floor(_265 * 256.0), 0.0, 255.0));
    float4 _278 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[int(6u) >> 2][int(6u) & 3] + _269)));
    float3 _308 = (*spvDescriptorSet0.m_28)._m24[1]._m4 + in.m_39;
    float3 _310 = fast::normalize(_308);
    float3 _314 = fast::normalize(in.m_39) + _310;
    float _316 = fast::max(dot(_310, _209), 0.0);
    float _324 = fast::clamp(fma((*spvDescriptorSet0.m_28)._m24[1]._m7, length(_308), (*spvDescriptorSet0.m_28)._m24[1]._m6), 0.0, 1.0);
    int _329 = int(fast::clamp(floor(_324 * 256.0), 0.0, 255.0));
    float4 _338 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[17 >> 2][17 & 3] + _329)));
    float _341 = fma(_338.y, fma(_324, 256.0, -float(_329)), _338.x);
    float _342 = dot(_314, _314);
    float _349 = fast::max(dot(_209, fast::normalize(_314)), 0.0);
    int _353 = int(fast::clamp(floor(_349 * 256.0), 0.0, 255.0));
    float4 _362 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[int(0u) >> 2][int(0u) & 3] + _353)));
    float _372 = fast::max(dot(_209, fast::normalize(in.m_39)), 0.0);
    int _376 = int(fast::clamp(floor(_372 * 256.0), 0.0, 255.0));
    float4 _385 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[int(6u) >> 2][int(6u) & 3] + _376)));
    float3 _415 = (*spvDescriptorSet0.m_28)._m24[2]._m4 + in.m_39;
    float3 _417 = fast::normalize(_415);
    float3 _421 = fast::normalize(in.m_39) + _417;
    float _423 = fast::max(dot(_417, _209), 0.0);
    float _427 = fast::max(dot(_209, fast::normalize(_421)), 0.0);
    int _431 = int(fast::clamp(floor(_427 * 256.0), 0.0, 255.0));
    float4 _440 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[int(10u) >> 2][int(10u) & 3] + _431)));
    float _444 = 1.0 * fma(_440.y, fma(_427, 256.0, -float(_431)), _440.x);
    float _445 = dot(_421, _421);
    float _452 = fast::max(dot(_209, fast::normalize(_421)), 0.0);
    int _456 = int(fast::clamp(floor(_452 * 256.0), 0.0, 255.0));
    float4 _465 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[int(0u) >> 2][int(0u) & 3] + _456)));
    float _476 = fast::max(dot(_209, fast::normalize(in.m_39)), 0.0);
    int _480 = int(fast::clamp(floor(_476 * 256.0), 0.0, 255.0));
    float4 _489 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[int(6u) >> 2][int(6u) & 3] + _480)));
    float4 _515 = ((float4(0.0, 0.0, 0.0, 1.0) + float4((((((*spvDescriptorSet0.m_28)._m24[0]._m0 * (1.0 * fma(_255.y, fma(_236, 256.0, -float(_241)), _255.x))) + ((float3(1.0 * fma(_278.y, fma(_265, 256.0, -float(_269)), _278.x)) * 1.0) * (*spvDescriptorSet0.m_28)._m24[0]._m1)) * 1.0) * 1.0) * 1.0, 0.0)) + float4((((((*spvDescriptorSet0.m_28)._m24[1]._m0 * (1.0 * fma(_362.y, fma(_349, 256.0, -float(_353)), _362.x))) + (((float3(1.0 * fma(_385.y, fma(_372, 256.0, -float(_376)), _385.x)) * 1.0) * (*spvDescriptorSet0.m_28)._m24[1]._m1) * ((_342 == 0.0) ? 0.0 : fast::min(_316 / _342, 1.0)))) * 1.0) * _341) * 1.0, 0.0)) + float4(((((((*spvDescriptorSet0.m_28)._m24[2]._m0 * (1.0 * fma(_465.y, fma(_452, 256.0, -float(_456)), _465.x))) * ((_445 == 0.0) ? 0.0 : fast::min(_423 / _445, 1.0))) + ((float3(1.0 * fma(_489.y, fma(_476, 256.0, -float(_480)), _489.x)) * 1.0) * (*spvDescriptorSet0.m_28)._m24[2]._m1)) * 1.0) * 1.0) * _444, 0.0);
    float3 _518 = (*spvDescriptorSet0.m_28)._m24[3]._m4 + in.m_39;
    float3 _520 = fast::normalize(_518);
    float3 _524 = fast::normalize(in.m_39) + _520;
    float _526 = fast::max(dot(_520, _209), 0.0);
    float _527 = dot(_524, _524);
    float _531 = (_527 == 0.0) ? 0.0 : fast::min(_526 / _527, 1.0);
    float _534 = fast::max(dot(_209, fast::normalize(_524)), 0.0);
    int _538 = int(fast::clamp(floor(_534 * 256.0), 0.0, 255.0));
    float4 _547 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[int(0u) >> 2][int(0u) & 3] + _538)));
    float _558 = fast::max(dot(_209, fast::normalize(in.m_39)), 0.0);
    int _562 = int(fast::clamp(floor(_558 * 256.0), 0.0, 255.0));
    float4 _571 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[int(6u) >> 2][int(6u) & 3] + _562)));
    float4 _605 = fast::clamp(_515 + float4(((((((*spvDescriptorSet0.m_28)._m24[3]._m0 * (1.0 * fma(_547.y, fma(_534, 256.0, -float(_538)), _547.x))) * _531) + (((float3(1.0 * fma(_571.y, fma(_558, 256.0, -float(_562)), _571.x)) * 1.0) * (*spvDescriptorSet0.m_28)._m24[3]._m1) * _531)) * 1.0) * 1.0) * 1.0, 0.0), float4(0.0), float4(1.0));
    float _659 = round(fast::clamp(mix((round(in.m_30 * 255.0) * 0.0039215688593685626983642578125).w, _115((*spvDescriptorSet0.m_28), in.m_34, spvDescriptorSet1.m_55, spvDescriptorSet1.m_55Smplr).w, fast::clamp(((((float4(0.0, 0.0, 0.0, 1.0) + float4(((((*spvDescriptorSet0.m_28)._m24[0]._m2 * fast::max(dot(_226, _209), 0.0)) + (*spvDescriptorSet0.m_28)._m24[0]._m3) * 1.0) * 1.0, 0.0)) + float4(((((*spvDescriptorSet0.m_28)._m24[1]._m2 * _316) + (*spvDescriptorSet0.m_28)._m24[1]._m3) * _341) * 1.0, 0.0)) + float4(((((*spvDescriptorSet0.m_28)._m24[2]._m2 * _423) + (*spvDescriptorSet0.m_28)._m24[2]._m3) * 1.0) * _444, 0.0)) + float4(((((*spvDescriptorSet0.m_28)._m24[3]._m2 * _526) + (*spvDescriptorSet0.m_28)._m24[3]._m3) * 1.0) * 1.0, 0.0)) + float4((*spvDescriptorSet0.m_28)._m23, 0.0), float4(0.0), float4(1.0)).w), 0.0, 1.0) * 255.0);
    float4 _665 = float4(fast::clamp((round(fast::clamp(_91((*spvDescriptorSet0.m_28), in.m_33, spvDescriptorSet1.m_54, spvDescriptorSet1.m_54Smplr).xyz - (float3(1.0) - float4(fast::clamp((round(fast::clamp(_61((*spvDescriptorSet0.m_28), in.m_32, spvDescriptorSet1.m_53, spvDescriptorSet1.m_53Smplr).www + (float3(1.0) - _115((*spvDescriptorSet0.m_28), in.m_34, spvDescriptorSet1.m_55, spvDescriptorSet1.m_55Smplr).xyz), float3(0.0), float3(1.0)) * 255.0) * 0.0039215688593685626983642578125) * 1.0, float3(0.0), float3(1.0)), fast::clamp((round(fast::clamp((_605.w + _61((*spvDescriptorSet0.m_28), in.m_32, spvDescriptorSet1.m_53, spvDescriptorSet1.m_53Smplr).w) - 0.5, 0.0, 1.0) * 255.0) * 0.0039215688593685626983642578125) * 1.0, 0.0, 1.0)).xyz), float3(0.0), float3(1.0)) * 255.0) * 0.0039215688593685626983642578125) * 2.0, float3(0.0), float3(1.0)), fast::clamp((_659 * 0.0039215688593685626983642578125) * 1.0, 0.0, 1.0));
    float4 _689 = float4(fast::clamp((round(fast::clamp(fast::min(_665.xyz + (float3(1.0) - _605.xyz), float3(1.0)) * _665.www, float3(0.0), float3(1.0)) * 255.0) * 0.0039215688593685626983642578125) * 1.0, float3(0.0), float3(1.0)), fast::clamp((round(fast::clamp(_605.w * _605.w, 0.0, 1.0) * 255.0) * 0.0039215688593685626983642578125) * 1.0, 0.0, 1.0));
    if (int(_689.w * 255.0) <= (*spvDescriptorSet0.m_28)._m1)
    {
        discard_fragment();
    }
    out.m_41 = round(_689 * 255.0) * 0.0039215688593685626983642578125;
    return out;
}

