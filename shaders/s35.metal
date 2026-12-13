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
    float3 _226 = fast::normalize((*spvDescriptorSet0.m_28)._m24[0]._m4);
    float3 _231 = fast::normalize(in.m_39) + _226;
    float _233 = fast::max(dot(_226, _209), 0.0);
    float _234 = dot(_231, _231);
    float _240 = fast::max(dot(_226, float3((*spvDescriptorSet0.m_28)._m24[0]._m5)), 0.0);
    int _245 = int(fast::clamp(floor(_240 * 256.0), 0.0, 255.0));
    float4 _259 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[int(0u) >> 2][int(0u) & 3] + _245)));
    float _270 = fast::max(dot(_209, fast::normalize(in.m_39)), 0.0);
    int _274 = int(fast::clamp(floor(_270 * 256.0), 0.0, 255.0));
    float4 _283 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[int(6u) >> 2][int(6u) & 3] + _274)));
    float3 _314 = fast::normalize((*spvDescriptorSet0.m_28)._m24[1]._m4);
    float _323 = fast::max(dot(_314, _209), 0.0);
    int _327 = int(fast::clamp(floor(_323 * 256.0), 0.0, 255.0));
    float4 _336 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[int(9u) >> 2][int(9u) & 3] + _327)));
    float _340 = 1.0 * fma(_336.y, fma(_323, 256.0, -float(_327)), _336.x);
    float _342 = fast::max(dot(_314, float3((*spvDescriptorSet0.m_28)._m24[1]._m5)), 0.0);
    int _346 = int(fast::clamp(floor(_342 * 256.0), 0.0, 255.0));
    float4 _355 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[int(0u) >> 2][int(0u) & 3] + _346)));
    float _365 = fast::max(dot(_209, fast::normalize(in.m_39)), 0.0);
    int _369 = int(fast::clamp(floor(_365 * 256.0), 0.0, 255.0));
    float4 _378 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[int(6u) >> 2][int(6u) & 3] + _369)));
    float3 _408 = fast::normalize((*spvDescriptorSet0.m_28)._m24[2]._m4);
    float3 _412 = fast::normalize(in.m_39) + _408;
    float _414 = fast::max(dot(_408, _209), 0.0);
    float _417 = fast::max(dot(_408, _209), 0.0);
    int _421 = int(fast::clamp(floor(_417 * 256.0), 0.0, 255.0));
    float4 _430 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[int(10u) >> 2][int(10u) & 3] + _421)));
    float _434 = 1.0 * fma(_430.y, fma(_417, 256.0, -float(_421)), _430.x);
    float _442 = fast::clamp(fma((*spvDescriptorSet0.m_28)._m24[2]._m7, length((*spvDescriptorSet0.m_28)._m24[2]._m4), (*spvDescriptorSet0.m_28)._m24[2]._m6), 0.0, 1.0);
    int _446 = int(fast::clamp(floor(_442 * 256.0), 0.0, 255.0));
    float4 _455 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[18 >> 2][18 & 3] + _446)));
    float _458 = fma(_455.y, fma(_442, 256.0, -float(_446)), _455.x);
    float _459 = dot(_412, _412);
    float _465 = fast::max(dot(_408, float3((*spvDescriptorSet0.m_28)._m24[2]._m5)), 0.0);
    int _469 = int(fast::clamp(floor(_465 * 256.0), 0.0, 255.0));
    float4 _478 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[int(0u) >> 2][int(0u) & 3] + _469)));
    float _489 = fast::max(dot(_209, fast::normalize(in.m_39)), 0.0);
    int _493 = int(fast::clamp(floor(_489 * 256.0), 0.0, 255.0));
    float4 _502 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[int(6u) >> 2][int(6u) & 3] + _493)));
    float4 _528 = ((float4(0.0, 0.0, 0.0, 1.0) + float4(((((((*spvDescriptorSet0.m_28)._m24[0]._m0 * (1.0 * fma(_259.y, fma(_240, 256.0, -float(_245)), _259.x))) * ((_234 == 0.0) ? 0.0 : fast::min(_233 / _234, 1.0))) + ((float3(1.0 * fma(_283.y, fma(_270, 256.0, -float(_274)), _283.x)) * 1.0) * (*spvDescriptorSet0.m_28)._m24[0]._m1)) * 1.0) * 1.0) * 1.0, 0.0)) + float4((((((*spvDescriptorSet0.m_28)._m24[1]._m0 * (1.0 * fma(_355.y, fma(_342, 256.0, -float(_346)), _355.x))) + ((float3(1.0 * fma(_378.y, fma(_365, 256.0, -float(_369)), _378.x)) * 1.0) * (*spvDescriptorSet0.m_28)._m24[1]._m1)) * 1.0) * 1.0) * _340, 0.0)) + float4(((((((*spvDescriptorSet0.m_28)._m24[2]._m0 * (1.0 * fma(_478.y, fma(_465, 256.0, -float(_469)), _478.x))) * ((_459 == 0.0) ? 0.0 : fast::min(_414 / _459, 1.0))) + ((float3(1.0 * fma(_502.y, fma(_489, 256.0, -float(_493)), _502.x)) * 1.0) * (*spvDescriptorSet0.m_28)._m24[2]._m1)) * 1.0) * _458) * _434, 0.0);
    float3 _531 = (*spvDescriptorSet0.m_28)._m24[3]._m4 + in.m_39;
    float3 _533 = fast::normalize(_531);
    float3 _537 = fast::normalize(in.m_39) + _533;
    float _539 = abs(dot(_533, _209));
    float _542 = abs(dot(_533, _209));
    int _546 = int(fast::clamp(floor(_542 * 256.0), 0.0, 255.0));
    float4 _555 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[int(11u) >> 2][int(11u) & 3] + _546)));
    float _559 = 1.0 * fma(_555.y, fma(_542, 256.0, -float(_546)), _555.x);
    float _560 = dot(_537, _537);
    float _566 = abs(dot(_533, float3((*spvDescriptorSet0.m_28)._m24[3]._m5)));
    int _570 = int(fast::clamp(floor(_566 * 256.0), 0.0, 255.0));
    float4 _579 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[int(0u) >> 2][int(0u) & 3] + _570)));
    float _589 = abs(dot(_209, fast::normalize(in.m_39)));
    int _593 = int(fast::clamp(floor(_589 * 256.0), 0.0, 255.0));
    float4 _602 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[int(6u) >> 2][int(6u) & 3] + _593)));
    float3 _632 = (*spvDescriptorSet0.m_28)._m24[4]._m4 + in.m_39;
    float3 _634 = fast::normalize(_632);
    float3 _638 = fast::normalize(in.m_39) + _634;
    float _640 = fast::max(dot(_634, _209), 0.0);
    float _643 = fast::max(dot(_634, _209), 0.0);
    int _647 = int(fast::clamp(floor(_643 * 256.0), 0.0, 255.0));
    float4 _656 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[int(12u) >> 2][int(12u) & 3] + _647)));
    float _660 = 1.0 * fma(_656.y, fma(_643, 256.0, -float(_647)), _656.x);
    float _666 = fast::clamp(fma((*spvDescriptorSet0.m_28)._m24[4]._m7, length(_632), (*spvDescriptorSet0.m_28)._m24[4]._m6), 0.0, 1.0);
    int _671 = int(fast::clamp(floor(_666 * 256.0), 0.0, 255.0));
    float4 _680 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[20 >> 2][20 & 3] + _671)));
    float _683 = fma(_680.y, fma(_666, 256.0, -float(_671)), _680.x);
    float _684 = dot(_638, _638);
    float _690 = fast::max(dot(_634, float3((*spvDescriptorSet0.m_28)._m24[4]._m5)), 0.0);
    int _694 = int(fast::clamp(floor(_690 * 256.0), 0.0, 255.0));
    float4 _703 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[int(0u) >> 2][int(0u) & 3] + _694)));
    float _713 = fast::max(dot(_209, fast::normalize(in.m_39)), 0.0);
    int _717 = int(fast::clamp(floor(_713 * 256.0), 0.0, 255.0));
    float4 _726 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[int(6u) >> 2][int(6u) & 3] + _717)));
    float3 _756 = (*spvDescriptorSet0.m_28)._m24[5]._m4 + in.m_39;
    float3 _758 = fast::normalize(_756);
    float3 _762 = fast::normalize(in.m_39) + _758;
    float _764 = fast::max(dot(_758, _209), 0.0);
    float _765 = dot(_762, _762);
    float _771 = fast::max(dot(_758, float3((*spvDescriptorSet0.m_28)._m24[5]._m5)), 0.0);
    int _775 = int(fast::clamp(floor(_771 * 256.0), 0.0, 255.0));
    float4 _784 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[int(0u) >> 2][int(0u) & 3] + _775)));
    float _794 = fast::max(dot(_209, fast::normalize(in.m_39)), 0.0);
    int _798 = int(fast::clamp(floor(_794 * 256.0), 0.0, 255.0));
    float4 _807 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[int(6u) >> 2][int(6u) & 3] + _798)));
    float4 _834 = ((_528 + float4((((((*spvDescriptorSet0.m_28)._m24[3]._m0 * (1.0 * fma(_579.y, fma(_566, 256.0, -float(_570)), _579.x))) + (((float3(1.0 * fma(_602.y, fma(_589, 256.0, -float(_593)), _602.x)) * 1.0) * (*spvDescriptorSet0.m_28)._m24[3]._m1) * ((_560 == 0.0) ? 0.0 : fast::min(_539 / _560, 1.0)))) * 1.0) * 1.0) * _559, 0.0)) + float4((((((*spvDescriptorSet0.m_28)._m24[4]._m0 * (1.0 * fma(_703.y, fma(_690, 256.0, -float(_694)), _703.x))) + (((float3(1.0 * fma(_726.y, fma(_713, 256.0, -float(_717)), _726.x)) * 1.0) * (*spvDescriptorSet0.m_28)._m24[4]._m1) * ((_684 == 0.0) ? 0.0 : fast::min(_640 / _684, 1.0)))) * 1.0) * _683) * _660, 0.0)) + float4((((((*spvDescriptorSet0.m_28)._m24[5]._m0 * (1.0 * fma(_784.y, fma(_771, 256.0, -float(_775)), _784.x))) + (((float3(1.0 * fma(_807.y, fma(_794, 256.0, -float(_798)), _807.x)) * 1.0) * (*spvDescriptorSet0.m_28)._m24[5]._m1) * ((_765 == 0.0) ? 0.0 : fast::min(_764 / _765, 1.0)))) * 1.0) * 1.0) * 1.0, 0.0);
    float4 _839 = ((((((float4(0.0, 0.0, 0.0, 1.0) + float4(((((*spvDescriptorSet0.m_28)._m24[0]._m2 * _233) + (*spvDescriptorSet0.m_28)._m24[0]._m3) * 1.0) * 1.0, 0.0)) + float4(((((*spvDescriptorSet0.m_28)._m24[1]._m2 * fast::max(dot(_314, _209), 0.0)) + (*spvDescriptorSet0.m_28)._m24[1]._m3) * 1.0) * _340, 0.0)) + float4(((((*spvDescriptorSet0.m_28)._m24[2]._m2 * _414) + (*spvDescriptorSet0.m_28)._m24[2]._m3) * _458) * _434, 0.0)) + float4(((((*spvDescriptorSet0.m_28)._m24[3]._m2 * _539) + (*spvDescriptorSet0.m_28)._m24[3]._m3) * 1.0) * _559, 0.0)) + float4(((((*spvDescriptorSet0.m_28)._m24[4]._m2 * _640) + (*spvDescriptorSet0.m_28)._m24[4]._m3) * _683) * _660, 0.0)) + float4(((((*spvDescriptorSet0.m_28)._m24[5]._m2 * _764) + (*spvDescriptorSet0.m_28)._m24[5]._m3) * 1.0) * 1.0, 0.0)) + float4((*spvDescriptorSet0.m_28)._m23, 0.0);
    float4 _841 = fast::clamp(_834, float4(0.0), float4(1.0));
    float4 _902 = float4(fast::clamp((round(fast::clamp(float4(fast::clamp((round(fast::clamp(_115((*spvDescriptorSet0.m_28), in.m_34, spvDescriptorSet1.m_55, spvDescriptorSet1.m_55Smplr).xyz + _841.xyz, float3(0.0), float3(1.0)) * 255.0) * 0.0039215688593685626983642578125) * 2.0, float3(0.0), float3(1.0)), fast::clamp((round(fast::clamp((_841.w + _115((*spvDescriptorSet0.m_28), in.m_34, spvDescriptorSet1.m_55, spvDescriptorSet1.m_55Smplr).w) - 0.5, 0.0, 1.0) * 255.0) * 0.0039215688593685626983642578125) * 1.0, 0.0, 1.0)).xyz, float3(0.0), float3(1.0)) * 255.0) * 0.0039215688593685626983642578125) * 1.0, float3(0.0), float3(1.0)), fast::clamp((round(fast::clamp(_841.w - _115((*spvDescriptorSet0.m_28), in.m_34, spvDescriptorSet1.m_55, spvDescriptorSet1.m_55Smplr).w, 0.0, 1.0) * 255.0) * 0.0039215688593685626983642578125) * 1.0, 0.0, 1.0));
    out.m_41 = round(float4(fast::clamp((round(fast::clamp(_149.www * _91((*spvDescriptorSet0.m_28), in.m_33, spvDescriptorSet1.m_54, spvDescriptorSet1.m_54Smplr).xyz, float3(0.0), float3(1.0)) * 255.0) * 0.0039215688593685626983642578125) * 1.0, float3(0.0), float3(1.0)), fast::clamp((round(fast::clamp(fast::min(_61((*spvDescriptorSet0.m_28), in.m_32, spvDescriptorSet1.m_53, spvDescriptorSet1.m_53Smplr).w + _841.w, 1.0) * float4(fast::clamp((round(fast::clamp(((float3(1.0) - _902.www) + fast::clamp(_839, float4(0.0), float4(1.0)).xyz) - float3(0.5), float3(0.0), float3(1.0)) * 255.0) * 0.0039215688593685626983642578125) * 1.0, float3(0.0), float3(1.0)), fast::clamp((round(fast::clamp(_115((*spvDescriptorSet0.m_28), in.m_34, spvDescriptorSet1.m_55, spvDescriptorSet1.m_55Smplr).w * _902.w, 0.0, 1.0) * 255.0) * 0.0039215688593685626983642578125) * 1.0, 0.0, 1.0)).w, 0.0, 1.0) * 255.0) * 0.0039215688593685626983642578125) * 1.0, 0.0, 1.0)) * 255.0) * 0.0039215688593685626983642578125;
    return out;
}

