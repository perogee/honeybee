// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include <algorithm>
#include <array>
#include <atomic>
#include <cmath>
#include <compare>
#include <cstdint>
#include <cstring>
#include <map>
#include <memory>
#include <mutex>
#include <utility>
#include <vector>
#import <Metal/Metal.h>
#import <QuartzCore/QuartzCore.h>
#include <simd/simd.h>
#import "honeybee/ios/banner_view.h"
#import "honeybee/ios/importer.h"
#include "honeybee/banner.h"

using Honeybee::Banner;
using Honeybee::BannerLight;
using Honeybee::BannerMaterial;
using Honeybee::BannerPart;

namespace {

constexpr NSUInteger Samples = 4;
constexpr MTLPixelFormat ColorFormat = MTLPixelFormatBGRA8Unorm;
constexpr MTLPixelFormat DepthFormat = MTLPixelFormatDepth32Float;
constexpr float Distance = 45; ///< Of the viewer
constexpr NSUInteger MostLights = 8;

/// What the 3DS's graphics chip does with every point of a picture: lights with curves, textures,
/// and six stages that combine them.
NSString* const ShaderSource = @R"(
#include <metal_stdlib>
using namespace metal;

struct Corner {
    packed_float3 position, normal, tangent, mirrored;
    packed_float4 color;
    packed_float2 uvs[3];
};
struct View {
    float2 middle, focal;
    float near, far;
    int lights;
};
struct Light {
    float4 ambient, diffuse, shine0, shine1;
    float3 place;
    int kind;
};
struct Material {
    float4 emission, ambient, diffuse, shine0, shine1, kept;
    float4 own_colors[6];
    int curve_rows[6];
    float curve_scales[6];
};

// A material's settings, which never change. Known when the program is made for it, so that no
// pixel spends time on what the material doesn't use.

/// Sources, operands, how to combine, scale
constant uint4 stage0 [[function_constant(0)]];
constant uint4 stage1 [[function_constant(1)]];
constant uint4 stage2 [[function_constant(2)]];
constant uint4 stage3 [[function_constant(3)]];
constant uint4 stage4 [[function_constant(4)]];
constant uint4 stage5 [[function_constant(5)]];
/// 5 bits each: used, only above zero, angle
constant uint curve_uses [[function_constant(6)]];
/// 4 bits each. 0 = no picture
constant uint picture_sides [[function_constant(7)]];
constant uint keeps [[function_constant(8)]];
constant uint alpha_test [[function_constant(9)]];
/// Which picture has the surface's directions. 3 = none
constant uint bumps [[function_constant(10)]];
constant bool lit [[function_constant(11)]];
constant bool edge_of_light [[function_constant(12)]];
constant bool edge_of_shine [[function_constant(13)]];
constant bool shine_needs_light [[function_constant(14)]];
constant bool soft_shine0 [[function_constant(15)]];
constant bool soft_shine1 [[function_constant(16)]];
constant bool bumps_need_height [[function_constant(17)]];
constant bool solid [[function_constant(18)]];

struct Shown {
    float4 at [[position]];
    float3 position, normal, tangent, mirrored;
    float4 color;
    float2 uv0, uv1, uv2;
};

vertex Shown Put(uint i [[vertex_id]], const device Corner* corners [[buffer(0)]],
                 constant View& view [[buffer(1)]]) {
    const device Corner& corner = corners[i];
    Shown shown;
    shown.position = corner.position;
    const float away = -shown.position.z;
    shown.at = float4(shown.position.xy * view.focal + view.middle * away,
                      (away - view.near) * view.far / (view.far - view.near), away);
    shown.normal = corner.normal;
    shown.tangent = corner.tangent;
    shown.mirrored = corner.mirrored;
    shown.color = saturate(float4(corner.color));
    shown.uv0 = corner.uvs[0];
    shown.uv1 = corner.uvs[1];
    shown.uv2 = corner.uvs[2];
    return shown;
}

float4 Sampled(int which, texture2d_array<float> picture, sampler smooth, float2 uv, float3 way) {
    const uint sides = (picture_sides >> (4 * which)) & 15;
    if (sides == 0) {
        return float4(0, 0, 0, 1);
    }
    if (sides == 1) {
        return picture.sample(smooth, uv, 0);
    }
    const float3 size = abs(way);
    float3 on;
    uint side;
    if (size.x >= size.y && size.x >= size.z) {
        side = way.x > 0 ? 0 : 1;
        on = float3(way.x > 0 ? -way.z : way.z, -way.y, size.x);
    } else if (size.y >= size.z) {
        side = way.y > 0 ? 2 : 3;
        on = float3(way.x, way.y > 0 ? way.z : -way.z, size.y);
    } else {
        side = way.z > 0 ? 4 : 5;
        on = float3(way.z > 0 ? way.x : -way.x, -way.y, size.z);
    }
    constexpr sampler edges(filter::linear, address::clamp_to_edge);
    return picture.sample(edges, on.xy / on.z * 0.5 + 0.5, side);
}

float3 Operand(float4 color, uint which) {
    switch (which) {
    case 0: return color.rgb;
    case 1: return 1 - color.rgb;
    case 2: return color.aaa;
    case 3: return 1 - color.aaa;
    case 4: return color.rrr;
    case 5: return 1 - color.rrr;
    case 8: return color.ggg;
    case 9: return 1 - color.ggg;
    case 12: return color.bbb;
    case 13: return 1 - color.bbb;
    default: return 0;
    }
}

float AlphaOperand(float4 color, uint which) {
    const float4 parts = color.argb;
    const float value = parts[which >> 1];
    return which & 1 ? 1 - value : value;
}

float3 Combined(uint how, float3 a, float3 b, float3 c) {
    switch (how) {
    case 1: return a * b;
    case 2: return a + b;
    case 3: return a + b - 0.5;
    case 4: return mix(b, a, c);
    case 5: return a - b;
    case 6:
    case 7: return 4 * dot(a - 0.5, b - 0.5);
    case 8: return a * b + c;
    case 9: return saturate(a + b) * c;
    default: return a;
    }
}

bool HasCurve(int which) {
    return (curve_uses >> (5 * which)) & 1;
}

/// `cosines` are of the angles normal to half, viewer to half, normal to viewer, light to normal.
float Strength(int which, constant Material& material, texture2d<float> curves, float4 cosines) {
    if (!HasCurve(which)) {
        return 1;
    }
    const uint angle = (curve_uses >> (5 * which + 2)) & 7;
    const float cosine = angle < 4 ? cosines[angle] : 0;
    int index;
    float past;
    if ((curve_uses >> (5 * which + 1)) & 1) {
        const float place = max(cosine, 0.0) * 256;
        index = clamp(int(floor(place)), 0, 255);
        past = place - index;
    } else {
        const float place = cosine * 128;
        const int whole = clamp(int(floor(place)), -128, 127);
        past = place - whole;
        index = whole & 255;
    }
    const float2 value = curves.read(uint2(index, material.curve_rows[which])).xy;
    return material.curve_scales[which] * (value.x + value.y * past);
}

bool Passes(float alpha) {
    const float limit = float((alpha_test >> 8) & 255);
    const float value = round(alpha * 255);
    switch ((alpha_test >> 4) & 7) {
    case 0: return false;
    case 2: return value == limit;
    case 3: return value != limit;
    case 4: return value < limit;
    case 5: return value <= limit;
    case 6: return value > limit;
    case 7: return value >= limit;
    default: return true;
    }
}

/// What the stages can take their colors from
struct Given {
    float4 color, light, shine, pictures[3], own, before, kept, next_kept;
};

float4 Source(uint4 stage, int shift, thread const Given& given) {
    switch ((stage.x >> shift) & 15) {
    case 0: return given.color;
    case 1: return given.light;
    case 2: return given.shine;
    case 3: return given.pictures[0];
    case 4: return given.pictures[1];
    case 5: return given.pictures[2];
    case 13: return given.kept;
    case 14: return given.own;
    case 15: return given.before;
    default: return 0;
    }
}

void Combine(int which, uint4 stage, float4 own, thread Given& given) {
    given.own = own;
    const uint how = stage.z & 15;
    float4 result;
    result.rgb = Combined(how, Operand(Source(stage, 0, given), stage.y & 15),
                          Operand(Source(stage, 4, given), (stage.y >> 4) & 15),
                          Operand(Source(stage, 8, given), (stage.y >> 8) & 15));
    if (how == 7) {
        result.a = result.r;
    } else {
        result.a = Combined((stage.z >> 16) & 15,
                            AlphaOperand(Source(stage, 16, given), (stage.y >> 12) & 7),
                            AlphaOperand(Source(stage, 20, given), (stage.y >> 16) & 7),
                            AlphaOperand(Source(stage, 24, given), (stage.y >> 20) & 7)).r;
    }
    result = saturate(result);
    result.rgb *= float(1 << (stage.w & 3));
    result.a *= float(1 << ((stage.w >> 16) & 3));
    result = saturate(result);
    given.kept = given.next_kept;
    if ((keeps >> (8 + which)) & 1) {
        given.next_kept.rgb = result.rgb;
    }
    if ((keeps >> (12 + which)) & 1) {
        given.next_kept.a = result.a;
    }
    given.before = result;
}

fragment float4 Colored(Shown shown [[stage_in]], constant View& view [[buffer(1)]],
                        constant Material& material [[buffer(2)]],
                        constant Light* lights [[buffer(3)]],
                        texture2d_array<float> picture0 [[texture(0)]],
                        texture2d_array<float> picture1 [[texture(1)]],
                        texture2d_array<float> picture2 [[texture(2)]],
                        texture2d<float> curves [[texture(3)]], sampler smooth0 [[sampler(0)]],
                        sampler smooth1 [[sampler(1)]], sampler smooth2 [[sampler(2)]]) {
    Given given;
    given.color = shown.color;
    given.pictures[0] = Sampled(0, picture0, smooth0, shown.uv0, shown.mirrored);
    given.pictures[1] = Sampled(1, picture1, smooth1, shown.uv1, shown.mirrored);
    given.pictures[2] = Sampled(2, picture2, smooth2, shown.uv2, shown.mirrored);

    float4 light = float4(material.emission.rgb, 1);
    float4 shine = float4(0, 0, 0, 1);
    if (lit) {
        float3 normal = normalize(shown.normal);
        if (bumps < 3) {
            const float3 tangent =
                normalize(shown.tangent - normal * dot(normal, shown.tangent) + float3(1e-6, 0, 0));
            float3 bump = given.pictures[bumps].xyz * 2 - 1;
            if (bumps_need_height) {
                bump.z = sqrt(max(1 - dot(bump.xy, bump.xy), 0.0));
            }
            normal = tangent * bump.x + cross(normal, tangent) * bump.y + normal * bump.z;
        }
        const float3 viewer = normalize(-shown.position);
        const float normal_viewer = dot(normal, viewer);
        for (int i = 0; i < view.lights; ++i) {
            constant Light& one = lights[i];
            light.rgb += one.ambient.rgb * material.ambient.rgb;
            if (one.kind == 2) {
                continue;
            }
            const float3 to = one.kind == 1 ? normalize(one.place - shown.position) : one.place;
            const float3 half_way = to + viewer;
            const float length2 = dot(half_way, half_way);
            const float3 half_unit = half_way / sqrt(max(length2, 1e-6));
            const float facing = max(dot(normal, to), 0.0);
            const float4 cosines = float4(dot(normal, half_unit), dot(viewer, half_unit),
                                          normal_viewer, facing);
            const float soft = length2 > 0 ? min(facing / length2, 1.0) : 0;
            const float strength0 =
                Strength(3, material, curves, cosines) * (soft_shine0 ? soft : 1);
            const float strength1 =
                Strength(4, material, curves, cosines) * (soft_shine1 ? soft : 1);
            float3 tint = material.shine1.rgb;
            if (HasCurve(0)) {
                tint = Strength(0, material, curves, cosines);
                tint.g = HasCurve(1) ? Strength(1, material, curves, cosines) : tint.r;
                tint.b = HasCurve(2) ? Strength(2, material, curves, cosines) : tint.r;
            }
            light.rgb += one.diffuse.rgb * material.diffuse.rgb * facing;
            if (facing > 0 || !shine_needs_light) {
                shine.rgb += strength0 * one.shine0.rgb * material.shine0.rgb +
                             strength1 * one.shine1.rgb * tint;
            }
            if (i == view.lights - 1) {
                const float edge = Strength(5, material, curves, cosines);
                light.a = edge_of_light ? edge : 1;
                shine.a = edge_of_shine ? edge : 1;
            }
        }
        light = saturate(light);
        shine = saturate(shine);
    }

    given.light = light;
    given.shine = shine;
    given.before = 0;
    given.kept = material.kept;
    given.next_kept = material.kept;
    Combine(0, stage0, material.own_colors[0], given);
    Combine(1, stage1, material.own_colors[1], given);
    Combine(2, stage2, material.own_colors[2], given);
    Combine(3, stage3, material.own_colors[3], given);
    Combine(4, stage4, material.own_colors[4], given);
    Combine(5, stage5, material.own_colors[5], given);
    const float4 color = given.before;
    if ((alpha_test & 1) && !Passes(color.a)) {
        discard_fragment();
    }
    return solid ? float4(color.rgb, 1) : color;
}
)";

