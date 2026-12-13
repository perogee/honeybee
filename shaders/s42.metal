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
    float _241 = fast::clamp(fma((*spvDescriptorSet0.m_28)._m24[0]._m7, length((*spvDescriptorSet0.m_28)._m24[0]._m4), (*spvDescriptorSet0.m_28)._m24[0]._m6), 0.0, 1.0);
    int _247 = int(fast::clamp(floor(_241 * 256.0), 0.0, 255.0));
    float4 _261 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[16 >> 2][16 & 3] + _247)));
    float _264 = fma(_261.y, fma(_241, 256.0, -float(_247)), _261.x);
    float _266 = fast::max(dot(_226, float3((*spvDescriptorSet0.m_28)._m24[0]._m5)), 0.0);
    int _270 = int(fast::clamp(floor(_266 * 256.0), 0.0, 255.0));
    float4 _279 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[int(0u) >> 2][int(0u) & 3] + _270)));
    float3 _312 = (*spvDescriptorSet0.m_28)._m24[1]._m4 + in.m_39;
    float3 _314 = fast::normalize(_312);
    float3 _318 = fast::normalize(in.m_39) + _314;
    float _320 = fast::max(dot(_314, _209), 0.0);
    float _324 = fast::max(dot(_209, fast::normalize(_318)), 0.0);
    int _328 = int(fast::clamp(floor(_324 * 256.0), 0.0, 255.0));
    float4 _337 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[int(9u) >> 2][int(9u) & 3] + _328)));
    float _341 = 1.0 * fma(_337.y, fma(_324, 256.0, -float(_328)), _337.x);
    float _347 = fast::clamp(fma((*spvDescriptorSet0.m_28)._m24[1]._m7, length(_312), (*spvDescriptorSet0.m_28)._m24[1]._m6), 0.0, 1.0);
    int _352 = int(fast::clamp(floor(_347 * 256.0), 0.0, 255.0));
    float4 _361 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[17 >> 2][17 & 3] + _352)));
    float _364 = fma(_361.y, fma(_347, 256.0, -float(_352)), _361.x);
    float _365 = dot(_318, _318);
    float _371 = fast::max(dot(_314, float3((*spvDescriptorSet0.m_28)._m24[1]._m5)), 0.0);
    int _375 = int(fast::clamp(floor(_371 * 256.0), 0.0, 255.0));
    float4 _384 = spvDescriptorSet0.m_48.read(spvTexelBufferCoord(((*spvDescriptorSet0.m_28)._m18[int(0u) >> 2][int(0u) & 3] + _375)));
    float4 _428 = _61((*spvDescriptorSet0.m_28), in.m_32, spvDescriptorSet1.m_53, spvDescriptorSet1.m_53Smplr);
    float _451 = fast::clamp((*spvDescriptorSet0.m_28)._m25[0].w - fast::clamp((float4(0.0, 0.0, 0.0, 1.0) + float4((((((*spvDescriptorSet0.m_28)._m24[0]._m0 * (1.0 * fma(_279.y, fma(_266, 256.0, -float(_270)), _279.x))) + ((float3(1.0) * 1.0) * (*spvDescriptorSet0.m_28)._m24[0]._m1)) * 1.0) * _264) * 1.0, 0.0)) + float4((((((*spvDescriptorSet0.m_28)._m24[1]._m0 * (1.0 * fma(_384.y, fma(_371, 256.0, -float(_375)), _384.x))) + (((float3(1.0) * 1.0) * (*spvDescriptorSet0.m_28)._m24[1]._m1) * ((_365 == 0.0) ? 0.0 : fast::min(_320 / _365, 1.0)))) * 1.0) * _364) * _341, 0.0), float4(0.0), float4(1.0)).w, 0.0, 1.0) * 255.0;
    float4 _458 = float4(fast::clamp((round(fast::clamp((fast::clamp(((float4(0.0, 0.0, 0.0, 1.0) + float4(((((*spvDescriptorSet0.m_28)._m24[0]._m2 * fast::max(dot(_226, _209), 0.0)) + (*spvDescriptorSet0.m_28)._m24[0]._m3) * _264) * 1.0, 0.0)) + float4(((((*spvDescriptorSet0.m_28)._m24[1]._m2 * _320) + (*spvDescriptorSet0.m_28)._m24[1]._m3) * _364) * _341, 0.0)) + float4((*spvDescriptorSet0.m_28)._m23, 0.0), float4(0.0), float4(1.0)).xyz + (float3(1.0) - _428.xyz)) - float3(0.5), float3(0.0), float3(1.0)) * 255.0) * 0.0039215688593685626983642578125) * 1.0, float3(0.0), float3(1.0)), fast::clamp((round(_451) * 0.0039215688593685626983642578125) * 1.0, 0.0, 1.0));
    if (int(_458.w * 255.0) <= (*spvDescriptorSet0.m_28)._m1)
    {
        discard_fragment();
    }
    out.m_41 = round(_458 * 255.0) * 0.0039215688593685626983642578125;
    return out;
}

