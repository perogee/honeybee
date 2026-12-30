// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#pragma once

/// What the 3DS's graphics chip does with every point of a picture: lights with curves, textures,
/// and six stages that combine them.
inline constexpr const char* BannerShaderSource = R"(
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
