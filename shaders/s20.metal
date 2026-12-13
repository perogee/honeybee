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
    float3 _231 = fast::normalize(in.m_39) + _226;
    float _233 = fast::max(dot(_226, _209), 0.0);
    float _242 = fast::clamp(fma((*spvDescriptorSet0.m_28)._m24[0]._m7, length((*spvDescriptorSet0.m_28)._m24[0]._m4), (*spvDescriptorSet0.m_28)._m24[0]._m6), 0.0, 1.0);
    int _248 = int(fast::clamp(floor(_242 * 256.0), 0.0, 255.0));
    float4 _262 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[16 >> 2][16 & 3] + _248)));
    float _265 = fma(_262.y, fma(_242, 256.0, -float(_248)), _262.x);
    float _266 = dot(_231, _231);
    float _273 = fast::max(dot(_209, fast::normalize(in.m_39)), 0.0);
    int _277 = int(fast::clamp(floor(_273 * 256.0), 0.0, 255.0));
    float4 _286 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[int(0u) >> 2][int(0u) & 3] + _277)));
    float3 _320 = (*spvDescriptorSet0.m_28)._m24[1]._m4 + in.m_39;
    float3 _322 = fast::normalize(_320);
    float3 _326 = fast::normalize(in.m_39) + _322;
    float _328 = abs(dot(_322, _209));
    float _334 = abs(dot(fast::normalize(in.m_39), fast::normalize(_326)));
    int _338 = int(fast::clamp(floor(_334 * 256.0), 0.0, 255.0));
    float4 _347 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[int(9u) >> 2][int(9u) & 3] + _338)));
    float _351 = 1.0 * fma(_347.y, fma(_334, 256.0, -float(_338)), _347.x);
    float _357 = fast::clamp(fma((*spvDescriptorSet0.m_28)._m24[1]._m7, length(_320), (*spvDescriptorSet0.m_28)._m24[1]._m6), 0.0, 1.0);
    int _362 = int(fast::clamp(floor(_357 * 256.0), 0.0, 255.0));
    float4 _371 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[17 >> 2][17 & 3] + _362)));
    float _374 = fma(_371.y, fma(_357, 256.0, -float(_362)), _371.x);
    float _375 = dot(_326, _326);
    float _379 = (_375 == 0.0) ? 0.0 : fast::min(_328 / _375, 1.0);
    float _382 = abs(dot(_209, fast::normalize(in.m_39)));
    int _386 = int(fast::clamp(floor(_382 * 256.0), 0.0, 255.0));
    float4 _395 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[int(0u) >> 2][int(0u) & 3] + _386)));
    float3 _429 = (*spvDescriptorSet0.m_28)._m24[2]._m4 + in.m_39;
    float3 _431 = fast::normalize(_429);
    float3 _435 = fast::normalize(in.m_39) + _431;
    float _437 = abs(dot(_431, _209));
    float _443 = abs(dot(fast::normalize(in.m_39), fast::normalize(_435)));
    int _447 = int(fast::clamp(floor(_443 * 256.0), 0.0, 255.0));
    float4 _456 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[int(10u) >> 2][int(10u) & 3] + _447)));
    float _460 = 1.0 * fma(_456.y, fma(_443, 256.0, -float(_447)), _456.x);
    float _461 = dot(_435, _435);
    float _468 = abs(dot(_209, fast::normalize(in.m_39)));
    int _472 = int(fast::clamp(floor(_468 * 256.0), 0.0, 255.0));
    float4 _481 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[int(0u) >> 2][int(0u) & 3] + _472)));
    float3 _515 = fast::normalize((*spvDescriptorSet0.m_28)._m24[3]._m4);
    float _521 = fast::max(dot(_515, _209), 0.0);
    float _525 = fast::max(dot(_209, fast::normalize(in.m_39)), 0.0);
    int _529 = int(fast::clamp(floor(_525 * 256.0), 0.0, 255.0));
    float4 _538 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[int(0u) >> 2][int(0u) & 3] + _529)));
    float4 _567 = (((float4(0.0, 0.0, 0.0, 1.0) + float4(((((((*spvDescriptorSet0.m_28)._m24[0]._m0 * (1.0 * fma(_286.y, fma(_273, 256.0, -float(_277)), _286.x))) * ((_266 == 0.0) ? 0.0 : fast::min(_233 / _266, 1.0))) + ((float3(1.0) * 1.0) * (*spvDescriptorSet0.m_28)._m24[0]._m1)) * sign(_233)) * _265) * 1.0, 0.0)) + float4(((((((*spvDescriptorSet0.m_28)._m24[1]._m0 * (1.0 * fma(_395.y, fma(_382, 256.0, -float(_386)), _395.x))) * _379) + (((float3(1.0) * 1.0) * (*spvDescriptorSet0.m_28)._m24[1]._m1) * _379)) * sign(_328)) * _374) * _351, 0.0)) + float4(((((((*spvDescriptorSet0.m_28)._m24[2]._m0 * (1.0 * fma(_481.y, fma(_468, 256.0, -float(_472)), _481.x))) * ((_461 == 0.0) ? 0.0 : fast::min(_437 / _461, 1.0))) + ((float3(1.0) * 1.0) * (*spvDescriptorSet0.m_28)._m24[2]._m1)) * sign(_437)) * 1.0) * _460, 0.0)) + float4((((((*spvDescriptorSet0.m_28)._m24[3]._m0 * (1.0 * fma(_538.y, fma(_525, 256.0, -float(_529)), _538.x))) + ((float3(1.0) * 1.0) * (*spvDescriptorSet0.m_28)._m24[3]._m1)) * sign(_521)) * 1.0) * 1.0, 0.0);
    float4 _608 = float4(fast::clamp((round(fast::clamp(_91((*spvDescriptorSet0.m_28), in.m_33, spvDescriptorSet1.m_54, spvDescriptorSet1.m_54Smplr).xyz * _91((*spvDescriptorSet0.m_28), in.m_33, spvDescriptorSet1.m_54, spvDescriptorSet1.m_54Smplr).xyz, float3(0.0), float3(1.0)) * 255.0) * 0.0039215688593685626983642578125) * 1.0, float3(0.0), float3(1.0)), fast::clamp((round(fast::clamp((round(in.m_30 * 255.0) * 0.0039215688593685626983642578125).w * _61((*spvDescriptorSet0.m_28), in.m_32, spvDescriptorSet1.m_53, spvDescriptorSet1.m_53Smplr).w, 0.0, 1.0) * 255.0) * 0.0039215688593685626983642578125) * 1.0, 0.0, 1.0));
    float4 _646 = _91((*spvDescriptorSet0.m_28), in.m_33, spvDescriptorSet1.m_54, spvDescriptorSet1.m_54Smplr);
    float4 _662 = float4(fast::clamp((round(fast::clamp((*spvDescriptorSet0.m_28)._m25[2].xyz, float3(0.0), float3(1.0)) * 255.0) * 0.0039215688593685626983642578125) * 1.0, float3(0.0), float3(1.0)), fast::clamp((round(fast::clamp(fast::min(fast::clamp(_567, float4(0.0), float4(1.0)).w + _646.w, 1.0) * (*spvDescriptorSet0.m_28)._m25[2].w, 0.0, 1.0) * 255.0) * 0.0039215688593685626983642578125) * 1.0, 0.0, 1.0));
    if (int(_662.w * 255.0) <= (*spvDescriptorSet0.m_28)._m1)
    {
        discard_fragment();
    }
    float _672 = gl_FragCoord.z * 128.0;
    float _675 = fast::clamp(floor(_672), 0.0, 127.0);
    float4 _682 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord((int(_675) + (*spvDescriptorSet0.m_28)._m10)));
    float3 _692 = mix((*spvDescriptorSet0.m_28)._m19, _662.xyz, float3(fast::clamp(fma(_672 - _675, _682.y, _682.x), 0.0, 1.0)));
    out.m_41 = round(float4(_692.x, _692.y, _692.z, _662.w) * 255.0) * 0.0039215688593685626983642578125;
    return out;
}

