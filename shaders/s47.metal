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
    float3 _225 = (*spvDescriptorSet0.m_28)._m24[0]._m4 + in.m_39;
    float3 _227 = fast::normalize(_225);
    float _237 = fast::max(dot(_209, fast::normalize(fast::normalize(in.m_39) + _227)), 0.0);
    int _242 = int(fast::clamp(floor(_237 * 256.0), 0.0, 255.0));
    float4 _256 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[int(8u) >> 2][int(8u) & 3] + _242)));
    float _260 = 1.0 * fma(_256.y, fma(_237, 256.0, -float(_242)), _256.x);
    float3 _290 = fast::normalize((*spvDescriptorSet0.m_28)._m24[1]._m4);
    float3 _294 = fast::normalize(in.m_39) + _290;
    float _296 = fast::max(dot(_290, _209), 0.0);
    float _300 = fast::max(dot(_209, fast::normalize(_294)), 0.0);
    int _304 = int(fast::clamp(floor(_300 * 256.0), 0.0, 255.0));
    float4 _313 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[int(9u) >> 2][int(9u) & 3] + _304)));
    float _317 = 1.0 * fma(_313.y, fma(_300, 256.0, -float(_304)), _313.x);
    float _318 = dot(_294, _294);
    float3 _351 = (*spvDescriptorSet0.m_28)._m24[2]._m4 + in.m_39;
    float3 _353 = fast::normalize(_351);
    float3 _357 = fast::normalize(in.m_39) + _353;
    float _359 = fast::max(dot(_353, _209), 0.0);
    float _363 = fast::max(dot(_209, fast::normalize(_357)), 0.0);
    int _367 = int(fast::clamp(floor(_363 * 256.0), 0.0, 255.0));
    float4 _376 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[int(10u) >> 2][int(10u) & 3] + _367)));
    float _380 = 1.0 * fma(_376.y, fma(_363, 256.0, -float(_367)), _376.x);
    float _388 = fast::clamp(fma((*spvDescriptorSet0.m_28)._m24[2]._m7, length(_351), (*spvDescriptorSet0.m_28)._m24[2]._m6), 0.0, 1.0);
    int _392 = int(fast::clamp(floor(_388 * 256.0), 0.0, 255.0));
    float4 _401 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[18 >> 2][18 & 3] + _392)));
    float _404 = fma(_401.y, fma(_388, 256.0, -float(_392)), _401.x);
    float _405 = dot(_357, _357);
    float _409 = (_405 == 0.0) ? 0.0 : fast::min(_359 / _405, 1.0);
    float3 _439 = (*spvDescriptorSet0.m_28)._m24[3]._m4 + in.m_39;
    float3 _441 = fast::normalize(_439);
    float3 _445 = fast::normalize(in.m_39) + _441;
    float _447 = fast::max(dot(_441, _209), 0.0);
    float _451 = fast::max(dot(_209, fast::normalize(_445)), 0.0);
    int _455 = int(fast::clamp(floor(_451 * 256.0), 0.0, 255.0));
    float4 _464 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[int(11u) >> 2][int(11u) & 3] + _455)));
    float _468 = 1.0 * fma(_464.y, fma(_451, 256.0, -float(_455)), _464.x);
    float _469 = dot(_445, _445);
    float3 _502 = (*spvDescriptorSet0.m_28)._m24[4]._m4 + in.m_39;
    float3 _504 = fast::normalize(_502);
    float3 _508 = fast::normalize(in.m_39) + _504;
    float _510 = fast::max(dot(_504, _209), 0.0);
    float _511 = dot(_508, _508);
    float4 _541 = ((((float4(0.0, 0.0, 0.0, 1.0) + float4((((((*spvDescriptorSet0.m_28)._m24[0]._m0 * 1.0) + ((float3(1.0) * 1.0) * (*spvDescriptorSet0.m_28)._m24[0]._m1)) * 1.0) * 1.0) * _260, 0.0)) + float4(((((((*spvDescriptorSet0.m_28)._m24[1]._m0 * 1.0) * ((_318 == 0.0) ? 0.0 : fast::min(_296 / _318, 1.0))) + ((float3(1.0) * 1.0) * (*spvDescriptorSet0.m_28)._m24[1]._m1)) * 1.0) * 1.0) * _317, 0.0)) + float4(((((((*spvDescriptorSet0.m_28)._m24[2]._m0 * 1.0) * _409) + (((float3(1.0) * 1.0) * (*spvDescriptorSet0.m_28)._m24[2]._m1) * _409)) * 1.0) * _404) * _380, 0.0)) + float4((((((*spvDescriptorSet0.m_28)._m24[3]._m0 * 1.0) + (((float3(1.0) * 1.0) * (*spvDescriptorSet0.m_28)._m24[3]._m1) * ((_469 == 0.0) ? 0.0 : fast::min(_447 / _469, 1.0)))) * 1.0) * 1.0) * _468, 0.0)) + float4((((((*spvDescriptorSet0.m_28)._m24[4]._m0 * 1.0) + (((float3(1.0) * 1.0) * (*spvDescriptorSet0.m_28)._m24[4]._m1) * ((_511 == 0.0) ? 0.0 : fast::min(_510 / _511, 1.0)))) * 1.0) * 1.0) * 1.0, 0.0);
    float3 _544 = (*spvDescriptorSet0.m_28)._m24[5]._m4 + in.m_39;
    float3 _546 = fast::normalize(_544);
    float4 _582 = ((((((float4(0.0, 0.0, 0.0, 1.0) + float4(((((*spvDescriptorSet0.m_28)._m24[0]._m2 * fast::max(dot(_227, _209), 0.0)) + (*spvDescriptorSet0.m_28)._m24[0]._m3) * 1.0) * _260, 0.0)) + float4(((((*spvDescriptorSet0.m_28)._m24[1]._m2 * _296) + (*spvDescriptorSet0.m_28)._m24[1]._m3) * 1.0) * _317, 0.0)) + float4(((((*spvDescriptorSet0.m_28)._m24[2]._m2 * _359) + (*spvDescriptorSet0.m_28)._m24[2]._m3) * _404) * _380, 0.0)) + float4(((((*spvDescriptorSet0.m_28)._m24[3]._m2 * _447) + (*spvDescriptorSet0.m_28)._m24[3]._m3) * 1.0) * _468, 0.0)) + float4(((((*spvDescriptorSet0.m_28)._m24[4]._m2 * _510) + (*spvDescriptorSet0.m_28)._m24[4]._m3) * 1.0) * 1.0, 0.0)) + float4(((((*spvDescriptorSet0.m_28)._m24[5]._m2 * fast::max(dot(_546, _209), 0.0)) + (*spvDescriptorSet0.m_28)._m24[5]._m3) * 1.0) * 1.0, 0.0)) + float4((*spvDescriptorSet0.m_28)._m23, 0.0);
    float4 _583 = fast::clamp(_582, float4(0.0), float4(1.0));
    float4 _584 = fast::clamp(_541 + float4((((((*spvDescriptorSet0.m_28)._m24[5]._m0 * 1.0) + ((float3(1.0) * 1.0) * (*spvDescriptorSet0.m_28)._m24[5]._m1)) * 1.0) * 1.0) * 1.0, 0.0), float4(0.0), float4(1.0));
    float4 _617 = float4(fast::clamp((round(fast::clamp(fma(_584.xyz, _115((*spvDescriptorSet0.m_28), in.m_34, spvDescriptorSet1.m_55, spvDescriptorSet1.m_55Smplr).xyz, float3(1.0) - _115((*spvDescriptorSet0.m_28), in.m_34, spvDescriptorSet1.m_55, spvDescriptorSet1.m_55Smplr).www), float3(0.0), float3(1.0)) * 255.0) * 0.0039215688593685626983642578125) * 1.0, float3(0.0), float3(1.0)), fast::clamp((round(fast::clamp(_115((*spvDescriptorSet0.m_28), in.m_34, spvDescriptorSet1.m_55, spvDescriptorSet1.m_55Smplr).w + _91((*spvDescriptorSet0.m_28), in.m_33, spvDescriptorSet1.m_54, spvDescriptorSet1.m_54Smplr).w, 0.0, 1.0) * 255.0) * 0.0039215688593685626983642578125) * 1.0, 0.0, 1.0));
    float4 _671 = float4(fast::clamp((round(fast::clamp(_91((*spvDescriptorSet0.m_28), in.m_33, spvDescriptorSet1.m_54, spvDescriptorSet1.m_54Smplr).xyz * _583.xyz, float3(0.0), float3(1.0)) * 255.0) * 0.0039215688593685626983642578125) * 2.0, float3(0.0), float3(1.0)), fast::clamp((round(fast::clamp(_91((*spvDescriptorSet0.m_28), in.m_33, spvDescriptorSet1.m_54, spvDescriptorSet1.m_54Smplr).w * _584.w, 0.0, 1.0) * 255.0) * 0.0039215688593685626983642578125) * 1.0, 0.0, 1.0));
    float4 _695 = float4(fast::clamp((round(fast::clamp((float3(1.0) - _583.www) + _583.xyz, float3(0.0), float3(1.0)) * 255.0) * 0.0039215688593685626983642578125) * 2.0, float3(0.0), float3(1.0)), fast::clamp((round(fast::clamp(_584.w * _671.w, 0.0, 1.0) * 255.0) * 0.0039215688593685626983642578125) * 1.0, 0.0, 1.0));
    float4 _700 = _115((*spvDescriptorSet0.m_28), in.m_34, spvDescriptorSet1.m_55, spvDescriptorSet1.m_55Smplr);
    float4 _710 = _115((*spvDescriptorSet0.m_28), in.m_34, spvDescriptorSet1.m_55, spvDescriptorSet1.m_55Smplr);
    float4 _723 = float4(fast::clamp((round(fast::clamp(mix(float3(1.0) - _695.www, float3(1.0) - _149.xyz, float3(1.0) - _700.www), float3(0.0), float3(1.0)) * 255.0) * 0.0039215688593685626983642578125) * 1.0, float3(0.0), float3(1.0)), fast::clamp((round(fast::clamp(fast::min(_584.w + _695.w, 1.0) * _710.w, 0.0, 1.0) * 255.0) * 0.0039215688593685626983642578125) * 1.0, 0.0, 1.0));
    if (int(_723.w * 255.0) <= (*spvDescriptorSet0.m_28)._m1)
    {
        discard_fragment();
    }
    out.m_41 = round(_723 * 255.0) * 0.0039215688593685626983642578125;
    return out;
}

