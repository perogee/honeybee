#pragma clang diagnostic ignored "-Wmissing-prototypes"
#pragma clang diagnostic ignored "-Wmissing-braces"

#include <metal_stdlib>
#include <simd/simd.h>

using namespace metal;

template<typename T, size_t Num>
struct spvUnsafeArray
{
    T elements[Num ? Num : 1];
    
    thread T& operator [] (size_t pos) thread
    {
        return elements[pos];
    }
    constexpr const thread T& operator [] (size_t pos) const thread
    {
        return elements[pos];
    }
    
    device T& operator [] (size_t pos) device
    {
        return elements[pos];
    }
    constexpr const device T& operator [] (size_t pos) const device
    {
        return elements[pos];
    }
    
    constexpr const constant T& operator [] (size_t pos) const constant
    {
        return elements[pos];
    }
    
    threadgroup T& operator [] (size_t pos) threadgroup
    {
        return elements[pos];
    }
    constexpr const threadgroup T& operator [] (size_t pos) const threadgroup
    {
        return elements[pos];
    }
};

// Returns 2D texture coords corresponding to 1D texel buffer coords
static inline __attribute__((always_inline))
uint2 spvTexelBufferCoord(uint tc)
{
    return uint2(tc % 4096, tc / 4096);
}

constant uint c0_tmp [[function_constant(0)]];
constant uint c0 = is_function_constant_defined(c0_tmp) ? c0_tmp : 0u;
constant uint c1_tmp [[function_constant(1)]];
constant uint c1 = is_function_constant_defined(c1_tmp) ? c1_tmp : 0u;
constant uint c2_tmp [[function_constant(2)]];
constant uint c2 = is_function_constant_defined(c2_tmp) ? c2_tmp : 0u;
constant uint c3_tmp [[function_constant(3)]];
constant uint c3 = is_function_constant_defined(c3_tmp) ? c3_tmp : 0u;
constant uint4 _159 = uint4(c0, c1, c2, c3);
constant uint c4_tmp [[function_constant(4)]];
constant uint c4 = is_function_constant_defined(c4_tmp) ? c4_tmp : 0u;
constant uint c5_tmp [[function_constant(5)]];
constant uint c5 = is_function_constant_defined(c5_tmp) ? c5_tmp : 0u;
constant uint c6_tmp [[function_constant(6)]];
constant uint c6 = is_function_constant_defined(c6_tmp) ? c6_tmp : 0u;
constant uint c7_tmp [[function_constant(7)]];
constant uint c7 = is_function_constant_defined(c7_tmp) ? c7_tmp : 0u;
constant uint4 _165 = uint4(c4, c5, c6, c7);
constant uint c8_tmp [[function_constant(8)]];
constant uint c8 = is_function_constant_defined(c8_tmp) ? c8_tmp : 0u;
constant uint c9_tmp [[function_constant(9)]];
constant uint c9 = is_function_constant_defined(c9_tmp) ? c9_tmp : 0u;
constant uint c10_tmp [[function_constant(10)]];
constant uint c10 = is_function_constant_defined(c10_tmp) ? c10_tmp : 0u;
constant uint c11_tmp [[function_constant(11)]];
constant uint c11 = is_function_constant_defined(c11_tmp) ? c11_tmp : 0u;
constant uint4 _171 = uint4(c8, c9, c10, c11);
constant uint c12_tmp [[function_constant(12)]];
constant uint c12 = is_function_constant_defined(c12_tmp) ? c12_tmp : 0u;
constant uint c13_tmp [[function_constant(13)]];
constant uint c13 = is_function_constant_defined(c13_tmp) ? c13_tmp : 0u;
constant uint c14_tmp [[function_constant(14)]];
constant uint c14 = is_function_constant_defined(c14_tmp) ? c14_tmp : 0u;
constant uint c15_tmp [[function_constant(15)]];
constant uint c15 = is_function_constant_defined(c15_tmp) ? c15_tmp : 0u;
constant uint4 _177 = uint4(c12, c13, c14, c15);
constant uint c16_tmp [[function_constant(16)]];
constant uint c16 = is_function_constant_defined(c16_tmp) ? c16_tmp : 0u;
constant uint c17_tmp [[function_constant(17)]];
constant uint c17 = is_function_constant_defined(c17_tmp) ? c17_tmp : 0u;
constant uint c18_tmp [[function_constant(18)]];
constant uint c18 = is_function_constant_defined(c18_tmp) ? c18_tmp : 0u;
constant uint c19_tmp [[function_constant(19)]];
constant uint c19 = is_function_constant_defined(c19_tmp) ? c19_tmp : 0u;
constant uint4 _183 = uint4(c16, c17, c18, c19);
constant uint c20_tmp [[function_constant(20)]];
constant uint c20 = is_function_constant_defined(c20_tmp) ? c20_tmp : 0u;
constant uint c21_tmp [[function_constant(21)]];
constant uint c21 = is_function_constant_defined(c21_tmp) ? c21_tmp : 0u;
constant uint c22_tmp [[function_constant(22)]];
constant uint c22 = is_function_constant_defined(c22_tmp) ? c22_tmp : 0u;
constant uint c23_tmp [[function_constant(23)]];
constant uint c23 = is_function_constant_defined(c23_tmp) ? c23_tmp : 0u;
constant uint4 _189 = uint4(c20, c21, c22, c23);
constant int c32_tmp [[function_constant(32)]];
constant int c32 = is_function_constant_defined(c32_tmp) ? c32_tmp : 0;
constant int c33_tmp [[function_constant(33)]];
constant int c33 = is_function_constant_defined(c33_tmp) ? c33_tmp : 0;
constant int c34_tmp [[function_constant(34)]];
constant int c34 = is_function_constant_defined(c34_tmp) ? c34_tmp : 0;
constant int c35_tmp [[function_constant(35)]];
constant int c35 = is_function_constant_defined(c35_tmp) ? c35_tmp : 0;
constant int4 u_tex2 = int4(c32, c33, c34, c35);
constant int c140_tmp [[function_constant(140)]];
constant int c140 = is_function_constant_defined(c140_tmp) ? c140_tmp : 0;
constant int c141_tmp [[function_constant(141)]];
constant int c141 = is_function_constant_defined(c141_tmp) ? c141_tmp : 0;
constant int c142_tmp [[function_constant(142)]];
constant int c142 = is_function_constant_defined(c142_tmp) ? c142_tmp : 0;
constant int c143_tmp [[function_constant(143)]];
constant int c143 = is_function_constant_defined(c143_tmp) ? c143_tmp : 0;
constant int4 u_fb2 = int4(c140, c141, c142, c143);
constant int _373 = u_fb2.y;
constant bool _374 = (_373 == 0);

