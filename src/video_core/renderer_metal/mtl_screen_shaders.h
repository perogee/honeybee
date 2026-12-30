// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#pragma once

namespace Metal {

/// The shaders that show the screens: the same as Vulkan's present, mirror, cursor and FSR ones.
inline constexpr const char* ScreenShaderSource = R"(
#include <metal_stdlib>
using namespace metal;

struct Quad {
    float4 place; // left, top, right, bottom in clip space
    float2 uv[4]; // at the top left, top right, bottom left and bottom right corners
    float4 info;  // For mirrors: width, height, radius, fade
    float4 more;  // For mirrors: opacity, round, mask layer (or -1)
    float4 part;  // The whole screen in its texture: left, top, right, bottom
};

struct Out {
    float4 position [[position]];
    float2 uv;
    float2 place; // In the quad, in the layout's pixels
};

vertex Out screen_vertex(uint id [[vertex_id]], constant Quad& quad [[buffer(0)]]) {
    const float2 corner = float2(float(id & 1), float(id >> 1));
    Out out;
    out.position = float4(mix(quad.place.xy, quad.place.zw, corner), 0.0, 1.0);
    out.uv = quad.uv[id];
    out.place = corner * quad.info.xy;
    return out;
}

// More may be stored next to the screen in its texture: its edges must not be mixed with that.
float4 SampleScreen(texture2d<float> picture, sampler sample, float2 uv, float4 part) {
    const float2 half_texel = 0.5 / float2(picture.get_width(), picture.get_height());
    return picture.sample(sample, clamp(uv, part.xy + half_texel, part.zw - half_texel));
}

fragment float4 screen_fragment(Out in [[stage_in]], constant Quad& quad [[buffer(0)]],
                                texture2d<float> picture [[texture(0)]],
                                sampler sample [[sampler(0)]]) {
    return float4(SampleScreen(picture, sample, in.uv, quad.part).rgb, 1.0);
}

fragment float4 mirror_fragment(Out in [[stage_in]], constant Quad& quad [[buffer(0)]],
                                texture2d<float> picture [[texture(0)]],
                                texture2d_array<float> masks [[texture(1)]],
                                sampler sample [[sampler(0)]], sampler mask_sample [[sampler(1)]]) {
    const float2 size = quad.info.xy;
    const float2 half_size = size * 0.5;
    const float2 p = in.place - half_size;
    const float shorter = min(half_size.x, half_size.y);
    const float radius = clamp(quad.info.z, 0.0, shorter);
    float dist; // From the edge, below 0 inside
    if (quad.more.y != 0.0) {
        dist = (length(p / max(half_size, float2(1e-4))) - 1.0) * shorter;
    } else {
        const float2 q = abs(p) - half_size + radius;
        dist = length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - radius;
    }
    const float edge = clamp(0.5 - dist, 0.0, 1.0);
    float soft = 1.0;
    if (radius > 0.0) {
        const float t = clamp(-dist / radius, 0.0, 1.0);
        soft = t * t * (3.0 - 2.0 * t);
    }
    float alpha = edge * mix(1.0, soft, clamp(quad.info.w, 0.0, 1.0));
    if (quad.more.z >= 0.0) {
        alpha *= masks.sample(mask_sample, in.place / size, uint(quad.more.z)).r;
    }
    return float4(SampleScreen(picture, sample, in.uv, quad.part).rgb, alpha * quad.more.x);
}

vertex float4 cursor_vertex(uint id [[vertex_id]], constant float2* points [[buffer(0)]]) {
    return float4(points[id], 0.0, 1.0);
}

fragment float4 cursor_fragment() {
    return float4(1.0);
}

// FSR 1 (AMD FidelityFX Super Resolution), as vulkan_fsr_easu.frag and vulkan_fsr_rcas.frag.
vertex float4 fsr_vertex(uint id [[vertex_id]]) {
    const float x = float((id & 1) << 2);
    const float y = float((id & 2) << 1);
    return float4(x - 1.0, y - 1.0, 0.0, 1.0);
}

struct FsrInfo {
    float4 input_rect; // Offset and size of the screen in the texture, in pixels
    float4 sizes;      // Size of the texture, then of the output, in pixels
};

float ARcpF1(float x) { return 1.0 / x; }
float ASatF1(float x) { return clamp(x, 0.0, 1.0); }
float APrxLoRcpF1(float a) { return as_type<float>(0x7ef07ebbu - as_type<uint>(a)); }
float APrxLoRsqF1(float a) { return as_type<float>(0x5f347d74u - (as_type<uint>(a) >> 1u)); }
float APrxMedRcpF1(float a) {
    const float b = as_type<float>(0x7ef19fffu - as_type<uint>(a));
    return b * (-b * a + 2.0);
}
float3 AMin3F3(float3 x, float3 y, float3 z) { return min(x, min(y, z)); }
float3 AMax3F3(float3 x, float3 y, float3 z) { return max(x, max(y, z)); }
float AMin3F1(float x, float y, float z) { return min(x, min(y, z)); }
float AMax3F1(float x, float y, float z) { return max(x, max(y, z)); }

void FsrEasuTapF(thread float3& aC, thread float& aW, float2 off, float2 dir, float2 len,
                 float lob, float clp, float3 c) {
    float2 v;
    v.x = (off.x * (dir.x)) + (off.y * dir.y);
    v.y = (off.x * (-dir.y)) + (off.y * dir.x);
    v *= len;
    float d2 = v.x * v.x + v.y * v.y;
    d2 = min(d2, clp);
    float wB = float(2.0 / 5.0) * d2 + -1.0;
    float wA = lob * d2 + -1.0;
    wB *= wB;
    wA *= wA;
    wB = float(25.0 / 16.0) * wB + float(-(25.0 / 16.0 - 1.0));
    const float w = wB * wA;
    aC += c * w;
    aW += w;
}

void FsrEasuSetF(thread float2& dir, thread float& len, float2 pp, bool biS, bool biT, bool biU,
                 bool biV, float lA, float lB, float lC, float lD, float lE) {
    float w = 0.0;
    if (biS) w = (1.0 - pp.x) * (1.0 - pp.y);
    if (biT) w = pp.x * (1.0 - pp.y);
    if (biU) w = (1.0 - pp.x) * pp.y;
    if (biV) w = pp.x * pp.y;
    const float dc = lD - lC;
    const float cb = lC - lB;
    float lenX = max(abs(dc), abs(cb));
    lenX = APrxLoRcpF1(lenX);
    const float dirX = lD - lB;
    dir.x += dirX * w;
    lenX = ASatF1(abs(dirX) * lenX);
    lenX *= lenX;
    len += lenX * w;
    const float ec = lE - lC;
    const float ca = lC - lA;
    float lenY = max(abs(ec), abs(ca));
    lenY = APrxLoRcpF1(lenY);
    const float dirY = lE - lA;
    dir.y += dirY * w;
    lenY = ASatF1(abs(dirY) * lenY);
    lenY *= lenY;
    len += lenY * w;
}

float3 FsrEasuLoadF(texture2d<float> picture, int2 p, int2 first, int2 last) {
    return picture.read(uint2(clamp(p, first, last))).rgb;
}

fragment float4 easu_fragment(float4 frag_coord [[position]], constant FsrInfo& info [[buffer(0)]],
                              texture2d<float> picture [[texture(0)]]) {
    // FsrEasuConOffset
    const float4 con0 = float4(info.input_rect.z * ARcpF1(info.sizes.z),
                               info.input_rect.w * ARcpF1(info.sizes.w),
                               0.5 * info.input_rect.z * ARcpF1(info.sizes.z) - 0.5 + info.input_rect.x,
                               0.5 * info.input_rect.w * ARcpF1(info.sizes.w) - 0.5 + info.input_rect.y);

    // FsrEasuF
    const float2 ip = float2(uint2(frag_coord.xy));
    float2 pp = ip * con0.xy + con0.zw;
    const float2 fp = floor(pp);
    pp -= fp;
    // The texels around it, only ever the screen's own: more may be stored next to it.
    const int2 first = int2(round(info.input_rect.xy));
    const int2 last = int2(round(info.input_rect.xy + info.input_rect.zw)) - 1;
    const int2 at = int2(fp);
    const float3 b = FsrEasuLoadF(picture, at + int2(0, -1), first, last);
    const float3 c = FsrEasuLoadF(picture, at + int2(1, -1), first, last);
    const float3 e = FsrEasuLoadF(picture, at + int2(-1, 0), first, last);
    const float3 f = FsrEasuLoadF(picture, at + int2(0, 0), first, last);
    const float3 g = FsrEasuLoadF(picture, at + int2(1, 0), first, last);
    const float3 h = FsrEasuLoadF(picture, at + int2(2, 0), first, last);
    const float3 i = FsrEasuLoadF(picture, at + int2(-1, 1), first, last);
    const float3 j = FsrEasuLoadF(picture, at + int2(0, 1), first, last);
    const float3 k = FsrEasuLoadF(picture, at + int2(1, 1), first, last);
    const float3 l = FsrEasuLoadF(picture, at + int2(2, 1), first, last);
    const float3 n = FsrEasuLoadF(picture, at + int2(0, 2), first, last);
    const float3 o = FsrEasuLoadF(picture, at + int2(1, 2), first, last);
    const float bL = b.b * 0.5 + (b.r * 0.5 + b.g);
    const float cL = c.b * 0.5 + (c.r * 0.5 + c.g);
    const float eL = e.b * 0.5 + (e.r * 0.5 + e.g);
    const float fL = f.b * 0.5 + (f.r * 0.5 + f.g);
    const float gL = g.b * 0.5 + (g.r * 0.5 + g.g);
    const float hL = h.b * 0.5 + (h.r * 0.5 + h.g);
    const float iL = i.b * 0.5 + (i.r * 0.5 + i.g);
    const float jL = j.b * 0.5 + (j.r * 0.5 + j.g);
    const float kL = k.b * 0.5 + (k.r * 0.5 + k.g);
    const float lL = l.b * 0.5 + (l.r * 0.5 + l.g);
    const float nL = n.b * 0.5 + (n.r * 0.5 + n.g);
    const float oL = o.b * 0.5 + (o.r * 0.5 + o.g);
    float2 dir = float2(0.0);
    float len = 0.0;
    FsrEasuSetF(dir, len, pp, true, false, false, false, bL, eL, fL, gL, jL);
    FsrEasuSetF(dir, len, pp, false, true, false, false, cL, fL, gL, hL, kL);
    FsrEasuSetF(dir, len, pp, false, false, true, false, fL, iL, jL, kL, nL);
    FsrEasuSetF(dir, len, pp, false, false, false, true, gL, jL, kL, lL, oL);
    const float2 dir2 = dir * dir;
    float dirR = dir2.x + dir2.y;
    const bool zro = dirR < float(1.0 / 32768.0);
    dirR = APrxLoRsqF1(dirR);
    dirR = zro ? 1.0 : dirR;
    dir.x = zro ? 1.0 : dir.x;
    dir *= float2(dirR);
    len = len * 0.5;
    len *= len;
    const float stretch = (dir.x * dir.x + dir.y * dir.y) * APrxLoRcpF1(max(abs(dir.x), abs(dir.y)));
    const float2 len2 = float2(1.0 + (stretch - 1.0) * len, 1.0 + -0.5 * len);
    const float lob = 0.5 + float((1.0 / 4.0 - 0.04) - 0.5) * len;
    const float clp = APrxLoRcpF1(lob);
    const float3 min4 = min(AMin3F3(f, g, j), k);
    const float3 max4 = max(AMax3F3(f, g, j), k);
    float3 aC = float3(0.0);
    float aW = 0.0;
    FsrEasuTapF(aC, aW, float2(0.0, -1.0) - pp, dir, len2, lob, clp, b);
    FsrEasuTapF(aC, aW, float2(1.0, -1.0) - pp, dir, len2, lob, clp, c);
    FsrEasuTapF(aC, aW, float2(-1.0, 1.0) - pp, dir, len2, lob, clp, i);
    FsrEasuTapF(aC, aW, float2(0.0, 1.0) - pp, dir, len2, lob, clp, j);
    FsrEasuTapF(aC, aW, float2(0.0, 0.0) - pp, dir, len2, lob, clp, f);
    FsrEasuTapF(aC, aW, float2(-1.0, 0.0) - pp, dir, len2, lob, clp, e);
    FsrEasuTapF(aC, aW, float2(1.0, 1.0) - pp, dir, len2, lob, clp, k);
    FsrEasuTapF(aC, aW, float2(2.0, 1.0) - pp, dir, len2, lob, clp, l);
    FsrEasuTapF(aC, aW, float2(2.0, 0.0) - pp, dir, len2, lob, clp, h);
    FsrEasuTapF(aC, aW, float2(1.0, 0.0) - pp, dir, len2, lob, clp, g);
    FsrEasuTapF(aC, aW, float2(1.0, 2.0) - pp, dir, len2, lob, clp, o);
    FsrEasuTapF(aC, aW, float2(0.0, 2.0) - pp, dir, len2, lob, clp, n);
    const float3 pix = min(max4, max(min4, aC * float3(ARcpF1(aW))));
    return float4(pix, 1.0);
}

float4 FsrRcasLoadF(texture2d<float> picture, int2 p) {
    const int2 size = int2(picture.get_width(), picture.get_height());
    return picture.read(uint2(clamp(p, int2(0), size - 1)));
}

fragment float4 rcas_fragment(Out in [[stage_in]], texture2d<float> picture [[texture(0)]]) {
    const int2 size = int2(picture.get_width(), picture.get_height());
    const int2 sp = clamp(int2(in.uv * float2(size)), int2(0), size - 1);
    const float sharpness = exp2(-0.2);
    const float3 b = FsrRcasLoadF(picture, sp + int2(0, -1)).rgb;
    const float3 d = FsrRcasLoadF(picture, sp + int2(-1, 0)).rgb;
    const float3 e = FsrRcasLoadF(picture, sp).rgb;
    const float3 f = FsrRcasLoadF(picture, sp + int2(1, 0)).rgb;
    const float3 h = FsrRcasLoadF(picture, sp + int2(0, 1)).rgb;
    const float bL = b.b * 0.5 + (b.r * 0.5 + b.g);
    const float dL = d.b * 0.5 + (d.r * 0.5 + d.g);
    const float eL = e.b * 0.5 + (e.r * 0.5 + e.g);
    const float fL = f.b * 0.5 + (f.r * 0.5 + f.g);
    const float hL = h.b * 0.5 + (h.r * 0.5 + h.g);
    float nz = 0.25 * bL + 0.25 * dL + 0.25 * fL + 0.25 * hL - eL;
    nz = ASatF1(abs(nz) * APrxMedRcpF1(AMax3F1(AMax3F1(bL, dL, eL), fL, hL) -
                                       AMin3F1(AMin3F1(bL, dL, eL), fL, hL)));
    nz = -0.5 * nz + 1.0;
    const float3 mn4 = min(AMin3F3(b, d, f), h);
    const float3 mx4 = max(AMax3F3(b, d, f), h);
    const float2 peakC = float2(1.0, -1.0 * 4.0);
    const float3 hitMin = min(mn4, e) * (1.0 / (4.0 * mx4));
    const float3 hitMax = (peakC.x - max(mx4, e)) * (1.0 / (4.0 * mn4 + peakC.y));
    const float3 lobe3 = max(-hitMin, hitMax);
    const float lobe = max(float(-(0.25 - (1.0 / 16.0))), min(AMax3F1(lobe3.r, lobe3.g, lobe3.b), 0.0)) *
                       sharpness;
    const float rcpL = APrxMedRcpF1(4.0 * lobe + 1.0);
    const float3 pix = (lobe * b + lobe * d + lobe * h + lobe * f + e) * rcpL;
    return float4(pix, 1.0);
}
)";

} // namespace Metal
