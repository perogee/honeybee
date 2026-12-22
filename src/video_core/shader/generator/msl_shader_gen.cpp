// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include <fmt/format.h>
#include "common/logging/log.h"
#include "video_core/shader/generator/msl_shader_gen.h"

namespace Pica::Shader::Generator::MSL {

namespace {

using ProcTexClamp = TexturingRegs::ProcTexClamp;
using ProcTexShift = TexturingRegs::ProcTexShift;
using ProcTexCombiner = TexturingRegs::ProcTexCombiner;
using ProcTexFilter = TexturingRegs::ProcTexFilter;
using TextureType = Pica::TexturingRegs::TextureConfig::TextureType;
using LogicOp = Pica::FramebufferRegs::LogicOp;

/**
 * GLSL names for Metal's types, so that the math reads like the GLSL generator's, and the uniform
 * blocks laid out like std140 (packed_float3 where GLSL has a vec3).
 */
constexpr std::string_view Prelude = R"(#include <metal_stdlib>
using namespace metal;
typedef float2 vec2;
typedef float3 vec3;
typedef float4 vec4;
typedef int2 ivec2;
typedef int3 ivec3;
typedef int4 ivec4;
typedef uint2 uvec2;
typedef uint3 uvec3;
typedef uint4 uvec4;

// SPIRV-Cross's way to keep a multiply and an add apart (GLSL's precise).
template <typename T> T spvFMul(T l, T r) { return fma(l, r, T(0)); }
template <typename T> T spvFAdd(T l, T r) { return fma(T(1), l, r); }
)";

constexpr std::string_view FSUniformsDef = R"(
struct LightSrc {
    packed_float3 specular_0; float pad0;
    packed_float3 specular_1; float pad1;
    packed_float3 diffuse; float pad2;
    packed_float3 ambient; float pad3;
    packed_float3 position; float pad4;
    packed_float3 spot_direction;
    float dist_atten_bias;
    float dist_atten_scale;
    float pad5[3];
};

struct FSData {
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
    int pad_a[2];
    int4 lighting_lut_offset[6];
    packed_float3 fog_color; float pad_b;
    float2 proctex_noise_f;
    float2 proctex_noise_a;
    float2 proctex_noise_p;
    float2 pad_c;
    packed_float3 lighting_global_ambient; float pad_d;
    LightSrc light_src[8];
    float4 const_color[6];
    float4 tev_combiner_buffer_color;
    packed_float3 tex_lod_bias; float pad_e;
    float4 tex_border_color[3];
    float4 blend_color;
};

/// What the GLSL shader has as globals: the uniforms, the tables and the inputs.
struct Ctx {
    constant FSData* fs;
    constant float2* lut_lf;
    constant float2* lut_rg;
    constant float4* lut_rgba;
    float4 m_frag_coord;
    float4 m_primary_color;
    float2 m_texcoord0;
    float2 m_texcoord1;
    float2 m_texcoord2;
    float m_texcoord0_w;
    float4 m_normquat;
    float3 m_view;
    float3 m_bary;
};

#define framebuffer_scale (c.fs->framebuffer_scale)
#define alphatest_ref (c.fs->alphatest_ref)
#define depth_scale (c.fs->depth_scale)
#define depth_offset (c.fs->depth_offset)
#define shadow_bias_constant (c.fs->shadow_bias_constant)
#define shadow_bias_linear (c.fs->shadow_bias_linear)
#define scissor_x1 (c.fs->scissor_x1)
#define scissor_y1 (c.fs->scissor_y1)
#define scissor_x2 (c.fs->scissor_x2)
#define scissor_y2 (c.fs->scissor_y2)
#define fog_lut_offset (c.fs->fog_lut_offset)
#define proctex_noise_lut_offset (c.fs->proctex_noise_lut_offset)
#define proctex_color_map_offset (c.fs->proctex_color_map_offset)
#define proctex_alpha_map_offset (c.fs->proctex_alpha_map_offset)
#define proctex_lut_offset (c.fs->proctex_lut_offset)
#define proctex_diff_lut_offset (c.fs->proctex_diff_lut_offset)
#define proctex_bias (c.fs->proctex_bias)
#define shadow_texture_bias (c.fs->shadow_texture_bias)
#define lighting_lut_offset (c.fs->lighting_lut_offset)
#define fog_color (float3(c.fs->fog_color))
#define proctex_noise_f (c.fs->proctex_noise_f)
#define proctex_noise_a (c.fs->proctex_noise_a)
#define proctex_noise_p (c.fs->proctex_noise_p)
#define lighting_global_ambient (float3(c.fs->lighting_global_ambient))
#define light_src (c.fs->light_src)
#define const_color (c.fs->const_color)
#define tev_combiner_buffer_color (c.fs->tev_combiner_buffer_color)
#define tex_lod_bias (c.fs->tex_lod_bias)
#define tex_border_color (c.fs->tex_border_color)
#define blend_color (c.fs->blend_color)

#define gl_FragCoord (c.m_frag_coord)
#define primary_color (c.m_primary_color)
#define texcoord0 (c.m_texcoord0)
#define texcoord1 (c.m_texcoord1)
#define texcoord2 (c.m_texcoord2)
#define texcoord0_w (c.m_texcoord0_w)
#define normquat (c.m_normquat)
#define view (c.m_view)
#define texture_buffer_lut_lf (c.lut_lf)
#define texture_buffer_lut_rg (c.lut_rg)
#define texture_buffer_lut_rgba (c.lut_rgba)

// Texel buffers of two and four floats, read like GLSL's texelFetch.
float4 texelFetch(constant float2* buffer, int index) {
    return float4(buffer[index], 0.0, 1.0);
}
float4 texelFetch(constant float4* buffer, int index) {
    return buffer[index];
}
)";

constexpr std::string_view HelpersDef = R"(
vec3 quaternion_rotate(vec4 q, vec3 v) {
    return v + 2.0 * cross(q.xyz, cross(q.xyz, v) + q.w * v);
}

float byteround(float x) {
    return round(x * 255.0) * (1.0 / 255.0);
}

vec2 byteround(vec2 x) {
    return round(x * 255.0) * (1.0 / 255.0);
}

vec3 byteround(vec3 x) {
    return round(x * 255.0) * (1.0 / 255.0);
}

vec4 byteround(vec4 x) {
    return round(x * 255.0) * (1.0 / 255.0);
}

float getLod(vec2 coord) {
    vec2 d = max(abs(dfdx(coord)), abs(dfdy(coord)));
    return log2(max(d.x, d.y));
}

uvec2 DecodeShadow(uint pixel) {
    return uvec2(pixel >> 8, pixel & 0xFFu);
}
)";

// Same as GLSL's QuaternionDerivativesDef.
constexpr std::string_view QuaternionDerivativesDef = R"(
vec4 CorrectQuaternion(vec4 quat, vec3 bary) {
    vec4 quat_dx = dfdx(quat);
    vec4 quat_dy = dfdy(quat);
    vec2 bary_dx = dfdx(bary.xy);
    vec2 bary_dy = dfdy(bary.xy);
    float det = bary_dx.x * bary_dy.y - bary_dx.y * bary_dy.x;
    vec4 edge_0 = (quat_dx * bary_dy.y - quat_dy * bary_dx.y) / det;
    vec4 edge_1 = (quat_dy * bary_dx.x - quat_dx * bary_dy.x) / det;
    vec4 quat_2 = quat - bary.x * edge_0 - bary.y * edge_1;
    vec4 quat_0 = quat_2 + edge_0;
    vec4 quat_1 = quat_2 + edge_1;
    vec4 corrected = quat;
    if (dot(quat_0, quat_1) < 0.0) {
        corrected -= 2.0 * bary.y * quat_1;
    }
    if (dot(quat_0, quat_2) < 0.0) {
        corrected -= 2.0 * bary.z * quat_2;
    }
    return corrected;
}
)";

bool IsPassThroughTevStage(const Pica::TexturingRegs::TevStageConfig& stage) {
    using TevStageConfig = Pica::TexturingRegs::TevStageConfig;
    return (stage.color_op == TevStageConfig::Operation::Replace &&
            stage.alpha_op == TevStageConfig::Operation::Replace &&
            stage.color_source1 == TevStageConfig::Source::Previous &&
            stage.alpha_source1 == TevStageConfig::Source::Previous &&
            stage.color_modifier1 == TevStageConfig::ColorModifier::SourceColor &&
            stage.alpha_modifier1 == TevStageConfig::AlphaModifier::SourceAlpha &&
            stage.GetColorMultiplier() == 1 && stage.GetAlphaMultiplier() == 1);
}

/// Logic operations the shader does with the framebuffer's color (Metal has none of its own).
bool LogicOpReadsDestination(LogicOp op) {
    switch (op) {
    case LogicOp::Clear:
    case LogicOp::Set:
    case LogicOp::Copy:
    case LogicOp::CopyInverted:
    case LogicOp::NoOp: // The pipeline's write mask keeps the color.
        return false;
    default:
        return true;
    }
}