// The same as in the shader

struct Corner {
    float position[3], normal[3], tangent[3], mirrored[3];
    float color[4];
    float uvs[3][2];
};

struct View {
    simd_float2 middle, focal;
    float near, far;
    int lights;
};

struct Light {
    simd_float4 ambient, diffuse, shine0, shine1;
    simd_float3 place;
    int kind;
};

struct Material {
    simd_float4 emission, ambient, diffuse, shine0, shine1, kept;
    simd_float4 own_colors[6];
    int curve_rows[6];
    float curve_scales[6];
};

simd_float4 ToSimd(const Honeybee::Color4& color) {
    return simd_make_float4(color[0], color[1], color[2], color[3]);
}

struct Tools {
    id<MTLDevice> device;
    id<MTLCommandQueue> queue;
    id<MTLLibrary> library;
};

/// Nil if the device can't. Takes a moment the first time.
const Tools* GetTools() {
    static const std::unique_ptr<Tools> tools = []() -> std::unique_ptr<Tools> {
        auto made = std::make_unique<Tools>();
        made->device = MTLCreateSystemDefaultDevice();
        made->queue = [made->device newCommandQueue];
        NSError* error = nil;
        made->library = [made->device newLibraryWithSource:ShaderSource options:nil error:&error];
        if (!made->library) {
            NSLog(@"3D icon shaders: %@", error);
            return nullptr;
        }
        return made;
    }();
    return tools.get();
}

