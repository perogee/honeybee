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
    float3 _225 = (*spvDescriptorSet0.m_28)._m24[0]._m4 + in.m_39;
    float3 _227 = fast::normalize(_225);
    float _242 = fast::clamp(fma((*spvDescriptorSet0.m_28)._m24[0]._m7, length(_225), (*spvDescriptorSet0.m_28)._m24[0]._m6), 0.0, 1.0);
    int _248 = int(fast::clamp(floor(_242 * 256.0), 0.0, 255.0));
    float4 _262 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[16 >> 2][16 & 3] + _248)));
    float _265 = fma(_262.y, fma(_242, 256.0, -float(_248)), _262.x);
    float _267 = fast::max(dot(_227, _209), 0.0);
    int _271 = int(fast::clamp(floor(_267 * 256.0), 0.0, 255.0));
    float4 _280 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[int(0u) >> 2][int(0u) & 3] + _271)));
    float3 _313 = (*spvDescriptorSet0.m_28)._m24[1]._m4 + in.m_39;
    float3 _315 = fast::normalize(_313);
    float3 _319 = fast::normalize(in.m_39) + _315;
    float _321 = fast::max(dot(_315, _209), 0.0);
    float _322 = dot(_319, _319);
    float _328 = fast::max(dot(_315, _209), 0.0);
    int _332 = int(fast::clamp(floor(_328 * 256.0), 0.0, 255.0));
    float4 _341 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[int(0u) >> 2][int(0u) & 3] + _332)));
    float3 _374 = (*spvDescriptorSet0.m_28)._m24[2]._m4 + in.m_39;
    float3 _376 = fast::normalize(_374);
    float _388 = fast::clamp(fma((*spvDescriptorSet0.m_28)._m24[2]._m7, length(_374), (*spvDescriptorSet0.m_28)._m24[2]._m6), 0.0, 1.0);
    int _392 = int(fast::clamp(floor(_388 * 256.0), 0.0, 255.0));
    float4 _401 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[18 >> 2][18 & 3] + _392)));
    float _404 = fma(_401.y, fma(_388, 256.0, -float(_392)), _401.x);
    float _406 = abs(dot(_376, _209));
    int _410 = int(fast::clamp(floor(_406 * 256.0), 0.0, 255.0));
    float4 _419 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[int(0u) >> 2][int(0u) & 3] + _410)));
    float3 _451 = (*spvDescriptorSet0.m_28)._m24[3]._m4 + in.m_39;
    float3 _453 = fast::normalize(_451);
    float _462 = fast::max(dot(_453, _209), 0.0);
    int _466 = int(fast::clamp(floor(_462 * 256.0), 0.0, 255.0));
    float4 _475 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[int(11u) >> 2][int(11u) & 3] + _466)));
    float _479 = 1.0 * fma(_475.y, fma(_462, 256.0, -float(_466)), _475.x);
    float _485 = fast::clamp(fma((*spvDescriptorSet0.m_28)._m24[3]._m7, length(_451), (*spvDescriptorSet0.m_28)._m24[3]._m6), 0.0, 1.0);
    int _490 = int(fast::clamp(floor(_485 * 256.0), 0.0, 255.0));
    float4 _499 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[19 >> 2][19 & 3] + _490)));
    float _502 = fma(_499.y, fma(_485, 256.0, -float(_490)), _499.x);
    float _504 = fast::max(dot(_453, _209), 0.0);
    int _508 = int(fast::clamp(floor(_504 * 256.0), 0.0, 255.0));
    float4 _517 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[int(0u) >> 2][int(0u) & 3] + _508)));
    float4 _546 = (((float4(0.0, 0.0, 0.0, 1.0) + float4((((((*spvDescriptorSet0.m_28)._m24[0]._m0 * (1.0 * fma(_280.y, fma(_267, 256.0, -float(_271)), _280.x))) + ((float3(1.0) * 1.0) * (*spvDescriptorSet0.m_28)._m24[0]._m1)) * 1.0) * _265) * 1.0, 0.0)) + float4(((((((*spvDescriptorSet0.m_28)._m24[1]._m0 * (1.0 * fma(_341.y, fma(_328, 256.0, -float(_332)), _341.x))) * ((_322 == 0.0) ? 0.0 : fast::min(_321 / _322, 1.0))) + ((float3(1.0) * 1.0) * (*spvDescriptorSet0.m_28)._m24[1]._m1)) * 1.0) * 1.0) * 1.0, 0.0)) + float4((((((*spvDescriptorSet0.m_28)._m24[2]._m0 * (1.0 * fma(_419.y, fma(_406, 256.0, -float(_410)), _419.x))) + ((float3(1.0) * 1.0) * (*spvDescriptorSet0.m_28)._m24[2]._m1)) * 1.0) * _404) * 1.0, 0.0)) + float4((((((*spvDescriptorSet0.m_28)._m24[3]._m0 * (1.0 * fma(_517.y, fma(_504, 256.0, -float(_508)), _517.x))) + ((float3(1.0) * 1.0) * (*spvDescriptorSet0.m_28)._m24[3]._m1)) * 1.0) * _502) * _479, 0.0);
    float4 _561 = _61((*spvDescriptorSet0.m_28), in.m_32, spvDescriptorSet1.m_53, spvDescriptorSet1.m_53Smplr);
    float4 _572 = _61((*spvDescriptorSet0.m_28), in.m_32, spvDescriptorSet1.m_53, spvDescriptorSet1.m_53Smplr);
    float4 _574 = _61((*spvDescriptorSet0.m_28), in.m_32, spvDescriptorSet1.m_53, spvDescriptorSet1.m_53Smplr);
    float4 _599 = _91((*spvDescriptorSet0.m_28), in.m_33, spvDescriptorSet1.m_54, spvDescriptorSet1.m_54Smplr);
    float4 _601 = _115((*spvDescriptorSet0.m_28), in.m_34, spvDescriptorSet1.m_55, spvDescriptorSet1.m_55Smplr);
    float4 _614 = float4(fast::clamp((round(fast::clamp((float3(1.0) - (*spvDescriptorSet0.m_28)._m25[1].www) - float4(fast::clamp((round(fast::clamp((float3(1.0) - _149.xyz) - _561.xyz, float3(0.0), float3(1.0)) * 255.0) * 0.0039215688593685626983642578125) * 1.0, float3(0.0), float3(1.0)), fast::clamp((round(fast::clamp(mix(_572.w, _149.w, _574.w), 0.0, 1.0) * 255.0) * 0.0039215688593685626983642578125) * 1.0, 0.0, 1.0)).xyz, float3(0.0), float3(1.0)) * 255.0) * 0.0039215688593685626983642578125) * 1.0, float3(0.0), float3(1.0)), fast::clamp((round(fast::clamp(_599.w * _601.w, 0.0, 1.0) * 255.0) * 0.0039215688593685626983642578125) * 1.0, 0.0, 1.0));
    if (int(_614.w * 255.0) <= (*spvDescriptorSet0.m_28)._m1)
    {
        discard_fragment();
    }
    float _624 = gl_FragCoord.z * 128.0;
    float _627 = fast::clamp(floor(_624), 0.0, 127.0);
    float4 _634 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord((int(_627) + (*spvDescriptorSet0.m_28)._m10)));
    float3 _643 = mix((*spvDescriptorSet0.m_28)._m19, _614.xyz, float3(fast::clamp(fma(_624 - _627, _634.y, _634.x), 0.0, 1.0)));
    out.m_41 = round(float4(_643.x, _643.y, _643.z, _614.w) * 255.0) * 0.0039215688593685626983642578125;
    return out;
}

