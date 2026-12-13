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
    float2 m_32 [[user(locn2)]];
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
    float3 _231 = fast::normalize(in.m_39) + _226;
    float _233 = fast::max(dot(_226, _209), 0.0);
    float _236 = fast::max(dot(_209, fast::normalize(_231)), 0.0);
    int _241 = int(fast::clamp(floor(_236 * 256.0), 0.0, 255.0));
    float4 _255 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[int(8u) >> 2][int(8u) & 3] + _241)));
    float _259 = 1.0 * fma(_255.y, fma(_236, 256.0, -float(_241)), _255.x);
    float _267 = fast::clamp(fma((*spvDescriptorSet0.m_28)._m24[0]._m7, length((*spvDescriptorSet0.m_28)._m24[0]._m4), (*spvDescriptorSet0.m_28)._m24[0]._m6), 0.0, 1.0);
    int _272 = int(fast::clamp(floor(_267 * 256.0), 0.0, 255.0));
    float4 _281 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[16 >> 2][16 & 3] + _272)));
    float _284 = fma(_281.y, fma(_267, 256.0, -float(_272)), _281.x);
    float _285 = dot(_231, _231);
    float _294 = fast::max(dot(_226, _209), 0.0);
    int _298 = int(fast::clamp(floor(_294 * 256.0), 0.0, 255.0));
    float4 _307 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[int(6u) >> 2][int(6u) & 3] + _298)));
    float3 _338 = (*spvDescriptorSet0.m_28)._m24[1]._m4 + in.m_39;
    float3 _340 = fast::normalize(_338);
    float3 _344 = fast::normalize(in.m_39) + _340;
    float _346 = fast::max(dot(_340, _209), 0.0);
    float _350 = fast::max(dot(_209, fast::normalize(_344)), 0.0);
    int _354 = int(fast::clamp(floor(_350 * 256.0), 0.0, 255.0));
    float4 _363 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[int(9u) >> 2][int(9u) & 3] + _354)));
    float _367 = 1.0 * fma(_363.y, fma(_350, 256.0, -float(_354)), _363.x);
    float _368 = dot(_344, _344);
    float _378 = fast::max(dot(_340, _209), 0.0);
    int _382 = int(fast::clamp(floor(_378 * 256.0), 0.0, 255.0));
    float4 _391 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[int(6u) >> 2][int(6u) & 3] + _382)));
    float3 _421 = fast::normalize((*spvDescriptorSet0.m_28)._m24[2]._m4);
    float3 _425 = fast::normalize(in.m_39) + _421;
    float _427 = fast::max(dot(_421, _209), 0.0);
    float _433 = fast::clamp(fma((*spvDescriptorSet0.m_28)._m24[2]._m7, length((*spvDescriptorSet0.m_28)._m24[2]._m4), (*spvDescriptorSet0.m_28)._m24[2]._m6), 0.0, 1.0);
    int _437 = int(fast::clamp(floor(_433 * 256.0), 0.0, 255.0));
    float4 _446 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[18 >> 2][18 & 3] + _437)));
    float _449 = fma(_446.y, fma(_433, 256.0, -float(_437)), _446.x);
    float _450 = dot(_425, _425);
    float _460 = fast::max(dot(_421, _209), 0.0);
    int _464 = int(fast::clamp(floor(_460 * 256.0), 0.0, 255.0));
    float4 _473 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[int(6u) >> 2][int(6u) & 3] + _464)));
    float4 _499 = ((float4(0.0, 0.0, 0.0, 1.0) + float4((((((*spvDescriptorSet0.m_28)._m24[0]._m0 * 1.0) + (((float3(1.0 * fma(_307.y, fma(_294, 256.0, -float(_298)), _307.x)) * 1.0) * (*spvDescriptorSet0.m_28)._m24[0]._m1) * ((_285 == 0.0) ? 0.0 : fast::min(_233 / _285, 1.0)))) * 1.0) * _284) * _259, 0.0)) + float4(((((((*spvDescriptorSet0.m_28)._m24[1]._m0 * 1.0) * ((_368 == 0.0) ? 0.0 : fast::min(_346 / _368, 1.0))) + ((float3(1.0 * fma(_391.y, fma(_378, 256.0, -float(_382)), _391.x)) * 1.0) * (*spvDescriptorSet0.m_28)._m24[1]._m1)) * 1.0) * 1.0) * _367, 0.0)) + float4(((((((*spvDescriptorSet0.m_28)._m24[2]._m0 * 1.0) * ((_450 == 0.0) ? 0.0 : fast::min(_427 / _450, 1.0))) + ((float3(1.0 * fma(_473.y, fma(_460, 256.0, -float(_464)), _473.x)) * 1.0) * (*spvDescriptorSet0.m_28)._m24[2]._m1)) * 1.0) * _449) * 1.0, 0.0);
    float3 _502 = (*spvDescriptorSet0.m_28)._m24[3]._m4 + in.m_39;
    float3 _504 = fast::normalize(_502);
    float _516 = fast::clamp(fma((*spvDescriptorSet0.m_28)._m24[3]._m7, length(_502), (*spvDescriptorSet0.m_28)._m24[3]._m6), 0.0, 1.0);
    int _521 = int(fast::clamp(floor(_516 * 256.0), 0.0, 255.0));
    float4 _530 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[19 >> 2][19 & 3] + _521)));
    float _533 = fma(_530.y, fma(_516, 256.0, -float(_521)), _530.x);
    float _538 = fast::max(dot(_504, _209), 0.0);
    int _542 = int(fast::clamp(floor(_538 * 256.0), 0.0, 255.0));
    float4 _551 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[int(6u) >> 2][int(6u) & 3] + _542)));
    float4 _583 = fast::clamp(((((float4(0.0, 0.0, 0.0, 1.0) + float4(((((*spvDescriptorSet0.m_28)._m24[0]._m2 * _233) + (*spvDescriptorSet0.m_28)._m24[0]._m3) * _284) * _259, 0.0)) + float4(((((*spvDescriptorSet0.m_28)._m24[1]._m2 * _346) + (*spvDescriptorSet0.m_28)._m24[1]._m3) * 1.0) * _367, 0.0)) + float4(((((*spvDescriptorSet0.m_28)._m24[2]._m2 * _427) + (*spvDescriptorSet0.m_28)._m24[2]._m3) * _449) * 1.0, 0.0)) + float4(((((*spvDescriptorSet0.m_28)._m24[3]._m2 * fast::max(dot(_504, _209), 0.0)) + (*spvDescriptorSet0.m_28)._m24[3]._m3) * _533) * 1.0, 0.0)) + float4((*spvDescriptorSet0.m_28)._m23, 0.0), float4(0.0), float4(1.0));
    float4 _591 = _61((*spvDescriptorSet0.m_28), in.m_32, spvDescriptorSet1.m_53, spvDescriptorSet1.m_53Smplr);
    float4 _603 = _61((*spvDescriptorSet0.m_28), in.m_32, spvDescriptorSet1.m_53, spvDescriptorSet1.m_53Smplr);
    float4 _605 = _115((*spvDescriptorSet0.m_28), in.m_34, spvDescriptorSet1.m_55, spvDescriptorSet1.m_55Smplr);
    float4 _618 = _115((*spvDescriptorSet0.m_28), in.m_34, spvDescriptorSet1.m_55, spvDescriptorSet1.m_55Smplr);
    float4 _641 = float4(fast::clamp((round(fast::clamp((_618.xyz + float4(fast::clamp((round(fast::clamp(_583.xyz * _591.www, float3(0.0), float3(1.0)) * 255.0) * 0.0039215688593685626983642578125) * 1.0, float3(0.0), float3(1.0)), fast::clamp((round(fast::clamp(_603.w + _605.w, 0.0, 1.0) * 255.0) * 0.0039215688593685626983642578125) * 1.0, 0.0, 1.0)).xyz) - float3(0.5), float3(0.0), float3(1.0)) * 255.0) * 0.0039215688593685626983642578125) * 2.0, float3(0.0), float3(1.0)), fast::clamp((round(fast::clamp(mix(_583.w, fast::clamp(_499 + float4((((((*spvDescriptorSet0.m_28)._m24[3]._m0 * 1.0) + ((float3(1.0 * fma(_551.y, fma(_538, 256.0, -float(_542)), _551.x)) * 1.0) * (*spvDescriptorSet0.m_28)._m24[3]._m1)) * 1.0) * _533) * 1.0, 0.0), float4(0.0), float4(1.0)).w, _583.w), 0.0, 1.0) * 255.0) * 0.0039215688593685626983642578125) * 1.0, 0.0, 1.0));
    if (int(_641.w * 255.0) <= (*spvDescriptorSet0.m_28)._m1)
    {
        discard_fragment();
    }
    out.m_41 = round(_641 * 255.0) * 0.0039215688593685626983642578125;
    return out;
}

