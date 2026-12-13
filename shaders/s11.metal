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
    texture2d<float> m_54 [[id(0)]];
    sampler m_54Smplr [[id(1)]];
    texture2d<float> m_55 [[id(2)]];
    sampler m_55Smplr [[id(3)]];
};

struct main0_out
{
    float4 m_41 [[color(0)]];
};

struct main0_in
{
    float4 m_30 [[user(locn1)]];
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
    float _233 = abs(dot(_226, _209));
    float _236 = abs(dot(_226, _209));
    int _241 = int(fast::clamp(floor(_236 * 256.0), 0.0, 255.0));
    float4 _255 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[int(8u) >> 2][int(8u) & 3] + _241)));
    float _259 = 1.0 * fma(_255.y, fma(_236, 256.0, -float(_241)), _255.x);
    float3 _288 = (*spvDescriptorSet0.m_28)._m24[1]._m4 + in.m_39;
    float3 _290 = fast::normalize(_288);
    float3 _294 = fast::normalize(in.m_39) + _290;
    float _296 = fast::max(dot(_290, _209), 0.0);
    float _300 = fast::max(dot(_290, _209), 0.0);
    int _304 = int(fast::clamp(floor(_300 * 256.0), 0.0, 255.0));
    float4 _313 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[int(9u) >> 2][int(9u) & 3] + _304)));
    float _317 = 1.0 * fma(_313.y, fma(_300, 256.0, -float(_304)), _313.x);
    float _318 = dot(_294, _294);
    float3 _351 = (*spvDescriptorSet0.m_28)._m24[2]._m4 + in.m_39;
    float3 _353 = fast::normalize(_351);
    float _359 = fast::max(dot(_353, _209), 0.0);
    float _368 = fast::clamp(fma((*spvDescriptorSet0.m_28)._m24[2]._m7, length(_351), (*spvDescriptorSet0.m_28)._m24[2]._m6), 0.0, 1.0);
    int _372 = int(fast::clamp(floor(_368 * 256.0), 0.0, 255.0));
    float4 _381 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[18 >> 2][18 & 3] + _372)));
    float _384 = fma(_381.y, fma(_368, 256.0, -float(_372)), _381.x);
    float3 _413 = fast::normalize((*spvDescriptorSet0.m_28)._m24[3]._m4);
    float _419 = abs(dot(_413, _209));
    float3 _448 = (*spvDescriptorSet0.m_28)._m24[4]._m4 + in.m_39;
    float3 _450 = fast::normalize(_448);
    float3 _454 = fast::normalize(in.m_39) + _450;
    float _456 = fast::max(dot(_450, _209), 0.0);
    float _460 = fast::max(dot(_450, _209), 0.0);
    int _464 = int(fast::clamp(floor(_460 * 256.0), 0.0, 255.0));
    float4 _473 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[int(12u) >> 2][int(12u) & 3] + _464)));
    float _477 = 1.0 * fma(_473.y, fma(_460, 256.0, -float(_464)), _473.x);
    float _478 = dot(_454, _454);
    float4 _508 = ((((float4(0.0, 0.0, 0.0, 1.0) + float4((((((*spvDescriptorSet0.m_28)._m24[0]._m0 * 1.0) + ((float3(1.0) * 1.0) * (*spvDescriptorSet0.m_28)._m24[0]._m1)) * sign(_233)) * 1.0) * _259, 0.0)) + float4(((((((*spvDescriptorSet0.m_28)._m24[1]._m0 * 1.0) * ((_318 == 0.0) ? 0.0 : fast::min(_296 / _318, 1.0))) + ((float3(1.0) * 1.0) * (*spvDescriptorSet0.m_28)._m24[1]._m1)) * sign(_296)) * 1.0) * _317, 0.0)) + float4((((((*spvDescriptorSet0.m_28)._m24[2]._m0 * 1.0) + ((float3(1.0) * 1.0) * (*spvDescriptorSet0.m_28)._m24[2]._m1)) * sign(_359)) * _384) * 1.0, 0.0)) + float4((((((*spvDescriptorSet0.m_28)._m24[3]._m0 * 1.0) + ((float3(1.0) * 1.0) * (*spvDescriptorSet0.m_28)._m24[3]._m1)) * sign(_419)) * 1.0) * 1.0, 0.0)) + float4((((((*spvDescriptorSet0.m_28)._m24[4]._m0 * 1.0) + (((float3(1.0) * 1.0) * (*spvDescriptorSet0.m_28)._m24[4]._m1) * ((_478 == 0.0) ? 0.0 : fast::min(_456 / _478, 1.0)))) * sign(_456)) * 1.0) * _477, 0.0);
    float3 _511 = (*spvDescriptorSet0.m_28)._m24[5]._m4 + in.m_39;
    float3 _513 = fast::normalize(_511);
    float3 _517 = fast::normalize(in.m_39) + _513;
    float _519 = abs(dot(_513, _209));
    float _523 = abs(dot(_513, _209));
    int _527 = int(fast::clamp(floor(_523 * 256.0), 0.0, 255.0));
    float4 _536 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[int(13u) >> 2][int(13u) & 3] + _527)));
    float _540 = 1.0 * fma(_536.y, fma(_523, 256.0, -float(_527)), _536.x);
    float _541 = dot(_517, _517);
    float _545 = (_541 == 0.0) ? 0.0 : fast::min(_519 / _541, 1.0);
    float4 _577 = ((((((float4(0.0, 0.0, 0.0, 1.0) + float4(((((*spvDescriptorSet0.m_28)._m24[0]._m2 * _233) + (*spvDescriptorSet0.m_28)._m24[0]._m3) * 1.0) * _259, 0.0)) + float4(((((*spvDescriptorSet0.m_28)._m24[1]._m2 * _296) + (*spvDescriptorSet0.m_28)._m24[1]._m3) * 1.0) * _317, 0.0)) + float4(((((*spvDescriptorSet0.m_28)._m24[2]._m2 * _359) + (*spvDescriptorSet0.m_28)._m24[2]._m3) * _384) * 1.0, 0.0)) + float4(((((*spvDescriptorSet0.m_28)._m24[3]._m2 * _419) + (*spvDescriptorSet0.m_28)._m24[3]._m3) * 1.0) * 1.0, 0.0)) + float4(((((*spvDescriptorSet0.m_28)._m24[4]._m2 * _456) + (*spvDescriptorSet0.m_28)._m24[4]._m3) * 1.0) * _477, 0.0)) + float4(((((*spvDescriptorSet0.m_28)._m24[5]._m2 * _519) + (*spvDescriptorSet0.m_28)._m24[5]._m3) * 1.0) * _540, 0.0)) + float4((*spvDescriptorSet0.m_28)._m23, 0.0);
    float4 _578 = fast::clamp(_577, float4(0.0), float4(1.0));
    float4 _579 = fast::clamp(_508 + float4(((((((*spvDescriptorSet0.m_28)._m24[5]._m0 * 1.0) * _545) + (((float3(1.0) * 1.0) * (*spvDescriptorSet0.m_28)._m24[5]._m1) * _545)) * sign(_519)) * 1.0) * _540, 0.0), float4(0.0), float4(1.0));
    float3 _664 = (round(fast::clamp(mix(float3(1.0) - float4(fast::clamp((round(fast::clamp(fast::min(_579.xyz + float4(fast::clamp((round(fast::clamp(fast::min(_578.www + (float3(1.0) - _149.xyz), float3(1.0)) * (*spvDescriptorSet0.m_28)._m25[0].xyz, float3(0.0), float3(1.0)) * 255.0) * 0.0039215688593685626983642578125) * 2.0, float3(0.0), float3(1.0)), fast::clamp((round(fast::clamp(fma(_578.w, _579.w, _91((*spvDescriptorSet0.m_28), in.m_33, spvDescriptorSet1.m_54, spvDescriptorSet1.m_54Smplr).w), 0.0, 1.0) * 255.0) * 0.0039215688593685626983642578125) * 1.0, 0.0, 1.0)).www, float3(1.0)) * (float3(1.0) - _115((*spvDescriptorSet0.m_28), in.m_34, spvDescriptorSet1.m_55, spvDescriptorSet1.m_55Smplr).www), float3(0.0), float3(1.0)) * 255.0) * 0.0039215688593685626983642578125) * 1.0, float3(0.0), float3(1.0)), fast::clamp((round(fast::clamp(_115((*spvDescriptorSet0.m_28), in.m_34, spvDescriptorSet1.m_55, spvDescriptorSet1.m_55Smplr).w, 0.0, 1.0) * 255.0) * 0.0039215688593685626983642578125) * 1.0, 0.0, 1.0)).xyz, float3(1.0) - (*spvDescriptorSet0.m_28)._m25[2].xyz, _149.xyz), float3(0.0), float3(1.0)) * 255.0) * 0.0039215688593685626983642578125) * 1.0;
    float4 _670 = _115((*spvDescriptorSet0.m_28), in.m_34, spvDescriptorSet1.m_55, spvDescriptorSet1.m_55Smplr);
    float4 _694 = float4(fast::clamp((round(fast::clamp(_579.xyz * (float3(1.0) - _670.xyz), float3(0.0), float3(1.0)) * 255.0) * 0.0039215688593685626983642578125) * 1.0, float3(0.0), float3(1.0)), fast::clamp((round(fast::clamp((*spvDescriptorSet0.m_28)._m25[3].w * _149.w, 0.0, 1.0) * 255.0) * 0.0039215688593685626983642578125) * 1.0, 0.0, 1.0));
    if (int(_694.w * 255.0) <= (*spvDescriptorSet0.m_28)._m1)
    {
        discard_fragment();
    }
    float _704 = gl_FragCoord.z * 128.0;
    float _707 = fast::clamp(floor(_704), 0.0, 127.0);
    float4 _714 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord((int(_707) + (*spvDescriptorSet0.m_28)._m10)));
    float3 _724 = mix((*spvDescriptorSet0.m_28)._m19, _694.xyz, float3(fast::clamp(fma(_704 - _707, _714.y, _714.x), 0.0, 1.0)));
    out.m_41 = round(float4(_724.x, _724.y, _724.z, _694.w) * 255.0) * 0.0039215688593685626983642578125;
    return out;
}