struct LightSrc
{
    float3 specular_0;
    float3 specular_1;
    float3 diffuse;
    float3 ambient;
    float3 position;
    packed_float3 spot_direction;
    float dist_atten_bias;
    float dist_atten_scale;
    char _m0_final_padding[12];
};

struct fs_data
{
    int framebuffer_scale;
    int alphatest_ref;
    float depth_scale;
    float depth_offset;
    float shadow_bias_constant;
    float shadow_bias_linear;
    int scissor_x1;
    int scissor_y1;
    int scissor_x2;
    int scissor_y2;
    int fog_lut_offset;
    int proctex_noise_lut_offset;
    int proctex_color_map_offset;
    int proctex_alpha_map_offset;
    int proctex_lut_offset;
    int proctex_diff_lut_offset;
    float proctex_bias;
    int shadow_texture_bias;
    int4 lighting_lut_offset[6];
    float3 fog_color;
    float2 proctex_noise_f;
    float2 proctex_noise_a;
    float2 proctex_noise_p;
    float3 lighting_global_ambient;
    LightSrc light_src[8];
    float4 const_color[6];
    float4 tev_combiner_buffer_color;
    float3 tex_lod_bias;
    float4 tex_border_color[3];
    float4 blend_color;
};

constant int c28_tmp [[function_constant(28)]];
constant int c28 = is_function_constant_defined(c28_tmp) ? c28_tmp : 0;
constant int c29_tmp [[function_constant(29)]];
constant int c29 = is_function_constant_defined(c29_tmp) ? c29_tmp : 0;
constant int c30_tmp [[function_constant(30)]];
constant int c30 = is_function_constant_defined(c30_tmp) ? c30_tmp : 0;
constant int c31_tmp [[function_constant(31)]];
constant int c31 = is_function_constant_defined(c31_tmp) ? c31_tmp : 0;
constant int4 u_tex = int4(c28, c29, c30, c31);
constant int c24_tmp [[function_constant(24)]];
constant int c24 = is_function_constant_defined(c24_tmp) ? c24_tmp : 0;
constant int c25_tmp [[function_constant(25)]];
constant int c25 = is_function_constant_defined(c25_tmp) ? c25_tmp : 0;
constant int c26_tmp [[function_constant(26)]];
constant int c26 = is_function_constant_defined(c26_tmp) ? c26_tmp : 0;
constant int c27_tmp [[function_constant(27)]];
constant int c27 = is_function_constant_defined(c27_tmp) ? c27_tmp : 0;
constant int4 u_fb = int4(c24, c25, c26, c27);
constant int _1324 = u_tex.y;
constant bool _1325 = (_1324 != 0);
constant int _1412 = u_tex2.x;
constant bool _1413 = (_1412 != 0);
constant int c36_tmp [[function_constant(36)]];
constant int c36 = is_function_constant_defined(c36_tmp) ? c36_tmp : 0;
constant int c37_tmp [[function_constant(37)]];
constant int c37 = is_function_constant_defined(c37_tmp) ? c37_tmp : 0;
constant int c38_tmp [[function_constant(38)]];
constant int c38 = is_function_constant_defined(c38_tmp) ? c38_tmp : 0;
constant int c39_tmp [[function_constant(39)]];
constant int c39 = is_function_constant_defined(c39_tmp) ? c39_tmp : 0;
constant int c40_tmp [[function_constant(40)]];
constant int c40 = is_function_constant_defined(c40_tmp) ? c40_tmp : 0;
constant int c41_tmp [[function_constant(41)]];
constant int c41 = is_function_constant_defined(c41_tmp) ? c41_tmp : 0;
constant int c42_tmp [[function_constant(42)]];
constant int c42 = is_function_constant_defined(c42_tmp) ? c42_tmp : 0;
constant int c43_tmp [[function_constant(43)]];
constant int c43 = is_function_constant_defined(c43_tmp) ? c43_tmp : 0;
constant int c44_tmp [[function_constant(44)]];
constant int c44 = is_function_constant_defined(c44_tmp) ? c44_tmp : 0;
constant int c45_tmp [[function_constant(45)]];
constant int c45 = is_function_constant_defined(c45_tmp) ? c45_tmp : 0;
constant int c46_tmp [[function_constant(46)]];
constant int c46 = is_function_constant_defined(c46_tmp) ? c46_tmp : 0;
constant int c47_tmp [[function_constant(47)]];
constant int c47 = is_function_constant_defined(c47_tmp) ? c47_tmp : 0;
constant int c48_tmp [[function_constant(48)]];
constant int c48 = is_function_constant_defined(c48_tmp) ? c48_tmp : 0;
constant int c49_tmp [[function_constant(49)]];
constant int c49 = is_function_constant_defined(c49_tmp) ? c49_tmp : 0;
constant int c50_tmp [[function_constant(50)]];
constant int c50 = is_function_constant_defined(c50_tmp) ? c50_tmp : 0;
constant int c51_tmp [[function_constant(51)]];
constant int c51 = is_function_constant_defined(c51_tmp) ? c51_tmp : 0;
constant int c52_tmp [[function_constant(52)]];
constant int c52 = is_function_constant_defined(c52_tmp) ? c52_tmp : 0;
constant int c53_tmp [[function_constant(53)]];
constant int c53 = is_function_constant_defined(c53_tmp) ? c53_tmp : 0;
constant int c54_tmp [[function_constant(54)]];
constant int c54 = is_function_constant_defined(c54_tmp) ? c54_tmp : 0;
constant int c55_tmp [[function_constant(55)]];
constant int c55 = is_function_constant_defined(c55_tmp) ? c55_tmp : 0;
constant int c56_tmp [[function_constant(56)]];
constant int c56 = is_function_constant_defined(c56_tmp) ? c56_tmp : 0;
constant int c57_tmp [[function_constant(57)]];
constant int c57 = is_function_constant_defined(c57_tmp) ? c57_tmp : 0;
constant int c58_tmp [[function_constant(58)]];
constant int c58 = is_function_constant_defined(c58_tmp) ? c58_tmp : 0;
constant int c59_tmp [[function_constant(59)]];
constant int c59 = is_function_constant_defined(c59_tmp) ? c59_tmp : 0;
constant int c60_tmp [[function_constant(60)]];
constant int c60 = is_function_constant_defined(c60_tmp) ? c60_tmp : 0;
constant int c61_tmp [[function_constant(61)]];
constant int c61 = is_function_constant_defined(c61_tmp) ? c61_tmp : 0;
constant int c62_tmp [[function_constant(62)]];
constant int c62 = is_function_constant_defined(c62_tmp) ? c62_tmp : 0;
constant int c63_tmp [[function_constant(63)]];
constant int c63 = is_function_constant_defined(c63_tmp) ? c63_tmp : 0;
constant int c64_tmp [[function_constant(64)]];
constant int c64 = is_function_constant_defined(c64_tmp) ? c64_tmp : 0;
constant int c65_tmp [[function_constant(65)]];
constant int c65 = is_function_constant_defined(c65_tmp) ? c65_tmp : 0;
constant int c66_tmp [[function_constant(66)]];
constant int c66 = is_function_constant_defined(c66_tmp) ? c66_tmp : 0;
constant int c67_tmp [[function_constant(67)]];
constant int c67 = is_function_constant_defined(c67_tmp) ? c67_tmp : 0;
constant int c68_tmp [[function_constant(68)]];
constant int c68 = is_function_constant_defined(c68_tmp) ? c68_tmp : 0;
constant int c69_tmp [[function_constant(69)]];
constant int c69 = is_function_constant_defined(c69_tmp) ? c69_tmp : 0;
constant int c70_tmp [[function_constant(70)]];
constant int c70 = is_function_constant_defined(c70_tmp) ? c70_tmp : 0;
constant int c71_tmp [[function_constant(71)]];
constant int c71 = is_function_constant_defined(c71_tmp) ? c71_tmp : 0;
constant int c72_tmp [[function_constant(72)]];
constant int c72 = is_function_constant_defined(c72_tmp) ? c72_tmp : 0;
constant int c73_tmp [[function_constant(73)]];
constant int c73 = is_function_constant_defined(c73_tmp) ? c73_tmp : 0;
constant int c74_tmp [[function_constant(74)]];
constant int c74 = is_function_constant_defined(c74_tmp) ? c74_tmp : 0;
constant int c75_tmp [[function_constant(75)]];
constant int c75 = is_function_constant_defined(c75_tmp) ? c75_tmp : 0;
constant int c76_tmp [[function_constant(76)]];
constant int c76 = is_function_constant_defined(c76_tmp) ? c76_tmp : 0;
constant int c77_tmp [[function_constant(77)]];
constant int c77 = is_function_constant_defined(c77_tmp) ? c77_tmp : 0;
constant int c78_tmp [[function_constant(78)]];
constant int c78 = is_function_constant_defined(c78_tmp) ? c78_tmp : 0;
constant int c79_tmp [[function_constant(79)]];
constant int c79 = is_function_constant_defined(c79_tmp) ? c79_tmp : 0;
constant float c80_tmp [[function_constant(80)]];
constant float c80 = is_function_constant_defined(c80_tmp) ? c80_tmp : 0.0;
constant float c81_tmp [[function_constant(81)]];
constant float c81 = is_function_constant_defined(c81_tmp) ? c81_tmp : 0.0;
constant float c82_tmp [[function_constant(82)]];
constant float c82 = is_function_constant_defined(c82_tmp) ? c82_tmp : 0.0;
constant float c83_tmp [[function_constant(83)]];
constant float c83 = is_function_constant_defined(c83_tmp) ? c83_tmp : 0.0;
constant float c84_tmp [[function_constant(84)]];
constant float c84 = is_function_constant_defined(c84_tmp) ? c84_tmp : 0.0;
constant float c85_tmp [[function_constant(85)]];
constant float c85 = is_function_constant_defined(c85_tmp) ? c85_tmp : 0.0;
constant float c86_tmp [[function_constant(86)]];
constant float c86 = is_function_constant_defined(c86_tmp) ? c86_tmp : 0.0;
constant float c87_tmp [[function_constant(87)]];
constant float c87 = is_function_constant_defined(c87_tmp) ? c87_tmp : 0.0;
constant int c88_tmp [[function_constant(88)]];
constant int c88 = is_function_constant_defined(c88_tmp) ? c88_tmp : 0;
constant int c89_tmp [[function_constant(89)]];
constant int c89 = is_function_constant_defined(c89_tmp) ? c89_tmp : 0;
constant int c90_tmp [[function_constant(90)]];
constant int c90 = is_function_constant_defined(c90_tmp) ? c90_tmp : 0;
constant int c91_tmp [[function_constant(91)]];
constant int c91 = is_function_constant_defined(c91_tmp) ? c91_tmp : 0;
constant int c92_tmp [[function_constant(92)]];
constant int c92 = is_function_constant_defined(c92_tmp) ? c92_tmp : 0;
constant int c93_tmp [[function_constant(93)]];
constant int c93 = is_function_constant_defined(c93_tmp) ? c93_tmp : 0;
constant int c94_tmp [[function_constant(94)]];
constant int c94 = is_function_constant_defined(c94_tmp) ? c94_tmp : 0;
constant int c95_tmp [[function_constant(95)]];
constant int c95 = is_function_constant_defined(c95_tmp) ? c95_tmp : 0;
constant int c96_tmp [[function_constant(96)]];
constant int c96 = is_function_constant_defined(c96_tmp) ? c96_tmp : 0;
constant int c97_tmp [[function_constant(97)]];
constant int c97 = is_function_constant_defined(c97_tmp) ? c97_tmp : 0;
constant int c98_tmp [[function_constant(98)]];
constant int c98 = is_function_constant_defined(c98_tmp) ? c98_tmp : 0;
constant int c99_tmp [[function_constant(99)]];
constant int c99 = is_function_constant_defined(c99_tmp) ? c99_tmp : 0;
constant int c100_tmp [[function_constant(100)]];
constant int c100 = is_function_constant_defined(c100_tmp) ? c100_tmp : 0;
constant int c101_tmp [[function_constant(101)]];
constant int c101 = is_function_constant_defined(c101_tmp) ? c101_tmp : 0;
constant int c102_tmp [[function_constant(102)]];
constant int c102 = is_function_constant_defined(c102_tmp) ? c102_tmp : 0;
constant int c103_tmp [[function_constant(103)]];
constant int c103 = is_function_constant_defined(c103_tmp) ? c103_tmp : 0;
constant int c104_tmp [[function_constant(104)]];
constant int c104 = is_function_constant_defined(c104_tmp) ? c104_tmp : 0;
constant int c105_tmp [[function_constant(105)]];
constant int c105 = is_function_constant_defined(c105_tmp) ? c105_tmp : 0;
constant int c106_tmp [[function_constant(106)]];
constant int c106 = is_function_constant_defined(c106_tmp) ? c106_tmp : 0;
constant int c107_tmp [[function_constant(107)]];
constant int c107 = is_function_constant_defined(c107_tmp) ? c107_tmp : 0;
constant int c108_tmp [[function_constant(108)]];
constant int c108 = is_function_constant_defined(c108_tmp) ? c108_tmp : 0;
constant int c109_tmp [[function_constant(109)]];
constant int c109 = is_function_constant_defined(c109_tmp) ? c109_tmp : 0;
constant int c110_tmp [[function_constant(110)]];
constant int c110 = is_function_constant_defined(c110_tmp) ? c110_tmp : 0;
constant int c111_tmp [[function_constant(111)]];
constant int c111 = is_function_constant_defined(c111_tmp) ? c111_tmp : 0;
constant int c112_tmp [[function_constant(112)]];
constant int c112 = is_function_constant_defined(c112_tmp) ? c112_tmp : 0;
constant int c113_tmp [[function_constant(113)]];
constant int c113 = is_function_constant_defined(c113_tmp) ? c113_tmp : 0;
constant int c114_tmp [[function_constant(114)]];
constant int c114 = is_function_constant_defined(c114_tmp) ? c114_tmp : 0;
constant int c115_tmp [[function_constant(115)]];
constant int c115 = is_function_constant_defined(c115_tmp) ? c115_tmp : 0;
constant int c116_tmp [[function_constant(116)]];
constant int c116 = is_function_constant_defined(c116_tmp) ? c116_tmp : 0;
constant int c117_tmp [[function_constant(117)]];
constant int c117 = is_function_constant_defined(c117_tmp) ? c117_tmp : 0;
constant int c118_tmp [[function_constant(118)]];
constant int c118 = is_function_constant_defined(c118_tmp) ? c118_tmp : 0;
constant int c119_tmp [[function_constant(119)]];
constant int c119 = is_function_constant_defined(c119_tmp) ? c119_tmp : 0;
constant int c120_tmp [[function_constant(120)]];
constant int c120 = is_function_constant_defined(c120_tmp) ? c120_tmp : 0;
constant int c121_tmp [[function_constant(121)]];
constant int c121 = is_function_constant_defined(c121_tmp) ? c121_tmp : 0;
constant int c122_tmp [[function_constant(122)]];
constant int c122 = is_function_constant_defined(c122_tmp) ? c122_tmp : 0;
constant int c123_tmp [[function_constant(123)]];
constant int c123 = is_function_constant_defined(c123_tmp) ? c123_tmp : 0;
constant int c124_tmp [[function_constant(124)]];
constant int c124 = is_function_constant_defined(c124_tmp) ? c124_tmp : 0;
constant int c125_tmp [[function_constant(125)]];
constant int c125 = is_function_constant_defined(c125_tmp) ? c125_tmp : 0;
constant int c126_tmp [[function_constant(126)]];
constant int c126 = is_function_constant_defined(c126_tmp) ? c126_tmp : 0;
constant int c127_tmp [[function_constant(127)]];
constant int c127 = is_function_constant_defined(c127_tmp) ? c127_tmp : 0;
constant int c128_tmp [[function_constant(128)]];
constant int c128 = is_function_constant_defined(c128_tmp) ? c128_tmp : 0;
constant int c129_tmp [[function_constant(129)]];
constant int c129 = is_function_constant_defined(c129_tmp) ? c129_tmp : 0;
constant int c130_tmp [[function_constant(130)]];
constant int c130 = is_function_constant_defined(c130_tmp) ? c130_tmp : 0;
constant int c131_tmp [[function_constant(131)]];
constant int c131 = is_function_constant_defined(c131_tmp) ? c131_tmp : 0;
constant int c132_tmp [[function_constant(132)]];
constant int c132 = is_function_constant_defined(c132_tmp) ? c132_tmp : 0;
constant int c133_tmp [[function_constant(133)]];
constant int c133 = is_function_constant_defined(c133_tmp) ? c133_tmp : 0;
constant int c134_tmp [[function_constant(134)]];
constant int c134 = is_function_constant_defined(c134_tmp) ? c134_tmp : 0;
constant int c135_tmp [[function_constant(135)]];
constant int c135 = is_function_constant_defined(c135_tmp) ? c135_tmp : 0;
constant float c136_tmp [[function_constant(136)]];
constant float c136 = is_function_constant_defined(c136_tmp) ? c136_tmp : 0.0;
constant float c137_tmp [[function_constant(137)]];
constant float c137 = is_function_constant_defined(c137_tmp) ? c137_tmp : 0.0;
constant float c138_tmp [[function_constant(138)]];
constant float c138 = is_function_constant_defined(c138_tmp) ? c138_tmp : 0.0;
constant float c139_tmp [[function_constant(139)]];
constant float c139 = is_function_constant_defined(c139_tmp) ? c139_tmp : 0.0;
constant float4 u_proctex_lod = float4(c136, c137, c138, c139);