/// Reads and prepares scenes, one after the other
dispatch_queue_t ReadQueue() {
    static dispatch_queue_t const queue = dispatch_queue_create(
        "honeybee.banner", dispatch_queue_attr_make_with_qos_class(
                               DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INITIATED, 0));
    return queue;
}

MTLBlendFactor BlendFactor(std::uint32_t factor) {
    constexpr std::array Factors{
        MTLBlendFactorZero,
        MTLBlendFactorOne,
        MTLBlendFactorSourceColor,
        MTLBlendFactorOneMinusSourceColor,
        MTLBlendFactorDestinationColor,
        MTLBlendFactorOneMinusDestinationColor,
        MTLBlendFactorSourceAlpha,
        MTLBlendFactorOneMinusSourceAlpha,
        MTLBlendFactorDestinationAlpha,
        MTLBlendFactorOneMinusDestinationAlpha,
    };
    return factor < Factors.size() ? Factors[factor] : MTLBlendFactorOne;
}

MTLBlendOperation BlendOperation(std::uint32_t equation) {
    constexpr std::array Operations{MTLBlendOperationAdd, MTLBlendOperationSubtract,
                                    MTLBlendOperationReverseSubtract, MTLBlendOperationMin,
                                    MTLBlendOperationMax};
    return equation < Operations.size() ? Operations[equation] : MTLBlendOperationAdd;
}