class FragmentModule {
public:
    FragmentModule(const FSConfig& config_, const Profile& profile_)
        : config{config_}, profile{profile_} {
        reads_destination = MSL::ReadsDestination(config, profile);
        config.ApplyProfile(profile);
        out.reserve(64 * 1024);
        uses_bary = config.lighting.enable != 0;
        // As GLSL's WritesDepth: the depth the PICA computes, which shadow rendering uses too.
        computes_depth = !profile.has_vertex_depth_range ||
                         config.framebuffer.depthmap_enable ==
                             RasterizerRegs::DepthBuffering::WBuffering;
        writes_depth = computes_depth && !config.framebuffer.shadow_rendering;
    }

    std::string Generate() {
        out += Prelude;
        out += FSUniformsDef;
        out += HelpersDef;
        DefineShadowHelpers();
        DefineLightingHelpers();
        DefineProcTexSampler();
        for (u32 i = 0; i < 4; i++) {
            DefineTexUnitSampler(i);
        }
        DefineEntry();
        WriteBody();
        WriteEnd();
        return std::move(out);
    }

private:
    /// The textures that unit 0 reads, as parameters and as arguments.
    std::string Tex0Params() const {
        switch (config.texture.texture0_type.Value()) {
        case TextureType::TextureCube:
            return "texturecube<float> tex0, sampler tex0_s";
        case TextureType::Shadow2D:
            return "texture2d<uint> shadow_texture_px";
        case TextureType::ShadowCube:
            return "texture2d<uint> face0, texture2d<uint> face1, texture2d<uint> face2, "
                   "texture2d<uint> face3, texture2d<uint> face4, texture2d<uint> face5";
        default:
            return "texture2d<float> tex0, sampler tex0_s";
        }
    }

    std::string Tex0Args() const {
        switch (config.texture.texture0_type.Value()) {
        case TextureType::Shadow2D:
            return "shadow_texture_px";
        case TextureType::ShadowCube:
            return "face0, face1, face2, face3, face4, face5";
        default:
            return "tex0, tex0_s";
        }
    }

    std::string SampleCall(u32 unit) const {
        switch (unit) {
        case 0:
            return fmt::format("sampleTexUnit0(c, {})", Tex0Args());
        case 1:
            return "sampleTexUnit1(c, tex1, tex1_s)";
        case 2:
            return "sampleTexUnit2(c, tex2, tex2_s)";
        default:
            return "sampleTexUnit3(c)";
        }
    }