struct spvDescriptorSetBuffer0
{
    constant fs_data* m_398 [[id(0)]];
    texture2d<float> texture_buffer_lut_lf [[id(1)]];
};

struct spvDescriptorSetBuffer1
{
    texture2d<float> tex0 [[id(0)]];
    sampler tex0Smplr [[id(1)]];
    texturecube<float> tex0_cube [[id(2)]];
    sampler tex0_cubeSmplr [[id(3)]];
    texture2d<float> tex1 [[id(4)]];
    sampler tex1Smplr [[id(5)]];
    texture2d<float> tex2 [[id(6)]];
    sampler tex2Smplr [[id(7)]];
};

struct spvDescriptorSetBuffer2
{
    texture2d<uint> shadow_buffer [[id(0)]];
};

struct main0_out
{
    float4 color [[color(0)]];
};

struct main0_in
{
    float4 primary_color [[user(locn1)]];
    float2 texcoord0 [[user(locn2)]];
    float2 texcoord1 [[user(locn3)]];
    float2 texcoord2 [[user(locn4)]];
    float texcoord0_w [[user(locn5)]];
};

static inline __attribute__((always_inline))
float4 byteround(thread const float4& x)
{
    return round(x * 255.0) * 0.0039215688593685626983642578125;
}

static inline __attribute__((always_inline))
float LodFromDerivatives(thread const float2& duv, thread const int2& size)
{
    float2 d = duv * float2(size);
    return log2(fast::max(d.x, d.y));
}