std::uint32_t SourceFactor(const BannerMaterial& material) {
    return (material.blend_factors >> 16) & 15;
}

std::uint32_t BackFactor(const BannerMaterial& material) {
    return (material.blend_factors >> 20) & 15;
}

/// Hides everything that's behind it
bool IsSolid(const BannerMaterial& material) {
    return !material.blends || (SourceFactor(material) == 1 && BackFactor(material) == 0);
}

/// What a material's program is made for: the shader's constants, in their order
struct Settings {
    std::array<std::uint32_t, 4 * 6> stages;
    std::array<std::uint32_t, 5> numbers;
    std::array<bool, 8> switches;
    std::uint32_t blend; ///< Not in the shader

    auto operator<=>(const Settings&) const = default;
};

Settings SettingsOf(const Banner& banner, const BannerMaterial& material) {
    Settings settings{};
    for (std::size_t i = 0; i < material.stages.size(); ++i) {
        const auto& stage = material.stages[i];
        settings.stages[4 * i] = stage.sources;
        settings.stages[4 * i + 1] = stage.operands;
        settings.stages[4 * i + 2] = stage.combine;
        settings.stages[4 * i + 3] = stage.scale;
    }
    const auto& light = material.light;
    std::uint32_t curves = 0;
    for (std::size_t i = 0; i < light.curves.size(); ++i) {
        const auto& use = light.curves[i];
        if (use.curve >= 0) {
            const std::uint32_t above_zero = banner.light_curves[use.curve].above_zero ? 1 : 0;
            curves |= (1 | above_zero << 1 | (use.angle & 7) << 2) << (5 * i);
        }
    }
    std::uint32_t sides = 0;
    for (std::size_t i = 0; i < material.textures.size(); ++i) {
        const int index = material.textures[i].index;
        sides |= (index < 0 ? 0 : banner.textures[index].sides) << (4 * i);
    }
    const bool has_bumps = light.bumps >= 0 && light.bumps < 3;
    settings.numbers = {curves, sides, material.buffer_updates, material.alpha_test,
                        has_bumps ? static_cast<std::uint32_t>(light.bumps) : 3};
    settings.switches = {material.lit,           light.edge_of_light, light.edge_of_shine,
                         light.shine_needs_light, light.soft_shine0,   light.soft_shine1,
                         light.bumps_need_height, IsSolid(material)};
    settings.blend = IsSolid(material) ? 0 : material.blend_factors;
    return settings;
}

id<MTLRenderPipelineState> MakePipeline(const Tools& tools, const BannerMaterial& material,
                                        const Settings& settings) {
    MTLFunctionConstantValues* const values = [[MTLFunctionConstantValues alloc] init];
    [values setConstantValues:settings.stages.data()
                         type:MTLDataTypeUInt4
                    withRange:NSMakeRange(0, 6)];
    [values setConstantValues:settings.numbers.data()
                         type:MTLDataTypeUInt
                    withRange:NSMakeRange(6, 5)];
    [values setConstantValues:settings.switches.data()
                         type:MTLDataTypeBool
                    withRange:NSMakeRange(11, 8)];
    NSError* error = nil;
    MTLRenderPipelineDescriptor* const state = [[MTLRenderPipelineDescriptor alloc] init];
    state.vertexFunction = [tools.library newFunctionWithName:@"Put"];
    state.fragmentFunction = [tools.library newFunctionWithName:@"Colored"
                                                 constantValues:values
                                                          error:&error];
    if (!state.fragmentFunction) {
        NSLog(@"3D icon shader: %@", error);
        return nil;
    }
    state.rasterSampleCount = Samples;
    state.depthAttachmentPixelFormat = DepthFormat;
    MTLRenderPipelineColorAttachmentDescriptor* const color = state.colorAttachments[0];
    color.pixelFormat = ColorFormat;
    if (!IsSolid(material)) {
        color.blendingEnabled = YES;
        color.sourceRGBBlendFactor = BlendFactor(SourceFactor(material));
        color.destinationRGBBlendFactor = BlendFactor(BackFactor(material));
        color.rgbBlendOperation = BlendOperation(material.blend_equation & 7);
        // The view is see-through where nothing is. What only adds light keeps it that way.
        const bool only_light = BackFactor(material) == 1;
        color.sourceAlphaBlendFactor = only_light ? MTLBlendFactorZero : MTLBlendFactorOne;
        color.destinationAlphaBlendFactor =
            only_light ? MTLBlendFactorOne : MTLBlendFactorOneMinusSourceAlpha;
    }
    id<MTLRenderPipelineState> const pipeline =
        [tools.device newRenderPipelineStateWithDescriptor:state error:&error];
    if (!pipeline) {
        NSLog(@"3D icon pipeline: %@", error);
    }
    return pipeline;
}

id<MTLDepthStencilState> MakeDepth(const Tools& tools, const BannerMaterial& material) {
    MTLDepthStencilDescriptor* const state = [[MTLDepthStencilDescriptor alloc] init];
    state.depthCompareFunction = MTLCompareFunctionAlways;
    if (material.depth_test) {
        constexpr std::array Compares{
            MTLCompareFunctionNever,     MTLCompareFunctionAlways,
            MTLCompareFunctionEqual,     MTLCompareFunctionNotEqual,
            MTLCompareFunctionLess,      MTLCompareFunctionLessEqual,
            MTLCompareFunctionLess,      MTLCompareFunctionLessEqual,
        };
        state.depthCompareFunction = Compares[material.depth_compare & 7];
        state.depthWriteEnabled = material.depth_write;
    }
    return [tools.device newDepthStencilStateWithDescriptor:state];
}

