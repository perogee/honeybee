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
    float _236 = fast::max(dot(_227, float3((*spvDescriptorSet0.m_28)._m24[0]._m5)), 0.0);
    int _241 = int(fast::clamp(floor(_236 * 256.0), 0.0, 255.0));
    float4 _255 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[int(8u) >> 2][int(8u) & 3] + _241)));
    float _259 = 1.0 * fma(_255.y, fma(_236, 256.0, -float(_241)), _255.x);
    float _260 = dot(_232, _232);
    float _264 = (_260 == 0.0) ? 0.0 : fast::min(_234 / _260, 1.0);
    float _267 = fast::max(dot(_209, fast::normalize(in.m_39)), 0.0);
    int _271 = int(fast::clamp(floor(_267 * 256.0), 0.0, 255.0));
    float4 _280 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[int(0u) >> 2][int(0u) & 3] + _271)));
    float _291 = fast::max(dot(_209, fast::normalize(_232)), 0.0);
    int _295 = int(fast::clamp(floor(_291 * 256.0), 0.0, 255.0));
    float4 _304 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[int(6u) >> 2][int(6u) & 3] + _295)));
    float3 _336 = fast::normalize((*spvDescriptorSet0.m_28)._m24[1]._m4);
    float3 _340 = fast::normalize(in.m_39) + _336;
    float _342 = fast::max(dot(_336, _209), 0.0);
    float _345 = fast::max(dot(_336, float3((*spvDescriptorSet0.m_28)._m24[1]._m5)), 0.0);
    int _349 = int(fast::clamp(floor(_345 * 256.0), 0.0, 255.0));
    float4 _358 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[int(9u) >> 2][int(9u) & 3] + _349)));
    float _362 = 1.0 * fma(_358.y, fma(_345, 256.0, -float(_349)), _358.x);
    float _363 = dot(_340, _340);
    float _370 = fast::max(dot(_209, fast::normalize(in.m_39)), 0.0);
    int _374 = int(fast::clamp(floor(_370 * 256.0), 0.0, 255.0));
    float4 _383 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[int(0u) >> 2][int(0u) & 3] + _374)));
    float _393 = fast::max(dot(_209, fast::normalize(_340)), 0.0);
    int _397 = int(fast::clamp(floor(_393 * 256.0), 0.0, 255.0));
    float4 _406 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[int(6u) >> 2][int(6u) & 3] + _397)));
    float3 _437 = fast::normalize((*spvDescriptorSet0.m_28)._m24[2]._m4);
    float _446 = fast::max(dot(_437, float3((*spvDescriptorSet0.m_28)._m24[2]._m5)), 0.0);
    int _450 = int(fast::clamp(floor(_446 * 256.0), 0.0, 255.0));
    float4 _459 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[int(10u) >> 2][int(10u) & 3] + _450)));
    float _463 = 1.0 * fma(_459.y, fma(_446, 256.0, -float(_450)), _459.x);
    float _471 = fast::clamp(fma((*spvDescriptorSet0.m_28)._m24[2]._m7, length((*spvDescriptorSet0.m_28)._m24[2]._m4), (*spvDescriptorSet0.m_28)._m24[2]._m6), 0.0, 1.0);
    int _475 = int(fast::clamp(floor(_471 * 256.0), 0.0, 255.0));
    float4 _484 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[18 >> 2][18 & 3] + _475)));
    float _487 = fma(_484.y, fma(_471, 256.0, -float(_475)), _484.x);
    float _490 = fast::max(dot(_209, fast::normalize(in.m_39)), 0.0);
    int _494 = int(fast::clamp(floor(_490 * 256.0), 0.0, 255.0));
    float4 _503 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[int(0u) >> 2][int(0u) & 3] + _494)));
    float _513 = fast::max(dot(_209, fast::normalize(fast::normalize(in.m_39) + _437)), 0.0);
    int _517 = int(fast::clamp(floor(_513 * 256.0), 0.0, 255.0));
    float4 _526 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[int(6u) >> 2][int(6u) & 3] + _517)));
    float4 _552 = ((float4(0.0, 0.0, 0.0, 1.0) + float4(((((((*spvDescriptorSet0.m_28)._m24[0]._m0 * (1.0 * fma(_280.y, fma(_267, 256.0, -float(_271)), _280.x))) * _264) + (((float3(1.0 * fma(_304.y, fma(_291, 256.0, -float(_295)), _304.x)) * 1.0) * (*spvDescriptorSet0.m_28)._m24[0]._m1) * _264)) * 1.0) * 1.0) * _259, 0.0)) + float4((((((*spvDescriptorSet0.m_28)._m24[1]._m0 * (1.0 * fma(_383.y, fma(_370, 256.0, -float(_374)), _383.x))) + (((float3(1.0 * fma(_406.y, fma(_393, 256.0, -float(_397)), _406.x)) * 1.0) * (*spvDescriptorSet0.m_28)._m24[1]._m1) * ((_363 == 0.0) ? 0.0 : fast::min(_342 / _363, 1.0)))) * 1.0) * 1.0) * _362, 0.0)) + float4((((((*spvDescriptorSet0.m_28)._m24[2]._m0 * (1.0 * fma(_503.y, fma(_490, 256.0, -float(_494)), _503.x))) + ((float3(1.0 * fma(_526.y, fma(_513, 256.0, -float(_517)), _526.x)) * 1.0) * (*spvDescriptorSet0.m_28)._m24[2]._m1)) * 1.0) * _487) * _463, 0.0);
    float3 _555 = (*spvDescriptorSet0.m_28)._m24[3]._m4 + in.m_39;
    float3 _557 = fast::normalize(_555);
    float _566 = fast::max(dot(_557, float3((*spvDescriptorSet0.m_28)._m24[3]._m5)), 0.0);
    int _570 = int(fast::clamp(floor(_566 * 256.0), 0.0, 255.0));
    float4 _579 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[int(11u) >> 2][int(11u) & 3] + _570)));
    float _583 = 1.0 * fma(_579.y, fma(_566, 256.0, -float(_570)), _579.x);
    float _589 = fast::clamp(fma((*spvDescriptorSet0.m_28)._m24[3]._m7, length(_555), (*spvDescriptorSet0.m_28)._m24[3]._m6), 0.0, 1.0);
    int _594 = int(fast::clamp(floor(_589 * 256.0), 0.0, 255.0));
    float4 _603 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[19 >> 2][19 & 3] + _594)));
    float _606 = fma(_603.y, fma(_589, 256.0, -float(_594)), _603.x);
    float _609 = fast::max(dot(_209, fast::normalize(in.m_39)), 0.0);
    int _613 = int(fast::clamp(floor(_609 * 256.0), 0.0, 255.0));
    float4 _622 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[int(0u) >> 2][int(0u) & 3] + _613)));
    float _632 = fast::max(dot(_209, fast::normalize(fast::normalize(in.m_39) + _557)), 0.0);
    int _636 = int(fast::clamp(floor(_632 * 256.0), 0.0, 255.0));
    float4 _645 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[int(6u) >> 2][int(6u) & 3] + _636)));
    float3 _674 = (*spvDescriptorSet0.m_28)._m24[4]._m4 + in.m_39;
    float3 _676 = fast::normalize(_674);
    float3 _680 = fast::normalize(in.m_39) + _676;
    float _682 = fast::max(dot(_676, _209), 0.0);
    float _683 = dot(_680, _680);
    float _690 = fast::max(dot(_209, fast::normalize(in.m_39)), 0.0);
    int _694 = int(fast::clamp(floor(_690 * 256.0), 0.0, 255.0));
    float4 _703 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[int(0u) >> 2][int(0u) & 3] + _694)));
    float _714 = fast::max(dot(_209, fast::normalize(_680)), 0.0);
    int _718 = int(fast::clamp(floor(_714 * 256.0), 0.0, 255.0));
    float4 _727 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[int(6u) >> 2][int(6u) & 3] + _718)));
    float3 _756 = (*spvDescriptorSet0.m_28)._m24[5]._m4 + in.m_39;
    float3 _758 = fast::normalize(_756);
    float3 _762 = fast::normalize(in.m_39) + _758;
    float _764 = fast::max(dot(_758, _209), 0.0);
    float _770 = fast::clamp(fma((*spvDescriptorSet0.m_28)._m24[5]._m7, length(_756), (*spvDescriptorSet0.m_28)._m24[5]._m6), 0.0, 1.0);
    int _775 = int(fast::clamp(floor(_770 * 256.0), 0.0, 255.0));
    float4 _784 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[21 >> 2][21 & 3] + _775)));
    float _787 = fma(_784.y, fma(_770, 256.0, -float(_775)), _784.x);
    float _788 = dot(_762, _762);
    float _795 = fast::max(dot(_209, fast::normalize(in.m_39)), 0.0);
    int _799 = int(fast::clamp(floor(_795 * 256.0), 0.0, 255.0));
    float4 _808 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[int(0u) >> 2][int(0u) & 3] + _799)));
    float _818 = fast::max(dot(_209, fast::normalize(_762)), 0.0);
    int _822 = int(fast::clamp(floor(_818 * 256.0), 0.0, 255.0));
    float4 _831 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[int(6u) >> 2][int(6u) & 3] + _822)));
    float4 _857 = (((((float4(0.0, 0.0, 0.0, 1.0) + float4(((((*spvDescriptorSet0.m_28)._m24[0]._m2 * _234) + (*spvDescriptorSet0.m_28)._m24[0]._m3) * 1.0) * _259, 0.0)) + float4(((((*spvDescriptorSet0.m_28)._m24[1]._m2 * _342) + (*spvDescriptorSet0.m_28)._m24[1]._m3) * 1.0) * _362, 0.0)) + float4(((((*spvDescriptorSet0.m_28)._m24[2]._m2 * fast::max(dot(_437, _209), 0.0)) + (*spvDescriptorSet0.m_28)._m24[2]._m3) * _487) * _463, 0.0)) + float4(((((*spvDescriptorSet0.m_28)._m24[3]._m2 * fast::max(dot(_557, _209), 0.0)) + (*spvDescriptorSet0.m_28)._m24[3]._m3) * _606) * _583, 0.0)) + float4(((((*spvDescriptorSet0.m_28)._m24[4]._m2 * _682) + (*spvDescriptorSet0.m_28)._m24[4]._m3) * 1.0) * 1.0, 0.0)) + float4(((((*spvDescriptorSet0.m_28)._m24[5]._m2 * _764) + (*spvDescriptorSet0.m_28)._m24[5]._m3) * _787) * 1.0, 0.0);
    float4 _858 = ((_552 + float4((((((*spvDescriptorSet0.m_28)._m24[3]._m0 * (1.0 * fma(_622.y, fma(_609, 256.0, -float(_613)), _622.x))) + ((float3(1.0 * fma(_645.y, fma(_632, 256.0, -float(_636)), _645.x)) * 1.0) * (*spvDescriptorSet0.m_28)._m24[3]._m1)) * 1.0) * _606) * _583, 0.0)) + float4(((((((*spvDescriptorSet0.m_28)._m24[4]._m0 * (1.0 * fma(_703.y, fma(_690, 256.0, -float(_694)), _703.x))) * ((_683 == 0.0) ? 0.0 : fast::min(_682 / _683, 1.0))) + ((float3(1.0 * fma(_727.y, fma(_714, 256.0, -float(_718)), _727.x)) * 1.0) * (*spvDescriptorSet0.m_28)._m24[4]._m1)) * 1.0) * 1.0) * 1.0, 0.0)) + float4((((((*spvDescriptorSet0.m_28)._m24[5]._m0 * (1.0 * fma(_808.y, fma(_795, 256.0, -float(_799)), _808.x))) + (((float3(1.0 * fma(_831.y, fma(_818, 256.0, -float(_822)), _831.x)) * 1.0) * (*spvDescriptorSet0.m_28)._m24[5]._m1) * ((_788 == 0.0) ? 0.0 : fast::min(_764 / _788, 1.0)))) * 1.0) * _787) * 1.0, 0.0);
    float4 _883 = _61((*spvDescriptorSet0.m_28), in.m_32, spvDescriptorSet1.m_53, spvDescriptorSet1.m_53Smplr);
    float4 _896 = float4(fast::clamp((round(fast::clamp((fast::clamp(_857 + float4((*spvDescriptorSet0.m_28)._m23, 0.0), float4(0.0), float4(1.0)).xyz + (float3(1.0) - _149.xyz)) - float3(0.5), float3(0.0), float3(1.0)) * 255.0) * 0.0039215688593685626983642578125) * 1.0, float3(0.0), float3(1.0)), fast::clamp((round(fast::clamp(_883.w - fast::clamp(_858, float4(0.0), float4(1.0)).w, 0.0, 1.0) * 255.0) * 0.0039215688593685626983642578125) * 1.0, 0.0, 1.0));
    if (int(_896.w * 255.0) <= (*spvDescriptorSet0.m_28)._m1)
    {
        discard_fragment();
    }
    float _906 = gl_FragCoord.z * 128.0;
    float _909 = fast::clamp(floor(_906), 0.0, 127.0);
    float4 _916 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord((int(_909) + (*spvDescriptorSet0.m_28)._m10)));
    float3 _925 = mix((*spvDescriptorSet0.m_28)._m19, _896.xyz, float3(fast::clamp(fma(_906 - _909, _916.y, _916.x), 0.0, 1.0)));
    out.m_41 = round(float4(_925.x, _925.y, _925.z, _896.w) * 255.0) * 0.0039215688593685626983642578125;
    return out;
}