static inline __attribute__((always_inline))
uint2 DecodeShadow(thread const uint& pixel)
{
    return uint2(pixel >> uint(8), pixel & 255u);
}

static inline __attribute__((always_inline))
float CompareShadow(thread const uint& pixel, thread const uint& z)
{
    uint param = pixel;
    uint2 p = DecodeShadow(param);
    return (p.x <= z) ? 0.0 : (float(p.y) * 0.0039215688593685626983642578125);
}

static inline __attribute__((always_inline))
float SampleShadow2D(thread const int2& uv, thread const uint& z, texture2d<uint> shadow_buffer)
{
    if (any(bool4(uv < int2(0), uv >= int2(shadow_buffer.get_width(), shadow_buffer.get_height()))))
    {
        return 1.0;
    }
    uint param = shadow_buffer.read(uint2(uv)).x;
    uint param_1 = z;
    return CompareShadow(param, param_1);
}

static inline __attribute__((always_inline))
float mix2(thread const float4& s, thread const float2& a)
{
    float2 t = mix(s.xy, s.zw, a.yy);
    return mix(t.x, t.y, a.x);
}

static inline __attribute__((always_inline))
float4 shadowTexture(thread float2& uv, thread const float& w, texture2d<uint> shadow_buffer, constant fs_data& _398)
{
    if (_374)
    {
        uv /= float2(w);
    }
    uint z = uint(max(0, (int(fast::min(abs(w), 1.0) * 16777215.0) - _398.shadow_texture_bias)));
    float2 coord = (float2(int2(shadow_buffer.get_width(), shadow_buffer.get_height())) * uv) - float2(0.5);
    float2 coord_floor = floor(coord);
    float2 f = coord - coord_floor;
    int2 i = int2(coord_floor);
    int2 param = i;
    uint param_1 = z;
    int2 param_2 = i + int2(1, 0);
    uint param_3 = z;
    int2 param_4 = i + int2(0, 1);
    uint param_5 = z;
    int2 param_6 = i + int2(1);
    uint param_7 = z;
    float4 s = float4(SampleShadow2D(param, param_1, shadow_buffer), SampleShadow2D(param_2, param_3, shadow_buffer), SampleShadow2D(param_4, param_5, shadow_buffer), SampleShadow2D(param_6, param_7, shadow_buffer));
    float4 param_8 = s;
    float2 param_9 = f;
    return float4(mix2(param_8, param_9));
}

