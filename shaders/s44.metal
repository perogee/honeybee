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
float4 _91(constant _26& _28, thread float2& _33, texture2d<float> _54, sampler _54Smplr)
{
    float2 _100 = _33 * float2(int2(_54.get_width(), _54.get_height()));
    float2 _105 = fast::max(abs(dfdx(_100)), abs(dfdy(_100)));
    return _54.sample(_54Smplr, _33, level(log2(fast::max(_105.x, _105.y)) + _28._m27.y));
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
    float3 _226 = fast::normalize((*spvDescriptorSet0.m_28)._m24[0]._m4);
    float3 _231 = fast::normalize(in.m_39) + _226;
    float _233 = fast::max(dot(_226, _209), 0.0);
    float _236 = fast::max(dot(_209, fast::normalize(in.m_39)), 0.0);
    int _241 = int(fast::clamp(floor(_236 * 256.0), 0.0, 255.0));
    float4 _255 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[int(8u) >> 2][int(8u) & 3] + _241)));
    float _259 = 1.0 * fma(_255.y, fma(_236, 256.0, -float(_241)), _255.x);
    float _260 = dot(_231, _231);
    float3 _295 = fast::normalize((*spvDescriptorSet0.m_28)._m24[1]._m4);
    float _305 = abs(dot(_209, fast::normalize(in.m_39)));
    int _309 = int(fast::clamp(floor(_305 * 256.0), 0.0, 255.0));
    float4 _318 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[int(9u) >> 2][int(9u) & 3] + _309)));
    float _322 = 1.0 * fma(_318.y, fma(_305, 256.0, -float(_309)), _318.x);
    float _330 = fast::clamp(fma((*spvDescriptorSet0.m_28)._m24[1]._m7, length((*spvDescriptorSet0.m_28)._m24[1]._m4), (*spvDescriptorSet0.m_28)._m24[1]._m6), 0.0, 1.0);
    int _335 = int(fast::clamp(floor(_330 * 256.0), 0.0, 255.0));
    float4 _344 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[17 >> 2][17 & 3] + _335)));
    float _347 = fma(_344.y, fma(_330, 256.0, -float(_335)), _344.x);
    float3 _375 = (*spvDescriptorSet0.m_28)._m24[2]._m4 + in.m_39;
    float3 _377 = fast::normalize(_375);
    float3 _381 = fast::normalize(in.m_39) + _377;
    float _383 = fast::max(dot(_377, _209), 0.0);
    float _387 = fast::max(dot(_209, fast::normalize(in.m_39)), 0.0);
    int _391 = int(fast::clamp(floor(_387 * 256.0), 0.0, 255.0));
    float4 _400 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[int(10u) >> 2][int(10u) & 3] + _391)));
    float _404 = 1.0 * fma(_400.y, fma(_387, 256.0, -float(_391)), _400.x);
    float _410 = fast::clamp(fma((*spvDescriptorSet0.m_28)._m24[2]._m7, length(_375), (*spvDescriptorSet0.m_28)._m24[2]._m6), 0.0, 1.0);
    int _414 = int(fast::clamp(floor(_410 * 256.0), 0.0, 255.0));
    float4 _423 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[18 >> 2][18 & 3] + _414)));
    float _426 = fma(_423.y, fma(_410, 256.0, -float(_414)), _423.x);
    float _427 = dot(_381, _381);
    float3 _461 = fast::normalize((*spvDescriptorSet0.m_28)._m24[3]._m4);
    float3 _465 = fast::normalize(in.m_39) + _461;
    float _467 = abs(dot(_461, _209));
    float _471 = abs(dot(_209, fast::normalize(in.m_39)));
    int _475 = int(fast::clamp(floor(_471 * 256.0), 0.0, 255.0));
    float4 _484 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[int(11u) >> 2][int(11u) & 3] + _475)));
    float _488 = 1.0 * fma(_484.y, fma(_471, 256.0, -float(_475)), _484.x);
    float _494 = fast::clamp(fma((*spvDescriptorSet0.m_28)._m24[3]._m7, length((*spvDescriptorSet0.m_28)._m24[3]._m4), (*spvDescriptorSet0.m_28)._m24[3]._m6), 0.0, 1.0);
    int _499 = int(fast::clamp(floor(_494 * 256.0), 0.0, 255.0));
    float4 _508 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[19 >> 2][19 & 3] + _499)));
    float _511 = fma(_508.y, fma(_494, 256.0, -float(_499)), _508.x);
    float _512 = dot(_465, _465);
    float4 _549 = fast::clamp((((float4(0.0, 0.0, 0.0, 1.0) + float4((((((*spvDescriptorSet0.m_28)._m24[0]._m0 * 1.0) + (((float3(1.0) * 1.0) * (*spvDescriptorSet0.m_28)._m24[0]._m1) * ((_260 == 0.0) ? 0.0 : fast::min(_233 / _260, 1.0)))) * 1.0) * 1.0) * _259, 0.0)) + float4((((((*spvDescriptorSet0.m_28)._m24[1]._m0 * 1.0) + ((float3(1.0) * 1.0) * (*spvDescriptorSet0.m_28)._m24[1]._m1)) * 1.0) * _347) * _322, 0.0)) + float4((((((*spvDescriptorSet0.m_28)._m24[2]._m0 * 1.0) + (((float3(1.0) * 1.0) * (*spvDescriptorSet0.m_28)._m24[2]._m1) * ((_427 == 0.0) ? 0.0 : fast::min(_383 / _427, 1.0)))) * 1.0) * _426) * _404, 0.0)) + float4(((((((*spvDescriptorSet0.m_28)._m24[3]._m0 * 1.0) * ((_512 == 0.0) ? 0.0 : fast::min(_467 / _512, 1.0))) + ((float3(1.0) * 1.0) * (*spvDescriptorSet0.m_28)._m24[3]._m1)) * 1.0) * _511) * _488, 0.0), float4(0.0), float4(1.0));
    float4 _584 = float4(fast::clamp((round(fast::clamp((_61((*spvDescriptorSet0.m_28), in.m_32, spvDescriptorSet1.m_53, spvDescriptorSet1.m_53Smplr).xyz + (float3(1.0) - _149.www)) - float3(0.5), float3(0.0), float3(1.0)) * 255.0) * 0.0039215688593685626983642578125) * 2.0, float3(0.0), float3(1.0)), fast::clamp((round(fast::clamp(_91((*spvDescriptorSet0.m_28), in.m_33, spvDescriptorSet1.m_54, spvDescriptorSet1.m_54Smplr).w + _549.w, 0.0, 1.0) * 255.0) * 0.0039215688593685626983642578125) * 1.0, 0.0, 1.0));
    float4 _611 = float4(fast::clamp((round(fast::clamp(fast::min(_149.xyz + (*spvDescriptorSet0.m_28)._m25[1].xyz, float3(1.0)) * (float3(1.0) - _584.xyz), float3(0.0), float3(1.0)) * 255.0) * 0.0039215688593685626983642578125) * 2.0, float3(0.0), float3(1.0)), fast::clamp((round(fast::clamp(mix(_584.w, _549.w, _584.w), 0.0, 1.0) * 255.0) * 0.0039215688593685626983642578125) * 1.0, 0.0, 1.0));
    float4 _641 = _61((*spvDescriptorSet0.m_28), in.m_32, spvDescriptorSet1.m_53, spvDescriptorSet1.m_53Smplr);
    float4 _650 = _61((*spvDescriptorSet0.m_28), in.m_32, spvDescriptorSet1.m_53, spvDescriptorSet1.m_53Smplr);
    float4 _652 = _61((*spvDescriptorSet0.m_28), in.m_32, spvDescriptorSet1.m_53, spvDescriptorSet1.m_53Smplr);
    float4 _665 = float4(fast::clamp((round(fast::clamp((float3(1.0) - _549.www) + _641.xyz, float3(0.0), float3(1.0)) * 255.0) * 0.0039215688593685626983642578125) * 1.0, float3(0.0), float3(1.0)), fast::clamp((round(fast::clamp(_650.w - _652.w, 0.0, 1.0) * 255.0) * 0.0039215688593685626983642578125) * 1.0, 0.0, 1.0));
    if (int(_665.w * 255.0) <= (*spvDescriptorSet0.m_28)._m1)
    {
        discard_fragment();
    }
    float _675 = gl_FragCoord.z * 128.0;
    float _678 = fast::clamp(floor(_675), 0.0, 127.0);
    float4 _685 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord((int(_678) + (*spvDescriptorSet0.m_28)._m10)));
    float3 _694 = mix((*spvDescriptorSet0.m_28)._m19, _665.xyz, float3(fast::clamp(fma(_675 - _678, _685.y, _685.x), 0.0, 1.0)));
    out.m_41 = round(float4(_694.x, _694.y, _694.z, _665.w) * 255.0) * 0.0039215688593685626983642578125;
    return out;
}

