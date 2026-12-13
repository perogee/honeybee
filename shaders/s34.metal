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
};

struct main0_out
{
    float4 m_41 [[color(0)]];
};

struct main0_in
{
    float4 m_30 [[user(locn1)]];
    float2 m_32 [[user(locn2)]];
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
    float _236 = abs(dot(_209, fast::normalize(fast::normalize(in.m_39) + _226)));
    int _241 = int(fast::clamp(floor(_236 * 256.0), 0.0, 255.0));
    float4 _255 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[int(8u) >> 2][int(8u) & 3] + _241)));
    float _259 = 1.0 * fma(_255.y, fma(_236, 256.0, -float(_241)), _255.x);
    float _262 = abs(dot(_209, fast::normalize(in.m_39)));
    int _266 = int(fast::clamp(floor(_262 * 256.0), 0.0, 255.0));
    float4 _275 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[int(0u) >> 2][int(0u) & 3] + _266)));
    float _284 = abs(dot(_226, _209));
    int _288 = int(fast::clamp(floor(_284 * 256.0), 0.0, 255.0));
    float4 _297 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[int(6u) >> 2][int(6u) & 3] + _288)));
    float3 _328 = fast::normalize((*spvDescriptorSet0.m_28)._m24[1]._m4);
    float3 _332 = fast::normalize(in.m_39) + _328;
    float _334 = fast::max(dot(_328, _209), 0.0);
    float _338 = fast::max(dot(_209, fast::normalize(_332)), 0.0);
    int _342 = int(fast::clamp(floor(_338 * 256.0), 0.0, 255.0));
    float4 _351 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[int(9u) >> 2][int(9u) & 3] + _342)));
    float _355 = 1.0 * fma(_351.y, fma(_338, 256.0, -float(_342)), _351.x);
    float _363 = fast::clamp(fma((*spvDescriptorSet0.m_28)._m24[1]._m7, length((*spvDescriptorSet0.m_28)._m24[1]._m4), (*spvDescriptorSet0.m_28)._m24[1]._m6), 0.0, 1.0);
    int _368 = int(fast::clamp(floor(_363 * 256.0), 0.0, 255.0));
    float4 _377 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[17 >> 2][17 & 3] + _368)));
    float _380 = fma(_377.y, fma(_363, 256.0, -float(_368)), _377.x);
    float _381 = dot(_332, _332);
    float _388 = fast::max(dot(_209, fast::normalize(in.m_39)), 0.0);
    int _392 = int(fast::clamp(floor(_388 * 256.0), 0.0, 255.0));
    float4 _401 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[int(0u) >> 2][int(0u) & 3] + _392)));
    float _411 = fast::max(dot(_328, _209), 0.0);
    int _415 = int(fast::clamp(floor(_411 * 256.0), 0.0, 255.0));
    float4 _424 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[int(6u) >> 2][int(6u) & 3] + _415)));
    float3 _454 = fast::normalize((*spvDescriptorSet0.m_28)._m24[2]._m4);
    float3 _458 = fast::normalize(in.m_39) + _454;
    float _460 = fast::max(dot(_454, _209), 0.0);
    float _464 = fast::max(dot(_209, fast::normalize(_458)), 0.0);
    int _468 = int(fast::clamp(floor(_464 * 256.0), 0.0, 255.0));
    float4 _477 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[int(10u) >> 2][int(10u) & 3] + _468)));
    float _481 = 1.0 * fma(_477.y, fma(_464, 256.0, -float(_468)), _477.x);
    float _482 = dot(_458, _458);
    float _486 = (_482 == 0.0) ? 0.0 : fast::min(_460 / _482, 1.0);
    float _489 = fast::max(dot(_209, fast::normalize(in.m_39)), 0.0);
    int _493 = int(fast::clamp(floor(_489 * 256.0), 0.0, 255.0));
    float4 _502 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[int(0u) >> 2][int(0u) & 3] + _493)));
    float _512 = fast::max(dot(_454, _209), 0.0);
    int _516 = int(fast::clamp(floor(_512 * 256.0), 0.0, 255.0));
    float4 _525 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[int(6u) >> 2][int(6u) & 3] + _516)));
    float4 _552 = ((float4(0.0, 0.0, 0.0, 1.0) + float4((((((*spvDescriptorSet0.m_28)._m24[0]._m0 * (1.0 * fma(_275.y, fma(_262, 256.0, -float(_266)), _275.x))) + ((float3(1.0 * fma(_297.y, fma(_284, 256.0, -float(_288)), _297.x)) * 1.0) * (*spvDescriptorSet0.m_28)._m24[0]._m1)) * 1.0) * 1.0) * _259, 0.0)) + float4(((((((*spvDescriptorSet0.m_28)._m24[1]._m0 * (1.0 * fma(_401.y, fma(_388, 256.0, -float(_392)), _401.x))) * ((_381 == 0.0) ? 0.0 : fast::min(_334 / _381, 1.0))) + ((float3(1.0 * fma(_424.y, fma(_411, 256.0, -float(_415)), _424.x)) * 1.0) * (*spvDescriptorSet0.m_28)._m24[1]._m1)) * 1.0) * _380) * _355, 0.0)) + float4(((((((*spvDescriptorSet0.m_28)._m24[2]._m0 * (1.0 * fma(_502.y, fma(_489, 256.0, -float(_493)), _502.x))) * _486) + (((float3(1.0 * fma(_525.y, fma(_512, 256.0, -float(_516)), _525.x)) * 1.0) * (*spvDescriptorSet0.m_28)._m24[2]._m1) * _486)) * 1.0) * 1.0) * _481, 0.0);
    float3 _555 = (*spvDescriptorSet0.m_28)._m24[3]._m4 + in.m_39;
    float3 _557 = fast::normalize(_555);
    float3 _561 = fast::normalize(in.m_39) + _557;
    float _563 = fast::max(dot(_557, _209), 0.0);
    float _567 = fast::max(dot(_209, fast::normalize(_561)), 0.0);
    int _571 = int(fast::clamp(floor(_567 * 256.0), 0.0, 255.0));
    float4 _580 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[int(11u) >> 2][int(11u) & 3] + _571)));
    float _584 = 1.0 * fma(_580.y, fma(_567, 256.0, -float(_571)), _580.x);
    float _590 = fast::clamp(fma((*spvDescriptorSet0.m_28)._m24[3]._m7, length(_555), (*spvDescriptorSet0.m_28)._m24[3]._m6), 0.0, 1.0);
    int _595 = int(fast::clamp(floor(_590 * 256.0), 0.0, 255.0));
    float4 _604 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[19 >> 2][19 & 3] + _595)));
    float _607 = fma(_604.y, fma(_590, 256.0, -float(_595)), _604.x);
    float _608 = dot(_561, _561);
    float _615 = fast::max(dot(_209, fast::normalize(in.m_39)), 0.0);
    int _619 = int(fast::clamp(floor(_615 * 256.0), 0.0, 255.0));
    float4 _628 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[int(0u) >> 2][int(0u) & 3] + _619)));
    float _637 = fast::max(dot(_557, _209), 0.0);
    int _641 = int(fast::clamp(floor(_637 * 256.0), 0.0, 255.0));
    float4 _650 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[int(6u) >> 2][int(6u) & 3] + _641)));
    float3 _680 = (*spvDescriptorSet0.m_28)._m24[4]._m4 + in.m_39;
    float3 _682 = fast::normalize(_680);
    float _692 = abs(dot(_209, fast::normalize(fast::normalize(in.m_39) + _682)));
    int _696 = int(fast::clamp(floor(_692 * 256.0), 0.0, 255.0));
    float4 _705 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[int(12u) >> 2][int(12u) & 3] + _696)));
    float _709 = 1.0 * fma(_705.y, fma(_692, 256.0, -float(_696)), _705.x);
    float _712 = abs(dot(_209, fast::normalize(in.m_39)));
    int _716 = int(fast::clamp(floor(_712 * 256.0), 0.0, 255.0));
    float4 _725 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[int(0u) >> 2][int(0u) & 3] + _716)));
    float _734 = abs(dot(_682, _209));
    int _738 = int(fast::clamp(floor(_734 * 256.0), 0.0, 255.0));
    float4 _747 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[int(6u) >> 2][int(6u) & 3] + _738)));
    float4 _778 = (((((float4(0.0, 0.0, 0.0, 1.0) + float4(((((*spvDescriptorSet0.m_28)._m24[0]._m2 * abs(dot(_226, _209))) + (*spvDescriptorSet0.m_28)._m24[0]._m3) * 1.0) * _259, 0.0)) + float4(((((*spvDescriptorSet0.m_28)._m24[1]._m2 * _334) + (*spvDescriptorSet0.m_28)._m24[1]._m3) * _380) * _355, 0.0)) + float4(((((*spvDescriptorSet0.m_28)._m24[2]._m2 * _460) + (*spvDescriptorSet0.m_28)._m24[2]._m3) * 1.0) * _481, 0.0)) + float4(((((*spvDescriptorSet0.m_28)._m24[3]._m2 * _563) + (*spvDescriptorSet0.m_28)._m24[3]._m3) * _607) * _584, 0.0)) + float4(((((*spvDescriptorSet0.m_28)._m24[4]._m2 * abs(dot(_682, _209))) + (*spvDescriptorSet0.m_28)._m24[4]._m3) * 1.0) * _709, 0.0)) + float4((*spvDescriptorSet0.m_28)._m23, 0.0);
    float4 _780 = fast::clamp((_552 + float4((((((*spvDescriptorSet0.m_28)._m24[3]._m0 * (1.0 * fma(_628.y, fma(_615, 256.0, -float(_619)), _628.x))) + (((float3(1.0 * fma(_650.y, fma(_637, 256.0, -float(_641)), _650.x)) * 1.0) * (*spvDescriptorSet0.m_28)._m24[3]._m1) * ((_608 == 0.0) ? 0.0 : fast::min(_563 / _608, 1.0)))) * 1.0) * _607) * _584, 0.0)) + float4((((((*spvDescriptorSet0.m_28)._m24[4]._m0 * (1.0 * fma(_725.y, fma(_712, 256.0, -float(_716)), _725.x))) + ((float3(1.0 * fma(_747.y, fma(_734, 256.0, -float(_738)), _747.x)) * 1.0) * (*spvDescriptorSet0.m_28)._m24[4]._m1)) * 1.0) * 1.0) * _709, 0.0), float4(0.0), float4(1.0));
    out.m_41 = round(float4(fast::clamp((round(fast::clamp(fast::min((round(in.m_30 * 255.0) * 0.0039215688593685626983642578125).www + (float3(1.0) - _61((*spvDescriptorSet0.m_28), in.m_32, spvDescriptorSet1.m_53, spvDescriptorSet1.m_53Smplr).www), float3(1.0)) * (float3(1.0) - (*spvDescriptorSet0.m_28)._m25[0].www), float3(0.0), float3(1.0)) * 255.0) * 0.0039215688593685626983642578125) * 1.0, float3(0.0), float3(1.0)), fast::clamp((round(fast::clamp((*spvDescriptorSet0.m_28)._m25[0].w + _780.w, 0.0, 1.0) * 255.0) * 0.0039215688593685626983642578125) * 1.0, 0.0, 1.0)) * 255.0) * 0.0039215688593685626983642578125;
    return out;
}