    void DefineEntry() {
        out += R"(
struct FragIn {
    float4 i_position [[position]];
    float4 i_primary_color [[user(color)]];
    float2 i_texcoord0 [[user(tc0)]];
    float2 i_texcoord1 [[user(tc1)]];
    float2 i_texcoord2 [[user(tc2)]];
    float i_texcoord0_w [[user(tc0w)]];
    float4 i_normquat [[user(nq)]];
    float3 i_view [[user(vw)]];
};
)";
        const bool shadow_rendering = config.framebuffer.shadow_rendering != 0;
        if (!shadow_rendering) {
            out += "struct FragOut {\n    float4 color [[color(0)]];\n";
            if (writes_depth) {
                out += "    float depth [[depth(any)]];\n";
            }
            out += "};\n";
        }
        out += shadow_rendering ? "fragment void" : "fragment FragOut";
        out += " fs_main(FragIn in [[stage_in]]";
        if (uses_bary) {
            out += ", float3 bary [[barycentric_coord]]";
        }
        out += fmt::format(", constant FSData& fs_data [[buffer({})]]", Binding::FSUniforms);
        out += fmt::format(", constant float2* lut_lf [[buffer({})]]", Binding::LutLF);
        out += fmt::format(", constant float2* lut_rg [[buffer({})]]", Binding::LutRG);
        out += fmt::format(", constant float4* lut_rgba [[buffer({})]]", Binding::LutRGBA);
        switch (config.texture.texture0_type.Value()) {
        case TextureType::TextureCube:
            out += fmt::format(", texturecube<float> tex0 [[texture({})]]", Binding::TextureCube);
            out += ", sampler tex0_s [[sampler(0)]]";
            break;
        case TextureType::Shadow2D:
            out += fmt::format(", texture2d<uint> shadow_texture_px [[texture({})]]",
                               Binding::ShadowTexture);
            break;
        case TextureType::ShadowCube:
            for (u32 i = 0; i < 6; ++i) {
                out += fmt::format(", texture2d<uint> face{} [[texture({})]]", i,
                                   Binding::ShadowCubeFaces + i);
            }
            break;
        default:
            out += ", texture2d<float> tex0 [[texture(0)]], sampler tex0_s [[sampler(0)]]";
            break;
        }
        out += ", texture2d<float> tex1 [[texture(1)]], sampler tex1_s [[sampler(1)]]";
        out += ", texture2d<float> tex2 [[texture(2)]], sampler tex2_s [[sampler(2)]]";
        if (shadow_rendering) {
            out += fmt::format(", texture2d<uint, access::read_write> shadow_buffer "
                               "[[texture({}), raster_order_group(0)]]",
                               Binding::ShadowBuffer);
        }
        if (reads_destination) {
            out += ", float4 dest_color_in [[color(0)]]";
        }
        out += ") {\n";
        out += R"(Ctx c;
c.fs = &fs_data;
c.lut_lf = lut_lf;
c.lut_rg = lut_rg;
c.lut_rgba = lut_rgba;
c.m_frag_coord = in.i_position;
c.m_primary_color = in.i_primary_color;
c.m_texcoord0 = in.i_texcoord0;
c.m_texcoord1 = in.i_texcoord1;
c.m_texcoord2 = in.i_texcoord2;
c.m_texcoord0_w = in.i_texcoord0_w;
c.m_normquat = in.i_normquat;
c.m_view = in.i_view;
)";
        out += uses_bary ? "c.m_bary = bary;\n" : "c.m_bary = float3(0.0);\n";
        out += "vec4 color = vec4(0.0);\nfloat frag_depth = 0.0;\n";
    }

    void WriteEnd() {
        if (config.framebuffer.shadow_rendering) {
            out += "}\n";
            return;
        }
        out += "FragOut frag_out;\nfrag_out.color = color;\n";
        if (writes_depth) {
            out += "frag_out.depth = frag_depth;\n";
        }
        out += "return frag_out;\n}\n";
    }

    void WriteBody() {
        // Round the interpolated primary color to the nearest 1/255th, keeping the PICA's 8 bits.
        out += R"(
vec4 rounded_primary_color = byteround(primary_color);
vec4 primary_fragment_color = vec4(0.0);
vec4 secondary_fragment_color = vec4(0.0);
)";
        if (config.framebuffer.alpha_test_func == FramebufferRegs::CompareFunc::Never) {
            out += "discard_fragment();\n";
            return;
        }

        WriteScissor();
        WriteDepth();
        WriteLighting();

        out += "vec4 combiner_buffer = vec4(0.0);\n"
               "vec4 next_combiner_buffer = tev_combiner_buffer_color;\n"
               "vec4 combiner_output = vec4(0.0);\n";
        out += "vec3 color_results_1 = vec3(0.0);\n"
               "vec3 color_results_2 = vec3(0.0);\n"
               "vec3 color_results_3 = vec3(0.0);\n";
        out += "float alpha_results_1 = 0.0;\n"
               "float alpha_results_2 = 0.0;\n"
               "float alpha_results_3 = 0.0;\n";

        for (u32 index = 0; index < config.texture.tev_stages.size(); index++) {
            WriteTevStage(index);
        }

        WriteAlphaTestCondition(config.framebuffer.alpha_test_func);

        switch (config.texture.fog_mode) {
        case TexturingRegs::FogMode::Fog:
            WriteFog();
            break;
        case TexturingRegs::FogMode::Gas:
            // Unimplemented, as in the GLSL generator: a transparent pixel rather than none.
            LOG_CRITICAL(Render, "Unimplemented gas mode");
            out += "color = vec4(0.0);\n";
            return;
        default:
            break;
        }

        if (config.framebuffer.shadow_rendering) {
            WriteShadow();
            return;
        }
        if (writes_depth) {
            out += "frag_depth = depth;\n";
        }
        out += "combiner_output = byteround(combiner_output);\n";
        WriteBlending();
        out += "color = combiner_output;\n";
        WriteLogicOp();
    }

    void WriteDepth() {
        if (!computes_depth) {
            out += "float depth = gl_FragCoord.z;\n";
            return;
        }
        // See the GLSL generator: Metal's depth range is [0, 1] like Vulkan's.
        out += "float z_over_w = -gl_FragCoord.z;\n";
        out += "float depth = z_over_w * depth_scale + depth_offset;\n";
        if (config.framebuffer.depthmap_enable == RasterizerRegs::DepthBuffering::WBuffering) {
            out += "depth /= gl_FragCoord.w;\n";
        }
    }

    void WriteScissor() {
        const auto scissor_mode = config.framebuffer.scissor_test_mode.Value();
        if (scissor_mode == RasterizerRegs::ScissorMode::Disabled) {
            return;
        }
        out += "if (";
        if (scissor_mode == RasterizerRegs::ScissorMode::Include) {
            out += '!';
        }
        out += "(gl_FragCoord.x >= float(scissor_x1) && "
               "gl_FragCoord.y >= float(scissor_y1) && "
               "gl_FragCoord.x < float(scissor_x2) && "
               "gl_FragCoord.y < float(scissor_y2))) discard_fragment();\n";
    }

    std::string GetSource(Pica::TexturingRegs::TevStageConfig::Source source, u32 tev_index) {
        using Source = Pica::TexturingRegs::TevStageConfig::Source;
        switch (source) {
        case Source::PrimaryColor:
            return "rounded_primary_color";
        case Source::PrimaryFragmentColor:
            return "primary_fragment_color";
        case Source::SecondaryFragmentColor:
            return "secondary_fragment_color";
        case Source::Texture0:
            return SampleCall(0);
        case Source::Texture1:
            return SampleCall(1);
        case Source::Texture2:
            return SampleCall(2);
        case Source::Texture3:
            return SampleCall(3);
        case Source::PreviousBuffer:
            return "combiner_buffer";
        case Source::Constant:
            return fmt::format("const_color[{}]", tev_index);
        case Source::Previous:
            return "combiner_output";
        default:
            LOG_CRITICAL(Render, "Unknown source op {}", source);
            return "vec4(0.0)";
        }
    }

    void AppendColorModifier(Pica::TexturingRegs::TevStageConfig::ColorModifier modifier,
                             Pica::TexturingRegs::TevStageConfig::Source source, u32 tev_index) {
        using Source = Pica::TexturingRegs::TevStageConfig::Source;
        using ColorModifier = Pica::TexturingRegs::TevStageConfig::ColorModifier;
        const TexturingRegs::TevStageConfig stage = config.texture.tev_stages[tev_index];
        const bool force_source3 = tev_index == 0 && source == Source::Previous;
        const auto color_source =
            GetSource(force_source3 ? stage.color_source3.Value() : source, tev_index);
        switch (modifier) {
        case ColorModifier::SourceColor:
            out += fmt::format("{}.rgb", color_source);
            break;
        case ColorModifier::OneMinusSourceColor:
            out += fmt::format("vec3(1.0) - {}.rgb", color_source);
            break;
        case ColorModifier::SourceAlpha:
            out += fmt::format("{}.aaa", color_source);
            break;
        case ColorModifier::OneMinusSourceAlpha:
            out += fmt::format("vec3(1.0) - {}.aaa", color_source);
            break;
        case ColorModifier::SourceRed:
            out += fmt::format("{}.rrr", color_source);
            break;
        case ColorModifier::OneMinusSourceRed:
            out += fmt::format("vec3(1.0) - {}.rrr", color_source);
            break;
        case ColorModifier::SourceGreen:
            out += fmt::format("{}.ggg", color_source);
            break;
        case ColorModifier::OneMinusSourceGreen:
            out += fmt::format("vec3(1.0) - {}.ggg", color_source);
            break;
        case ColorModifier::SourceBlue:
            out += fmt::format("{}.bbb", color_source);
            break;
        case ColorModifier::OneMinusSourceBlue:
            out += fmt::format("vec3(1.0) - {}.bbb", color_source);
            break;
        default:
            out += "vec3(0.0)";
            LOG_CRITICAL(Render, "Unknown color modifier op {}", modifier);
            break;
        }
    }

    void AppendAlphaModifier(Pica::TexturingRegs::TevStageConfig::AlphaModifier modifier,
                             Pica::TexturingRegs::TevStageConfig::Source source, u32 tev_index) {
        using Source = Pica::TexturingRegs::TevStageConfig::Source;
        using AlphaModifier = Pica::TexturingRegs::TevStageConfig::AlphaModifier;
        const TexturingRegs::TevStageConfig stage = config.texture.tev_stages[tev_index];
        const bool force_source3 = tev_index == 0 && source == Source::Previous;
        const auto alpha_source =
            GetSource(force_source3 ? stage.alpha_source3.Value() : source, tev_index);
        switch (modifier) {
        case AlphaModifier::SourceAlpha:
            out += fmt::format("{}.a", alpha_source);
            break;
        case AlphaModifier::OneMinusSourceAlpha:
            out += fmt::format("1.0 - {}.a", alpha_source);
            break;
        case AlphaModifier::SourceRed:
            out += fmt::format("{}.r", alpha_source);
            break;
        case AlphaModifier::OneMinusSourceRed:
            out += fmt::format("1.0 - {}.r", alpha_source);
            break;
        case AlphaModifier::SourceGreen:
            out += fmt::format("{}.g", alpha_source);
            break;
        case AlphaModifier::OneMinusSourceGreen:
            out += fmt::format("1.0 - {}.g", alpha_source);
            break;
        case AlphaModifier::SourceBlue:
            out += fmt::format("{}.b", alpha_source);
            break;
        case AlphaModifier::OneMinusSourceBlue:
            out += fmt::format("1.0 - {}.b", alpha_source);
            break;
        default:
            out += "0.0";
            LOG_CRITICAL(Render, "Unknown alpha modifier op {}", modifier);
            break;
        }
    }

    void AppendColorCombiner(Pica::TexturingRegs::TevStageConfig::Operation operation) {
        const auto get_combiner = [operation] {
            using Operation = Pica::TexturingRegs::TevStageConfig::Operation;
            switch (operation) {
            case Operation::Replace:
                return "color_results_1";
            case Operation::Modulate:
                return "color_results_1 * color_results_2";
            case Operation::Add:
                return "color_results_1 + color_results_2";
            case Operation::AddSigned:
                return "color_results_1 + color_results_2 - vec3(0.5)";
            case Operation::Lerp:
                return "mix(color_results_2, color_results_1, color_results_3)";
            case Operation::Subtract:
                return "color_results_1 - color_results_2";
            case Operation::MultiplyThenAdd:
                return "fma(color_results_1, color_results_2, color_results_3)";
            case Operation::AddThenMultiply:
                return "min(color_results_1 + color_results_2, vec3(1.0)) * color_results_3";
            case Operation::Dot3_RGB:
            case Operation::Dot3_RGBA:
                return "vec3(dot(color_results_1 - vec3(0.5), color_results_2 - vec3(0.5)) * "
                       "4.0)";
            default:
                LOG_CRITICAL(Render, "Unknown color combiner operation: {}", operation);
                return "vec3(0.0)";
            }
        };
        out += fmt::format("clamp({}, vec3(0.0), vec3(1.0))", get_combiner());
    }

    void AppendAlphaCombiner(Pica::TexturingRegs::TevStageConfig::Operation operation) {
        const auto get_combiner = [operation] {
            using Operation = Pica::TexturingRegs::TevStageConfig::Operation;
            switch (operation) {
            case Operation::Replace:
                return "alpha_results_1";
            case Operation::Modulate:
                return "alpha_results_1 * alpha_results_2";
            case Operation::Add:
                return "alpha_results_1 + alpha_results_2";
            case Operation::AddSigned:
                return "alpha_results_1 + alpha_results_2 - 0.5";
            case Operation::Lerp:
                return "mix(alpha_results_2, alpha_results_1, alpha_results_3)";
            case Operation::Subtract:
                return "alpha_results_1 - alpha_results_2";
            case Operation::MultiplyThenAdd:
                return "fma(alpha_results_1, alpha_results_2, alpha_results_3)";
            case Operation::AddThenMultiply:
                return "min(alpha_results_1 + alpha_results_2, 1.0) * alpha_results_3";
            default:
                LOG_CRITICAL(Render, "Unknown alpha combiner operation: {}", operation);
                return "0.0";
            }
        };
        out += fmt::format("clamp({}, 0.0, 1.0)", get_combiner());
    }

    void WriteAlphaTestCondition(FramebufferRegs::CompareFunc func) {
        using CompareFunc = Pica::FramebufferRegs::CompareFunc;
        std::string cond;
        switch (func) {
        case CompareFunc::Never:
            cond = "true";
            break;
        case CompareFunc::Always:
            return;
        case CompareFunc::Equal:
        case CompareFunc::NotEqual:
        case CompareFunc::LessThan:
        case CompareFunc::LessThanOrEqual:
        case CompareFunc::GreaterThan:
        case CompareFunc::GreaterThanOrEqual: {
            static constexpr std::array op{"!=", "==", ">=", ">", "<=", "<"};
            const auto index = static_cast<u32>(func) - static_cast<u32>(CompareFunc::Equal);
            cond = fmt::format("int(combiner_output.a * 255.0) {} alphatest_ref", op[index]);
            break;
        }
        default:
            LOG_CRITICAL(Render, "Unknown alpha test condition {}", func);
            return;
        }
        out += fmt::format("if ({}) discard_fragment();\n", cond);
    }

    void WriteTevStage(u32 index) {
        const TexturingRegs::TevStageConfig stage = config.texture.tev_stages[index];
        if (!IsPassThroughTevStage(stage)) {
            out += "color_results_1 = ";
            AppendColorModifier(stage.color_modifier1, stage.color_source1, index);
            out += ";\ncolor_results_2 = ";
            AppendColorModifier(stage.color_modifier2, stage.color_source2, index);
            out += ";\ncolor_results_3 = ";
            AppendColorModifier(stage.color_modifier3, stage.color_source3, index);

            out += fmt::format(";\nvec3 color_output_{} = byteround(", index);
            AppendColorCombiner(stage.color_op);
            out += ");\n";

            if (stage.color_op == Pica::TexturingRegs::TevStageConfig::Operation::Dot3_RGBA) {
                out += fmt::format("float alpha_output_{0} = color_output_{0}[0];\n", index);
            } else {
                out += "alpha_results_1 = ";
                AppendAlphaModifier(stage.alpha_modifier1, stage.alpha_source1, index);
                out += ";\nalpha_results_2 = ";
                AppendAlphaModifier(stage.alpha_modifier2, stage.alpha_source2, index);
                out += ";\nalpha_results_3 = ";
                AppendAlphaModifier(stage.alpha_modifier3, stage.alpha_source3, index);

                out += fmt::format(";\nfloat alpha_output_{} = byteround(", index);
                AppendAlphaCombiner(stage.alpha_op);
                out += ");\n";
            }

            out += fmt::format("combiner_output = vec4("
                               "clamp(color_output_{} * {}.0, vec3(0.0), vec3(1.0)), "
                               "clamp(alpha_output_{} * {}.0, 0.0, 1.0));\n",
                               index, stage.GetColorMultiplier(), index,
                               stage.GetAlphaMultiplier());
        }

        out += "combiner_buffer = next_combiner_buffer;\n";
        if (config.TevStageUpdatesCombinerBufferColor(index)) {
            out += "next_combiner_buffer.rgb = combiner_output.rgb;\n";
        }
        if (config.TevStageUpdatesCombinerBufferAlpha(index)) {
            out += "next_combiner_buffer.a = combiner_output.a;\n";
        }
    }

    void WriteLighting() {
        if (!config.lighting.enable) {
            return;
        }
        const auto& lighting = config.lighting;

        out += "vec4 diffuse_sum = vec4(0.0, 0.0, 0.0, 1.0);\n"
               "vec4 specular_sum = vec4(0.0, 0.0, 0.0, 1.0);\n"
               "vec3 light_vector = vec3(0.0);\n"
               "float light_distance = 0.0;\n"
               "vec3 refl_value = vec3(0.0);\n"
               "vec3 spot_dir = vec3(0.0);\n"
               "vec3 half_vector = vec3(0.0);\n"
               "float dot_product = 0.0;\n"
               "float clamp_highlights = 1.0;\n"
               "float geo_factor = 1.0;\n";

        const auto perturbation = [&] {
            return fmt::format("2.0 * ({}).rgb - 1.0", SampleCall(lighting.bump_selector.Value()));
        };

        switch (lighting.bump_mode) {
        case LightingRegs::LightingBumpMode::NormalMap: {
            out += fmt::format("vec3 surface_normal = {};\n", perturbation());
            if (lighting.bump_renorm) {
                constexpr std::string_view val = "(1.0 - (surface_normal.x*surface_normal.x + "
                                                 "surface_normal.y*surface_normal.y))";
                out += fmt::format("surface_normal.z = sqrt(max({}, 0.0));\n", val);
            }
            out += "vec3 surface_tangent = vec3(1.0, 0.0, 0.0);\n";
            break;
        }
        case LightingRegs::LightingBumpMode::TangentMap: {
            out += fmt::format("vec3 surface_tangent = {};\n", perturbation());
            out += "vec3 surface_normal = vec3(0.0, 0.0, 1.0);\n";
            break;
        }
        default:
            out += "vec3 surface_normal = vec3(0.0, 0.0, 1.0);\n"
                   "vec3 surface_tangent = vec3(1.0, 0.0, 0.0);\n";
        }

        // The quaternions of a triangle's corners, corrected from the pixel's place in it (Metal
        // gives that place, but not the corners' values), as on MoltenVK.
        out += "vec4 normalized_normquat = normalize(CorrectQuaternion(normquat, c.m_bary));\n";
        out += "vec3 normal = quaternion_rotate(normalized_normquat, surface_normal);\n"
               "vec3 tangent = quaternion_rotate(normalized_normquat, surface_tangent);\n";

        if (lighting.enable_shadow) {
            const std::string shadow_texture = SampleCall(lighting.shadow_selector.Value());
            if (lighting.shadow_invert) {
                out += fmt::format("vec4 shadow = vec4(1.0) - {};\n", shadow_texture);
            } else {
                out += fmt::format("vec4 shadow = {};\n", shadow_texture);
            }
        } else {
            out += "vec4 shadow = vec4(1.0);\n";
        }

        const auto get_lut_value = [&lighting](LightingRegs::LightingSampler sampler,
                                               u32 light_num, LightingRegs::LightingLutInput input,
                                               bool abs) {
            std::string index;
            switch (input) {
            case LightingRegs::LightingLutInput::NH:
                index = "dot(normal, normalize(half_vector))";
                break;
            case LightingRegs::LightingLutInput::VH:
                index = "dot(normalize(view), normalize(half_vector))";
                break;
            case LightingRegs::LightingLutInput::NV:
                index = "dot(normal, normalize(view))";
                break;
            case LightingRegs::LightingLutInput::LN:
                index = "dot(light_vector, normal)";
                break;
            case LightingRegs::LightingLutInput::SP:
                index = "dot(light_vector, spot_dir)";
                break;
            case LightingRegs::LightingLutInput::CP:
                if (lighting.config == LightingRegs::LightingConfig::Config7) {
                    constexpr std::string_view half_angle_proj =
                        "normalize(half_vector) - normal * dot(normal, normalize(half_vector))";
                    index = fmt::format("dot({}, tangent)", half_angle_proj);
                } else {
                    index = "0.0";
                }
                break;
            default:
                LOG_CRITICAL(HW_GPU, "Unknown lighting LUT input {}", static_cast<int>(input));
                index = "0.0";
                break;
            }

            const auto sampler_index = static_cast<u32>(sampler);
            if (abs) {
                index = lighting.lights[light_num].two_sided_diffuse
                            ? fmt::format("abs({})", index)
                            : fmt::format("max({}, 0.0)", index);
                return fmt::format("LookupLightingLUTUnsigned(c, {}, {})", sampler_index, index);
            }
            return fmt::format("LookupLightingLUTSigned(c, {}, {})", sampler_index, index);
        };

        for (u32 light_index = 0; light_index < lighting.src_num; ++light_index) {
            const auto& light_config = lighting.lights[light_index];
            const std::string light_src = fmt::format("light_src[{}]", light_config.num.Value());

            if (light_config.directional) {
                out += fmt::format("light_vector = vec3({}.position);\n", light_src);
            } else {
                out += fmt::format("light_vector = vec3({}.position) + view;\n", light_src);
            }
            out += "light_distance = length(light_vector);\n";
            out += "light_vector = normalize(light_vector);\n";

            out += fmt::format("spot_dir = vec3({}.spot_direction);\n", light_src);
            out += "half_vector = normalize(view) + light_vector;\n";

            out += "dot_product = ";
            out += light_config.two_sided_diffuse ? "abs(dot(light_vector, normal));\n"
                                                  : "max(dot(light_vector, normal), 0.0);\n";

            if (lighting.clamp_highlights) {
                out += "clamp_highlights = sign(dot_product);\n";
            }

            std::string spot_atten = "1.0";
            if (light_config.spot_atten_enable &&
                LightingRegs::IsLightingSamplerSupported(
                    lighting.config, LightingRegs::LightingSampler::SpotlightAttenuation)) {
                const std::string value = get_lut_value(
                    LightingRegs::SpotlightAttenuationSampler(light_config.num), light_config.num,
                    lighting.lut_sp.type, lighting.lut_sp.abs_input);
                spot_atten = fmt::format("({:#} * {})", lighting.lut_sp.GetScale(), value);
            }

            std::string dist_atten = "1.0";
            if (light_config.dist_atten_enable) {
                const std::string index = fmt::format("clamp({}.dist_atten_scale * light_distance "
                                                      "+ {}.dist_atten_bias, 0.0, 1.0)",
                                                      light_src, light_src);
                const auto sampler = LightingRegs::DistanceAttenuationSampler(light_config.num);
                dist_atten = fmt::format("LookupLightingLUTUnsigned(c, {}, {})", sampler, index);
            }

            if (light_config.geometric_factor_0 || light_config.geometric_factor_1) {
                out += "geo_factor = dot(half_vector, half_vector);\n"
                       "geo_factor = geo_factor == 0.0 ? 0.0 : min("
                       "dot_product / geo_factor, 1.0);\n";
            }

            std::string d0_lut_value = "1.0";
            if (lighting.lut_d0.enable &&
                LightingRegs::IsLightingSamplerSupported(
                    lighting.config, LightingRegs::LightingSampler::Distribution0)) {
                const std::string value =
                    get_lut_value(LightingRegs::LightingSampler::Distribution0, light_config.num,
                                  lighting.lut_d0.type, lighting.lut_d0.abs_input);
                d0_lut_value = fmt::format("({:#} * {})", lighting.lut_d0.GetScale(), value);
            }
            std::string specular_0 =
                fmt::format("({} * vec3({}.specular_0))", d0_lut_value, light_src);
            if (light_config.geometric_factor_0) {
                specular_0 = fmt::format("({} * geo_factor)", specular_0);
            }

            if (lighting.lut_rr.enable &&
                LightingRegs::IsLightingSamplerSupported(
                    lighting.config, LightingRegs::LightingSampler::ReflectRed)) {
                std::string value =
                    get_lut_value(LightingRegs::LightingSampler::ReflectRed, light_config.num,
                                  lighting.lut_rr.type, lighting.lut_rr.abs_input);
                value = fmt::format("({:#} * {})", lighting.lut_rr.GetScale(), value);
                out += fmt::format("refl_value.r = {};\n", value);
            } else {
                out += "refl_value.r = 1.0;\n";
            }

            if (lighting.lut_rg.enable &&
                LightingRegs::IsLightingSamplerSupported(
                    lighting.config, LightingRegs::LightingSampler::ReflectGreen)) {
                std::string value =
                    get_lut_value(LightingRegs::LightingSampler::ReflectGreen, light_config.num,
                                  lighting.lut_rg.type, lighting.lut_rg.abs_input);
                value = fmt::format("({:#} * {})", lighting.lut_rg.GetScale(), value);
                out += fmt::format("refl_value.g = {};\n", value);
            } else {
                out += "refl_value.g = refl_value.r;\n";
            }

            if (lighting.lut_rb.enable &&
                LightingRegs::IsLightingSamplerSupported(
                    lighting.config, LightingRegs::LightingSampler::ReflectBlue)) {
                std::string value =
                    get_lut_value(LightingRegs::LightingSampler::ReflectBlue, light_config.num,
                                  lighting.lut_rb.type, lighting.lut_rb.abs_input);
                value = fmt::format("({:#} * {})", lighting.lut_rb.GetScale(), value);
                out += fmt::format("refl_value.b = {};\n", value);
            } else {
                out += "refl_value.b = refl_value.r;\n";
            }

            std::string d1_lut_value = "1.0";
            if (lighting.lut_d1.enable &&
                LightingRegs::IsLightingSamplerSupported(
                    lighting.config, LightingRegs::LightingSampler::Distribution1)) {
                const std::string value =
                    get_lut_value(LightingRegs::LightingSampler::Distribution1, light_config.num,
                                  lighting.lut_d1.type, lighting.lut_d1.abs_input);
                d1_lut_value = fmt::format("({:#} * {})", lighting.lut_d1.GetScale(), value);
            }
            std::string specular_1 =
                fmt::format("({} * refl_value * vec3({}.specular_1))", d1_lut_value, light_src);
            if (light_config.geometric_factor_1) {
                specular_1 = fmt::format("({} * geo_factor)", specular_1);
            }

            if (light_index == lighting.src_num - 1 && lighting.lut_fr.enable &&
                LightingRegs::IsLightingSamplerSupported(lighting.config,
                                                         LightingRegs::LightingSampler::Fresnel)) {
                std::string value =
                    get_lut_value(LightingRegs::LightingSampler::Fresnel, light_config.num,
                                  lighting.lut_fr.type, lighting.lut_fr.abs_input);
                value = fmt::format("({:#} * {})", lighting.lut_fr.GetScale(), value);
                if (lighting.enable_primary_alpha) {
                    out += fmt::format("diffuse_sum.a = {};\n", value);
                }
                if (lighting.enable_secondary_alpha) {
                    out += fmt::format("specular_sum.a = {};\n", value);
                }
            }

            const bool shadow_primary_enable =
                lighting.shadow_primary && light_config.shadow_enable;
            const bool shadow_secondary_enable =
                lighting.shadow_secondary && light_config.shadow_enable;
            const auto shadow_primary = shadow_primary_enable ? " * shadow.rgb" : "";
            const auto shadow_secondary = shadow_secondary_enable ? " * shadow.rgb" : "";

            out += fmt::format("diffuse_sum.rgb += ((vec3({}.diffuse) * dot_product{}) + "
                               "vec3({}.ambient)) * {} * {};\n",
                               light_src, shadow_primary, light_src, dist_atten, spot_atten);
            out += fmt::format("specular_sum.rgb += ({} + {}) * clamp_highlights * {} * {}{};\n",
                               specular_0, specular_1, dist_atten, spot_atten, shadow_secondary);
        }

        if (lighting.shadow_alpha) {
            if (lighting.enable_primary_alpha) {
                out += "diffuse_sum.a *= shadow.a;\n";
            }
            if (lighting.enable_secondary_alpha) {
                out += "specular_sum.a *= shadow.a;\n";
            }
        }

        out += "diffuse_sum.rgb += lighting_global_ambient;\n"
               "primary_fragment_color = clamp(diffuse_sum, vec4(0.0), vec4(1.0));\n"
               "secondary_fragment_color = clamp(specular_sum, vec4(0.0), vec4(1.0));\n";
    }

    void WriteFog() {
        if (config.texture.fog_flip) {
            out += "float fog_index = (1.0 - float(depth)) * 128.0;\n";
        } else {
            out += "float fog_index = depth * 128.0;\n";
        }
        out += "float fog_i = clamp(floor(fog_index), 0.0, 127.0);\n"
               "float fog_f = fog_index - fog_i;\n"
               "vec2 fog_lut_entry = texelFetch(texture_buffer_lut_lf, int(fog_i) + "
               "fog_lut_offset).rg;\n"
               "float fog_factor = fog_lut_entry.r + fog_lut_entry.g * fog_f;\n"
               "fog_factor = clamp(fog_factor, 0.0, 1.0);\n";
        out += "combiner_output.rgb = mix(fog_color.rgb, combiner_output.rgb, fog_factor);\n";
    }

    void WriteShadow() {
        // In raster order, like the fragment shader interlock of the GLSL version.
        out += R"(
uint d = uint(clamp(depth, 0.0, 1.0) * float(0xFFFFFF));
uint s = uint(combiner_output.g * float(0xFF));
uint2 image_coord = uint2(gl_FragCoord.xy);
uint old_shadow = shadow_buffer.read(image_coord).x;
uint new_shadow = UpdateShadow(c, old_shadow, d, s);
shadow_buffer.write(uint4(new_shadow), image_coord);
)";
    }

    void WriteLogicOp() {
        const auto logic_op = config.framebuffer.logic_op.Value();
        switch (logic_op) {
        case LogicOp::Clear:
            out += "color = vec4(0.0);\n";
            return;
        case LogicOp::Set:
            out += "color = vec4(1.0);\n";
            return;
        case LogicOp::Copy:
            return;
        case LogicOp::CopyInverted:
            out += "color = vec4(1.0) - color;\n";
            return;
        case LogicOp::NoOp:
            // The pipeline's write mask keeps the color, as on Vulkan.
            return;
        default:
            break;
        }
        // The others on the 8 bits of each component, with the color in the framebuffer.
        out += "uint4 src_bits = uint4(round(color * 255.0));\n"
               "uint4 dst_bits = uint4(round(dest_color_in * 255.0));\n";
        const char* expression = "src_bits";
        switch (logic_op) {
        case LogicOp::And:
            expression = "src_bits & dst_bits";
            break;
        case LogicOp::AndReverse:
            expression = "src_bits & ~dst_bits";
            break;
        case LogicOp::Invert:
            expression = "~dst_bits";
            break;
        case LogicOp::Nand:
            expression = "~(src_bits & dst_bits)";
            break;
        case LogicOp::Or:
            expression = "src_bits | dst_bits";
            break;
        case LogicOp::Nor:
            expression = "~(src_bits | dst_bits)";
            break;
        case LogicOp::Xor:
            expression = "src_bits ^ dst_bits";
            break;
        case LogicOp::Equiv:
            expression = "~(src_bits ^ dst_bits)";
            break;
        case LogicOp::AndInverted:
            expression = "~src_bits & dst_bits";
            break;
        case LogicOp::OrReverse:
            expression = "src_bits | ~dst_bits";
            break;
        case LogicOp::OrInverted:
            expression = "~src_bits | dst_bits";
            break;
        default:
            LOG_CRITICAL(HW_GPU, "Unhandled logic_op {:x}", logic_op);
            break;
        }
        out += fmt::format("color = vec4(({}) & uint4(0xFFu)) * (1.0 / 255.0);\n", expression);
    }

    void WriteBlending() {
        const bool requires_rgb_minmax_emulation =
            config.framebuffer.requested_rgb_blend.RequiresMinMaxEmulation();
        const bool requires_alpha_minmax_emulation =
            config.framebuffer.requested_alpha_blend.RequiresMinMaxEmulation();
        if (!requires_rgb_minmax_emulation && !requires_alpha_minmax_emulation) [[likely]] {
            return;
        }

        using BlendFactor = Pica::FramebufferRegs::BlendFactor;
        out += "vec4 source_color = combiner_output;\n";
        out += "vec4 dest_color = dest_color_in;\n";
        const auto get_factor = [&](BlendFactor factor) -> std::string {
            switch (factor) {
            case BlendFactor::Zero:
                return "vec4(0.f)";
            case BlendFactor::One:
                return "vec4(1.f)";
            case BlendFactor::SourceColor:
                return "source_color";
            case BlendFactor::OneMinusSourceColor:
                return "vec4(1.f) - source_color";
            case BlendFactor::DestColor:
                return "dest_color";
            case BlendFactor::OneMinusDestColor:
                return "vec4(1.f) - dest_color";
            case BlendFactor::SourceAlpha:
                return "source_color.aaaa";
            case BlendFactor::OneMinusSourceAlpha:
                return "vec4(1.f) - source_color.aaaa";
            case BlendFactor::DestAlpha:
                return "dest_color.aaaa";
            case BlendFactor::OneMinusDestAlpha:
                return "vec4(1.f) - dest_color.aaaa";
            case BlendFactor::ConstantColor:
                return "blend_color";
            case BlendFactor::OneMinusConstantColor:
                return "vec4(1.f) - blend_color";
            case BlendFactor::ConstantAlpha:
                return "blend_color.aaaa";
            case BlendFactor::OneMinusConstantAlpha:
                return "vec4(1.f) - blend_color.aaaa";
            default:
                LOG_CRITICAL(Render, "Unknown blend factor {}", factor);
                return "vec4(1.f)";
            }
        };
        const auto get_func = [](Pica::FramebufferRegs::BlendEquation eq) {
            return eq == Pica::FramebufferRegs::BlendEquation::Min ? "min" : "max";
        };
        if (requires_rgb_minmax_emulation) {
            out += fmt::format("combiner_output.rgb = {}(source_color.rgb * ({}).rgb, "
                               "dest_color.rgb * ({}).rgb);\n",
                               get_func(config.framebuffer.requested_rgb_blend.eq),
                               get_factor(config.framebuffer.requested_rgb_blend.src_factor),
                               get_factor(config.framebuffer.requested_rgb_blend.dst_factor));
        }
        if (requires_alpha_minmax_emulation) {
            out += fmt::format(
                "combiner_output.a = {}(source_color.a * ({}).a, dest_color.a * ({}).a);\n",
                get_func(config.framebuffer.requested_alpha_blend.eq),
                get_factor(config.framebuffer.requested_alpha_blend.src_factor),
                get_factor(config.framebuffer.requested_alpha_blend.dst_factor));
        }
    }

    void AppendProcTexShiftOffset(std::string_view v, ProcTexShift mode,
                                  ProcTexClamp clamp_mode) {
        const auto offset = (clamp_mode == ProcTexClamp::MirroredRepeat) ? "1.0" : "0.5";
        switch (mode) {
        case ProcTexShift::None:
            out += "0.0";
            break;
        case ProcTexShift::Odd:
            out += fmt::format("{} * float((int({}) / 2) % 2)", offset, v);
            break;
        case ProcTexShift::Even:
            out += fmt::format("{} * float(((int({}) + 1) / 2) % 2)", offset, v);
            break;
        default:
            LOG_CRITICAL(HW_GPU, "Unknown shift mode {}", mode);
            out += "0.0";
            break;
        }
    }

    void AppendProcTexClamp(std::string_view var, ProcTexClamp mode) {
        switch (mode) {
        case ProcTexClamp::ToZero:
            out += fmt::format("{0} = {0} > 1.0 ? 0.0 : {0};\n", var);
            break;
        case ProcTexClamp::ToEdge:
            out += fmt::format("{0} = min({0}, 1.0);\n", var);
            break;
        case ProcTexClamp::SymmetricalRepeat:
            out += fmt::format("{0} = fract({0});\n", var);
            break;
        case ProcTexClamp::MirroredRepeat:
            out +=
                fmt::format("{0} = int({0}) % 2 == 0 ? fract({0}) : 1.0 - fract({0});\n", var);
            break;
        case ProcTexClamp::Pulse:
            out += fmt::format("{0} = {0} > 0.5 ? 1.0 : 0.0;\n", var);
            break;
        default:
            LOG_CRITICAL(HW_GPU, "Unknown clamp mode {}", mode);
            out += fmt::format("{0} = min({0}, 1.0);\n", var);
            break;
        }
    }

    void AppendProcTexCombineAndMap(ProcTexCombiner combiner, std::string_view offset) {
        const auto combined = [combiner] {
            switch (combiner) {
            case ProcTexCombiner::U:
                return "u";
            case ProcTexCombiner::U2:
                return "(u * u)";
            case TexturingRegs::ProcTexCombiner::V:
                return "v";
            case TexturingRegs::ProcTexCombiner::V2:
                return "(v * v)";
            case TexturingRegs::ProcTexCombiner::Add:
                return "((u + v) * 0.5)";
            case TexturingRegs::ProcTexCombiner::Add2:
                return "((u * u + v * v) * 0.5)";
            case TexturingRegs::ProcTexCombiner::SqrtAdd2:
                return "min(sqrt(u * u + v * v), 1.0)";
            case TexturingRegs::ProcTexCombiner::Min:
                return "min(u, v)";
            case TexturingRegs::ProcTexCombiner::Max:
                return "max(u, v)";
            case TexturingRegs::ProcTexCombiner::RMax:
                return "min(((u + v) * 0.5 + sqrt(u * u + v * v)) * 0.5, 1.0)";
            default:
                LOG_CRITICAL(HW_GPU, "Unknown combiner {}", combiner);
                return "0.0";
            }
        }();
        out += fmt::format("ProcTexLookupLUT(c, {}, {})", offset, combined);
    }

    void DefineProcTexSampler() {
        if (!config.proctex.enable) {
            return;
        }
        out += R"(
float ProcTexLookupLUT(thread const Ctx& c, int offset, float coord) {
    coord *= 128.0;
    float index_i = clamp(floor(coord), 0.0, 127.0);
    float index_f = coord - index_i;
    vec2 entry = texelFetch(texture_buffer_lut_rg, int(index_i) + offset).rg;
    return clamp(entry.r + entry.g * index_f, 0.0, 1.0);
}
)";
        if (config.proctex.noise_enable) {
            out += R"(
int ProcTexNoiseRand1D(int v) {
    const int table[16] = {0,4,10,8,4,9,7,12,5,15,13,14,11,15,2,11};
    return ((v % 9 + 2) * 3 & 0xF) ^ table[(v / 9) & 0xF];
}

float ProcTexNoiseRand2D(vec2 point) {
    const int table[16] = {10,2,15,8,0,7,4,5,5,13,2,6,13,9,3,14};
    int u2 = ProcTexNoiseRand1D(int(point.x));
    int v2 = ProcTexNoiseRand1D(int(point.y));
    v2 += ((u2 & 3) == 1) ? 4 : 0;
    v2 ^= (u2 & 1) * 6;
    v2 += 10 + u2;
    v2 &= 0xF;
    v2 ^= table[u2];
    return -1.0 + float(v2) * (2.0/15.0);
}

float ProcTexNoiseCoef(thread const Ctx& c, vec2 x) {
    vec2 grid  = 9.0 * proctex_noise_f * abs(x + proctex_noise_p);
    vec2 point = floor(grid);
    vec2 frac  = grid - point;

    float g0 = ProcTexNoiseRand2D(point) * (frac.x + frac.y);
    float g1 = ProcTexNoiseRand2D(point + vec2(1.0, 0.0)) * (frac.x + frac.y - 1.0);
    float g2 = ProcTexNoiseRand2D(point + vec2(0.0, 1.0)) * (frac.x + frac.y - 1.0);
    float g3 = ProcTexNoiseRand2D(point + vec2(1.0, 1.0)) * (frac.x + frac.y - 2.0);

    float x_noise = ProcTexLookupLUT(c, proctex_noise_lut_offset, frac.x);
    float y_noise = ProcTexLookupLUT(c, proctex_noise_lut_offset, frac.y);
    float x0 = mix(g0, g1, x_noise);
    float x1 = mix(g2, g3, x_noise);
    return mix(x0, x1, y_noise);
}
)";
        }

        out += "vec4 SampleProcTexColor(thread const Ctx& c, float lut_coord, int level) {\n";
        out += fmt::format("int lut_width = {} >> level;\n", config.proctex.lut_width);
        out += fmt::format("int lut_offsets[8] = {{{}, {}, {}, {}, 0xF0, 0xF8, 0xFC, 0xFE}};\n",
                           config.proctex.lut_offset0, config.proctex.lut_offset1,
                           config.proctex.lut_offset2, config.proctex.lut_offset3);
        out += "int lut_offset = lut_offsets[level];\n";
        out += "lut_coord *= float(lut_width - 1);\n";

        switch (config.proctex.lut_filter) {
        case ProcTexFilter::Linear:
        case ProcTexFilter::LinearMipmapLinear:
        case ProcTexFilter::LinearMipmapNearest:
            out += "int lut_index_i = int(lut_coord) + lut_offset;\n";
            out += "float lut_index_f = fract(lut_coord);\n";
            out += "return texelFetch(texture_buffer_lut_rgba, lut_index_i + "
                   "proctex_lut_offset) + "
                   "lut_index_f * "
                   "texelFetch(texture_buffer_lut_rgba, lut_index_i + proctex_diff_lut_offset);\n";
            break;
        case ProcTexFilter::Nearest:
        case ProcTexFilter::NearestMipmapLinear:
        case ProcTexFilter::NearestMipmapNearest:
            out += "lut_coord += float(lut_offset);\n";
            out += "return texelFetch(texture_buffer_lut_rgba, int(round(lut_coord)) + "
                   "proctex_lut_offset);\n";
            break;
        }
        out += "}\n";

        out += "vec4 ProcTex(thread const Ctx& c) {\n";
        if (config.proctex.coord < 3) {
            out += fmt::format("vec2 uv = abs(texcoord{});\n", config.proctex.coord.Value());
        } else {
            LOG_CRITICAL(Render, "Unexpected proctex.coord >= 3");
            out += "vec2 uv = abs(texcoord0);\n";
        }
        out += "vec2 duv = max(abs(dfdx(uv)), abs(dfdy(uv)));\n";
        out += fmt::format("float lod = log2(abs(float({}) * proctex_bias) * (duv.x + duv.y));\n",
                           config.proctex.lut_width);
        out += "if (proctex_bias == 0.0) lod = 0.0;\n";
        out += fmt::format("lod = clamp(lod, {:#}, {:#});\n",
                           std::max(0.0f, static_cast<f32>(config.proctex.lod_min)),
                           std::min(7.0f, static_cast<f32>(config.proctex.lod_max)));

        out += "float u_shift = ";
        AppendProcTexShiftOffset("uv.y", config.proctex.u_shift, config.proctex.u_clamp);
        out += ";\n";
        out += "float v_shift = ";
        AppendProcTexShiftOffset("uv.x", config.proctex.v_shift, config.proctex.v_clamp);
        out += ";\n";

        if (config.proctex.noise_enable) {
            out += "uv += proctex_noise_a * ProcTexNoiseCoef(c, uv);\n"
                   "uv = abs(uv);\n";
        }

        out += "float u = uv.x + u_shift;\n"
               "float v = uv.y + v_shift;\n";

        AppendProcTexClamp("u", config.proctex.u_clamp);
        AppendProcTexClamp("v", config.proctex.v_clamp);

        out += "float lut_coord = ";
        AppendProcTexCombineAndMap(config.proctex.color_combiner, "proctex_color_map_offset");
        out += ";\n";

        switch (config.proctex.lut_filter) {
        case ProcTexFilter::Linear:
        case ProcTexFilter::Nearest:
            out += "vec4 final_color = SampleProcTexColor(c, lut_coord, 0);\n";
            break;
        case ProcTexFilter::NearestMipmapNearest:
        case ProcTexFilter::LinearMipmapNearest:
            out += "vec4 final_color = SampleProcTexColor(c, lut_coord, int(round(lod)));\n";
            break;
        case ProcTexFilter::NearestMipmapLinear:
        case ProcTexFilter::LinearMipmapLinear:
            out += "int lod_i = int(lod);\n"
                   "float lod_f = fract(lod);\n"
                   "vec4 final_color = mix(SampleProcTexColor(c, lut_coord, lod_i), "
                   "SampleProcTexColor(c, lut_coord, lod_i + 1), lod_f);\n";
            break;
        }

        if (config.proctex.separate_alpha) {
            out += "float final_alpha = ";
            AppendProcTexCombineAndMap(config.proctex.alpha_combiner, "proctex_alpha_map_offset");
            out += ";\n";
            out += "return vec4(final_color.xyz, final_alpha);\n}\n";
        } else {
            out += "return final_color;\n}\n";
        }
    }

    void DefineLightingHelpers() {
        if (!config.lighting.enable) {
            return;
        }
        out += R"(
float LookupLightingLUT(thread const Ctx& c, int lut_index, int index, float delta) {
    vec2 entry = texelFetch(texture_buffer_lut_lf, lighting_lut_offset[lut_index >> 2][lut_index & 3] + index).rg;
    return entry.r + entry.g * delta;
}

float LookupLightingLUTUnsigned(thread const Ctx& c, int lut_index, float pos) {
    int index = int(clamp(floor(pos * 256.0), 0.f, 255.f));
    float delta = pos * 256.0 - float(index);
    return LookupLightingLUT(c, lut_index, index, delta);
}

float LookupLightingLUTSigned(thread const Ctx& c, int lut_index, float pos) {
    int index = int(clamp(floor(pos * 128.0), -128.f, 127.f));
    float delta = pos * 128.0 - float(index);
    if (index < 0) index += 256;
    return LookupLightingLUT(c, lut_index, index, delta);
}
)";
        out += QuaternionDerivativesDef;
    }

    void DefineShadowHelpers() {
        if (config.framebuffer.shadow_rendering) {
            out += R"(
uint EncodeShadow(uvec2 pixel) {
    return (pixel.x << 8) | pixel.y;
}

uint UpdateShadow(thread const Ctx& c, uint pixel, uint d, uint s) {
    uvec2 ref = DecodeShadow(pixel);
    if (d < ref.x) {
        if (s == 0u) {
            ref.x = d;
        } else {
            s = uint(float(s) / (shadow_bias_constant + shadow_bias_linear * float(d) / float(ref.x)));
            ref.y = min(s, ref.y);
        }
    }
    return EncodeShadow(ref);
}
)";
        }

        const auto type = config.texture.texture0_type.Value();
        if (type != TextureType::Shadow2D && type != TextureType::ShadowCube) {
            return;
        }
        out += R"(