static inline __attribute__((always_inline))
bool BorderS(thread const int& unit)
{
    return (u_tex2.y & (1 << (unit * 2))) != 0;
}

static inline __attribute__((always_inline))
bool BorderT(thread const int& unit)
{
    return (u_tex2.y & (1 << ((unit * 2) + 1))) != 0;
}

static inline __attribute__((always_inline))
bool OutsideBorder(thread const int& unit, thread const float2& uv)
{
    int param = unit;
    bool _245 = BorderS(param);
    bool _259;
    if (_245)
    {
        bool _250 = uv.x < 0.0;
        bool _258;
        if (!_250)
        {
            _258 = uv.x > 1.0;
        }
        else
        {
            _258 = _250;
        }
        _259 = _258;
    }
    else
    {
        _259 = _245;
    }
    bool _279;
    if (!_259)
    {
        int param_1 = unit;
        bool _265 = BorderT(param_1);
        bool _278;
        if (_265)
        {
            bool _270 = uv.y < 0.0;
            bool _277;
            if (!_270)
            {
                _277 = uv.y > 1.0;
            }
            else
            {
                _277 = _270;
            }
            _278 = _277;
        }
        else
        {
            _278 = _265;
        }
        _279 = _278;
    }
    else
    {
        _279 = _259;
    }
    return _279;
}

static inline __attribute__((always_inline))
float4 SampleTexUnit0(thread const float2& duv, texture2d<uint> shadow_buffer, constant fs_data& _398, texture2d<float> tex0, sampler tex0Smplr, thread float2& texcoord0, thread float& texcoord0_w, texturecube<float> tex0_cube, sampler tex0_cubeSmplr)
{
    int type = u_tex.x;
    float4 result;
    if (type == 0)
    {
        float2 param = duv;
        int2 param_1 = int2(tex0.get_width(), tex0.get_height());
        result = tex0.sample(tex0Smplr, texcoord0, level(LodFromDerivatives(param, param_1) + _398.tex_lod_bias.x));
    }
    else
    {
        if (type == 3)
        {
            float3 _507 = float3(texcoord0, texcoord0_w);
            result = tex0.sample(tex0Smplr, _507.xy / _507.z);
        }
        else
        {
            if (type == 1)
            {
                result = tex0_cube.sample(tex0_cubeSmplr, float3(texcoord0, texcoord0_w));
            }
            else
            {
                if (type == 2)
                {
                    float2 param_2 = texcoord0;
                    float param_3 = texcoord0_w;
                    float4 _534 = shadowTexture(param_2, param_3, shadow_buffer, _398);
                    result = _534;
                }
                else
                {
                    return float4(0.0);
                }
            }
        }
    }
    int param_4 = 0;
    float2 param_5 = texcoord0;
    float4 _541;
    if (OutsideBorder(param_4, param_5))
    {
        _541 = _398.tex_border_color[0];
    }
    else
    {
        _541 = result;
    }
    return _541;
}

static inline __attribute__((always_inline))
float4 SampleTexUnit1(thread const float2& duv, constant fs_data& _398, texture2d<float> tex1, sampler tex1Smplr, thread float2& texcoord1)
{
    float2 param = duv;
    int2 param_1 = int2(tex1.get_width(), tex1.get_height());
    float4 result = tex1.sample(tex1Smplr, texcoord1, level(LodFromDerivatives(param, param_1) + _398.tex_lod_bias.y));
    int param_2 = 1;
    float2 param_3 = texcoord1;
    float4 _573;
    if (OutsideBorder(param_2, param_3))
    {
        _573 = _398.tex_border_color[1];
    }
    else
    {
        _573 = result;
    }
    return _573;
}

static inline __attribute__((always_inline))
float4 SampleTexUnit2(thread const float2& uv, thread const float2& duv, constant fs_data& _398, texture2d<float> tex2, sampler tex2Smplr)
{
    float2 param = duv;
    int2 param_1 = int2(tex2.get_width(), tex2.get_height());
    float4 result = tex2.sample(tex2Smplr, uv, level(LodFromDerivatives(param, param_1) + _398.tex_lod_bias.z));
    int param_2 = 2;
    float2 param_3 = uv;
    float4 _603;
    if (OutsideBorder(param_2, param_3))
    {
        _603 = _398.tex_border_color[2];
    }
    else
    {
        _603 = result;
    }
    return _603;
}

