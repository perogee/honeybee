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
    float _237 = fast::max(dot(_209, fast::normalize(in.m_39)), 0.0);
    int _242 = int(fast::clamp(floor(_237 * 256.0), 0.0, 255.0));
    float4 _256 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[int(0u) >> 2][int(0u) & 3] + _242)));
    float3 _289 = (*spvDescriptorSet0.m_28)._m24[1]._m4 + in.m_39;
    float3 _291 = fast::normalize(_289);
    float3 _295 = fast::normalize(in.m_39) + _291;
    float _297 = fast::max(dot(_291, _209), 0.0);
    float _302 = fast::max(dot(fast::normalize(in.m_39), fast::normalize(_295)), 0.0);
    int _306 = int(fast::clamp(floor(_302 * 256.0), 0.0, 255.0));
    float4 _315 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[int(9u) >> 2][int(9u) & 3] + _306)));
    float _319 = 1.0 * fma(_315.y, fma(_302, 256.0, -float(_306)), _315.x);
    float _327 = fast::clamp(fma((*spvDescriptorSet0.m_28)._m24[1]._m7, length(_289), (*spvDescriptorSet0.m_28)._m24[1]._m6), 0.0, 1.0);
    int _332 = int(fast::clamp(floor(_327 * 256.0), 0.0, 255.0));
    float4 _341 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[17 >> 2][17 & 3] + _332)));
    float _344 = fma(_341.y, fma(_327, 256.0, -float(_332)), _341.x);
    float _345 = dot(_295, _295);
    float _349 = (_345 == 0.0) ? 0.0 : fast::min(_297 / _345, 1.0);
    float _352 = fast::max(dot(_209, fast::normalize(in.m_39)), 0.0);
    int _356 = int(fast::clamp(floor(_352 * 256.0), 0.0, 255.0));
    float4 _365 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[int(0u) >> 2][int(0u) & 3] + _356)));
    float3 _399 = (*spvDescriptorSet0.m_28)._m24[2]._m4 + in.m_39;
    float3 _401 = fast::normalize(_399);
    float _410 = fast::max(dot(_209, fast::normalize(in.m_39)), 0.0);
    int _414 = int(fast::clamp(floor(_410 * 256.0), 0.0, 255.0));
    float4 _423 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[int(0u) >> 2][int(0u) & 3] + _414)));
    float4 _458 = fast::clamp((((float4(0.0, 0.0, 0.0, 1.0) + float4(((((*spvDescriptorSet0.m_28)._m24[0]._m2 * fast::max(dot(_227, _209), 0.0)) + (*spvDescriptorSet0.m_28)._m24[0]._m3) * 1.0) * 1.0, 0.0)) + float4(((((*spvDescriptorSet0.m_28)._m24[1]._m2 * _297) + (*spvDescriptorSet0.m_28)._m24[1]._m3) * _344) * _319, 0.0)) + float4(((((*spvDescriptorSet0.m_28)._m24[2]._m2 * fast::max(dot(_401, _209), 0.0)) + (*spvDescriptorSet0.m_28)._m24[2]._m3) * 1.0) * 1.0, 0.0)) + float4((*spvDescriptorSet0.m_28)._m23, 0.0), float4(0.0), float4(1.0));
    float4 _459 = fast::clamp(((float4(0.0, 0.0, 0.0, 1.0) + float4((((((*spvDescriptorSet0.m_28)._m24[0]._m0 * (1.0 * fma(_256.y, fma(_237, 256.0, -float(_242)), _256.x))) + ((float3(1.0) * 1.0) * (*spvDescriptorSet0.m_28)._m24[0]._m1)) * 1.0) * 1.0) * 1.0, 0.0)) + float4(((((((*spvDescriptorSet0.m_28)._m24[1]._m0 * (1.0 * fma(_365.y, fma(_352, 256.0, -float(_356)), _365.x))) * _349) + (((float3(1.0) * 1.0) * (*spvDescriptorSet0.m_28)._m24[1]._m1) * _349)) * 1.0) * _344) * _319, 0.0)) + float4((((((*spvDescriptorSet0.m_28)._m24[2]._m0 * (1.0 * fma(_423.y, fma(_410, 256.0, -float(_414)), _423.x))) + ((float3(1.0) * 1.0) * (*spvDescriptorSet0.m_28)._m24[2]._m1)) * 1.0) * 1.0) * 1.0, 0.0), float4(0.0), float4(1.0));
    float4 _565 = float4(fast::clamp((round(fast::clamp((*spvDescriptorSet0.m_28)._m25[3].xyz, float3(0.0), float3(1.0)) * 255.0) * 0.0039215688593685626983642578125) * 2.0, float3(0.0), float3(1.0)), fast::clamp((round(fast::clamp(_91((*spvDescriptorSet0.m_28), in.m_33, spvDescriptorSet1.m_54, spvDescriptorSet1.m_54Smplr).w * _458.w, 0.0, 1.0) * 255.0) * 0.0039215688593685626983642578125) * 1.0, 0.0, 1.0));
    float4 _618 = float4(fast::clamp((round(fast::clamp(fast::min(_459.www + (float3(1.0) - (*spvDescriptorSet0.m_28)._m25[5].xyz), float3(1.0)) * _61((*spvDescriptorSet0.m_28), in.m_32, spvDescriptorSet1.m_53, spvDescriptorSet1.m_53Smplr).xyz, float3(0.0), float3(1.0)) * 255.0) * 0.0039215688593685626983642578125) * 1.0, float3(0.0), float3(1.0)), fast::clamp((round(fast::clamp(_115((*spvDescriptorSet0.m_28), in.m_34, spvDescriptorSet1.m_55, spvDescriptorSet1.m_55Smplr).w + _458.w, 0.0, 1.0) * 255.0) * 0.0039215688593685626983642578125) * 1.0, 0.0, 1.0));
    float _620 = gl_FragCoord.z * 128.0;
    float _623 = fast::clamp(floor(_620), 0.0, 127.0);
    float4 _630 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord((int(_623) + (*spvDescriptorSet0.m_28)._m10)));
    float3 _640 = mix((*spvDescriptorSet0.m_28)._m19, _618.xyz, float3(fast::clamp(fma(_620 - _623, _630.y, _630.x), 0.0, 1.0)));
    out.m_41 = round(float4(_640.x, _640.y, _640.z, _618.w) * 255.0) * 0.0039215688593685626983642578125;
    return out;
}