float CompareShadow(uint pixel, uint z) {
    uvec2 p = DecodeShadow(pixel);
    return p.x <= z ? 0.0 : float(p.y) * (1.0 / 255.0);
}

float mix2(vec4 s, vec2 a) {
    vec2 t = mix(s.xy, s.zw, a.yy);
    return mix(t.x, t.y, a.x);
}
)";
        if (type == TextureType::Shadow2D) {
            out += R"(
float SampleShadow2D(texture2d<uint> shadow_texture_px, ivec2 uv, uint z) {
    ivec2 size = ivec2(shadow_texture_px.get_width(), shadow_texture_px.get_height());
    if (any(uv < ivec2(0)) || any(uv >= size))
        return 1.0;
    return CompareShadow(shadow_texture_px.read(uint2(uv)).x, z);
}

vec4 shadowTexture(thread const Ctx& c, texture2d<uint> shadow_texture_px, vec2 uv, float w) {
)";
            if (!config.texture.shadow_texture_orthographic) {
                out += "uv /= w;";
            }
            out += R"(
    uint z = uint(max(0, int(min(abs(w), 1.0) * float(0xFFFFFF)) - shadow_texture_bias));
    vec2 coord = vec2(shadow_texture_px.get_width(), shadow_texture_px.get_height()) * uv - vec2(0.5);
    vec2 coord_floor = floor(coord);
    vec2 f = coord - coord_floor;
    ivec2 i = ivec2(coord_floor);
    vec4 s = vec4(
        SampleShadow2D(shadow_texture_px, i              , z),
        SampleShadow2D(shadow_texture_px, i + ivec2(1, 0), z),
        SampleShadow2D(shadow_texture_px, i + ivec2(0, 1), z),
        SampleShadow2D(shadow_texture_px, i + ivec2(1, 1), z));
    return vec4(mix2(s, f));
}
)";
            return;
        }
        out += R"(
