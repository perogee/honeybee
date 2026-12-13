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
constant uint4 _324 = uint4(c0, c1, c2, c3);
constant uint c4_tmp [[function_constant(4)]];
constant uint c4 = is_function_constant_defined(c4_tmp) ? c4_tmp : 0u;
constant uint c5_tmp [[function_constant(5)]];
constant uint c5 = is_function_constant_defined(c5_tmp) ? c5_tmp : 0u;
constant uint c6_tmp [[function_constant(6)]];
constant uint c6 = is_function_constant_defined(c6_tmp) ? c6_tmp : 0u;
constant uint c7_tmp [[function_constant(7)]];
constant uint c7 = is_function_constant_defined(c7_tmp) ? c7_tmp : 0u;
constant uint4 _330 = uint4(c4, c5, c6, c7);
constant uint c8_tmp [[function_constant(8)]];
constant uint c8 = is_function_constant_defined(c8_tmp) ? c8_tmp : 0u;
constant uint c9_tmp [[function_constant(9)]];
constant uint c9 = is_function_constant_defined(c9_tmp) ? c9_tmp : 0u;
constant uint c10_tmp [[function_constant(10)]];
constant uint c10 = is_function_constant_defined(c10_tmp) ? c10_tmp : 0u;
constant uint c11_tmp [[function_constant(11)]];
constant uint c11 = is_function_constant_defined(c11_tmp) ? c11_tmp : 0u;
constant uint4 _336 = uint4(c8, c9, c10, c11);
constant uint c12_tmp [[function_constant(12)]];
constant uint c12 = is_function_constant_defined(c12_tmp) ? c12_tmp : 0u;
constant uint c13_tmp [[function_constant(13)]];
constant uint c13 = is_function_constant_defined(c13_tmp) ? c13_tmp : 0u;
constant uint c14_tmp [[function_constant(14)]];
constant uint c14 = is_function_constant_defined(c14_tmp) ? c14_tmp : 0u;
constant uint c15_tmp [[function_constant(15)]];
constant uint c15 = is_function_constant_defined(c15_tmp) ? c15_tmp : 0u;
constant uint4 _342 = uint4(c12, c13, c14, c15);
constant uint c16_tmp [[function_constant(16)]];
constant uint c16 = is_function_constant_defined(c16_tmp) ? c16_tmp : 0u;
constant uint c17_tmp [[function_constant(17)]];
constant uint c17 = is_function_constant_defined(c17_tmp) ? c17_tmp : 0u;
constant uint c18_tmp [[function_constant(18)]];
constant uint c18 = is_function_constant_defined(c18_tmp) ? c18_tmp : 0u;
constant uint c19_tmp [[function_constant(19)]];
constant uint c19 = is_function_constant_defined(c19_tmp) ? c19_tmp : 0u;
constant uint4 _348 = uint4(c16, c17, c18, c19);
constant uint c20_tmp [[function_constant(20)]];
constant uint c20 = is_function_constant_defined(c20_tmp) ? c20_tmp : 0u;
constant uint c21_tmp [[function_constant(21)]];
constant uint c21 = is_function_constant_defined(c21_tmp) ? c21_tmp : 0u;
constant uint c22_tmp [[function_constant(22)]];
constant uint c22 = is_function_constant_defined(c22_tmp) ? c22_tmp : 0u;
constant uint c23_tmp [[function_constant(23)]];
constant uint c23 = is_function_constant_defined(c23_tmp) ? c23_tmp : 0u;
constant uint4 _354 = uint4(c20, c21, c22, c23);
constant int c36_tmp [[function_constant(36)]];
constant int c36 = is_function_constant_defined(c36_tmp) ? c36_tmp : 0;
constant int c37_tmp [[function_constant(37)]];
constant int c37 = is_function_constant_defined(c37_tmp) ? c37_tmp : 0;
constant int c38_tmp [[function_constant(38)]];
constant int c38 = is_function_constant_defined(c38_tmp) ? c38_tmp : 0;
constant int c39_tmp [[function_constant(39)]];
constant int c39 = is_function_constant_defined(c39_tmp) ? c39_tmp : 0;
constant int4 _370 = int4(c36, c37, c38, c39);
constant int c40_tmp [[function_constant(40)]];
constant int c40 = is_function_constant_defined(c40_tmp) ? c40_tmp : 0;
constant int c41_tmp [[function_constant(41)]];
constant int c41 = is_function_constant_defined(c41_tmp) ? c41_tmp : 0;
constant int c42_tmp [[function_constant(42)]];
constant int c42 = is_function_constant_defined(c42_tmp) ? c42_tmp : 0;
constant int c43_tmp [[function_constant(43)]];
constant int c43 = is_function_constant_defined(c43_tmp) ? c43_tmp : 0;
constant int4 _376 = int4(c40, c41, c42, c43);
constant int c44_tmp [[function_constant(44)]];
constant int c44 = is_function_constant_defined(c44_tmp) ? c44_tmp : 0;
constant int c45_tmp [[function_constant(45)]];
constant int c45 = is_function_constant_defined(c45_tmp) ? c45_tmp : 0;
constant int c46_tmp [[function_constant(46)]];
constant int c46 = is_function_constant_defined(c46_tmp) ? c46_tmp : 0;
constant int c47_tmp [[function_constant(47)]];
constant int c47 = is_function_constant_defined(c47_tmp) ? c47_tmp : 0;
constant int4 _382 = int4(c44, c45, c46, c47);
constant int c48_tmp [[function_constant(48)]];
constant int c48 = is_function_constant_defined(c48_tmp) ? c48_tmp : 0;
constant int c49_tmp [[function_constant(49)]];
constant int c49 = is_function_constant_defined(c49_tmp) ? c49_tmp : 0;
constant int c50_tmp [[function_constant(50)]];
constant int c50 = is_function_constant_defined(c50_tmp) ? c50_tmp : 0;
constant int c51_tmp [[function_constant(51)]];
constant int c51 = is_function_constant_defined(c51_tmp) ? c51_tmp : 0;
constant int4 _388 = int4(c48, c49, c50, c51);
constant int c52_tmp [[function_constant(52)]];
constant int c52 = is_function_constant_defined(c52_tmp) ? c52_tmp : 0;
constant int c53_tmp [[function_constant(53)]];
constant int c53 = is_function_constant_defined(c53_tmp) ? c53_tmp : 0;
constant int c54_tmp [[function_constant(54)]];
constant int c54 = is_function_constant_defined(c54_tmp) ? c54_tmp : 0;
constant int c55_tmp [[function_constant(55)]];
constant int c55 = is_function_constant_defined(c55_tmp) ? c55_tmp : 0;
constant int4 _408 = int4(c52, c53, c54, c55);
constant int c56_tmp [[function_constant(56)]];
constant int c56 = is_function_constant_defined(c56_tmp) ? c56_tmp : 0;
constant int c57_tmp [[function_constant(57)]];
constant int c57 = is_function_constant_defined(c57_tmp) ? c57_tmp : 0;
constant int c58_tmp [[function_constant(58)]];
constant int c58 = is_function_constant_defined(c58_tmp) ? c58_tmp : 0;
constant int c59_tmp [[function_constant(59)]];
constant int c59 = is_function_constant_defined(c59_tmp) ? c59_tmp : 0;
constant int4 _414 = int4(c56, c57, c58, c59);
constant int c60_tmp [[function_constant(60)]];
constant int c60 = is_function_constant_defined(c60_tmp) ? c60_tmp : 0;
constant int c61_tmp [[function_constant(61)]];
constant int c61 = is_function_constant_defined(c61_tmp) ? c61_tmp : 0;
constant int c62_tmp [[function_constant(62)]];
constant int c62 = is_function_constant_defined(c62_tmp) ? c62_tmp : 0;
constant int c63_tmp [[function_constant(63)]];
constant int c63 = is_function_constant_defined(c63_tmp) ? c63_tmp : 0;
constant int4 _420 = int4(c60, c61, c62, c63);
constant int c64_tmp [[function_constant(64)]];
constant int c64 = is_function_constant_defined(c64_tmp) ? c64_tmp : 0;
constant int c65_tmp [[function_constant(65)]];
constant int c65 = is_function_constant_defined(c65_tmp) ? c65_tmp : 0;
constant int c66_tmp [[function_constant(66)]];
constant int c66 = is_function_constant_defined(c66_tmp) ? c66_tmp : 0;
constant int c67_tmp [[function_constant(67)]];
constant int c67 = is_function_constant_defined(c67_tmp) ? c67_tmp : 0;
constant int4 _426 = int4(c64, c65, c66, c67);
constant int c68_tmp [[function_constant(68)]];
constant int c68 = is_function_constant_defined(c68_tmp) ? c68_tmp : 0;
constant int c69_tmp [[function_constant(69)]];
constant int c69 = is_function_constant_defined(c69_tmp) ? c69_tmp : 0;
constant int c70_tmp [[function_constant(70)]];
constant int c70 = is_function_constant_defined(c70_tmp) ? c70_tmp : 0;
constant int c71_tmp [[function_constant(71)]];
constant int c71 = is_function_constant_defined(c71_tmp) ? c71_tmp : 0;
constant int4 _432 = int4(c68, c69, c70, c71);
constant int c72_tmp [[function_constant(72)]];
constant int c72 = is_function_constant_defined(c72_tmp) ? c72_tmp : 0;
constant int c73_tmp [[function_constant(73)]];
constant int c73 = is_function_constant_defined(c73_tmp) ? c73_tmp : 0;
constant int c74_tmp [[function_constant(74)]];
constant int c74 = is_function_constant_defined(c74_tmp) ? c74_tmp : 0;
constant int c75_tmp [[function_constant(75)]];
constant int c75 = is_function_constant_defined(c75_tmp) ? c75_tmp : 0;
constant int4 _438 = int4(c72, c73, c74, c75);
constant int c76_tmp [[function_constant(76)]];
constant int c76 = is_function_constant_defined(c76_tmp) ? c76_tmp : 0;
constant int c77_tmp [[function_constant(77)]];
constant int c77 = is_function_constant_defined(c77_tmp) ? c77_tmp : 0;
constant int c78_tmp [[function_constant(78)]];
constant int c78 = is_function_constant_defined(c78_tmp) ? c78_tmp : 0;
constant int c79_tmp [[function_constant(79)]];
constant int c79 = is_function_constant_defined(c79_tmp) ? c79_tmp : 0;
constant int4 _444 = int4(c76, c77, c78, c79);
constant float c80_tmp [[function_constant(80)]];
constant float c80 = is_function_constant_defined(c80_tmp) ? c80_tmp : 0.0;
constant float c81_tmp [[function_constant(81)]];
constant float c81 = is_function_constant_defined(c81_tmp) ? c81_tmp : 0.0;
constant float c82_tmp [[function_constant(82)]];
constant float c82 = is_function_constant_defined(c82_tmp) ? c82_tmp : 0.0;
constant float c83_tmp [[function_constant(83)]];
constant float c83 = is_function_constant_defined(c83_tmp) ? c83_tmp : 0.0;
constant float4 _457 = float4(c80, c81, c82, c83);
constant float c84_tmp [[function_constant(84)]];
constant float c84 = is_function_constant_defined(c84_tmp) ? c84_tmp : 0.0;
constant float c85_tmp [[function_constant(85)]];
constant float c85 = is_function_constant_defined(c85_tmp) ? c85_tmp : 0.0;
constant float c86_tmp [[function_constant(86)]];
constant float c86 = is_function_constant_defined(c86_tmp) ? c86_tmp : 0.0;
constant float c87_tmp [[function_constant(87)]];
constant float c87 = is_function_constant_defined(c87_tmp) ? c87_tmp : 0.0;
constant float4 _463 = float4(c84, c85, c86, c87);
constant int c88_tmp [[function_constant(88)]];
constant int c88 = is_function_constant_defined(c88_tmp) ? c88_tmp : 0;
constant int c89_tmp [[function_constant(89)]];
constant int c89 = is_function_constant_defined(c89_tmp) ? c89_tmp : 0;
constant int c90_tmp [[function_constant(90)]];
constant int c90 = is_function_constant_defined(c90_tmp) ? c90_tmp : 0;
constant int c91_tmp [[function_constant(91)]];
constant int c91 = is_function_constant_defined(c91_tmp) ? c91_tmp : 0;
constant int4 _482 = int4(c88, c89, c90, c91);
constant int c92_tmp [[function_constant(92)]];
constant int c92 = is_function_constant_defined(c92_tmp) ? c92_tmp : 0;
constant int c93_tmp [[function_constant(93)]];
constant int c93 = is_function_constant_defined(c93_tmp) ? c93_tmp : 0;
constant int c94_tmp [[function_constant(94)]];
constant int c94 = is_function_constant_defined(c94_tmp) ? c94_tmp : 0;
constant int c95_tmp [[function_constant(95)]];
constant int c95 = is_function_constant_defined(c95_tmp) ? c95_tmp : 0;
constant int4 _488 = int4(c92, c93, c94, c95);
constant int c96_tmp [[function_constant(96)]];
constant int c96 = is_function_constant_defined(c96_tmp) ? c96_tmp : 0;
constant int c97_tmp [[function_constant(97)]];
constant int c97 = is_function_constant_defined(c97_tmp) ? c97_tmp : 0;
constant int c98_tmp [[function_constant(98)]];
constant int c98 = is_function_constant_defined(c98_tmp) ? c98_tmp : 0;
constant int c99_tmp [[function_constant(99)]];
constant int c99 = is_function_constant_defined(c99_tmp) ? c99_tmp : 0;
constant int4 _494 = int4(c96, c97, c98, c99);
constant int c100_tmp [[function_constant(100)]];
constant int c100 = is_function_constant_defined(c100_tmp) ? c100_tmp : 0;
constant int c101_tmp [[function_constant(101)]];
constant int c101 = is_function_constant_defined(c101_tmp) ? c101_tmp : 0;
constant int c102_tmp [[function_constant(102)]];
constant int c102 = is_function_constant_defined(c102_tmp) ? c102_tmp : 0;
constant int c103_tmp [[function_constant(103)]];
constant int c103 = is_function_constant_defined(c103_tmp) ? c103_tmp : 0;
constant int4 _500 = int4(c100, c101, c102, c103);
constant int c104_tmp [[function_constant(104)]];
constant int c104 = is_function_constant_defined(c104_tmp) ? c104_tmp : 0;
constant int c105_tmp [[function_constant(105)]];
constant int c105 = is_function_constant_defined(c105_tmp) ? c105_tmp : 0;
constant int c106_tmp [[function_constant(106)]];
constant int c106 = is_function_constant_defined(c106_tmp) ? c106_tmp : 0;
constant int c107_tmp [[function_constant(107)]];
constant int c107 = is_function_constant_defined(c107_tmp) ? c107_tmp : 0;
constant int4 _506 = int4(c104, c105, c106, c107);
constant int c108_tmp [[function_constant(108)]];
constant int c108 = is_function_constant_defined(c108_tmp) ? c108_tmp : 0;
constant int c109_tmp [[function_constant(109)]];
constant int c109 = is_function_constant_defined(c109_tmp) ? c109_tmp : 0;
constant int c110_tmp [[function_constant(110)]];
constant int c110 = is_function_constant_defined(c110_tmp) ? c110_tmp : 0;
constant int c111_tmp [[function_constant(111)]];
constant int c111 = is_function_constant_defined(c111_tmp) ? c111_tmp : 0;
constant int4 _512 = int4(c108, c109, c110, c111);
constant int c112_tmp [[function_constant(112)]];
constant int c112 = is_function_constant_defined(c112_tmp) ? c112_tmp : 0;
constant int c113_tmp [[function_constant(113)]];
constant int c113 = is_function_constant_defined(c113_tmp) ? c113_tmp : 0;
constant int c114_tmp [[function_constant(114)]];
constant int c114 = is_function_constant_defined(c114_tmp) ? c114_tmp : 0;
constant int c115_tmp [[function_constant(115)]];
constant int c115 = is_function_constant_defined(c115_tmp) ? c115_tmp : 0;
constant int4 _518 = int4(c112, c113, c114, c115);
constant int c116_tmp [[function_constant(116)]];
constant int c116 = is_function_constant_defined(c116_tmp) ? c116_tmp : 0;
constant int c117_tmp [[function_constant(117)]];
constant int c117 = is_function_constant_defined(c117_tmp) ? c117_tmp : 0;
constant int c118_tmp [[function_constant(118)]];
constant int c118 = is_function_constant_defined(c118_tmp) ? c118_tmp : 0;
constant int c119_tmp [[function_constant(119)]];
constant int c119 = is_function_constant_defined(c119_tmp) ? c119_tmp : 0;
constant int4 _524 = int4(c116, c117, c118, c119);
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
constant int _747 = u_fb2.y;
constant bool _748 = (_747 == 0);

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
constant int _2407 = u_tex.y;
constant bool _2408 = (_2407 != 0);
constant int _2501 = u_tex2.x;
constant bool _2502 = (_2501 != 0);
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
    constant fs_data* m_771 [[id(0)]];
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
    float4 normquat [[user(locn6)]];
    float3 view [[user(locn7)]];
    float3 gl_BaryCoordEXT [[barycentric_coord, center_perspective]];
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
float4 shadowTexture(thread float2& uv, thread const float& w, texture2d<uint> shadow_buffer, constant fs_data& _771)
{
    if (_748)
    {
        uv /= float2(w);
    }
    uint z = uint(max(0, (int(fast::min(abs(w), 1.0) * 16777215.0) - _771.shadow_texture_bias)));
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
    bool _619 = BorderS(param);
    bool _633;
    if (_619)
    {
        bool _624 = uv.x < 0.0;
        bool _632;
        if (!_624)
        {
            _632 = uv.x > 1.0;
        }
        else
        {
            _632 = _624;
        }
        _633 = _632;
    }
    else
    {
        _633 = _619;
    }
    bool _653;
    if (!_633)
    {
        int param_1 = unit;
        bool _639 = BorderT(param_1);
        bool _652;
        if (_639)
        {
            bool _644 = uv.y < 0.0;
            bool _651;
            if (!_644)
            {
                _651 = uv.y > 1.0;
            }
            else
            {
                _651 = _644;
            }
            _652 = _651;
        }
        else
        {
            _652 = _639;
        }
        _653 = _652;
    }
    else
    {
        _653 = _633;
    }
    return _653;
}

