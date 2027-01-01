// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#pragma once

inline constexpr const char* MiiShaderSource = R"(
#include <metal_stdlib>
using namespace metal;

struct Corner {
    packed_float3 at;
    packed_float2 uv;
};
struct Place {
    float4x4 to_screen;
    float4 color;
    float2 spread;
    float back;
};
struct Shown {
    float4 at [[position]];
    float2 uv;
};

vertex Shown Put(uint i [[vertex_id]], uint copy [[instance_id]],
                 const device Corner* points [[buffer(0)]], constant Place& place [[buffer(1)]]) {
    Shown shown;
    shown.at = place.to_screen * float4(float3(points[i].at), 1.0);
    const bool outer = copy < 24;
    const float turn = float(copy) * 2.0 * M_PI_F / (outer ? 24.0 : 12.0);
    shown.at.xy += place.spread * (outer ? 1.0 : 0.5) * float2(cos(turn), sin(turn));
    shown.at.z += place.back;
    shown.uv = float2(points[i].uv);
    return shown;
}

fragment float4 Plain(constant Place& place [[buffer(1)]]) {
    return place.color;
}

fragment float4 Pictured(Shown shown [[stage_in]], texture2d<float> picture [[texture(0)]]) {
    // Pictures are half of something symmetric, mirrored at their right edge.
    constexpr sampler smooth(filter::linear, mip_filter::linear, s_address::mirrored_repeat,
                             t_address::clamp_to_edge);
    return picture.sample(smooth, float2(shown.uv.x, 1.0 - shown.uv.y));
}
)";
