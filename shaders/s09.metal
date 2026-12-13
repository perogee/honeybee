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
    float _235 = dot(_232, _232);
    float _242 = fast::max(dot(_209, fast::normalize(in.m_39)), 0.0);
    int _247 = int(fast::clamp(floor(_242 * 256.0), 0.0, 255.0));
    float4 _261 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[int(0u) >> 2][int(0u) & 3] + _247)));
    float _271 = fast::max(dot(_209, fast::normalize(_232)), 0.0);
    int _275 = int(fast::clamp(floor(_271 * 256.0), 0.0, 255.0));
    float4 _284 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[int(6u) >> 2][int(6u) & 3] + _275)));
    float3 _315 = (*spvDescriptorSet0.m_28)._m24[1]._m4 + in.m_39;
    float3 _317 = fast::normalize(_315);
    float3 _321 = fast::normalize(in.m_39) + _317;
    float _323 = fast::max(dot(_317, _209), 0.0);
    float _326 = fast::max(dot(_317, float3((*spvDescriptorSet0.m_28)._m24[1]._m5)), 0.0);
    int _330 = int(fast::clamp(floor(_326 * 256.0), 0.0, 255.0));
    float4 _339 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[int(9u) >> 2][int(9u) & 3] + _330)));
    float _343 = 1.0 * fma(_339.y, fma(_326, 256.0, -float(_330)), _339.x);
    float _351 = fast::clamp(fma((*spvDescriptorSet0.m_28)._m24[1]._m7, length(_315), (*spvDescriptorSet0.m_28)._m24[1]._m6), 0.0, 1.0);
    int _356 = int(fast::clamp(floor(_351 * 256.0), 0.0, 255.0));
    float4 _365 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[17 >> 2][17 & 3] + _356)));
    float _368 = fma(_365.y, fma(_351, 256.0, -float(_356)), _365.x);
    float _369 = dot(_321, _321);
    float _376 = fast::max(dot(_209, fast::normalize(in.m_39)), 0.0);
    int _380 = int(fast::clamp(floor(_376 * 256.0), 0.0, 255.0));
    float4 _389 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[int(0u) >> 2][int(0u) & 3] + _380)));
    float _400 = fast::max(dot(_209, fast::normalize(_321)), 0.0);
    int _404 = int(fast::clamp(floor(_400 * 256.0), 0.0, 255.0));
    float4 _413 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[int(6u) >> 2][int(6u) & 3] + _404)));
    float3 _442 = (*spvDescriptorSet0.m_28)._m24[2]._m4 + in.m_39;
    float3 _444 = fast::normalize(_442);
    float _453 = abs(dot(_444, float3((*spvDescriptorSet0.m_28)._m24[2]._m5)));
    int _457 = int(fast::clamp(floor(_453 * 256.0), 0.0, 255.0));
    float4 _466 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[int(10u) >> 2][int(10u) & 3] + _457)));
    float _470 = 1.0 * fma(_466.y, fma(_453, 256.0, -float(_457)), _466.x);
    float _473 = abs(dot(_209, fast::normalize(in.m_39)));
    int _477 = int(fast::clamp(floor(_473 * 256.0), 0.0, 255.0));
    float4 _486 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[int(0u) >> 2][int(0u) & 3] + _477)));
    float _496 = abs(dot(_209, fast::normalize(fast::normalize(in.m_39) + _444)));
    int _500 = int(fast::clamp(floor(_496 * 256.0), 0.0, 255.0));
    float4 _509 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[int(6u) >> 2][int(6u) & 3] + _500)));
    float4 _535 = ((float4(0.0, 0.0, 0.0, 1.0) + float4((((((*spvDescriptorSet0.m_28)._m24[0]._m0 * (1.0 * fma(_261.y, fma(_242, 256.0, -float(_247)), _261.x))) + (((float3(1.0 * fma(_284.y, fma(_271, 256.0, -float(_275)), _284.x)) * 1.0) * (*spvDescriptorSet0.m_28)._m24[0]._m1) * ((_235 == 0.0) ? 0.0 : fast::min(_234 / _235, 1.0)))) * 1.0) * 1.0) * 1.0, 0.0)) + float4(((((((*spvDescriptorSet0.m_28)._m24[1]._m0 * (1.0 * fma(_389.y, fma(_376, 256.0, -float(_380)), _389.x))) * ((_369 == 0.0) ? 0.0 : fast::min(_323 / _369, 1.0))) + ((float3(1.0 * fma(_413.y, fma(_400, 256.0, -float(_404)), _413.x)) * 1.0) * (*spvDescriptorSet0.m_28)._m24[1]._m1)) * 1.0) * _368) * _343, 0.0)) + float4((((((*spvDescriptorSet0.m_28)._m24[2]._m0 * (1.0 * fma(_486.y, fma(_473, 256.0, -float(_477)), _486.x))) + ((float3(1.0 * fma(_509.y, fma(_496, 256.0, -float(_500)), _509.x)) * 1.0) * (*spvDescriptorSet0.m_28)._m24[2]._m1)) * 1.0) * 1.0) * _470, 0.0);
    float3 _539 = fast::normalize((*spvDescriptorSet0.m_28)._m24[3]._m4);
    float3 _543 = fast::normalize(in.m_39) + _539;
    float _545 = fast::max(dot(_539, _209), 0.0);
    float _551 = fast::clamp(fma((*spvDescriptorSet0.m_28)._m24[3]._m7, length((*spvDescriptorSet0.m_28)._m24[3]._m4), (*spvDescriptorSet0.m_28)._m24[3]._m6), 0.0, 1.0);
    int _556 = int(fast::clamp(floor(_551 * 256.0), 0.0, 255.0));
    float4 _565 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[19 >> 2][19 & 3] + _556)));
    float _568 = fma(_565.y, fma(_551, 256.0, -float(_556)), _565.x);
    float _569 = dot(_543, _543);
    float _576 = fast::max(dot(_209, fast::normalize(in.m_39)), 0.0);
    int _580 = int(fast::clamp(floor(_576 * 256.0), 0.0, 255.0));
    float4 _589 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[int(0u) >> 2][int(0u) & 3] + _580)));
    float _600 = fast::max(dot(_209, fast::normalize(_543)), 0.0);
    int _604 = int(fast::clamp(floor(_600 * 256.0), 0.0, 255.0));
    float4 _613 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[int(6u) >> 2][int(6u) & 3] + _604)));
    float4 _645 = fast::clamp(((((float4(0.0, 0.0, 0.0, 1.0) + float4(((((*spvDescriptorSet0.m_28)._m24[0]._m2 * _234) + (*spvDescriptorSet0.m_28)._m24[0]._m3) * 1.0) * 1.0, 0.0)) + float4(((((*spvDescriptorSet0.m_28)._m24[1]._m2 * _323) + (*spvDescriptorSet0.m_28)._m24[1]._m3) * _368) * _343, 0.0)) + float4(((((*spvDescriptorSet0.m_28)._m24[2]._m2 * abs(dot(_444, _209))) + (*spvDescriptorSet0.m_28)._m24[2]._m3) * 1.0) * _470, 0.0)) + float4(((((*spvDescriptorSet0.m_28)._m24[3]._m2 * _545) + (*spvDescriptorSet0.m_28)._m24[3]._m3) * _568) * 1.0, 0.0)) + float4((*spvDescriptorSet0.m_28)._m23, 0.0), float4(0.0), float4(1.0));
    float4 _646 = fast::clamp(_535 + float4(((((((*spvDescriptorSet0.m_28)._m24[3]._m0 * (1.0 * fma(_589.y, fma(_576, 256.0, -float(_580)), _589.x))) * ((_569 == 0.0) ? 0.0 : fast::min(_545 / _569, 1.0))) + ((float3(1.0 * fma(_613.y, fma(_600, 256.0, -float(_604)), _613.x)) * 1.0) * (*spvDescriptorSet0.m_28)._m24[3]._m1)) * 1.0) * _568) * 1.0, 0.0), float4(0.0), float4(1.0));
    float4 _737 = float4(fast::clamp((round(fast::clamp((float3(1.0) - _646.xyz) - _646.xyz, float3(0.0), float3(1.0)) * 255.0) * 0.0039215688593685626983642578125) * 1.0, float3(0.0), float3(1.0)), fast::clamp((round(fast::clamp(float4(fast::clamp((round(fast::clamp(_646.xyz * (float3(1.0) - (*spvDescriptorSet0.m_28)._m25[1].xyz), float3(0.0), float3(1.0)) * 255.0) * 0.0039215688593685626983642578125) * 1.0, float3(0.0), float3(1.0)), fast::clamp((round(fast::clamp(_645.w * _149.w, 0.0, 1.0) * 255.0) * 0.0039215688593685626983642578125) * 1.0, 0.0, 1.0)).w - _645.w, 0.0, 1.0) * 255.0) * 0.0039215688593685626983642578125) * 1.0, 0.0, 1.0));
    float4 _760 = float4(fast::clamp((round(fast::clamp(_737.xyz + _646.xyz, float3(0.0), float3(1.0)) * 255.0) * 0.0039215688593685626983642578125) * 2.0, float3(0.0), float3(1.0)), fast::clamp((round(fast::clamp(_645.w - _737.w, 0.0, 1.0) * 255.0) * 0.0039215688593685626983642578125) * 1.0, 0.0, 1.0));
    float _762 = gl_FragCoord.z * 128.0;
    float _765 = fast::clamp(floor(_762), 0.0, 127.0);
    float4 _772 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord((int(_765) + (*spvDescriptorSet0.m_28)._m10)));
    float3 _781 = mix((*spvDescriptorSet0.m_28)._m19, _760.xyz, float3(fast::clamp(fma(_762 - _765, _772.y, _772.x), 0.0, 1.0)));
    out.m_41 = round(float4(_781.x, _781.y, _781.z, _760.w) * 255.0) * 0.0039215688593685626983642578125;
    return out;
}