id<MTLSamplerState> MakeSampler(const Tools& tools, std::uint32_t config) {
    const auto address = [](std::uint32_t wrap) {
        return wrap == 2   ? MTLSamplerAddressModeRepeat
               : wrap == 3 ? MTLSamplerAddressModeMirrorRepeat
                           : MTLSamplerAddressModeClampToEdge;
    };
    MTLSamplerDescriptor* const state = [[MTLSamplerDescriptor alloc] init];
    state.minFilter = MTLSamplerMinMagFilterLinear;
    state.magFilter = MTLSamplerMinMagFilterLinear;
    state.sAddressMode = address((config >> 12) & 7);
    state.tAddressMode = address((config >> 8) & 7);
    return [tools.device newSamplerStateWithDescriptor:state];
}

id<MTLTexture> MakeTexture(const Tools& tools, const Honeybee::BannerTexture& texture) {
    MTLTextureDescriptor* const wanted = [[MTLTextureDescriptor alloc] init];
    wanted.textureType = MTLTextureType2DArray;
    wanted.pixelFormat = MTLPixelFormatRGBA8Unorm;
    wanted.width = texture.width;
    wanted.height = texture.height;
    wanted.arrayLength = texture.sides;
    wanted.usage = MTLTextureUsageShaderRead;
    id<MTLTexture> const made = [tools.device newTextureWithDescriptor:wanted];
    const NSUInteger row = texture.width * 4;
    const NSUInteger side_size = row * texture.height;
    for (int side = 0; side < texture.sides; ++side) {
        [made replaceRegion:MTLRegionMake2D(0, 0, texture.width, texture.height)
                mipmapLevel:0
                      slice:side
                  withBytes:texture.rgba.data() + side * side_size
                bytesPerRow:row
              bytesPerImage:side_size];
    }
    return made;
}

id<MTLTexture> MakeCurves(const Tools& tools, const Banner& banner) {
    constexpr NSUInteger Size = Honeybee::BannerLightCurve::Size;
    MTLTextureDescriptor* const wanted = [MTLTextureDescriptor
        texture2DDescriptorWithPixelFormat:MTLPixelFormatRG32Float
                                     width:Size
                                    height:std::max<NSUInteger>(banner.light_curves.size(), 1)
                                 mipmapped:NO];
    wanted.usage = MTLTextureUsageShaderRead;
    id<MTLTexture> const made = [tools.device newTextureWithDescriptor:wanted];
    NSUInteger row = 0;
    for (const auto& curve : banner.light_curves) {
        [made replaceRegion:MTLRegionMake2D(0, row++, Size, 1)
                mipmapLevel:0
                  withBytes:curve.values.data()
                bytesPerRow:sizeof(curve.values)];
    }
    return made;
}

/// A scene with everything that drawing it needs
struct Scene {
    struct Look {
        id<MTLRenderPipelineState> pipeline;
        id<MTLDepthStencilState> depth;
        std::array<id<MTLSamplerState>, 3> samplers;
    };
    Banner banner;
    Honeybee::BannerExtent extent;
    std::map<const BannerMaterial*, Look> looks;
    std::map<const Honeybee::BannerMesh*, id<MTLBuffer>> triangles;
    std::vector<id<MTLTexture>> textures;
    id<MTLTexture> curves;
};

using Pipelines = std::map<Settings, id<MTLRenderPipelineState>>;

/// All that a scene needs. Many materials share theirs.
Pipelines MakePipelines(const Tools& tools, const Banner& banner, bool side_by_side) {
    struct Wanted {
        Settings settings;
        const BannerMaterial* material;
        id<MTLRenderPipelineState> pipeline;
    };
    std::map<Settings, const BannerMaterial*> materials;
    for (const auto& model : banner.models) {
        for (const BannerMaterial& material : model.materials) {
            materials.try_emplace(SettingsOf(banner, material), &material);
        }
    }
    std::vector<Wanted> wanted;
    for (const auto& [settings, material] : materials) {
        wanted.push_back({settings, material, nil});
    }
    if (side_by_side) {
        Wanted* const each = wanted.data();
        dispatch_apply(wanted.size(), DISPATCH_APPLY_AUTO, ^(size_t i) {
          each[i].pipeline = MakePipeline(tools, *each[i].material, each[i].settings);
        });
    } else {
        for (Wanted& one : wanted) {
            one.pipeline = MakePipeline(tools, *one.material, one.settings);
        }
    }
    Pipelines pipelines;
    for (const Wanted& one : wanted) {
        pipelines[one.settings] = one.pipeline;
    }
    return pipelines;
}

