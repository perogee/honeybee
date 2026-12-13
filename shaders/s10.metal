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
};

struct main0_out
{
    float4 m_41 [[color(0)]];
};

struct main0_in
{
    float4 m_30 [[user(locn1)]];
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
    float3 _225 = (*spvDescriptorSet0.m_28)._m24[0]._m4 + in.m_39;
    float3 _227 = fast::normalize(_225);
    float _240 = abs(dot(_209, fast::normalize(in.m_39)));
    int _245 = int(fast::clamp(floor(_240 * 256.0), 0.0, 255.0));
    float4 _259 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[int(6u) >> 2][int(6u) & 3] + _245)));
    float3 _289 = (*spvDescriptorSet0.m_28)._m24[1]._m4 + in.m_39;
    float3 _291 = fast::normalize(_289);
    float3 _295 = fast::normalize(in.m_39) + _291;
    float _297 = fast::max(dot(_291, _209), 0.0);
    float _298 = dot(_295, _295);
    float _309 = fast::max(dot(_209, fast::normalize(in.m_39)), 0.0);
    int _313 = int(fast::clamp(floor(_309 * 256.0), 0.0, 255.0));
    float4 _322 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[int(6u) >> 2][int(6u) & 3] + _313)));
    float3 _351 = (*spvDescriptorSet0.m_28)._m24[2]._m4 + in.m_39;
    float3 _353 = fast::normalize(_351);
    float _362 = abs(dot(_353, _209));
    int _366 = int(fast::clamp(floor(_362 * 256.0), 0.0, 255.0));
    float4 _375 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[int(10u) >> 2][int(10u) & 3] + _366)));
    float _379 = 1.0 * fma(_375.y, fma(_362, 256.0, -float(_366)), _375.x);
    float _385 = abs(dot(_209, fast::normalize(in.m_39)));
    int _389 = int(fast::clamp(floor(_385 * 256.0), 0.0, 255.0));
    float4 _398 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[int(6u) >> 2][int(6u) & 3] + _389)));
    float3 _427 = (*spvDescriptorSet0.m_28)._m24[3]._m4 + in.m_39;
    float3 _429 = fast::normalize(_427);
    float3 _433 = fast::normalize(in.m_39) + _429;
    float _435 = abs(dot(_429, _209));
    float _443 = fast::clamp(fma((*spvDescriptorSet0.m_28)._m24[3]._m7, length(_427), (*spvDescriptorSet0.m_28)._m24[3]._m6), 0.0, 1.0);
    int _448 = int(fast::clamp(floor(_443 * 256.0), 0.0, 255.0));
    float4 _457 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[19 >> 2][19 & 3] + _448)));
    float _460 = fma(_457.y, fma(_443, 256.0, -float(_448)), _457.x);
    float _461 = dot(_433, _433);
    float _472 = abs(dot(_209, fast::normalize(in.m_39)));
    int _476 = int(fast::clamp(floor(_472 * 256.0), 0.0, 255.0));
    float4 _485 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[int(6u) >> 2][int(6u) & 3] + _476)));
    float4 _511 = (((float4(0.0, 0.0, 0.0, 1.0) + float4((((((*spvDescriptorSet0.m_28)._m24[0]._m0 * 1.0) + ((float3(1.0 * fma(_259.y, fma(_240, 256.0, -float(_245)), _259.x)) * 1.0) * (*spvDescriptorSet0.m_28)._m24[0]._m1)) * 1.0) * 1.0) * 1.0, 0.0)) + float4(((((((*spvDescriptorSet0.m_28)._m24[1]._m0 * 1.0) * ((_298 == 0.0) ? 0.0 : fast::min(_297 / _298, 1.0))) + ((float3(1.0 * fma(_322.y, fma(_309, 256.0, -float(_313)), _322.x)) * 1.0) * (*spvDescriptorSet0.m_28)._m24[1]._m1)) * 1.0) * 1.0) * 1.0, 0.0)) + float4((((((*spvDescriptorSet0.m_28)._m24[2]._m0 * 1.0) + ((float3(1.0 * fma(_398.y, fma(_385, 256.0, -float(_389)), _398.x)) * 1.0) * (*spvDescriptorSet0.m_28)._m24[2]._m1)) * 1.0) * 1.0) * _379, 0.0)) + float4(((((((*spvDescriptorSet0.m_28)._m24[3]._m0 * 1.0) * ((_461 == 0.0) ? 0.0 : fast::min(_435 / _461, 1.0))) + ((float3(1.0 * fma(_485.y, fma(_472, 256.0, -float(_476)), _485.x)) * 1.0) * (*spvDescriptorSet0.m_28)._m24[3]._m1)) * 1.0) * _460) * 1.0, 0.0);
    float3 _514 = (*spvDescriptorSet0.m_28)._m24[4]._m4 + in.m_39;
    float3 _516 = fast::normalize(_514);
    float _525 = abs(dot(_516, _209));
    int _529 = int(fast::clamp(floor(_525 * 256.0), 0.0, 255.0));
    float4 _538 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[int(12u) >> 2][int(12u) & 3] + _529)));
    float _542 = 1.0 * fma(_538.y, fma(_525, 256.0, -float(_529)), _538.x);
    float _548 = abs(dot(_209, fast::normalize(in.m_39)));
    int _552 = int(fast::clamp(floor(_548 * 256.0), 0.0, 255.0));
    float4 _561 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[int(6u) >> 2][int(6u) & 3] + _552)));
    float4 _592 = (((((float4(0.0, 0.0, 0.0, 1.0) + float4(((((*spvDescriptorSet0.m_28)._m24[0]._m2 * abs(dot(_227, _209))) + (*spvDescriptorSet0.m_28)._m24[0]._m3) * 1.0) * 1.0, 0.0)) + float4(((((*spvDescriptorSet0.m_28)._m24[1]._m2 * _297) + (*spvDescriptorSet0.m_28)._m24[1]._m3) * 1.0) * 1.0, 0.0)) + float4(((((*spvDescriptorSet0.m_28)._m24[2]._m2 * abs(dot(_353, _209))) + (*spvDescriptorSet0.m_28)._m24[2]._m3) * 1.0) * _379, 0.0)) + float4(((((*spvDescriptorSet0.m_28)._m24[3]._m2 * _435) + (*spvDescriptorSet0.m_28)._m24[3]._m3) * _460) * 1.0, 0.0)) + float4(((((*spvDescriptorSet0.m_28)._m24[4]._m2 * abs(dot(_516, _209))) + (*spvDescriptorSet0.m_28)._m24[4]._m3) * 1.0) * _542, 0.0)) + float4((*spvDescriptorSet0.m_28)._m23, 0.0);
    float4 _593 = fast::clamp(_592, float4(0.0), float4(1.0));
    float4 _594 = fast::clamp(_511 + float4((((((*spvDescriptorSet0.m_28)._m24[4]._m0 * 1.0) + ((float3(1.0 * fma(_561.y, fma(_548, 256.0, -float(_552)), _561.x)) * 1.0) * (*spvDescriptorSet0.m_28)._m24[4]._m1)) * 1.0) * 1.0) * _542, 0.0), float4(0.0), float4(1.0));
    out.m_41 = round(float4(fast::clamp((round(fast::clamp((*spvDescriptorSet0.m_28)._m25[1].xyz * (round(in.m_30 * 255.0) * 0.0039215688593685626983642578125).xyz, float3(0.0), float3(1.0)) * 255.0) * 0.0039215688593685626983642578125) * 1.0, float3(0.0), float3(1.0)), fast::clamp((round(fast::clamp(fast::min(_594.w + (*spvDescriptorSet0.m_28)._m25[1].w, 1.0) * _91((*spvDescriptorSet0.m_28), in.m_33, spvDescriptorSet1.m_54, spvDescriptorSet1.m_54Smplr).w, 0.0, 1.0) * 255.0) * 0.0039215688593685626983642578125) * 1.0, 0.0, 1.0)) * 255.0) * 0.0039215688593685626983642578125;
    return out;
}