static inline __attribute__((always_inline))
float4 SampleTexUnit0(thread const float2& duv, texture2d<uint> shadow_buffer, constant fs_data& _771, texture2d<float> tex0, sampler tex0Smplr, thread float2& texcoord0, thread float& texcoord0_w, texturecube<float> tex0_cube, sampler tex0_cubeSmplr)
{
    int type = u_tex.x;
    float4 result;
    if (type == 0)
    {
        float2 param = duv;
        int2 param_1 = int2(tex0.get_width(), tex0.get_height());
        result = tex0.sample(tex0Smplr, texcoord0, level(LodFromDerivatives(param, param_1) + _771.tex_lod_bias.x));
    }
    else
    {
        if (type == 3)
        {
            float3 _879 = float3(texcoord0, texcoord0_w);
            result = tex0.sample(tex0Smplr, _879.xy / _879.z);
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
                    float4 _906 = shadowTexture(param_2, param_3, shadow_buffer, _771);
                    result = _906;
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
    float4 _913;
    if (OutsideBorder(param_4, param_5))
    {
        _913 = _771.tex_border_color[0];
    }
    else
    {
        _913 = result;
    }
    return _913;
}

static inline __attribute__((always_inline))
float4 SampleTexUnit1(thread const float2& duv, constant fs_data& _771, texture2d<float> tex1, sampler tex1Smplr, thread float2& texcoord1)
{
    float2 param = duv;
    int2 param_1 = int2(tex1.get_width(), tex1.get_height());
    float4 result = tex1.sample(tex1Smplr, texcoord1, level(LodFromDerivatives(param, param_1) + _771.tex_lod_bias.y));
    int param_2 = 1;
    float2 param_3 = texcoord1;
    float4 _945;
    if (OutsideBorder(param_2, param_3))
    {
        _945 = _771.tex_border_color[1];
    }
    else
    {
        _945 = result;
    }
    return _945;
}

static inline __attribute__((always_inline))
float4 SampleTexUnit2(thread const float2& uv, thread const float2& duv, constant fs_data& _771, texture2d<float> tex2, sampler tex2Smplr)
{
    float2 param = duv;
    int2 param_1 = int2(tex2.get_width(), tex2.get_height());
    float4 result = tex2.sample(tex2Smplr, uv, level(LodFromDerivatives(param, param_1) + _771.tex_lod_bias.z));
    int param_2 = 2;
    float2 param_3 = uv;
    float4 _974;
    if (OutsideBorder(param_2, param_3))
    {
        _974 = _771.tex_border_color[2];
    }
    else
    {
        _974 = result;
    }
    return _974;
}

static inline __attribute__((always_inline))
int4 u_light_f(thread const int& i)
{
    switch (i)
    {
        case 0:
        {
            return _370;
        }
        case 1:
        {
            return _376;
        }
        case 2:
        {
            return _382;
        }
        case 3:
        {
            return _388;
        }
    }
    return int4(0);
}

static inline __attribute__((always_inline))
float4 Texel(thread const int& unit, thread spvUnsafeArray<float4, 4>& texel)
{
    switch (unit & 3)
    {
        case 0:
        {
            return texel[0];
        }
        case 1:
        {
            return texel[1];
        }
        case 2:
        {
            return texel[2];
        }
        default:
        {
            return texel[3];
        }
    }
}

static inline __attribute__((always_inline))
float4 CorrectQuaternion(thread const float4& quat, thread const float3& bary)
{
    float4 quat_dx = dfdx(quat);
    float4 quat_dy = dfdy(quat);
    float2 bary_dx = dfdx(bary.xy);
    float2 bary_dy = dfdy(bary.xy);
    float det = (bary_dx.x * bary_dy.y) - (bary_dx.y * bary_dy.x);
    float4 edge_0 = ((quat_dx * bary_dy.y) - (quat_dy * bary_dx.y)) / float4(det);
    float4 edge_1 = ((quat_dy * bary_dx.x) - (quat_dx * bary_dy.x)) / float4(det);
    float4 quat_2 = (quat - (edge_0 * bary.x)) - (edge_1 * bary.y);
    float4 quat_0 = quat_2 + edge_0;
    float4 quat_1 = quat_2 + edge_1;
    float4 corrected = quat;
    if (dot(quat_0, quat_1) < 0.0)
    {
        corrected -= (quat_1 * (2.0 * bary.y));
    }
    if (dot(quat_0, quat_2) < 0.0)
    {
        corrected -= (quat_2 * (2.0 * bary.z));
    }
    return corrected;
}

static inline __attribute__((always_inline))
float3 quaternion_rotate(thread const float4& q, thread const float3& v)
{
    return v + (cross(q.xyz, cross(q.xyz, v) + (v * q.w)) * 2.0);
}

static inline __attribute__((always_inline))
int4 u_lights_f(thread const int& i)
{
    switch (i)
    {
        case 0:
        {
            return _482;
        }
        case 1:
        {
            return _488;
        }
        case 2:
        {
            return _494;
        }
        case 3:
        {
            return _500;
        }
        case 4:
        {
            return _506;
        }
        case 5:
        {
            return _512;
        }
        case 6:
        {
            return _518;
        }
        case 7:
        {
            return _524;
        }
    }
    return int4(0);
}

static inline __attribute__((always_inline))
int4 u_lut_f(thread const int& i)
{
    switch (i)
    {
        case 0:
        {
            return _408;
        }
        case 1:
        {
            return _414;
        }
        case 2:
        {
            return _420;
        }
        case 3:
        {
            return _426;
        }
        case 4:
        {
            return _432;
        }
        case 5:
        {
            return _438;
        }
        case 6:
        {
            return _444;
        }
    }
    return int4(0);
}

static inline __attribute__((always_inline))
float4 u_lut_scale_f(thread const int& i)
{
    switch (i)
    {
        case 0:
        {
            return _457;
        }
        case 1:
        {
            return _463;
        }
    }
    return float4(0.0);
}

static inline __attribute__((always_inline))
float LutScale(thread const int& lut)
{
    int param = lut >> 2;
    return u_lut_scale_f(param)[lut & 3];
}

static inline __attribute__((always_inline))
float LightingLutInput(thread const int& input_type, thread float3& light_vector, thread float3& spot_dir, thread float3& view_direction, thread float3& half_direction, thread float3& normal, thread float3& tangent)
{
    switch (input_type)
    {
        case 0:
        {
            return dot(normal, half_direction);
        }
        case 1:
        {
            return dot(view_direction, half_direction);
        }
        case 2:
        {
            return dot(normal, view_direction);
        }
        case 3:
        {
            return dot(light_vector, normal);
        }
        case 4:
        {
            return dot(light_vector, spot_dir);
        }
        case 5:
        {
            int param = 1;
            if (u_light_f(param).z == 8)
            {
                float3 half_angle_proj = half_direction - (normal * dot(normal, half_direction));
                return dot(half_angle_proj, tangent);
            }
            return 0.0;
        }
        default:
        {
            return 0.0;
        }
    }
}

static inline __attribute__((always_inline))
float LookupLightingLUT(thread const int& lut_index, thread const int& index, thread const float& delta, constant fs_data& _771, texture2d<float> texture_buffer_lut_lf)
{
    float2 entry = texture_buffer_lut_lf.read(spvTexelBufferCoord((_771.lighting_lut_offset[lut_index >> 2][lut_index & 3] + index))).xy;
    return entry.x + (entry.y * delta);
}

static inline __attribute__((always_inline))
float LookupLightingLUTUnsigned(thread const int& lut_index, thread const float& pos, constant fs_data& _771, texture2d<float> texture_buffer_lut_lf)
{
    int index = int(fast::clamp(floor(pos * 256.0), 0.0, 255.0));
    float delta = (pos * 256.0) - float(index);
    int param = lut_index;
    int param_1 = index;
    float param_2 = delta;
    return LookupLightingLUT(param, param_1, param_2, _771, texture_buffer_lut_lf);
}

static inline __attribute__((always_inline))
float LookupLightingLUTSigned(thread const int& lut_index, thread const float& pos, constant fs_data& _771, texture2d<float> texture_buffer_lut_lf)
{
    int index = int(fast::clamp(floor(pos * 128.0), -128.0, 127.0));
    float delta = (pos * 128.0) - float(index);
    if (index < 0)
    {
        index += 256;
    }
    int param = lut_index;
    int param_1 = index;
    float param_2 = delta;
    return LookupLightingLUT(param, param_1, param_2, _771, texture_buffer_lut_lf);
}

static inline __attribute__((always_inline))
float LightingLutValue(thread const int& lut, thread const int& lut_sampler, thread const int& light_num, thread float3& light_vector, thread float3& spot_dir, thread float3& view_direction, thread float3& half_direction, constant fs_data& _771, texture2d<float> texture_buffer_lut_lf, thread float3& normal, thread float3& tangent)
{
    int param = lut;
    int param_1 = u_lut_f(param).z;
    float index = LightingLutInput(param_1, light_vector, spot_dir, view_direction, half_direction, normal, tangent);
    int param_2 = lut;
    if (u_lut_f(param_2).y != 0)
    {
        int param_3 = light_num & 7;
        float _1138;
        if (u_lights_f(param_3).z != 0)
        {
            _1138 = abs(index);
        }
        else
        {
            _1138 = fast::max(index, 0.0);
        }
        index = _1138;
        int param_4 = lut_sampler;
        float param_5 = index;
        return LookupLightingLUTUnsigned(param_4, param_5, _771, texture_buffer_lut_lf);
    }
    int param_6 = lut_sampler;
    float param_7 = index;
    return LookupLightingLUTSigned(param_6, param_7, _771, texture_buffer_lut_lf);
}

static inline __attribute__((always_inline))
void ComputeLighting(thread float4& primary_fragment_color, thread float4& secondary_fragment_color, thread float3& light_vector, thread float3& spot_dir, thread float3& view_direction, thread float3& half_direction, thread spvUnsafeArray<float4, 4>& texel, constant fs_data& _771, texture2d<float> texture_buffer_lut_lf, thread float3& normal, thread float3& tangent, thread float4& normquat, thread float3& gl_BaryCoordEXT, thread float3& view)
{
    float4 diffuse_sum = float4(0.0, 0.0, 0.0, 1.0);
    float4 specular_sum = float4(0.0, 0.0, 0.0, 1.0);
    float light_distance = 0.0;
    float3 refl_value = float3(0.0);
    float dot_product = 0.0;
    float clamp_highlights = 1.0;
    float geo_factor = 1.0;
    int param = 0;
    int bump_mode = u_light_f(param).z;
    int param_1 = 0;
    int bump_selector = u_light_f(param_1).w;
    float3 surface_normal = float3(0.0, 0.0, 1.0);
    float3 surface_tangent = float3(1.0, 0.0, 0.0);
    if (bump_mode == 1)
    {
        int param_2 = bump_selector;
        surface_normal = (Texel(param_2, texel).xyz * 2.0) - float3(1.0);
        int param_3 = 1;
        if (u_light_f(param_3).x != 0)
        {
            float val = 1.0 - ((surface_normal.x * surface_normal.x) + (surface_normal.y * surface_normal.y));
            surface_normal.z = sqrt(fast::max(val, 0.0));
        }
    }
    else
    {
        if (bump_mode == 2)
        {
            int param_4 = bump_selector;
            surface_tangent = (Texel(param_4, texel).xyz * 2.0) - float3(1.0);
        }
    }
    float4 param_5 = normquat;
    float3 param_6 = gl_BaryCoordEXT;
    float4 normalized_normquat = fast::normalize(CorrectQuaternion(param_5, param_6));
    float4 param_7 = normalized_normquat;
    float3 param_8 = surface_normal;
    normal = quaternion_rotate(param_7, param_8);
    float4 param_9 = normalized_normquat;
    float3 param_10 = surface_tangent;
    tangent = quaternion_rotate(param_9, param_10);
    float4 shadow = float4(1.0);
    int param_11 = 2;
    if (u_light_f(param_11).y != 0)
    {
        int param_12 = 3;
        int param_13 = u_light_f(param_12).z;
        shadow = Texel(param_13, texel);
        int param_14 = 3;
        if (u_light_f(param_14).x != 0)
        {
            shadow = float4(1.0) - shadow;
        }
    }
    view_direction = fast::normalize(view);
    int param_15 = 0;
    int src_num = clamp(u_light_f(param_15).y, 0, 8);
    float _1418;
    float _1460;
    float _1478;
    float _1498;
    float3 _1595;
    float3 _1610;
    for (int light_index = 0; light_index < src_num; light_index++)
    {
        int param_16 = light_index;
        int4 light = u_lights_f(param_16);
        int num = light.x & 7;
        int flags = light.w;
        if (light.y != 0)
        {
            light_vector = _771.light_src[num].position;
        }
        else
        {
            light_vector = _771.light_src[num].position + view;
        }
        light_distance = length(light_vector);
        light_vector = fast::normalize(light_vector);
        spot_dir = float3(_771.light_src[num].spot_direction);
        float3 half_vector = view_direction + light_vector;
        half_direction = fast::normalize(half_vector);
        if (light.z != 0)
        {
            dot_product = abs(dot(light_vector, normal));
        }
        else
        {
            dot_product = fast::max(dot(light_vector, normal), 0.0);
        }
        int param_17 = 1;
        if (u_light_f(param_17).y != 0)
        {
            clamp_highlights = sign(dot_product);
        }
        float spot_atten = 1.0;
        bool _1362 = (flags & 2) != 0;
        bool _1369;
        if (_1362)
        {
            int param_18 = 2;
            _1369 = u_lut_f(param_18).x != 0;
        }
        else
        {
            _1369 = _1362;
        }
        if (_1369)
        {
            int param_19 = 2;
            int param_20 = 2;
            int param_21 = 8 + num;
            int param_22 = num;
            spot_atten = LutScale(param_19) * LightingLutValue(param_20, param_21, param_22, light_vector, spot_dir, view_direction, half_direction, _771, texture_buffer_lut_lf, normal, tangent);
        }
        float dist_atten = 1.0;
        if ((flags & 1) != 0)
        {
            float index = fast::clamp((_771.light_src[num].dist_atten_scale * light_distance) + _771.light_src[num].dist_atten_bias, 0.0, 1.0);
            int param_23 = 16 + num;
            float param_24 = index;
            dist_atten = LookupLightingLUTUnsigned(param_23, param_24, _771, texture_buffer_lut_lf);
        }
        if ((flags & 12) != 0)
        {
            geo_factor = dot(half_vector, half_vector);
            if (geo_factor == 0.0)
            {
                _1418 = 0.0;
            }
            else
            {
                _1418 = fast::min(dot_product / geo_factor, 1.0);
            }
            geo_factor = _1418;
        }
        float d0_lut_value = 1.0;
        int param_25 = 0;
        if (u_lut_f(param_25).x != 0)
        {
            int param_26 = 0;
            int param_27 = 0;
            int param_28 = 0;
            int param_29 = num;
            d0_lut_value = LutScale(param_26) * LightingLutValue(param_27, param_28, param_29, light_vector, spot_dir, view_direction, half_direction, _771, texture_buffer_lut_lf, normal, tangent);
        }
        float3 specular_0 = _771.light_src[num].specular_0 * d0_lut_value;
        if ((flags & 4) != 0)
        {
            specular_0 *= geo_factor;
        }
        int param_30 = 4;
        if (u_lut_f(param_30).x != 0)
        {
            int param_31 = 4;
            int param_32 = 4;
            int param_33 = 6;
            int param_34 = num;
            _1460 = LutScale(param_31) * LightingLutValue(param_32, param_33, param_34, light_vector, spot_dir, view_direction, half_direction, _771, texture_buffer_lut_lf, normal, tangent);
        }
        else
        {
            _1460 = 1.0;
        }
        refl_value.x = _1460;
        int param_35 = 5;
        if (u_lut_f(param_35).x != 0)
        {
            int param_36 = 5;
            int param_37 = 5;
            int param_38 = 5;
            int param_39 = num;
            _1478 = LutScale(param_36) * LightingLutValue(param_37, param_38, param_39, light_vector, spot_dir, view_direction, half_direction, _771, texture_buffer_lut_lf, normal, tangent);
        }
        else
        {
            _1478 = refl_value.x;
        }
        refl_value.y = _1478;
        int param_40 = 6;
        if (u_lut_f(param_40).x != 0)
        {
            int param_41 = 6;
            int param_42 = 6;
            int param_43 = 4;
            int param_44 = num;
            _1498 = LutScale(param_41) * LightingLutValue(param_42, param_43, param_44, light_vector, spot_dir, view_direction, half_direction, _771, texture_buffer_lut_lf, normal, tangent);
        }
        else
        {
            _1498 = refl_value.x;
        }
        refl_value.z = _1498;
        float d1_lut_value = 1.0;
        int param_45 = 1;
        if (u_lut_f(param_45).x != 0)
        {
            int param_46 = 1;
            int param_47 = 1;
            int param_48 = 1;
            int param_49 = num;
            d1_lut_value = LutScale(param_46) * LightingLutValue(param_47, param_48, param_49, light_vector, spot_dir, view_direction, half_direction, _771, texture_buffer_lut_lf, normal, tangent);
        }
        float3 specular_1 = (refl_value * d1_lut_value) * _771.light_src[num].specular_1;
        if ((flags & 8) != 0)
        {
            specular_1 *= geo_factor;
        }
        bool _1548 = light_index == (src_num - 1);
        bool _1555;
        if (_1548)
        {
            int param_50 = 3;
            _1555 = u_lut_f(param_50).x != 0;
        }
        else
        {
            _1555 = _1548;
        }
        if (_1555)
        {
            int param_51 = 3;
            int param_52 = 3;
            int param_53 = 3;
            int param_54 = num;
            float value = LutScale(param_51) * LightingLutValue(param_52, param_53, param_54, light_vector, spot_dir, view_direction, half_direction, _771, texture_buffer_lut_lf, normal, tangent);
            int param_55 = 1;
            if (u_light_f(param_55).w != 0)
            {
                diffuse_sum.w = value;
            }
            int param_56 = 2;
            if (u_light_f(param_56).x != 0)
            {
                specular_sum.w = value;
            }
        }
        bool shadow_enable = (flags & 16) != 0;
        int param_57 = 2;
        if ((u_light_f(param_57).z != 0) && shadow_enable)
        {
            _1595 = shadow.xyz;
        }
        else
        {
            _1595 = float3(1.0);
        }
        float3 shadow_primary = _1595;
        int param_58 = 2;
        if ((u_light_f(param_58).w != 0) && shadow_enable)
        {
            _1610 = shadow.xyz;
        }
        else
        {
            _1610 = float3(1.0);
        }
        float3 shadow_secondary = _1610;
        float4 _1632 = diffuse_sum;
        float3 _1634 = _1632.xyz + (((((_771.light_src[num].diffuse * dot_product) * shadow_primary) + _771.light_src[num].ambient) * dist_atten) * spot_atten);
        diffuse_sum.x = _1634.x;
        diffuse_sum.y = _1634.y;
        diffuse_sum.z = _1634.z;
        float4 _1652 = specular_sum;
        float3 _1654 = _1652.xyz + (((((specular_0 + specular_1) * clamp_highlights) * dist_atten) * spot_atten) * shadow_secondary);
        specular_sum.x = _1654.x;
        specular_sum.y = _1654.y;
        specular_sum.z = _1654.z;
    }
    int param_59 = 3;
    if (u_light_f(param_59).y != 0)
    {
        int param_60 = 1;
        if (u_light_f(param_60).w != 0)
        {
            diffuse_sum.w *= shadow.w;
        }
        int param_61 = 2;
        if (u_light_f(param_61).x != 0)
        {
            specular_sum.w *= shadow.w;
        }
    }
    float4 _1696 = diffuse_sum;
    float3 _1698 = _1696.xyz + _771.lighting_global_ambient;
    diffuse_sum.x = _1698.x;
    diffuse_sum.y = _1698.y;
    diffuse_sum.z = _1698.z;
    primary_fragment_color = fast::clamp(diffuse_sum, float4(0.0), float4(1.0));
    secondary_fragment_color = fast::clamp(specular_sum, float4(0.0), float4(1.0));
}

static inline __attribute__((always_inline))
uint4 u_tev_f(thread const int& i)
{
    switch (i)
    {
        case 0:
        {
            return _324;
        }
        case 1:
        {
            return _330;
        }
        case 2:
        {
            return _336;
        }
        case 3:
        {
            return _342;
        }
        case 4:
        {
            return _348;
        }
        case 5:
        {
            return _354;
        }
    }
    return uint4(0u);
}

static inline __attribute__((always_inline))
uint Multiplier(thread const uint& scale)
{
    uint _1959;
    if (scale < 3u)
    {
        _1959 = 1u << scale;
    }
    else
    {
        _1959 = 1u;
    }
    return _1959;
}

static inline __attribute__((always_inline))
float4 GetSource(thread const uint& source, thread const int& stage, thread float4& primary_fragment_color, thread float4& secondary_fragment_color, thread float4& combiner_buffer, thread float4& combiner_output, thread spvUnsafeArray<float4, 4>& texel, constant fs_data& _771, thread float4& rounded_primary_color)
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
            return _771.const_color[stage];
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
void RunTevStage(thread const int& index, thread float4& primary_fragment_color, thread float4& secondary_fragment_color, thread float4& combiner_buffer, thread float4& combiner_output, thread spvUnsafeArray<float4, 4>& texel, constant fs_data& _771, thread float4& rounded_primary_color, thread float4& next_combiner_buffer)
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
        float4 param_6 = GetSource(param_3, param_4, primary_fragment_color, secondary_fragment_color, combiner_buffer, combiner_output, texel, _771, rounded_primary_color);
        float3 color_results_1 = ColorModifier(param_5, param_6);
        float3 color_results_2 = float3(0.0);
        float3 color_results_3 = float3(0.0);
        if (color_op != 0u)
        {
            uint param_7 = (first && (cs2 == 15u)) ? cs3 : cs2;
            int param_8 = index;
            uint param_9 = cm2;
            float4 param_10 = GetSource(param_7, param_8, primary_fragment_color, secondary_fragment_color, combiner_buffer, combiner_output, texel, _771, rounded_primary_color);
            color_results_2 = ColorModifier(param_9, param_10);
        }
        if ((color_op == 4u) || (color_op >= 8u))
        {
            uint param_11 = cs3;
            int param_12 = index;
            uint param_13 = cm3;
            float4 param_14 = GetSource(param_11, param_12, primary_fragment_color, secondary_fragment_color, combiner_buffer, combiner_output, texel, _771, rounded_primary_color);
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
            float4 param_23 = GetSource(param_20, param_21, primary_fragment_color, secondary_fragment_color, combiner_buffer, combiner_output, texel, _771, rounded_primary_color);
            float alpha_results_1 = AlphaModifier(param_22, param_23);
            float alpha_results_2 = 0.0;
            float alpha_results_3 = 0.0;
            if (alpha_op != 0u)
            {
                uint param_24 = (first && (as2 == 15u)) ? as3 : as2;
                int param_25 = index;
                uint param_26 = am2;
                float4 param_27 = GetSource(param_24, param_25, primary_fragment_color, secondary_fragment_color, combiner_buffer, combiner_output, texel, _771, rounded_primary_color);
                alpha_results_2 = AlphaModifier(param_26, param_27);
            }
            if ((alpha_op == 4u) || (alpha_op >= 8u))
            {
                uint param_28 = as3;
                int param_29 = index;
                uint param_30 = am3;
                float4 param_31 = GetSource(param_28, param_29, primary_fragment_color, secondary_fragment_color, combiner_buffer, combiner_output, texel, _771, rounded_primary_color);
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
bool AlphaTestFails(thread const int& func, thread float4& combiner_output, constant fs_data& _771)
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
            return alpha != _771.alphatest_ref;
        }
        case 3:
        {
            return alpha == _771.alphatest_ref;
        }
        case 4:
        {
            return alpha >= _771.alphatest_ref;
        }
        case 5:
        {
            return alpha > _771.alphatest_ref;
        }
        case 6:
        {
            return alpha <= _771.alphatest_ref;
        }
        case 7:
        {
            return alpha < _771.alphatest_ref;
        }
        default:
        {
            return false;
        }
    }
}

static inline __attribute__((always_inline))
void ShadeFragment(thread float4& primary_fragment_color, thread float4& secondary_fragment_color, thread float4& combiner_buffer, thread float4& combiner_output, thread float3& light_vector, thread float3& spot_dir, thread float3& view_direction, thread float3& half_direction, thread spvUnsafeArray<float4, 4>& texel, texture2d<uint> shadow_buffer, constant fs_data& _771, texture2d<float> tex0, sampler tex0Smplr, thread float2& texcoord0, thread float& texcoord0_w, texturecube<float> tex0_cube, sampler tex0_cubeSmplr, texture2d<float> tex1, sampler tex1Smplr, thread float2& texcoord1, texture2d<float> tex2, sampler tex2Smplr, texture2d<float> texture_buffer_lut_lf, thread float3& normal, thread float3& tangent, thread float4& normquat, thread float3& gl_BaryCoordEXT, thread float3& view, thread float4& rounded_primary_color, thread float4& next_combiner_buffer, thread float4& primary_color, thread float4& gl_FragCoord, thread float2& texcoord2, thread float4& color)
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
        bool _2343 = gl_FragCoord.x >= float(_771.scissor_x1);
        bool _2352;
        if (_2343)
        {
            _2352 = gl_FragCoord.y >= float(_771.scissor_y1);
        }
        else
        {
            _2352 = _2343;
        }
        bool _2361;
        if (_2352)
        {
            _2361 = gl_FragCoord.x < float(_771.scissor_x2);
        }
        else
        {
            _2361 = _2352;
        }
        bool _2371;
        if (_2361)
        {
            _2371 = gl_FragCoord.y < float(_771.scissor_y2);
        }
        else
        {
            _2371 = _2361;
        }
        bool inside = _2371;
        bool _2374;
        if (scissor_mode == 3)
        {
            _2374 = !inside;
        }
        else
        {
            _2374 = inside;
        }
        if (_2374)
        {
            discard_fragment();
        }
    }
    float depth = gl_FragCoord.z;
    int texel_mask = u_tex2.w;
    float2 duv0 = fast::max(abs(dfdx(texcoord0)), abs(dfdy(texcoord0)));
    float2 duv1 = fast::max(abs(dfdx(texcoord1)), abs(dfdy(texcoord1)));
    float2 uv2 = select(texcoord2, texcoord1, bool2(_2408));
    float2 duv2 = fast::max(abs(dfdx(uv2)), abs(dfdy(uv2)));
    float4 _2425;
    if ((texel_mask & 1) != 0)
    {
        float2 param_1 = duv0;
        _2425 = SampleTexUnit0(param_1, shadow_buffer, _771, tex0, tex0Smplr, texcoord0, texcoord0_w, tex0_cube, tex0_cubeSmplr);
    }
    else
    {
        _2425 = float4(0.0);
    }
    texel[0] = _2425;
    float4 _2437;
    if ((texel_mask & 2) != 0)
    {
        float2 param_2 = duv1;
        _2437 = SampleTexUnit1(param_2, _771, tex1, tex1Smplr, texcoord1);
    }
    else
    {
        _2437 = float4(0.0);
    }
    texel[1] = _2437;
    float4 _2449;
    if ((texel_mask & 4) != 0)
    {
        float2 param_3 = uv2;
        float2 param_4 = duv2;
        _2449 = SampleTexUnit2(param_3, param_4, _771, tex2, tex2Smplr);
    }
    else
    {
        _2449 = float4(0.0);
    }
    texel[2] = _2449;
    texel[3] = float4(0.0);
    int param_5 = 0;
    if (u_light_f(param_5).x != 0)
    {
        ComputeLighting(primary_fragment_color, secondary_fragment_color, light_vector, spot_dir, view_direction, half_direction, texel, _771, texture_buffer_lut_lf, normal, tangent, normquat, gl_BaryCoordEXT, view);
    }
    next_combiner_buffer = _771.tev_combiner_buffer_color;
    int num_stages = min(u_fb2.w, 6);
    for (int i = 0; i < num_stages; i++)
    {
        int param_6 = i;
        RunTevStage(param_6, primary_fragment_color, secondary_fragment_color, combiner_buffer, combiner_output, texel, _771, rounded_primary_color, next_combiner_buffer);
    }
    int param_7 = alpha_test_func;
    if (AlphaTestFails(param_7, combiner_output, _771))
    {
        discard_fragment();
    }
    int fog_mode = u_tex.w;
    if (fog_mode == 5)
    {
        float _2503;
        if (_2502)
        {
            _2503 = (1.0 - depth) * 128.0;
        }
        else
        {
            _2503 = depth * 128.0;
        }
        float fog_index = _2503;
        float fog_i = fast::clamp(floor(fog_index), 0.0, 127.0);
        float fog_f = fog_index - fog_i;
        float2 fog_lut_entry = texture_buffer_lut_lf.read(spvTexelBufferCoord((int(fog_i) + _771.fog_lut_offset))).xy;
        float fog_factor = fast::clamp(fog_lut_entry.x + (fog_lut_entry.y * fog_f), 0.0, 1.0);
        float4 _2544 = combiner_output;
        float3 _2548 = mix(_771.fog_color, _2544.xyz, float3(fog_factor));
        combiner_output.x = _2548.x;
        combiner_output.y = _2548.y;
        combiner_output.z = _2548.z;
    }
    float4 param_8 = combiner_output;
    combiner_output = byteround(param_8);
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
    spvUnsafeArray<float4, 4> texel;
    float3 normal;
    float3 tangent;
    float4 rounded_primary_color;
    float4 next_combiner_buffer;
    ShadeFragment(primary_fragment_color, secondary_fragment_color, combiner_buffer, combiner_output, light_vector, spot_dir, view_direction, half_direction, texel, spvDescriptorSet2.shadow_buffer, (*spvDescriptorSet0.m_771), spvDescriptorSet1.tex0, spvDescriptorSet1.tex0Smplr, in.texcoord0, in.texcoord0_w, spvDescriptorSet1.tex0_cube, spvDescriptorSet1.tex0_cubeSmplr, spvDescriptorSet1.tex1, spvDescriptorSet1.tex1Smplr, in.texcoord1, spvDescriptorSet1.tex2, spvDescriptorSet1.tex2Smplr, spvDescriptorSet0.texture_buffer_lut_lf, normal, tangent, in.normquat, in.gl_BaryCoordEXT, in.view, rounded_primary_color, next_combiner_buffer, in.primary_color, gl_FragCoord, in.texcoord2, out.color);
    return out;
}