static inline __attribute__((always_inline))
uint4 u_tev_f(thread const int& i)
{
    switch (i)
    {
        case 0:
        {
            return _159;
        }
        case 1:
        {
            return _165;
        }
        case 2:
        {
            return _171;
        }
        case 3:
        {
            return _177;
        }
        case 4:
        {
            return _183;
        }
        case 5:
        {
            return _189;
        }
    }
    return uint4(0u);
}

static inline __attribute__((always_inline))
uint Multiplier(thread const uint& scale)
{
    uint _868;
    if (scale < 3u)
    {
        _868 = 1u << scale;
    }
    else
    {
        _868 = 1u;
    }
    return _868;
}

static inline __attribute__((always_inline))
float4 GetSource(thread const uint& source, thread const int& stage, thread float4& primary_fragment_color, thread float4& secondary_fragment_color, thread float4& combiner_buffer, thread float4& combiner_output, constant fs_data& _398, thread float4& rounded_primary_color, thread spvUnsafeArray<float4, 4>& texel)
{
    switch (source)
    {
        case 0u:
        {
            return rounded_primary_color;
        }
        case 1u:
        {
            return primary_fragment_color;
        }
        case 2u:
        {
            return secondary_fragment_color;
        }
        case 3u:
        {
            return texel[0];
        }
        case 4u:
        {
            return texel[1];
        }
        case 5u:
        {
            return texel[2];
        }
        case 6u:
        {
            return texel[3];
        }
        case 13u:
        {
            return combiner_buffer;
        }
        case 14u:
        {
            return _398.const_color[stage];
        }
        case 15u:
        {
            return combiner_output;
        }
        default:
        {
            return float4(0.0);
        }
    }
}

static inline __attribute__((always_inline))
float3 ColorModifier(thread const uint& modifier, thread const float4& v)
{
    switch (modifier)
    {
        case 0u:
        {
            return v.xyz;
        }
        case 1u:
        {
            return float3(1.0) - v.xyz;
        }
        case 2u:
        {
            return v.www;
        }
        case 3u:
        {
            return float3(1.0) - v.www;
        }
        case 4u:
        {
            return v.xxx;
        }
        case 5u:
        {
            return float3(1.0) - v.xxx;
        }
        case 8u:
        {
            return v.yyy;
        }
        case 9u:
        {
            return float3(1.0) - v.yyy;
        }
        case 12u:
        {
            return v.zzz;
        }
        case 13u:
        {
            return float3(1.0) - v.zzz;
        }
        default:
        {
            return float3(0.0);
        }
    }
}

static inline __attribute__((always_inline))
float3 ColorCombine(thread const uint& op, thread const float3& r1, thread const float3& r2, thread const float3& r3)
{
    switch (op)
    {
        case 0u:
        {
            return r1;
        }
        case 1u:
        {
            return r1 * r2;
        }
        case 2u:
        {
            return r1 + r2;
        }
        case 3u:
        {
            return (r1 + r2) - float3(0.5);
        }
        case 4u:
        {
            return mix(r2, r1, r3);
        }
        case 5u:
        {
            return r1 - r2;
        }
        case 6u:
        case 7u:
        {
            return float3(dot(r1 - float3(0.5), r2 - float3(0.5)) * 4.0);
        }
        case 8u:
        {
            return fma(r1, r2, r3);
        }
        case 9u:
        {
            return fast::min(r1 + r2, float3(1.0)) * r3;
        }
        default:
        {
            return float3(0.0);
        }
    }
}

static inline __attribute__((always_inline))
float3 byteround(thread const float3& x)
{
    return round(x * 255.0) * 0.0039215688593685626983642578125;
}

static inline __attribute__((always_inline))
float AlphaModifier(thread const uint& modifier, thread const float4& v)
{
    switch (modifier)
    {
        case 0u:
        {
            return v.w;
        }
        case 1u:
        {
            return 1.0 - v.w;
        }
        case 2u:
        {
            return v.x;
        }
        case 3u:
        {
            return 1.0 - v.x;
        }
        case 4u:
        {
            return v.y;
        }
        case 5u:
        {
            return 1.0 - v.y;
        }
        case 6u:
        {
            return v.z;
        }
        case 7u:
        {
            return 1.0 - v.z;
        }
        default:
        {
            return 0.0;
        }
    }
}

static inline __attribute__((always_inline))
float AlphaCombine(thread const uint& op, thread const float& r1, thread const float& r2, thread const float& r3)
{
    switch (op)
    {
        case 0u:
        {
            return r1;
        }
        case 1u:
        {
            return r1 * r2;
        }
        case 2u:
        {
            return r1 + r2;
        }
        case 3u:
        {
            return (r1 + r2) - 0.5;
        }
        case 4u:
        {
            return mix(r2, r1, r3);
        }
        case 5u:
        {
            return r1 - r2;
        }
        case 8u:
        {
            return fma(r1, r2, r3);
        }
        case 9u:
        {
            return fast::min(r1 + r2, 1.0) * r3;
        }
        default:
        {
            return 0.0;
        }
    }
}

static inline __attribute__((always_inline))
float byteround(thread const float& x)
{
    return round(x * 255.0) * 0.0039215688593685626983642578125;
}