uvec4 SampleShadowCube(texture2d<uint> face, ivec2 i00, ivec2 i10, ivec2 i01, ivec2 i11) {
    return uvec4(
        face.read(uint2(i00)).r,
        face.read(uint2(i10)).r,
        face.read(uint2(i01)).r,
        face.read(uint2(i11)).r);
}

vec4 shadowTextureCube(thread const Ctx& c, texture2d<uint> face0, texture2d<uint> face1,
                       texture2d<uint> face2, texture2d<uint> face3, texture2d<uint> face4,
                       texture2d<uint> face5, vec2 uv, float w) {
    ivec2 size = ivec2(face0.get_width(), face0.get_height());
    vec3 cv = vec3(uv, w);
    vec3 a = abs(cv);
    if (a.x > a.y && a.x > a.z) {
        w = a.x;
        uv = -cv.zy;
        if (cv.x < 0.0) uv.x = -uv.x;
    } else if (a.y > a.z) {
        w = a.y;
        uv = cv.xz;
        if (cv.y < 0.0) uv.y = -uv.y;
    } else {
        w = a.z;
        uv = -cv.xy;
        if (cv.z > 0.0) uv.x = -uv.x;
    }
    uint z = uint(max(0, int(min(w, 1.0) * float(0xFFFFFF)) - shadow_texture_bias));
    vec2 coord = vec2(size) * (uv / w * vec2(0.5) + vec2(0.5)) - vec2(0.5);
    vec2 coord_floor = floor(coord);
    vec2 f = coord - coord_floor;
    ivec2 i00 = ivec2(coord_floor);
    ivec2 i10 = i00 + ivec2(1, 0);
    ivec2 i01 = i00 + ivec2(0, 1);
    ivec2 i11 = i00 + ivec2(1, 1);
    ivec2 cmin = ivec2(0), cmax = size - ivec2(1, 1);
    i00 = clamp(i00, cmin, cmax);
    i10 = clamp(i10, cmin, cmax);
    i01 = clamp(i01, cmin, cmax);
    i11 = clamp(i11, cmin, cmax);
    uvec4 pixels;
    if (a.x > a.y && a.x > a.z) {
        pixels = cv.x > 0.0 ? SampleShadowCube(face0, i00, i10, i01, i11)
                            : SampleShadowCube(face1, i00, i10, i01, i11);
    } else if (a.y > a.z) {
        pixels = cv.y > 0.0 ? SampleShadowCube(face2, i00, i10, i01, i11)
                            : SampleShadowCube(face3, i00, i10, i01, i11);
    } else {
        pixels = cv.z > 0.0 ? SampleShadowCube(face4, i00, i10, i01, i11)
                            : SampleShadowCube(face5, i00, i10, i01, i11);
    }
    vec4 s = vec4(
        CompareShadow(pixels.x, z),
        CompareShadow(pixels.y, z),
        CompareShadow(pixels.z, z),
        CompareShadow(pixels.w, z));
    return vec4(mix2(s, f));
}
)";
    }

    void DefineTexUnitSampler(u32 texture_unit) {
        switch (texture_unit) {
        case 0:
            out += fmt::format("vec4 sampleTexUnit0(thread const Ctx& c, {}) {{\n", Tex0Params());
            break;
        case 1:
        case 2:
            out += fmt::format("vec4 sampleTexUnit{0}(thread const Ctx& c, texture2d<float> "
                               "tex{0}, sampler tex{0}_s) {{\n",
                               texture_unit);
            break;
        default:
            out += "vec4 sampleTexUnit3(thread const Ctx& c) {\n";
            break;
        }
        if (texture_unit == 0 &&
            config.texture.texture0_type == TexturingRegs::TextureConfig::Disabled) {
            out += "return vec4(0.0);\n}\n";
            return;
        }

        if (texture_unit < 3) {
            const u32 texcoord_num =
                texture_unit == 2 && config.texture.texture2_use_coord1 ? 1 : texture_unit;
            if (config.texture.texture_border_color[texture_unit].enable_s) {
                out += fmt::format("if (texcoord{0}.x < 0.0 || texcoord{0}.x > 1.0) {{ return "
                                   "tex_border_color[{1}]; }}\n",
                                   texcoord_num, texture_unit);
            }
            if (config.texture.texture_border_color[texture_unit].enable_t) {
                out += fmt::format("if (texcoord{0}.y < 0.0 || texcoord{0}.y > 1.0) {{ return "
                                   "tex_border_color[{1}]; }}\n",
                                   texcoord_num, texture_unit);
            }
        }

        const auto lod_sample = [&](u32 unit, u32 coord) {
            return fmt::format("return tex{0}.sample(tex{0}_s, texcoord{1}, level(getLod("
                               "texcoord{1} * vec2(tex{0}.get_width(), tex{0}.get_height())) + "
                               "tex_lod_bias[{0}]));",
                               unit, coord);
        };
        switch (texture_unit) {
        case 0:
            switch (config.texture.texture0_type) {
            case TexturingRegs::TextureConfig::Texture2D:
                out += lod_sample(0, 0);
                break;
            case TexturingRegs::TextureConfig::Projection2D:
                out += "return tex0.sample(tex0_s, texcoord0 / texcoord0_w);";
                break;
            case TexturingRegs::TextureConfig::TextureCube:
                out += "return tex0.sample(tex0_s, vec3(texcoord0, texcoord0_w));";
                break;
            case TexturingRegs::TextureConfig::Shadow2D:
                out += "return shadowTexture(c, shadow_texture_px, texcoord0, texcoord0_w);";
                break;
            case TexturingRegs::TextureConfig::ShadowCube:
                out += "return shadowTextureCube(c, face0, face1, face2, face3, face4, face5, "
                       "texcoord0, texcoord0_w);";
                break;
            default:
                LOG_CRITICAL(HW_GPU, "Unhandled texture type {:x}",
                             config.texture.texture0_type.Value());
                out += "return tex0.sample(tex0_s, texcoord0);";
                break;
            }
            break;
        case 1:
            out += lod_sample(1, 1);
            break;
        case 2:
            out += lod_sample(2, config.texture.texture2_use_coord1 ? 1 : 2);
            break;
        case 3:
            out += config.proctex.enable ? "return ProcTex(c);" : "return vec4(0.0);";
            break;
        default:
            UNREACHABLE();
            break;
        }
        out += "\n}\n";
    }

    FSConfig config;
    const Profile& profile;
    std::string out;
    bool reads_destination{};
    bool uses_bary{};
    bool computes_depth{};
    bool writes_depth{};
};

} // Anonymous namespace

