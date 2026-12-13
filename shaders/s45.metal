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
    float3 _232 = fast::normalize(in.m_39) + _227;
    float _234 = fast::max(dot(_227, _209), 0.0);
    float _242 = fast::clamp(fma((*spvDescriptorSet0.m_28)._m24[0]._m7, length(_225), (*spvDescriptorSet0.m_28)._m24[0]._m6), 0.0, 1.0);
    int _248 = int(fast::clamp(floor(_242 * 256.0), 0.0, 255.0));
    float4 _262 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[16 >> 2][16 & 3] + _248)));
    float _265 = fma(_262.y, fma(_242, 256.0, -float(_248)), _262.x);
    float _266 = dot(_232, _232);
    float _277 = fast::max(dot(_209, fast::normalize(in.m_39)), 0.0);
    int _281 = int(fast::clamp(floor(_277 * 256.0), 0.0, 255.0));
    float4 _290 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[int(6u) >> 2][int(6u) & 3] + _281)));
    float3 _321 = fast::normalize((*spvDescriptorSet0.m_28)._m24[1]._m4);
    float _333 = fast::clamp(fma((*spvDescriptorSet0.m_28)._m24[1]._m7, length((*spvDescriptorSet0.m_28)._m24[1]._m4), (*spvDescriptorSet0.m_28)._m24[1]._m6), 0.0, 1.0);
    int _338 = int(fast::clamp(floor(_333 * 256.0), 0.0, 255.0));
    float4 _347 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[17 >> 2][17 & 3] + _338)));
    float _350 = fma(_347.y, fma(_333, 256.0, -float(_338)), _347.x);
    float _356 = abs(dot(_209, fast::normalize(in.m_39)));
    int _360 = int(fast::clamp(floor(_356 * 256.0), 0.0, 255.0));
    float4 _369 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[int(6u) >> 2][int(6u) & 3] + _360)));
    float3 _398 = (*spvDescriptorSet0.m_28)._m24[2]._m4 + in.m_39;
    float3 _400 = fast::normalize(_398);
    float _410 = abs(dot(_209, fast::normalize(fast::normalize(in.m_39) + _400)));
    int _414 = int(fast::clamp(floor(_410 * 256.0), 0.0, 255.0));
    float4 _423 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[int(10u) >> 2][int(10u) & 3] + _414)));
    float _427 = 1.0 * fma(_423.y, fma(_410, 256.0, -float(_414)), _423.x);
    float _433 = fast::clamp(fma((*spvDescriptorSet0.m_28)._m24[2]._m7, length(_398), (*spvDescriptorSet0.m_28)._m24[2]._m6), 0.0, 1.0);
    int _437 = int(fast::clamp(floor(_433 * 256.0), 0.0, 255.0));
    float4 _446 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[18 >> 2][18 & 3] + _437)));
    float _449 = fma(_446.y, fma(_433, 256.0, -float(_437)), _446.x);
    float _455 = abs(dot(_209, fast::normalize(in.m_39)));
    int _459 = int(fast::clamp(floor(_455 * 256.0), 0.0, 255.0));
    float4 _468 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[int(6u) >> 2][int(6u) & 3] + _459)));
    float3 _497 = (*spvDescriptorSet0.m_28)._m24[3]._m4 + in.m_39;
    float3 _499 = fast::normalize(_497);
    float _511 = fast::clamp(fma((*spvDescriptorSet0.m_28)._m24[3]._m7, length(_497), (*spvDescriptorSet0.m_28)._m24[3]._m6), 0.0, 1.0);
    int _516 = int(fast::clamp(floor(_511 * 256.0), 0.0, 255.0));
    float4 _525 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[19 >> 2][19 & 3] + _516)));
    float _528 = fma(_525.y, fma(_511, 256.0, -float(_516)), _525.x);
    float _534 = fast::max(dot(_209, fast::normalize(in.m_39)), 0.0);
    int _538 = int(fast::clamp(floor(_534 * 256.0), 0.0, 255.0));
    float4 _547 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[int(6u) >> 2][int(6u) & 3] + _538)));
    float4 _573 = (((float4(0.0, 0.0, 0.0, 1.0) + float4(((((((*spvDescriptorSet0.m_28)._m24[0]._m0 * 1.0) * ((_266 == 0.0) ? 0.0 : fast::min(_234 / _266, 1.0))) + ((float3(1.0 * fma(_290.y, fma(_277, 256.0, -float(_281)), _290.x)) * 1.0) * (*spvDescriptorSet0.m_28)._m24[0]._m1)) * 1.0) * _265) * 1.0, 0.0)) + float4((((((*spvDescriptorSet0.m_28)._m24[1]._m0 * 1.0) + ((float3(1.0 * fma(_369.y, fma(_356, 256.0, -float(_360)), _369.x)) * 1.0) * (*spvDescriptorSet0.m_28)._m24[1]._m1)) * 1.0) * _350) * 1.0, 0.0)) + float4((((((*spvDescriptorSet0.m_28)._m24[2]._m0 * 1.0) + ((float3(1.0 * fma(_468.y, fma(_455, 256.0, -float(_459)), _468.x)) * 1.0) * (*spvDescriptorSet0.m_28)._m24[2]._m1)) * 1.0) * _449) * _427, 0.0)) + float4((((((*spvDescriptorSet0.m_28)._m24[3]._m0 * 1.0) + ((float3(1.0 * fma(_547.y, fma(_534, 256.0, -float(_538)), _547.x)) * 1.0) * (*spvDescriptorSet0.m_28)._m24[3]._m1)) * 1.0) * _528) * 1.0, 0.0);
    float4 _579 = fast::clamp(((((float4(0.0, 0.0, 0.0, 1.0) + float4(((((*spvDescriptorSet0.m_28)._m24[0]._m2 * _234) + (*spvDescriptorSet0.m_28)._m24[0]._m3) * _265) * 1.0, 0.0)) + float4(((((*spvDescriptorSet0.m_28)._m24[1]._m2 * abs(dot(_321, _209))) + (*spvDescriptorSet0.m_28)._m24[1]._m3) * _350) * 1.0, 0.0)) + float4(((((*spvDescriptorSet0.m_28)._m24[2]._m2 * abs(dot(_400, _209))) + (*spvDescriptorSet0.m_28)._m24[2]._m3) * _449) * _427, 0.0)) + float4(((((*spvDescriptorSet0.m_28)._m24[3]._m2 * fast::max(dot(_499, _209), 0.0)) + (*spvDescriptorSet0.m_28)._m24[3]._m3) * _528) * 1.0, 0.0)) + float4((*spvDescriptorSet0.m_28)._m23, 0.0), float4(0.0), float4(1.0));
    float4 _610 = float4(fast::clamp((round(fast::clamp(_91((*spvDescriptorSet0.m_28), in.m_33, spvDescriptorSet1.m_54, spvDescriptorSet1.m_54Smplr).xyz * fast::clamp(_573, float4(0.0), float4(1.0)).www, float3(0.0), float3(1.0)) * 255.0) * 0.0039215688593685626983642578125) * 1.0, float3(0.0), float3(1.0)), fast::clamp((round(fast::clamp(_579.w - _149.w, 0.0, 1.0) * 255.0) * 0.0039215688593685626983642578125) * 1.0, 0.0, 1.0));
    float4 _633 = float4(fast::clamp((round(fast::clamp(_610.xyz * _610.xyz, float3(0.0), float3(1.0)) * 255.0) * 0.0039215688593685626983642578125) * 2.0, float3(0.0), float3(1.0)), fast::clamp((round(fast::clamp(_61((*spvDescriptorSet0.m_28), in.m_32, spvDescriptorSet1.m_53, spvDescriptorSet1.m_53Smplr).w + _149.w, 0.0, 1.0) * 255.0) * 0.0039215688593685626983642578125) * 1.0, 0.0, 1.0));
    float _635 = gl_FragCoord.z * 128.0;
    float _638 = fast::clamp(floor(_635), 0.0, 127.0);
    float4 _645 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord((int(_638) + (*spvDescriptorSet0.m_28)._m10)));
    float3 _654 = mix((*spvDescriptorSet0.m_28)._m19, _633.xyz, float3(fast::clamp(fma(_635 - _638, _645.y, _645.x), 0.0, 1.0)));
    out.m_41 = round(float4(_654.x, _654.y, _654.z, _633.w) * 255.0) * 0.0039215688593685626983642578125;
    return out;
}