static inline __attribute__((always_inline))
void RunTevStage(thread const int& index, thread float4& primary_fragment_color, thread float4& secondary_fragment_color, thread float4& combiner_buffer, thread float4& combiner_output, constant fs_data& _398, thread float4& rounded_primary_color, thread spvUnsafeArray<float4, 4>& texel, thread float4& next_combiner_buffer)
{
    int param = index;
    uint4 stage = u_tev_f(param);
    uint cs1 = extract_bits(stage.x, uint(0), uint(4));
    uint cs2 = extract_bits(stage.x, uint(4), uint(4));
    uint cs3 = extract_bits(stage.x, uint(8), uint(4));
    uint as1 = extract_bits(stage.x, uint(16), uint(4));
    uint as2 = extract_bits(stage.x, uint(20), uint(4));
    uint as3 = extract_bits(stage.x, uint(24), uint(4));
    uint cm1 = extract_bits(stage.y, uint(0), uint(4));
    uint cm2 = extract_bits(stage.y, uint(4), uint(4));
    uint cm3 = extract_bits(stage.y, uint(8), uint(4));
    uint am1 = extract_bits(stage.y, uint(12), uint(3));
    uint am2 = extract_bits(stage.y, uint(16), uint(3));
    uint am3 = extract_bits(stage.y, uint(20), uint(3));
    uint color_op = extract_bits(stage.z, uint(0), uint(4));
    uint alpha_op = extract_bits(stage.z, uint(16), uint(4));
    uint param_1 = extract_bits(stage.w, uint(0), uint(2));
    uint color_mul = Multiplier(param_1);
    uint param_2 = extract_bits(stage.w, uint(16), uint(2));
    uint alpha_mul = Multiplier(param_2);
    bool pass_through = (((((((color_op == 0u) && (alpha_op == 0u)) && (cs1 == 15u)) && (as1 == 15u)) && (cm1 == 0u)) && (am1 == 0u)) && (color_mul == 1u)) && (alpha_mul == 1u);
    if (!pass_through)
    {
        bool first = index == 0;
        uint param_3 = (first && (cs1 == 15u)) ? cs3 : cs1;
        int param_4 = index;
        uint param_5 = cm1;
        float4 param_6 = GetSource(param_3, param_4, primary_fragment_color, secondary_fragment_color, combiner_buffer, combiner_output, _398, rounded_primary_color, texel);
        float3 color_results_1 = ColorModifier(param_5, param_6);
        float3 color_results_2 = float3(0.0);
        float3 color_results_3 = float3(0.0);
        if (color_op != 0u)
        {
            uint param_7 = (first && (cs2 == 15u)) ? cs3 : cs2;
            int param_8 = index;
            uint param_9 = cm2;
            float4 param_10 = GetSource(param_7, param_8, primary_fragment_color, secondary_fragment_color, combiner_buffer, combiner_output, _398, rounded_primary_color, texel);
            color_results_2 = ColorModifier(param_9, param_10);
        }
        if ((color_op == 4u) || (color_op >= 8u))
        {
            uint param_11 = cs3;
            int param_12 = index;
            uint param_13 = cm3;
            float4 param_14 = GetSource(param_11, param_12, primary_fragment_color, secondary_fragment_color, combiner_buffer, combiner_output, _398, rounded_primary_color, texel);
            color_results_3 = ColorModifier(param_13, param_14);
        }
        uint param_15 = color_op;
        float3 param_16 = color_results_1;
        float3 param_17 = color_results_2;
        float3 param_18 = color_results_3;
        float3 param_19 = fast::clamp(ColorCombine(param_15, param_16, param_17, param_18), float3(0.0), float3(1.0));
        float3 color_output = byteround(param_19);
        float alpha_output;
        if (color_op == 7u)
        {
            alpha_output = color_output.x;
        }
        else
        {
            uint param_20 = (first && (as1 == 15u)) ? as3 : as1;
            int param_21 = index;
            uint param_22 = am1;
            float4 param_23 = GetSource(param_20, param_21, primary_fragment_color, secondary_fragment_color, combiner_buffer, combiner_output, _398, rounded_primary_color, texel);
            float alpha_results_1 = AlphaModifier(param_22, param_23);
            float alpha_results_2 = 0.0;
            float alpha_results_3 = 0.0;
            if (alpha_op != 0u)
            {
                uint param_24 = (first && (as2 == 15u)) ? as3 : as2;
                int param_25 = index;
                uint param_26 = am2;
                float4 param_27 = GetSource(param_24, param_25, primary_fragment_color, secondary_fragment_color, combiner_buffer, combiner_output, _398, rounded_primary_color, texel);
                alpha_results_2 = AlphaModifier(param_26, param_27);
            }
            if ((alpha_op == 4u) || (alpha_op >= 8u))
            {
                uint param_28 = as3;
                int param_29 = index;
                uint param_30 = am3;
                float4 param_31 = GetSource(param_28, param_29, primary_fragment_color, secondary_fragment_color, combiner_buffer, combiner_output, _398, rounded_primary_color, texel);
                alpha_results_3 = AlphaModifier(param_30, param_31);
            }
            uint param_32 = alpha_op;
            float param_33 = alpha_results_1;
            float param_34 = alpha_results_2;
            float param_35 = alpha_results_3;
            float param_36 = fast::clamp(AlphaCombine(param_32, param_33, param_34, param_35), 0.0, 1.0);
            alpha_output = byteround(param_36);
        }
        combiner_output = float4(fast::clamp(color_output * float(color_mul), float3(0.0), float3(1.0)), fast::clamp(alpha_output * float(alpha_mul), 0.0, 1.0));
    }
    combiner_buffer = next_combiner_buffer;
    if (index < 4)
    {
        int update_mask = u_tex.z;
        if ((update_mask & (1 << index)) != 0)
        {
            next_combiner_buffer.x = combiner_output.xyz.x;
            next_combiner_buffer.y = combiner_output.xyz.y;
            next_combiner_buffer.z = combiner_output.xyz.z;
        }
        if (((update_mask >> 4) & (1 << index)) != 0)
        {
            next_combiner_buffer.w = combiner_output.w;
        }
    }
}

static inline __attribute__((always_inline))
bool AlphaTestFails(thread const int& func, thread float4& combiner_output, constant fs_data& _398)
{
    int alpha = int(combiner_output.w * 255.0);
    switch (func)
    {
        case 0:
        {
            return true;
        }
        case 2:
        {
            return alpha != _398.alphatest_ref;
        }
        case 3:
        {
            return alpha == _398.alphatest_ref;
        }
        case 4:
        {
            return alpha >= _398.alphatest_ref;
        }
        case 5:
        {
            return alpha > _398.alphatest_ref;
        }
        case 6:
        {
            return alpha <= _398.alphatest_ref;
        }
        case 7:
        {
            return alpha < _398.alphatest_ref;
        }
        default:
        {
            return false;
        }
    }
}