std::shared_ptr<Scene> ReadScene(NSString* path) {
    const Tools* const tools = GetTools();
    auto banner = tools ? Honeybee::ReadGameBanner(path.fileSystemRepresentation) : std::nullopt;
    if (!banner) {
        return nullptr;
    }
    const auto scene = std::make_shared<Scene>();
    scene->banner = std::move(*banner);
    scene->extent = Honeybee::MeasureBanner(scene->banner, Distance);
    if (scene->extent.half[0] <= 0 || scene->extent.half[1] <= 0) {
        return nullptr;
    }
    const Pipelines pipelines = MakePipelines(*tools, scene->banner, true);
    for (const auto& model : scene->banner.models) {
        for (const BannerMaterial& material : model.materials) {
            id<MTLRenderPipelineState> const pipeline =
                pipelines.at(SettingsOf(scene->banner, material));
            if (!pipeline) {
                return nullptr;
            }
            Scene::Look look{pipeline, MakeDepth(*tools, material), {}};
            for (std::size_t i = 0; i < look.samplers.size(); ++i) {
                look.samplers[i] = MakeSampler(*tools, material.textures[i].config);
            }
            scene->looks[&material] = look;
        }
        for (const auto& mesh : model.meshes) {
            if (!mesh.triangles.empty()) {
                scene->triangles[&mesh] = [tools->device
                    newBufferWithBytes:mesh.triangles.data()
                                length:mesh.triangles.size() * sizeof(mesh.triangles[0])
                               options:MTLResourceStorageModeShared];
            }
        }
    }
    for (const auto& texture : scene->banner.textures) {
        scene->textures.push_back(MakeTexture(*tools, texture));
    }
    scene->curves = MakeCurves(*tools, scene->banner);
    return scene;
}

Material MaterialOf(const BannerPart& part) {
    const BannerMaterial& from = *part.material;
    Material material{};
    material.emission = ToSimd(part.colors[BannerMaterial::Emission]);
    material.ambient = ToSimd(part.colors[BannerMaterial::Ambient]);
    material.diffuse = ToSimd(part.colors[BannerMaterial::Diffuse]);
    material.shine0 = ToSimd(part.colors[BannerMaterial::Specular0]);
    material.shine1 = ToSimd(part.colors[BannerMaterial::Specular1]);
    for (int i = 0; i < 4; ++i) {
        material.kept[i] = ((from.buffer_color >> (8 * i)) & 255) / 255.0f;
    }
    for (std::size_t i = 0; i < from.stages.size(); ++i) {
        material.own_colors[i] = ToSimd(part.colors[from.stages[i].constant]);
    }
    for (std::size_t i = 0; i < from.light.curves.size(); ++i) {
        material.curve_rows[i] = std::max(from.light.curves[i].curve, 0);
        material.curve_scales[i] = from.light.curves[i].scale;
    }
    return material;
}

void Draw(id<MTLRenderCommandEncoder> encoder, const Tools& tools, const Scene& scene,
          const std::vector<BannerPart>& parts, const std::vector<BannerLight>& scene_lights,
          View view) {
    std::array<Light, MostLights> lights{};
    view.lights = static_cast<int>(std::min(scene_lights.size(), lights.size()));
    for (int i = 0; i < view.lights; ++i) {
        const BannerLight& from = scene_lights[i];
        lights[i] = {ToSimd(from.ambient),
                     ToSimd(from.diffuse),
                     ToSimd(from.shine0),
                     ToSimd(from.shine1),
                     simd_make_float3(from.place[0], from.place[1], from.place[2]),
                     from.kind == BannerLight::Kind::FarAway ? 0
                     : from.kind == BannerLight::Kind::Near  ? 1
                                                             : 2};
    }
    std::size_t corners = 0;
    for (const BannerPart& part : parts) {
        corners += part.points.size();
    }
    if (corners == 0) {
        return;
    }
    id<MTLBuffer> const buffer =
        [tools.device newBufferWithLength:corners * sizeof(Corner)
                                  options:MTLResourceStorageModeShared |
                                          MTLResourceCPUCacheModeWriteCombined];
    auto* to = static_cast<Corner*>(buffer.contents);
    [encoder setVertexBuffer:buffer offset:0 atIndex:0];
    [encoder setVertexBytes:&view length:sizeof(view) atIndex:1];
    [encoder setFragmentBytes:&view length:sizeof(view) atIndex:1];
    [encoder setFragmentBytes:lights.data() length:sizeof(lights) atIndex:3];
    [encoder setFragmentTexture:scene.curves atIndex:3];
    [encoder setFrontFacingWinding:MTLWindingCounterClockwise];
    NSUInteger offset = 0;
    for (const BannerPart& part : parts) {
        for (const auto& point : part.points) {
            Corner corner;
            std::ranges::copy(point.position, corner.position);
            std::ranges::copy(point.normal, corner.normal);
            std::ranges::copy(point.tangent, corner.tangent);
            std::ranges::copy(point.mirrored, corner.mirrored);
            std::ranges::copy(point.color, corner.color);
            for (int i = 0; i < 3; ++i) {
                std::ranges::copy(point.uvs[i], corner.uvs[i]);
            }
            *to++ = corner;
        }
        const Scene::Look& look = scene.looks.at(part.material);
        const Material material = MaterialOf(part);
        [encoder setRenderPipelineState:look.pipeline];
        [encoder setDepthStencilState:look.depth];
        [encoder setCullMode:part.material->cull == 1   ? MTLCullModeFront
                             : part.material->cull == 2 ? MTLCullModeBack
                                                        : MTLCullModeNone];
        [encoder setVertexBufferOffset:offset atIndex:0];
        [encoder setFragmentBytes:&material length:sizeof(material) atIndex:2];
        for (std::size_t i = 0; i < 3; ++i) {
            const int index = part.material->textures[i].index;
            [encoder setFragmentTexture:index < 0 ? nil : scene.textures[index] atIndex:i];
            [encoder setFragmentSamplerState:look.samplers[i] atIndex:i];
        }
        [encoder drawIndexedPrimitives:MTLPrimitiveTypeTriangle
                            indexCount:part.mesh->triangles.size()
                             indexType:MTLIndexTypeUInt16
                           indexBuffer:scene.triangles.at(part.mesh)
                     indexBufferOffset:0];
        offset += part.points.size() * sizeof(Corner);
    }
}