std::string GenerateTrivialVertexShader() {
    return std::string{Prelude} + fmt::format(R"(
struct VSData {{
    uint enable_clip1;
    uint flip_viewport;
    float depth_scale;
    float depth_offset;
    float4 clip_coef;
}};

struct VertIn {{
    float4 position [[attribute(0)]];
    float4 color [[attribute(1)]];
    float2 texcoord0 [[attribute(2)]];
    float2 texcoord1 [[attribute(3)]];
    float2 texcoord2 [[attribute(4)]];
    float texcoord0_w [[attribute(5)]];
    float4 normquat [[attribute(6)]];
    float3 view [[attribute(7)]];
}};

struct VertOut {{
    float4 position [[position, invariant]];
    float4 primary_color [[user(color)]];
    float2 texcoord0 [[user(tc0)]];
    float2 texcoord1 [[user(tc1)]];
    float2 texcoord2 [[user(tc2)]];
    float texcoord0_w [[user(tc0w)]];
    float4 normquat [[user(nq)]];
    float3 view [[user(vw)]];
    float clip_distance [[clip_distance]] [3];
}};

vertex VertOut vs_main(VertIn v [[stage_in]], constant VSData& vs [[buffer({})]]) {{
    VertOut out;
    out.primary_color = v.color;
    out.texcoord0 = v.texcoord0;
    out.texcoord1 = v.texcoord1;
    out.texcoord2 = v.texcoord2;
    out.texcoord0_w = v.texcoord0_w;
    out.normquat = v.normquat;
    out.view = v.view;
    float4 vtx_pos = v.position;
    float ndc_z = vtx_pos.z / vtx_pos.w;
    if (ndc_z > 0.f && ndc_z < 0.000001f) {{
        vtx_pos.z = 0.f;
    }}
    if (ndc_z < -1.f && ndc_z > -1.00001f) {{
        vtx_pos.z = -vtx_pos.w;
    }}
    if (vs.flip_viewport != 0u) {{
        vtx_pos.y = -vtx_pos.y;
    }}
    // PICA depth is z / w * scale + offset (kept apart like GLSL's precise).
    float z = spvFAdd(spvFMul(vtx_pos.z, vs.depth_scale), spvFMul(vtx_pos.w, vs.depth_offset));
    // Vulkan's y points down, Metal's up.
    out.position = float4(vtx_pos.x, -vtx_pos.y, z, vtx_pos.w);
    out.clip_distance[0] = -vtx_pos.z;
    out.clip_distance[1] = vs.enable_clip1 != 0u ? dot(vs.clip_coef, vtx_pos) : 0.0;
    out.clip_distance[2] = vtx_pos.z + vtx_pos.w;
    return out;
}}
)",
                                              Binding::VSUniforms);
}

bool ReadsDestination(const FSConfig& config, const Profile& profile) {
    if (config.framebuffer.shadow_rendering) {
        return false;
    }
    FSConfig copy = config;
    copy.ApplyProfile(profile);
    return copy.framebuffer.requested_rgb_blend.RequiresMinMaxEmulation() ||
           copy.framebuffer.requested_alpha_blend.RequiresMinMaxEmulation() ||
           LogicOpReadsDestination(copy.framebuffer.logic_op.Value());
}

std::string GenerateFragmentShader(const FSConfig& config, const Profile& profile) {
    FragmentModule module{config, profile};
    return module.Generate();
}

} // namespace Pica::Shader::Generator::MSL