static inline __attribute__((always_inline))
void ShadeFragment(thread float4& primary_fragment_color, thread float4& secondary_fragment_color, thread float4& combiner_buffer, thread float4& combiner_output, texture2d<uint> shadow_buffer, constant fs_data& _398, texture2d<float> tex0, sampler tex0Smplr, thread float2& texcoord0, thread float& texcoord0_w, texturecube<float> tex0_cube, sampler tex0_cubeSmplr, texture2d<float> tex1, sampler tex1Smplr, thread float2& texcoord1, texture2d<float> tex2, sampler tex2Smplr, thread float4& rounded_primary_color, thread spvUnsafeArray<float4, 4>& texel, thread float4& next_combiner_buffer, thread float4& primary_color, thread float4& gl_FragCoord, thread float2& texcoord2, texture2d<float> texture_buffer_lut_lf, thread float4& color)
{
    float4 param = primary_color;
    rounded_primary_color = byteround(param);
    int alpha_test_func = u_fb.x;
    if (alpha_test_func == 0)
    {
        discard_fragment();
    }
    int scissor_mode = u_fb.y;
    if (scissor_mode != 0)
    {
        bool _1259 = gl_FragCoord.x >= float(_398.scissor_x1);
        bool _1269;
        if (_1259)
        {
            _1269 = gl_FragCoord.y >= float(_398.scissor_y1);
        }
        else
        {
            _1269 = _1259;
        }
        bool _1278;
        if (_1269)
        {
            _1278 = gl_FragCoord.x < float(_398.scissor_x2);
        }
        else
        {
            _1278 = _1269;
        }
        bool _1288;
        if (_1278)
        {
            _1288 = gl_FragCoord.y < float(_398.scissor_y2);
        }
        else
        {
            _1288 = _1278;
        }
        bool inside = _1288;
        bool _1291;
        if (scissor_mode == 3)
        {
            _1291 = !inside;
        }
        else
        {
            _1291 = inside;
        }
        if (_1291)
        {
            discard_fragment();
        }
    }
    float depth = gl_FragCoord.z;
    int texel_mask = u_tex2.w;
    float2 duv0 = fast::max(abs(dfdx(texcoord0)), abs(dfdy(texcoord0)));
    float2 duv1 = fast::max(abs(dfdx(texcoord1)), abs(dfdy(texcoord1)));
    float2 uv2 = select(texcoord2, texcoord1, bool2(_1325));
    float2 duv2 = fast::max(abs(dfdx(uv2)), abs(dfdy(uv2)));
    float4 _1342;
    if ((texel_mask & 1) != 0)
    {
        float2 param_1 = duv0;
        _1342 = SampleTexUnit0(param_1, shadow_buffer, _398, tex0, tex0Smplr, texcoord0, texcoord0_w, tex0_cube, tex0_cubeSmplr);
    }
    else
    {
        _1342 = float4(0.0);
    }
    texel[0] = _1342;
    float4 _1354;
    if ((texel_mask & 2) != 0)
    {
        float2 param_2 = duv1;
        _1354 = SampleTexUnit1(param_2, _398, tex1, tex1Smplr, texcoord1);
    }
    else
    {
        _1354 = float4(0.0);
    }
    texel[1] = _1354;
    float4 _1366;
    if ((texel_mask & 4) != 0)
    {
        float2 param_3 = uv2;
        float2 param_4 = duv2;
        _1366 = SampleTexUnit2(param_3, param_4, _398, tex2, tex2Smplr);
    }
    else
    {
        _1366 = float4(0.0);
    }
    texel[2] = _1366;
    texel[3] = float4(0.0);
    next_combiner_buffer = _398.tev_combiner_buffer_color;
    int num_stages = min(u_fb2.w, 6);
    for (int i = 0; i < num_stages; i++)
    {
        int param_5 = i;
        RunTevStage(param_5, primary_fragment_color, secondary_fragment_color, combiner_buffer, combiner_output, _398, rounded_primary_color, texel, next_combiner_buffer);
    }
    int param_6 = alpha_test_func;
    if (AlphaTestFails(param_6, combiner_output, _398))
    {
        discard_fragment();
    }
    int fog_mode = u_tex.w;
    if (fog_mode == 5)
    {
        float _1414;
        if (_1413)
        {
            _1414 = (1.0 - depth) * 128.0;
        }
        else
        {
            _1414 = depth * 128.0;
        }
        float fog_index = _1414;
        float fog_i = fast::clamp(floor(fog_index), 0.0, 127.0);
        float fog_f = fog_index - fog_i;
        float2 fog_lut_entry = texture_buffer_lut_lf.read(spvTexelBufferCoord((int(fog_i) + _398.fog_lut_offset))).xy;
        float fog_factor = fast::clamp(fog_lut_entry.x + (fog_lut_entry.y * fog_f), 0.0, 1.0);
        float4 _1462 = combiner_output;
        float3 _1466 = mix(_398.fog_color, _1462.xyz, float3(fog_factor));
        combiner_output.x = _1466.x;
        combiner_output.y = _1466.y;
        combiner_output.z = _1466.z;
    }
    float4 param_7 = combiner_output;
    combiner_output = byteround(param_7);
    color = combiner_output;
    int logic_op = u_fb.w;
    if (logic_op == 0)
    {
        color = float4(0.0);
    }
    else
    {
        if (logic_op == 4)
        {
            color = float4(1.0);
        }
    }
}

fragment main0_out main0(main0_in in [[stage_in]], constant spvDescriptorSetBuffer0& spvDescriptorSet0 [[buffer(0)]], constant spvDescriptorSetBuffer1& spvDescriptorSet1 [[buffer(1)]], constant spvDescriptorSetBuffer2& spvDescriptorSet2 [[buffer(2)]], float4 gl_FragCoord [[position]])
{
    main0_out out = {};
    float4 primary_fragment_color = float4(0.0);
    float4 secondary_fragment_color = float4(0.0);
    float4 combiner_buffer = float4(0.0);
    float4 combiner_output = float4(0.0);
    float3 light_vector = float3(0.0);
    float3 spot_dir = float3(0.0);
    float3 view_direction = float3(0.0);
    float3 half_direction = float3(0.0);
    float4 rounded_primary_color;
    spvUnsafeArray<float4, 4> texel;
    float4 next_combiner_buffer;
    ShadeFragment(primary_fragment_color, secondary_fragment_color, combiner_buffer, combiner_output, spvDescriptorSet2.shadow_buffer, (*spvDescriptorSet0.m_398), spvDescriptorSet1.tex0, spvDescriptorSet1.tex0Smplr, in.texcoord0, in.texcoord0_w, spvDescriptorSet1.tex0_cube, spvDescriptorSet1.tex0_cubeSmplr, spvDescriptorSet1.tex1, spvDescriptorSet1.tex1Smplr, in.texcoord1, spvDescriptorSet1.tex2, spvDescriptorSet1.tex2Smplr, rounded_primary_color, texel, next_combiner_buffer, in.primary_color, gl_FragCoord, in.texcoord2, spvDescriptorSet0.texture_buffer_lut_lf, out.color);
    float3 normal;
    float3 tangent;
    return out;
}