NSString* const PreparedKey = @"3D icons prepared";
NSString* const PreparedByKey = @"3D icons prepared by";

std::atomic_bool preparing{false};

/// The system forgets what was made when the app or the system itself changes.
NSString* Preparer() {
    return [NSString
        stringWithFormat:@"%@ %@",
                         [NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleVersion"],
                         NSProcessInfo.processInfo.operatingSystemVersionString];
}

/// Whether a game's scene has to be prepared. Only says so once.
bool TakeUnprepared(NSString* name) {
    static std::mutex mutex;
    const std::scoped_lock lock{mutex};
    NSUserDefaults* const saved = NSUserDefaults.standardUserDefaults;
    NSArray<NSString*>* prepared = @[];
    if ([[saved stringForKey:PreparedByKey] isEqualToString:Preparer()]) {
        prepared = [saved stringArrayForKey:PreparedKey] ?: @[];
    }
    // Another file with the same name is another game.
    NSString* const path = [GamesFolder() stringByAppendingPathComponent:name];
    NSFileManager* const files = [[NSFileManager alloc] init];
    const auto size = [files attributesOfItemAtPath:path error:nil].fileSize;
    NSString* const key = [NSString stringWithFormat:@"%@ %llu", name, size];
    if (!IsGame(name) || [prepared containsObject:key]) {
        return false;
    }
    // Noted before it's done, so that a file that can't be handled is only tried once.
    [saved setObject:Preparer() forKey:PreparedByKey];
    [saved setObject:[prepared arrayByAddingObject:key] forKey:PreparedKey];
    return true;
}

void Prepare(NSString* name, bool side_by_side) {
    @autoreleasepool {
        if (!preparing || !TakeUnprepared(name)) {
            return;
        }
        NSString* const path = [GamesFolder() stringByAppendingPathComponent:name];
        const Tools* const tools = GetTools();
        const auto banner =
            tools ? Honeybee::ReadGameBanner(path.fileSystemRepresentation) : std::nullopt;
        if (banner) {
            MakePipelines(*tools, *banner, side_by_side);
        }
    }
}

} // Anonymous namespace

void PrepareBanners() {
    // Apart from the scene that's to be shown now, which doesn't wait for this
    static dispatch_queue_t const queue = dispatch_queue_create(
        "honeybee.banners",
        dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_UTILITY, 0));
    preparing = true;
    dispatch_async(queue, ^{
      NSFileManager* const files = [[NSFileManager alloc] init];
      for (NSString* name in [files contentsOfDirectoryAtPath:GamesFolder() error:nil]) {
          Prepare(name, false);
      }
    });
}

void PrepareBanner(NSString* file, void (^done)(void)) {
    // Someone waits for this one.
    static dispatch_queue_t const queue = dispatch_queue_create(
        "honeybee.imported", dispatch_queue_attr_make_with_qos_class(
                                 DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INITIATED, 0));
    dispatch_async(queue, ^{
      Prepare(file, true);
      done();
    });
}

void StopPreparingBanners() {
    preparing = false;
}

@implementation BannerView {
    std::shared_ptr<Scene> _scene;
    std::shared_ptr<std::atomic<int>> _asked; // Only the last one counts.
    id<MTLTexture> _color;
    id<MTLTexture> _depth;
    CADisplayLink* _clock;
    CFTimeInterval _began;
    CFTimeInterval _last;
    float _turn; // By a finger
    float _turning;
    bool _held;
}

+ (Class)layerClass {
    return CAMetalLayer.class;
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    _asked = std::make_shared<std::atomic<int>>(0);
    CAMetalLayer* const layer = (CAMetalLayer*)self.layer;
    layer.pixelFormat = ColorFormat;
    layer.opaque = NO;
    self.alpha = 0;
    [self addGestureRecognizer:[[UIPanGestureRecognizer alloc] initWithTarget:self
                                                                       action:@selector(drag:)]];
    // Ahead of the first game, which would wait for it.
    dispatch_async(ReadQueue(), ^{
      GetTools();
    });
    return self;
}

