// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#pragma once

namespace Metal {

/// Copies, clears and conversions of textures
inline constexpr const char* HelperShaderSource = R"(
#include <metal_stdlib>
using namespace metal;

struct BlitOut {
    float4 position [[position]];
    float2 uv;
};

// rects[0]: where to draw, in clip space (left, top, right, bottom); rects[1]: what to read (u, v).
vertex BlitOut blit_vertex(uint id [[vertex_id]], constant float4* rects [[buffer(0)]]) {
    const float2 corner = float2(float(id & 1), float(id >> 1));
    BlitOut out;
    out.position = float4(mix(rects[0].xy, rects[0].zw, corner), 0.0, 1.0);
    out.uv = mix(rects[1].xy, rects[1].zw, corner);
    return out;
}

fragment float4 blit_color(BlitOut in [[stage_in]], texture2d<float> source [[texture(0)]],
                           sampler sample [[sampler(0)]]) {
    return source.sample(sample, in.uv);
}

struct DepthStencilOut {
    float depth [[depth(any)]];
    uint stencil [[stencil]];
};

fragment DepthStencilOut blit_depth_stencil(BlitOut in [[stage_in]],
                                            texture2d<float> depth [[texture(0)]],
                                            texture2d<uint> stencil [[texture(1)]]) {
    const uint2 at = uint2(in.uv * float2(depth.get_width(), depth.get_height()));
    DepthStencilOut out;
    out.depth = depth.read(at).x;
    out.stencil = stencil.read(at).x;
    return out;
}

struct DepthOut {
    float depth [[depth(any)]];
};

fragment DepthOut blit_depth(BlitOut in [[stage_in]], texture2d<float> depth [[texture(0)]]) {
    const uint2 at = uint2(in.uv * float2(depth.get_width(), depth.get_height()));
    DepthOut out;
    out.depth = depth.read(at).x;
    return out;
}

fragment float4 clear_color(BlitOut in [[stage_in]], constant float4& value [[buffer(0)]]) {
    return value;
}

fragment DepthOut clear_depth(BlitOut in [[stage_in]], constant float4& value [[buffer(0)]]) {
    DepthOut out;
    out.depth = value.x;
    return out;
}

// Every other block; then all but each fourth; then every other one of those, and so on.
bool left_out(uint2 block, uint halvings) {
    const uint apart = halvings / 2; // As a power of two
    return ((block.x | block.y) & ((1u << apart) - 1u)) != 0 ||
           ((halvings & 1) != 0 && (((block.x + block.y) >> apart) & 1) != 0);
}

struct StencilOut {
    uint stencil [[stencil]];
};

// settings: which bits to mark, and the width of a block
fragment StencilOut mark_blocks(BlitOut in [[stage_in]], constant uint2& settings [[buffer(0)]]) {
    const uint2 block = uint2(in.position.xy) / settings.y;
    StencilOut out;
    uint left = 0;
    for (uint halvings = 1; halvings <= 6; ++halvings) {
        left |= left_out(block, halvings) ? 0x100u >> halvings : 0u;
    }
    out.stencil = left & settings.x;
    return out;
}

struct FillSettings {
    uint2 size;
    uint halvings; // How often the pixels were halved
    uint block;    // The width of a block
    uint keeps;    // Whether the blocks that were drawn stay as they are
};

// The blocks that were drawn, each as one pixel: the average of its own
fragment float4 gather_blocks(BlitOut in [[stage_in]], texture2d<float> source [[texture(0)]],
                              constant FillSettings& settings [[buffer(0)]]) {
    constexpr sampler average(coord::pixel, filter::linear, address::clamp_to_edge);
    const uint size = settings.block;
    const float2 corner = floor(in.position.xy) * float(size << (settings.halvings / 2));
    float4 sum = 0.0;
    for (uint y = 1; y < size; y += 2) {
        for (uint x = 1; x < size; x += 2) {
            sum += source.sample(average, corner + float2(x, y)); // Four at a time
        }
    }
    return sum * 4.0 / float(size * size);
}

// After more than one halving, from the four blocks around it in what gather_blocks drew. They're
// on a grid, which is turned by 45 degrees after an odd number of halvings.
fragment float4 fill_wide(BlitOut in [[stage_in]], texture2d<float> blocks [[texture(0)]],
                          constant FillSettings& settings [[buffer(0)]]) {
    const uint2 at = uint2(in.position.xy);
    const uint2 size = settings.size;
    const uint halvings = settings.halvings;
    if (settings.keeps != 0 && !left_out(at / settings.block, halvings)) {
        discard_fragment();
    }
    const float apart = float(1u << (halvings / 2));
    const bool turned = (halvings & 1) != 0;
    const float width = float(settings.block);
    float2 place = ((float2(at) + 0.5) / width - 0.5) / apart;
    if (turned) {
        place = float2(place.x + place.y, place.x - place.y) / 2.0;
    }
    const float2 first = floor(place);
    const float2 part = place - first;
    float4 sum = 0.0;
    float total = 0.0;
    for (uint i = 0; i < 4; ++i) {
        const float2 step = float2(i & 1, i >> 1);
        float2 found = first + step;
        if (turned) {
            found = float2(found.x + found.y, found.x - found.y);
        }
        const float2 middle = (found * apart + 0.5) * width;
        const float2 share = mix(1.0 - part, part, step);
        // (The smallest share keeps corners of the picture from having none.)
        const float weight = all(middle > 0.0) && all(middle < float2(size))
                                 ? max(share.x * share.y, 1.0 / 4096.0)
                                 : 0.0;
        sum += weight > 0.0 ? blocks.read(uint2(found)) * weight : float4(0.0);
        total += weight;
    }
    return total > 0.0 ? sum / total : blocks.read(at / (settings.block << (halvings / 2)));
}

// After one halving. For every other block: from those to the sides, or above and below, rather those
// that are more alike, so edges stay whole.
fragment float4 fill_gaps(BlitOut in [[stage_in]], texture2d<float> source [[texture(0)]],
                          constant FillSettings& settings [[buffer(0)]]) {
    const uint2 at = uint2(in.position.xy);
    const uint2 size = settings.size;
    const uint width = settings.block;
    if (!left_out(at / width, 1)) {
        discard_fragment();
    }
    const uint2 block = at / width * width;
    const bool2 has_before = block > 0;
    const bool2 has_after = block + width < size;
    const uint2 before = select(block + width, block - 1, has_before);
    const uint2 after = select(block - 1, block + width, has_after);
    const float4 left = source.read(uint2(before.x, at.y));
    const float4 right = source.read(uint2(after.x, at.y));
    const float4 top = source.read(uint2(at.x, before.y));
    const float4 bottom = source.read(uint2(at.x, after.y));
    const float2 place = (float2(at - block) + 1.0) / float(width + 1);
    const float across = dot(abs(left - right), float4(1.0));
    const float down = dot(abs(top - bottom), float4(1.0));
    const float share = (down + 1.0 / 1024.0) / (across + down + 2.0 / 1024.0);
    return mix(mix(top, bottom, place.y), mix(left, right, place.x), share);
}

// The nearest block that wasn't left out, if there's one to the left and above
uint2 drawn_block(uint2 block, uint halvings) {
    const uint apart = halvings / 2;
    uint2 found = block >> apart;
    if ((halvings & 1) != 0 && ((found.x + found.y) & 1) != 0) {
        found.x = found.x != 0 ? found.x - 1 : found.x + 1;
    }
    return found << apart;
}

struct ConvertSettings {
    int2 offset;     // From where it's drawn to where it's read
    uint2 gaps;      // As far as blocks were left out,
    uint halvings;   // how often the pixels were halved then,
    uint block;      // and the width of a block
    uint marks;      // The stencil buffer's bits that mark blocks,
    uint under;      // and what they would be without that
};

// See Vulkan's vulkan_d24s8_to_rgba8.comp. What was left out has no depth: it gets a neighbor's.
fragment float4 d24s8_to_rgba8(BlitOut in [[stage_in]], texture2d<float> depth [[texture(0)]],
                               texture2d<uint> stencil [[texture(1)]],
                               constant ConvertSettings& settings [[buffer(0)]]) {
    uint2 at = uint2(int2(in.position.xy) + settings.offset);
    const uint2 block = at / settings.block;
    if (settings.halvings != 0 && all(at < settings.gaps) && left_out(block, settings.halvings)) {
        const uint2 near = drawn_block(block, settings.halvings) * settings.block +
                           at % settings.block;
        at = all(near < settings.gaps) ? near : at;
    }
    const uint depth_value = uint(depth.read(at).x * 4294967295.0);
    const uint stencil_value =
        (stencil.read(at).x & ~settings.marks) | (settings.under & settings.marks);
    const uint4 components =
        uint4(stencil_value, (uint3(depth_value) >> uint3(24u, 16u, 8u)) & 0xFFu);
    return float4(components) / 255.0;
}
)";

} // namespace Metal