- (void)didMoveToWindow {
    [super didMoveToWindow];
    [_clock invalidate];
    _clock = nil;
    if (self.window) {
        _clock = [CADisplayLink displayLinkWithTarget:self selector:@selector(tick)];
        _clock.preferredFrameRateRange = CAFrameRateRangeMake(30, 60, 60);
        [_clock addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
    }
}

- (void)showGame:(NSString*)path done:(void (^)(bool))done {
    const int asked = ++*_asked;
    const auto latest = _asked;
    __weak BannerView* const weak_self = self;
    dispatch_async(ReadQueue(), ^{
      if (*latest != asked) {
          return;
      }
      const auto scene = ReadScene(path);
      dispatch_async(dispatch_get_main_queue(), ^{
        BannerView* const view = weak_self;
        if (!view || *latest != asked) {
            return;
        }
        view->_scene = scene;
        view->_began = CACurrentMediaTime();
        view->_turn = 0;
        view->_turning = 0;
        [view.layer removeAllAnimations];
        view.alpha = 0;
        done(scene != nullptr);
        if (scene) {
            [view tick];
            [UIView animateWithDuration:0.35
                                  delay:0
                                options:UIViewAnimationOptionAllowUserInteraction
                             animations:^{
                               view.alpha = 1;
                             }
                             completion:nil];
        }
      });
    });
}

- (void)drag:(UIPanGestureRecognizer*)drag {
    constexpr CGFloat RadiansPerPoint = 0.012;
    _held = drag.state == UIGestureRecognizerStateBegan ||
            drag.state == UIGestureRecognizerStateChanged;
    _turn += [drag translationInView:self].x * RadiansPerPoint;
    [drag setTranslation:CGPointZero inView:self];
    _turning = _held ? 0 : [drag velocityInView:self].x * RadiansPerPoint;
}

/// What's drawn on, in the view's size
- (bool)prepare:(const Tools&)tools {
    const CGFloat scale = self.traitCollection.displayScale;
    const CGSize size = self.bounds.size;
    const CGSize pixels =
        CGSizeMake(std::round(size.width * scale), std::round(size.height * scale));
    if (pixels.width < 1 || pixels.height < 1) {
        return false;
    }
    CAMetalLayer* const layer = (CAMetalLayer*)self.layer;
    if (_color && CGSizeEqualToSize(pixels, layer.drawableSize)) {
        return true;
    }
    layer.device = tools.device;
    layer.contentsScale = scale;
    layer.drawableSize = pixels;
    const auto make = [&](MTLPixelFormat format) {
        MTLTextureDescriptor* const wanted =
            [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:format
                                                               width:pixels.width
                                                              height:pixels.height
                                                           mipmapped:NO];
        wanted.textureType = MTLTextureType2DMultisample;
        wanted.sampleCount = Samples;
        wanted.usage = MTLTextureUsageRenderTarget;
        wanted.storageMode = MTLStorageModeMemoryless;
        return [tools.device newTextureWithDescriptor:wanted];
    };
    _color = make(ColorFormat);
    _depth = make(DepthFormat);
    return true;
}

/// Where the scene is, and how large
- (View)placed {
    // As large as fits, but what's meant to fill the 3DS's screen isn't made small for its edges,
    // and what's small isn't made huge.
    constexpr float LeastHalfHeight = 6;
    constexpr float MostHalfHeight = 9.5f;
    constexpr float MostHalfWidth = 16;
    const auto& extent = _scene->extent;
    const float half_height = std::clamp(extent.half[1], LeastHalfHeight, MostHalfHeight);
    const float half_width = std::min(extent.half[0], MostHalfWidth);
    const float unit = std::min(static_cast<float>(_room.size.height) / 2 / half_height,
                                static_cast<float>(_room.size.width) / 2 / half_width);
    const CGSize size = self.bounds.size;
    const float x = CGRectGetMidX(_room) - extent.middle[0] * unit;
    const float y = CGRectGetMidY(_room) + extent.middle[1] * unit;
    View view{};
    view.middle = simd_make_float2(2 * x / size.width - 1, 1 - 2 * y / size.height);
    view.focal = simd_make_float2(2 * unit * Distance / size.width,
                                  2 * unit * Distance / size.height);
    view.near = 4;
    view.far = 400;
    return view;
}

- (void)tick {
    const CFTimeInterval now = CACurrentMediaTime();
    const float passed = std::clamp(static_cast<float>(now - _last), 0.0f, 0.1f);
    _last = now;
    if (!_scene || self.superview.hidden) {
        return;
    }
    if (!_held) {
        // Back to the front, the shorter way
        constexpr float Pull = 14;
        constexpr float Drag = 4;
        const float whole = 2 * static_cast<float>(M_PI);
        const float from_front = _turn - whole * std::round(_turn / whole);
        _turning += (-Pull * std::sin(from_front) - Drag * _turning) * passed;
        _turn += _turning * passed;
    }
    const Tools* const tools = GetTools();
    if (!tools || ![self prepare:*tools]) {
        return;
    }
    id<CAMetalDrawable> const drawable = [(CAMetalLayer*)self.layer nextDrawable];
    if (!drawable) {
        return;
    }
    Honeybee::BannerView view{Distance, 0, {_turn, 0}};
    float seconds = 0;
    if (!UIAccessibilityIsReduceMotionEnabled()) {
        seconds = static_cast<float>(now - _began);
        if (_scene->banner.frames == 0) {
            // It doesn't move by itself.
            view.turns[0] += 0.3f * std::sin(seconds * 1.1f);
        }
    }
    const auto parts = Honeybee::BannerAt(_scene->banner, seconds, view);
    MTLRenderPassDescriptor* const pass = [MTLRenderPassDescriptor renderPassDescriptor];
    pass.colorAttachments[0].texture = _color;
    pass.colorAttachments[0].resolveTexture = drawable.texture;
    pass.colorAttachments[0].loadAction = MTLLoadActionClear;
    pass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 0);
    pass.colorAttachments[0].storeAction = MTLStoreActionMultisampleResolve;
    pass.depthAttachment.texture = _depth;
    pass.depthAttachment.loadAction = MTLLoadActionClear;
    pass.depthAttachment.clearDepth = 1;
    pass.depthAttachment.storeAction = MTLStoreActionDontCare;
    id<MTLCommandBuffer> const commands = [tools->queue commandBuffer];
    id<MTLRenderCommandEncoder> const encoder = [commands renderCommandEncoderWithDescriptor:pass];
    Draw(encoder, *tools, *_scene, parts, Honeybee::BannerLightsAt(_scene->banner, view),
         self.placed);
    [encoder endEncoding];
    [commands presentDrawable:drawable];
    [commands commit];
}

@end
