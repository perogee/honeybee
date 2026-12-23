// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#import <Metal/Metal.h>
#import <QuartzCore/CAMetalLayer.h>

#include <algorithm>
#include <array>
#include <cmath>
#include <condition_variable>
#include <memory>
#include <mutex>
#include <thread>
#include <cstdlib>
#include <cstring>
#include <optional>
#include <vector>
#include "common/color.h"
#include "common/logging/log.h"
#include "common/settings.h"
#include "core/core.h"
#include "core/frontend/emu_window.h"
#include "core/memory.h"
#include "video_core/pica/pica_core.h"
#include "video_core/pixel_watch.h"
#include "video_core/renderer_metal/mtl_rasterizer.h"
#include "video_core/renderer_metal/renderer_metal.h"

extern "C" void* objc_autoreleasePoolPush(void);
extern "C" void objc_autoreleasePoolPop(void* pool);

namespace Metal {

namespace {

constexpr std::size_t FramesInFlight = 3;

/// The screens as the 3DS shows them: top 400x240, bottom 320x240.
constexpr std::array<u32, 2> ScreenWidths{400, 320};
constexpr u32 ScreenHeight = 240;

/// Of each side of a mirror's mask, as Honeybee::MirrorMaskSize
constexpr u32 MaskSize = 256;
constexpr u32 MaskBytes = MaskSize * MaskSize;
constexpr u32 MaskLayers = 16;

constexpr std::size_t PixelCopies = 3;
constexpr std::size_t MaxPixelSpots = 32;
constexpr std::size_t PixelSize = 48; ///< Room for one, a multiple of every size

/// The shaders that show the screens: the same as Vulkan's present, mirror, cursor and FSR ones.
constexpr const char* ShaderSource = R"(
#include <metal_stdlib>
using namespace metal;

struct Quad {
    float4 place; // left, top, right, bottom in clip space
    float2 uv[4]; // at the top left, top right, bottom left and bottom right corners
    float4 info;  // For mirrors: width, height, radius, fade
    float4 more;  // For mirrors: opacity, round, mask layer (or -1)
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

fragment float4 screen_fragment(Out in [[stage_in]], texture2d<float> picture [[texture(0)]],
                                sampler sample [[sampler(0)]]) {
    return float4(picture.sample(sample, in.uv).rgb, 1.0);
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
    return float4(picture.sample(sample, in.uv).rgb, alpha * quad.more.x);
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

fragment float4 easu_fragment(float4 frag_coord [[position]], constant FsrInfo& info [[buffer(0)]],
                              texture2d<float> picture [[texture(0)]],
                              sampler sample [[sampler(0)]]) {
    // FsrEasuConOffset
    const float4 con0 = float4(info.input_rect.z * ARcpF1(info.sizes.z),
                               info.input_rect.w * ARcpF1(info.sizes.w),
                               0.5 * info.input_rect.z * ARcpF1(info.sizes.z) - 0.5 + info.input_rect.x,
                               0.5 * info.input_rect.w * ARcpF1(info.sizes.w) - 0.5 + info.input_rect.y);
    const float4 con1 = float4(ARcpF1(info.sizes.x), ARcpF1(info.sizes.y),
                               1.0 * ARcpF1(info.sizes.x), -1.0 * ARcpF1(info.sizes.y));
    const float4 con2 = float4(-1.0 * ARcpF1(info.sizes.x), 2.0 * ARcpF1(info.sizes.y),
                               1.0 * ARcpF1(info.sizes.x), 2.0 * ARcpF1(info.sizes.y));
    const float4 con3 = float4(0.0 * ARcpF1(info.sizes.x), 4.0 * ARcpF1(info.sizes.y), 0.0, 0.0);

    // FsrEasuF
    const float2 ip = float2(uint2(frag_coord.xy));
    float2 pp = ip * con0.xy + con0.zw;
    const float2 fp = floor(pp);
    pp -= fp;
    const float2 p0 = fp * con1.xy + con1.zw;
    const float2 p1 = p0 + con2.xy;
    const float2 p2 = p0 + con2.zw;
    const float2 p3 = p0 + con3.xy;
    const float4 bczzR = picture.gather(sample, p0, int2(0), component::x);
    const float4 bczzG = picture.gather(sample, p0, int2(0), component::y);
    const float4 bczzB = picture.gather(sample, p0, int2(0), component::z);
    const float4 ijfeR = picture.gather(sample, p1, int2(0), component::x);
    const float4 ijfeG = picture.gather(sample, p1, int2(0), component::y);
    const float4 ijfeB = picture.gather(sample, p1, int2(0), component::z);
    const float4 klhgR = picture.gather(sample, p2, int2(0), component::x);
    const float4 klhgG = picture.gather(sample, p2, int2(0), component::y);
    const float4 klhgB = picture.gather(sample, p2, int2(0), component::z);
    const float4 zzonR = picture.gather(sample, p3, int2(0), component::x);
    const float4 zzonG = picture.gather(sample, p3, int2(0), component::y);
    const float4 zzonB = picture.gather(sample, p3, int2(0), component::z);
    const float4 bczzL = bczzB * 0.5 + (bczzR * 0.5 + bczzG);
    const float4 ijfeL = ijfeB * 0.5 + (ijfeR * 0.5 + ijfeG);
    const float4 klhgL = klhgB * 0.5 + (klhgR * 0.5 + klhgG);
    const float4 zzonL = zzonB * 0.5 + (zzonR * 0.5 + zzonG);
    const float bL = bczzL.x;
    const float cL = bczzL.y;
    const float iL = ijfeL.x;
    const float jL = ijfeL.y;
    const float fL = ijfeL.z;
    const float eL = ijfeL.w;
    const float kL = klhgL.x;
    const float lL = klhgL.y;
    const float hL = klhgL.z;
    const float gL = klhgL.w;
    const float oL = zzonL.z;
    const float nL = zzonL.w;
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
    const float3 min4 = min(AMin3F3(float3(ijfeR.z, ijfeG.z, ijfeB.z),
                                    float3(klhgR.w, klhgG.w, klhgB.w),
                                    float3(ijfeR.y, ijfeG.y, ijfeB.y)),
                            float3(klhgR.x, klhgG.x, klhgB.x));
    const float3 max4 = max(AMax3F3(float3(ijfeR.z, ijfeG.z, ijfeB.z),
                                    float3(klhgR.w, klhgG.w, klhgB.w),
                                    float3(ijfeR.y, ijfeG.y, ijfeB.y)),
                            float3(klhgR.x, klhgG.x, klhgB.x));
    float3 aC = float3(0.0);
    float aW = 0.0;
    FsrEasuTapF(aC, aW, float2(0.0, -1.0) - pp, dir, len2, lob, clp, float3(bczzR.x, bczzG.x, bczzB.x));
    FsrEasuTapF(aC, aW, float2(1.0, -1.0) - pp, dir, len2, lob, clp, float3(bczzR.y, bczzG.y, bczzB.y));
    FsrEasuTapF(aC, aW, float2(-1.0, 1.0) - pp, dir, len2, lob, clp, float3(ijfeR.x, ijfeG.x, ijfeB.x));
    FsrEasuTapF(aC, aW, float2(0.0, 1.0) - pp, dir, len2, lob, clp, float3(ijfeR.y, ijfeG.y, ijfeB.y));
    FsrEasuTapF(aC, aW, float2(0.0, 0.0) - pp, dir, len2, lob, clp, float3(ijfeR.z, ijfeG.z, ijfeB.z));
    FsrEasuTapF(aC, aW, float2(-1.0, 0.0) - pp, dir, len2, lob, clp, float3(ijfeR.w, ijfeG.w, ijfeB.w));
    FsrEasuTapF(aC, aW, float2(1.0, 1.0) - pp, dir, len2, lob, clp, float3(klhgR.x, klhgG.x, klhgB.x));
    FsrEasuTapF(aC, aW, float2(2.0, 1.0) - pp, dir, len2, lob, clp, float3(klhgR.y, klhgG.y, klhgB.y));
    FsrEasuTapF(aC, aW, float2(2.0, 0.0) - pp, dir, len2, lob, clp, float3(klhgR.z, klhgG.z, klhgB.z));
    FsrEasuTapF(aC, aW, float2(1.0, 0.0) - pp, dir, len2, lob, clp, float3(klhgR.w, klhgG.w, klhgB.w));
    FsrEasuTapF(aC, aW, float2(1.0, 2.0) - pp, dir, len2, lob, clp, float3(zzonR.z, zzonG.z, zzonB.z));
    FsrEasuTapF(aC, aW, float2(0.0, 2.0) - pp, dir, len2, lob, clp, float3(zzonR.w, zzonG.w, zzonB.w));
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

struct Quad {
    float place[4];
    float uv[4][2];
    float info[4];
    float more[4];
};

/// What to show for a screen.
struct Screen {
    id<MTLTexture> texture;
    /// The part to show, as Vulkan's ScreenInfo::texcoords if `sideways`, else from the top left.
    Common::Rectangle<f32> texcoords{0.f, 0.f, 1.f, 1.f};
    bool sideways = false;  ///< Stored as the 3DS stores it, on its side.
    bool rcas = false;      ///< Made bigger with FSR: shown with its sharpening.
    ScreenTexture cached{}; ///< Where it came from, if it was drawn by the GPU
    std::optional<Common::Vec3<u8>> fill;

    /// The texture coordinates of a point of the screen, from 0 to 1 from its top left.
    std::array<float, 2> At(float x, float y) const {
        const auto& t = texcoords;
        if (sideways) {
            return {std::lerp(t.bottom, t.top, y), std::lerp(t.left, t.right, x)};
        }
        return {std::lerp(t.left, t.right, x), std::lerp(t.top, t.bottom, y)};
    }
};

struct FsrTexture {
    id<MTLTexture> texture;
    u32 width = 0;
    u32 height = 0;
};

struct PixelCopy {
    u64 tick = 0; ///< 0 while it's free
    u64 version = 0;
    std::vector<VideoCore::PixelFormat> formats; ///< Of the spots. Invalid for unknown ones.
    std::vector<std::optional<Common::Vec3<u8>>> fills;
};

VideoCore::PixelColor DecodePixel(VideoCore::PixelFormat format, const u8* data) {
    using VideoCore::PixelFormat;
    const u32 packed = data[0] | (data[1] << 8);
    // The same way as the 3DS's own pictures are read
    const auto expand = [](u32 value, u32 bits) {
        return bits == 4   ? Common::Color::Convert4To8(static_cast<u8>(value))
               : bits == 5 ? Common::Color::Convert5To8(static_cast<u8>(value))
                           : Common::Color::Convert6To8(static_cast<u8>(value));
    };
    switch (format) {
    case PixelFormat::RGBA8:
    case PixelFormat::RGB8:
        return {data[0], data[1], data[2]};
    case PixelFormat::RGB565:
        return {expand(packed >> 11, 5), expand((packed >> 5) & 63, 6), expand(packed & 31, 5)};
    case PixelFormat::RGB5A1:
        return {expand(packed >> 11, 5), expand((packed >> 6) & 31, 5),
                expand((packed >> 1) & 31, 5)};
    default: // RGBA4
        return {expand(packed >> 12, 4), expand((packed >> 8) & 15, 4),
                expand((packed >> 4) & 15, 4)};
    }
}

u32 PixelBytes(VideoCore::PixelFormat format) {
    using VideoCore::PixelFormat;
    switch (format) {
    case PixelFormat::RGBA8:
    case PixelFormat::RGB8:
        return 4;
    case PixelFormat::RGB565:
    case PixelFormat::RGB5A1:
    case PixelFormat::RGBA4:
        return 2;
    default:
        return 0;
    }
}

bool HasMask(const Layout::FramebufferLayout::Mirror& mirror) {
    return mirror.mask && mirror.mask->size() == MaskBytes;
}

} // namespace

/**
 * Mailbox presentation (as Vulkan does when the frame limit is above 100%): frames are drawn into
 * images of their own, and a thread of its own shows the newest finished one at the display's
 * pace, so the emulation is paced by the frame limiter, never by the display.
 */
/// What the screen showed: how many refreshes apart new images appeared (1 is smooth), and
/// images replaced before they were shown. Logged every 1,200 images.
struct DisplayStats {
    std::mutex mutex;
    double last = 0.0;
    std::array<u32, 4> gaps{}; ///< 1, 2, 3, 4+ refreshes
    u32 not_shown = 0;
    u32 replaced = 0;
    u32 count = 0;

    void Presented(double time) {
        std::scoped_lock lock{mutex};
        if (time <= 0.0) {
            ++not_shown;
            return;
        }
        if (last > 0.0) {
            const int refreshes = static_cast<int>(std::lround((time - last) * 60.0));
            ++gaps[std::clamp(refreshes, 1, 4) - 1];
        }
        last = time;
        if (++count % 1200 == 0) {
            LOG_INFO(Render, "Metal display: gaps {} {} {} {}, not shown {}, replaced {}", gaps[0],
                     gaps[1], gaps[2], gaps[3], not_shown, replaced);
            gaps = {};
            not_shown = replaced = 0;
        }
    }
};

DisplayStats& Display() {
    static DisplayStats stats;
    return stats;
}

void WatchPresented(id<CAMetalDrawable> drawable) {
    [drawable addPresentedHandler:^(id<MTLDrawable> shown) {
      Display().Presented(shown.presentedTime);
    }];
}

struct Presenter {
    static constexpr int NumImages = 4;
    enum class Use { Free, Drawing, Ready, Showing };

    std::mutex mutex;
    std::condition_variable changed;
    std::array<id<MTLTexture>, NumImages> images;
    std::array<Use, NumImages> uses{};
    int newest = -1; ///< The newest finished frame, not shown yet
    bool stop = false;
    std::thread thread;

    /// A frame is done on the GPU: it replaces a finished one that wasn't shown.
    void Finished(int index) {
        std::scoped_lock lock{mutex};
        if (newest >= 0 && uses[newest] == Use::Ready) {
            uses[newest] = Use::Free;
            std::scoped_lock display_lock{Display().mutex};
            ++Display().replaced;
        }
        uses[index] = Use::Ready;
        newest = index;
        changed.notify_all();
    }

    void Shown(int index) {
        std::scoped_lock lock{mutex};
        uses[index] = Use::Free;
        changed.notify_all();
    }
};

void PresentLoop(std::shared_ptr<Presenter> presenter, CAMetalLayer* layer,
                 id<MTLCommandQueue> queue) {
    Presenter& p = *presenter;
    while (true) {
        @autoreleasepool {
            {
                std::unique_lock lock{p.mutex};
                p.changed.wait(lock, [&] { return p.stop || p.newest >= 0; });
                if (p.stop) {
                    return;
                }
            }
            // Waits for the display; meanwhile a newer frame may finish.
            id<CAMetalDrawable> drawable = [layer nextDrawable];
            if (!drawable) {
                continue;
            }
            int index;
            {
                std::scoped_lock lock{p.mutex};
                if (p.stop) {
                    return;
                }
                index = p.newest;
                p.newest = -1;
                if (index < 0) {
                    continue;
                }
                p.uses[index] = Presenter::Use::Showing;
            }
            id<MTLTexture> image = p.images[index];
            id<MTLTexture> target = drawable.texture;
            id<MTLCommandBuffer> buffer = [queue commandBuffer];
            id<MTLBlitCommandEncoder> blit = [buffer blitCommandEncoder];
            [blit copyFromTexture:image
                      sourceSlice:0
                      sourceLevel:0
                     sourceOrigin:MTLOriginMake(0, 0, 0)
                       sourceSize:MTLSizeMake(std::min(image.width, target.width),
                                              std::min(image.height, target.height), 1)
                        toTexture:target
                 destinationSlice:0
                 destinationLevel:0
                destinationOrigin:MTLOriginMake(0, 0, 0)];
            [blit endEncoding];
            WatchPresented(drawable);
            [buffer presentDrawable:drawable];
            std::shared_ptr<Presenter> keep = presenter;
            [buffer addCompletedHandler:^(id<MTLCommandBuffer>) {
              keep->Shown(index);
            }];
            [buffer commit];
        }
    }
}

struct RendererMetal::State {
    State(Core::System& system, Pica::PicaCore& pica, VideoCore::RendererBase& renderer)
        : scheduler{device}, render_manager{scheduler},
          rasterizer{system.Memory(), pica, system.CustomTexManager(), renderer,
                     device,          scheduler, render_manager} {}

    id<MTLRenderPipelineState> MakePipeline(id<MTLLibrary> library, NSString* vertex,
                                            NSString* fragment, MTLPixelFormat format,
                                            int blend);

    Device device;
    Scheduler scheduler;
    RenderManager render_manager;
    RasterizerMetal rasterizer;
    CAMetalLayer* layer;
    id<MTLRenderPipelineState> present;
    id<MTLRenderPipelineState> present_rcas;
    id<MTLRenderPipelineState> mirror;
    id<MTLRenderPipelineState> cursor;
    id<MTLRenderPipelineState> easu;
    id<MTLSamplerState> linear;
    id<MTLSamplerState> nearest;
    /// Pictures made on the CPU (a color fill), one pair per frame the GPU may still be reading
    std::array<std::array<id<MTLTexture>, 2>, FramesInFlight> screens;
    std::array<u64, FramesInFlight> frame_ticks{}; ///< The GPU work of each frame in flight
    std::size_t frame = 0;
    std::vector<u8> pixels; ///< One screen, RGBA, rows from the top
    std::array<FsrTexture, 2> fsr{};
    id<MTLTexture> masks;
    std::array<std::shared_ptr<const std::vector<u8>>, MaskLayers> uploaded_masks{};
    std::array<PixelCopy, PixelCopies> pixel_copies{};
    id<MTLBuffer> pixel_buffer;
    std::shared_ptr<Presenter> presenter; ///< Null: each frame waits for the display (FIFO)
};

id<MTLRenderPipelineState> RendererMetal::State::MakePipeline(id<MTLLibrary> library,
                                                              NSString* vertex, NSString* fragment,
                                                              MTLPixelFormat format, int blend) {
    MTLRenderPipelineDescriptor* desc = [MTLRenderPipelineDescriptor new];
    desc.vertexFunction = [library newFunctionWithName:vertex];
    desc.fragmentFunction = [library newFunctionWithName:fragment];
    MTLRenderPipelineColorAttachmentDescriptor* color = desc.colorAttachments[0];
    color.pixelFormat = format;
    switch (blend) {
    case 1: // A second layer, see Vulkan's ApplySecondLayerOpacity
        color.blendingEnabled = YES;
        color.sourceRGBBlendFactor = MTLBlendFactorBlendAlpha;
        color.destinationRGBBlendFactor = MTLBlendFactorOneMinusBlendAlpha;
        color.sourceAlphaBlendFactor = MTLBlendFactorBlendAlpha;
        color.destinationAlphaBlendFactor = MTLBlendFactorOneMinusBlendAlpha;
        break;
    case 2: // Mirrors
        color.blendingEnabled = YES;
        color.sourceRGBBlendFactor = MTLBlendFactorSourceAlpha;
        color.destinationRGBBlendFactor = MTLBlendFactorOneMinusSourceAlpha;
        color.sourceAlphaBlendFactor = MTLBlendFactorOne;
        color.destinationAlphaBlendFactor = MTLBlendFactorOneMinusSourceAlpha;
        break;
    case 3: // The cursor inverts what's below it
        color.blendingEnabled = YES;
        color.sourceRGBBlendFactor = MTLBlendFactorOneMinusDestinationColor;
        color.destinationRGBBlendFactor = MTLBlendFactorOneMinusSourceColor;
        color.sourceAlphaBlendFactor = MTLBlendFactorOne;
        color.destinationAlphaBlendFactor = MTLBlendFactorZero;
        break;
    default:
        break;
    }
    NSError* error = nil;
    id<MTLRenderPipelineState> state =
        [device.Get() newRenderPipelineStateWithDescriptor:desc error:&error];
    if (!state) {
        LOG_CRITICAL(Render, "Metal: a screen pipeline failed: {}",
                     error.localizedDescription.UTF8String);
    }
    return state;
}

RendererMetal::RendererMetal(Core::System& system_, Pica::PicaCore& pica_,
                             Frontend::EmuWindow& window)
    : VideoCore::RendererBase{system_, window, nullptr}, memory{system_.Memory()}, pica{pica_},
      state{std::make_unique<State>(system_, pica_, *this)} {
    @autoreleasepool {
        State& s = *state;
        id<MTLDevice> device = s.device.Get();
        s.layer = (__bridge CAMetalLayer*)window.GetWindowInfo().render_surface;
        s.layer.device = device;
        s.layer.pixelFormat = MTLPixelFormatBGRA8Unorm;
        s.layer.framebufferOnly = YES;
        // Each frame waits for the screen: measured on the screen, mailbox (like Vulkan's, when
        // the frame limit is above 100%) stalled as often and also dropped frames.
        const double limit = Settings::GetFrameLimit();
        static const bool mailbox = std::getenv("HONEYBEE_METAL_MAILBOX") != nullptr;
        if (mailbox && Settings::values.use_vsync.GetValue() && (limit > 100 || limit == 0)) {
            s.layer.framebufferOnly = NO; // Frames are copied in
            s.presenter = std::make_shared<Presenter>();
            s.presenter->thread =
                std::thread(PresentLoop, s.presenter, s.layer, s.device.Queue());
            LOG_INFO(Render, "Metal: mailbox presentation");
        }

        NSError* error = nil;
        id<MTLLibrary> library = [device newLibraryWithSource:@(ShaderSource)
                                                      options:nil
                                                        error:&error];
        if (!library) {
            LOG_CRITICAL(Render, "Metal: the screen shaders didn't compile: {}",
                         error.localizedDescription.UTF8String);
        }
        const MTLPixelFormat bgra = MTLPixelFormatBGRA8Unorm;
        s.present = s.MakePipeline(library, @"screen_vertex", @"screen_fragment", bgra, 1);
        s.present_rcas = s.MakePipeline(library, @"screen_vertex", @"rcas_fragment", bgra, 1);
        s.mirror = s.MakePipeline(library, @"screen_vertex", @"mirror_fragment", bgra, 2);
        s.cursor = s.MakePipeline(library, @"cursor_vertex", @"cursor_fragment", bgra, 3);
        s.easu = s.MakePipeline(library, @"fsr_vertex", @"easu_fragment", MTLPixelFormatRGBA8Unorm,
                                0);

        MTLSamplerDescriptor* sampler = [MTLSamplerDescriptor new];
        sampler.sAddressMode = MTLSamplerAddressModeClampToEdge;
        sampler.tAddressMode = MTLSamplerAddressModeClampToEdge;
        sampler.minFilter = MTLSamplerMinMagFilterLinear;
        sampler.magFilter = MTLSamplerMinMagFilterLinear;
        s.linear = [device newSamplerStateWithDescriptor:sampler];
        sampler.minFilter = MTLSamplerMinMagFilterNearest;
        sampler.magFilter = MTLSamplerMinMagFilterNearest;
        s.nearest = [device newSamplerStateWithDescriptor:sampler];

        for (auto& pair : s.screens) {
            for (std::size_t i = 0; i < pair.size(); ++i) {
                MTLTextureDescriptor* texture = [MTLTextureDescriptor
                    texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
                                                 width:ScreenWidths[i]
                                                height:ScreenHeight
                                             mipmapped:NO];
                texture.usage = MTLTextureUsageShaderRead;
                texture.storageMode = MTLStorageModeShared;
                pair[i] = [device newTextureWithDescriptor:texture];
            }
        }

        MTLTextureDescriptor* masks = [MTLTextureDescriptor new];
        masks.textureType = MTLTextureType2DArray;
        masks.pixelFormat = MTLPixelFormatR8Unorm;
        masks.width = MaskSize;
        masks.height = MaskSize;
        masks.arrayLength = MaskLayers;
        masks.usage = MTLTextureUsageShaderRead;
        masks.storageMode = MTLStorageModeShared;
        s.masks = [device newTextureWithDescriptor:masks];
        // Until one is there, a layer shows all of a mirror.
        const std::vector<u8> all(MaskBytes, 0xFF);
        for (u32 i = 0; i < MaskLayers; ++i) {
            [s.masks replaceRegion:MTLRegionMake2D(0, 0, MaskSize, MaskSize)
                       mipmapLevel:0
                             slice:i
                         withBytes:all.data()
                       bytesPerRow:MaskSize
                     bytesPerImage:MaskBytes];
        }
        s.pixel_buffer = [device newBufferWithLength:PixelCopies * MaxPixelSpots * PixelSize
                                             options:MTLResourceStorageModeShared];

        s.pixels.resize(ScreenWidths[0] * ScreenHeight * 4);
        LOG_INFO(Render, "Metal renderer on {}", device.name.UTF8String);
    }
    if (const char* count = std::getenv("HONEYBEE_MSL_SELFTEST")) {
        state->rasterizer.GetPipelineCache().SelfTest(
            static_cast<u32>(std::max(1, std::atoi(count))));
    }
}

RendererMetal::~RendererMetal() {
    // Lets the GPU finish what reads the textures.
    state->render_manager.EndRendering();
    state->scheduler.Finish();
    if (state->presenter) {
        {
            std::scoped_lock lock{state->presenter->mutex};
            state->presenter->stop = true;
            state->presenter->changed.notify_all();
        }
        state->presenter->thread.join();
    }
}

VideoCore::RasterizerInterface* RendererMetal::Rasterizer() {
    return &state->rasterizer;
}

namespace {

/// The screen's current picture from emulated memory, upright, into `pixels` (RGBA).
bool LoadScreen(const Pica::PicaCore& pica, Memory::MemorySystem& memory, std::size_t index,
                std::vector<u8>& pixels) {
    const auto& config = pica.regs.framebuffer_config[index];
    const auto& fill = index == 0 ? pica.regs_lcd.color_fill_top : pica.regs_lcd.color_fill_bottom;
    const u32 width = ScreenWidths[index];
    if (fill.is_enabled) {
        for (u32 i = 0; i < width * ScreenHeight; ++i) {
            u8* const out = pixels.data() + i * 4;
            out[0] = static_cast<u8>(fill.color_r);
            out[1] = static_cast<u8>(fill.color_g);
            out[2] = static_cast<u8>(fill.color_b);
            out[3] = 255;
        }
        return true;
    }
    const PAddr address = config.active_fb == 0 ? config.address_left1 : config.address_left2;
    const auto format = static_cast<Pica::PixelFormat>(config.color_format.Value());
    const u32 pixel_size = Pica::BytesPerPixel(format);
    if (address == 0 || pixel_size == 0 || config.stride < ScreenHeight * pixel_size) {
        return false;
    }
    const u8* const data = memory.GetPhysicalPointer(address);
    if (!data) {
        return false;
    }
    // The 3DS's screens are on their side: each row in memory is one column of the picture, from
    // the bottom up.
    for (u32 y = 0; y < ScreenHeight; ++y) {
        u8* out = pixels.data() + static_cast<std::size_t>(y) * width * 4;
        const u8* in = data + (ScreenHeight - 1 - y) * pixel_size;
        for (u32 x = 0; x < width; ++x, out += 4, in += config.stride) {
            Common::Vec4<u8> color;
            switch (format) {
            case Pica::PixelFormat::RGBA8:
                color = Common::Color::DecodeRGBA8(in);
                break;
            case Pica::PixelFormat::RGB8:
                color = Common::Color::DecodeRGB8(in);
                break;
            case Pica::PixelFormat::RGB565:
                color = Common::Color::DecodeRGB565(in);
                break;
            case Pica::PixelFormat::RGB5A1:
                color = Common::Color::DecodeRGB5A1(in);
                break;
            case Pica::PixelFormat::RGBA4:
                color = Common::Color::DecodeRGBA4(in);
                break;
            default:
                return false;
            }
            std::memcpy(out, color.AsArray(), 4);
        }
    }
    return true;
}

MTLRenderPassDescriptor* ClearingPass(id<MTLTexture> target) {
    MTLRenderPassDescriptor* pass = [MTLRenderPassDescriptor renderPassDescriptor];
    pass.colorAttachments[0].texture = target;
    pass.colorAttachments[0].loadAction = MTLLoadActionClear;
    pass.colorAttachments[0].storeAction = MTLStoreActionStore;
    pass.colorAttachments[0].clearColor =
        MTLClearColorMake(Settings::values.bg_red.GetValue(), Settings::values.bg_green.GetValue(),
                          Settings::values.bg_blue.GetValue(), 1);
    return pass;
}

/// Draws the screens, mirrors and cursor where `layout` places them, on `width` x `height` pixels.
void EncodePresent(RendererMetal::State& s, id<MTLRenderCommandEncoder> encoder,
                   const Layout::FramebufferLayout& layout, u32 width, u32 height,
                   const std::array<Screen, 2>& screens, const Frontend::EmuWindow& window) {
    // The layout is in the layout's pixels; the target may differ while the app resizes it.
    const float scale_x = static_cast<float>(width) / static_cast<float>(std::max(layout.width, 1U));
    const float scale_y =
        static_cast<float>(height) / static_cast<float>(std::max(layout.height, 1U));
    const float target_w = static_cast<float>(width);
    const float target_h = static_cast<float>(height);
    const auto x = [&](float value) { return value * scale_x / target_w * 2 - 1; };
    const auto y = [&](float value) { return 1 - value * scale_y / target_h * 2; };
    const auto place = [&](const Common::Rectangle<u32>& where, Quad& quad) {
        quad.place[0] = x(static_cast<float>(where.left));
        quad.place[1] = y(static_cast<float>(where.top));
        quad.place[2] = x(static_cast<float>(where.right));
        quad.place[3] = y(static_cast<float>(where.bottom));
    };
    id<MTLSamplerState> sampler = Settings::values.filter_mode.GetValue() ? s.linear : s.nearest;

    const auto draw = [&](const Common::Rectangle<u32>& where, std::size_t index, float opacity) {
        const Screen& screen = screens[index];
        if (!screen.texture) {
            return;
        }
        Quad quad{};
        place(where, quad);
        // Each corner's point of the screen: shown on their side, the screens turn.
        const std::array<std::array<float, 2>, 4> corners =
            layout.is_rotated
                ? std::array<std::array<float, 2>, 4>{{{0, 0}, {1, 0}, {0, 1}, {1, 1}}}
                : std::array<std::array<float, 2>, 4>{{{1, 0}, {1, 1}, {0, 0}, {0, 1}}};
        for (std::size_t corner = 0; corner < 4; ++corner) {
            const auto uv = screen.At(corners[corner][0], corners[corner][1]);
            quad.uv[corner][0] = uv[0];
            quad.uv[corner][1] = uv[1];
        }
        [encoder setRenderPipelineState:screen.rcas ? s.present_rcas : s.present];
        [encoder setBlendColorRed:0 green:0 blue:0 alpha:std::clamp(opacity, 0.0f, 1.0f)];
        [encoder setVertexBytes:&quad length:sizeof(quad) atIndex:0];
        [encoder setFragmentTexture:screen.texture atIndex:0];
        [encoder setFragmentSamplerState:sampler atIndex:0];
        [encoder drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4];
    };
    const auto draw_top = [&](const Common::Rectangle<u32>& where, float opacity) {
        if (layout.top_screen_enabled) {
            draw(where, 0, opacity);
        }
    };
    const auto draw_bottom = [&](const Common::Rectangle<u32>& where, float opacity) {
        if (layout.bottom_screen_enabled) {
            draw(where, 1, opacity);
        }
    };
    if (!Settings::values.swap_screen.GetValue()) {
        draw_top(layout.top_screen, 1.0f);
        draw_bottom(layout.bottom_screen, layout.bottom_opacity);
    } else {
        draw_bottom(layout.bottom_screen, 1.0f);
        draw_top(layout.top_screen, layout.top_opacity);
    }
    if (layout.additional_screen_enabled) {
        if (!layout.additional_screen_is_bottom) {
            draw_top(layout.additional_screen, 1.0f);
        } else {
            draw_bottom(layout.additional_screen, 1.0f);
        }
    }

    // Mirrors show parts of the bottom screen elsewhere (honeycombs): the picture as it is, not
    // the one FSR made bigger for the bottom screen's own place.
    Screen bottom = screens[1];
    if (bottom.cached.texture) {
        bottom.texture = bottom.cached.texture;
        bottom.texcoords = bottom.cached.texcoords;
        bottom.sideways = true;
    }
    if (bottom.texture && layout.num_mirrors > 0) {
        [encoder setRenderPipelineState:s.mirror];
        [encoder setFragmentTexture:bottom.texture atIndex:0];
        [encoder setFragmentTexture:s.masks atIndex:1];
        [encoder setFragmentSamplerState:sampler atIndex:0];
        [encoder setFragmentSamplerState:s.linear atIndex:1];
        for (u32 i = 0; i < layout.num_mirrors; ++i) {
            const auto& mirror = layout.mirrors[i];
            Quad quad{};
            place(mirror.place, quad);
            const std::array<std::array<float, 2>, 4> corners{{{0, 0}, {1, 0}, {0, 1}, {1, 1}}};
            for (std::size_t corner = 0; corner < 4; ++corner) {
                const float part_x =
                    std::lerp(mirror.part.left, mirror.part.right, corners[corner][0]);
                const float part_y =
                    std::lerp(mirror.part.top, mirror.part.bottom, corners[corner][1]);
                const auto uv = bottom.At(part_x, part_y);
                quad.uv[corner][0] = uv[0];
                quad.uv[corner][1] = uv[1];
            }
            const bool masked =
                i < MaskLayers && HasMask(mirror) && s.uploaded_masks[i] == mirror.mask;
            quad.info[0] = static_cast<float>(mirror.place.GetWidth());
            quad.info[1] = static_cast<float>(mirror.place.GetHeight());
            quad.info[2] = mirror.radius;
            quad.info[3] = mirror.fade;
            quad.more[0] = std::clamp(mirror.opacity, 0.0f, 1.0f);
            quad.more[1] = mirror.round ? 1.0f : 0.0f;
            quad.more[2] = masked ? static_cast<float>(i) : -1.0f;
            [encoder setVertexBytes:&quad length:sizeof(quad) atIndex:0];
            [encoder setFragmentBytes:&quad length:sizeof(quad) atIndex:0];
            [encoder drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4];
        }
    }

    // The touchpad cursor, as Vulkan's DrawCursor (in the layout's pixels, then clip space).
    const auto cursor = window.GetCursorInfo();
    if (cursor.visible) {
        const auto& screen = layout.bottom_screen;
        const float cx = static_cast<float>(screen.left) + cursor.projected_x;
        const float cy = static_cast<float>(screen.top) + cursor.projected_y;
        const float ratio = static_cast<float>(screen.GetHeight()) / 30.0f;
        const float bl = static_cast<float>(screen.left);
        const float bt = static_cast<float>(screen.top);
        const float br = static_cast<float>(screen.right);
        const float bb = static_cast<float>(screen.bottom);
        const float vl = std::fmax(cx - ratio / 5.0f, bl);
        const float vr = std::fmin(cx + ratio / 5.0f, br);
        const float vt = std::fmax(cy - ratio, bt);
        const float vb = std::fmin(cy + ratio, bb);
        const float hl = std::fmax(cx - ratio, bl);
        const float hr = std::fmin(cx + ratio, br);
        const float ht = std::fmax(cy - ratio / 5.0f, bt);
        const float hb = std::fmin(cy + ratio / 5.0f, bb);
        const std::array<float, 24> points{
            x(vl), y(vt), x(vr), y(vt), x(vr), y(vb), x(vl), y(vt), x(vr), y(vb), x(vl), y(vb),
            x(hl), y(ht), x(hr), y(ht), x(hr), y(hb), x(hl), y(ht), x(hr), y(hb), x(hl), y(hb),
        };
        [encoder setRenderPipelineState:s.cursor];
        [encoder setVertexBytes:points.data() length:sizeof(points) atIndex:0];
        [encoder drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:12];
    }
}

/// Makes a screen bigger with FSR 1 for its place, if it gets bigger (Vulkan's UpscaleScreen).
void Upscale(RendererMetal::State& s, Screen& screen, FsrTexture& fsr, u32 width, u32 height) {
    static constexpr u32 MaxSize = 8192;
    if (!screen.texture || !screen.sideways || width == 0 || height == 0 || width > MaxSize ||
        height > MaxSize) {
        return;
    }
    // Left to right in the texture is top to bottom in texcoords, see AccelerateDisplay.
    const auto& all = screen.texcoords;
    const float x0 = std::min(all.top, all.bottom);
    const float x1 = std::max(all.top, all.bottom);
    const float y0 = std::min(all.left, all.right);
    const float y1 = std::max(all.left, all.right);
    const float texture_width = static_cast<float>(screen.texture.width);
    const float texture_height = static_cast<float>(screen.texture.height);
    const float input_width = (x1 - x0) * texture_width;
    const float input_height = (y1 - y0) * texture_height;
    // Only when it gets bigger. Otherwise it's made smaller as usual, which looks smooth.
    if (input_width < 1 || input_height < 1 || static_cast<float>(width) <= input_width ||
        static_cast<float>(height) <= input_height) {
        return;
    }
    if (fsr.width != width || fsr.height != height) {
        MTLTextureDescriptor* desc =
            [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
                                                               width:width
                                                              height:height
                                                           mipmapped:NO];
        desc.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
        desc.storageMode = MTLStorageModePrivate;
        // The old one lives on while command buffers still use it.
        fsr.texture = [s.device.Get() newTextureWithDescriptor:desc];
        fsr.width = width;
        fsr.height = height;
    }
    if (!fsr.texture) {
        return;
    }
    const std::array<float, 8> info = {
        x0 * texture_width,
        y0 * texture_height,
        input_width,
        input_height,
        texture_width,
        texture_height,
        static_cast<float>(width),
        static_cast<float>(height),
    };
    MTLRenderPassDescriptor* pass = [MTLRenderPassDescriptor renderPassDescriptor];
    pass.colorAttachments[0].texture = fsr.texture;
    pass.colorAttachments[0].loadAction = MTLLoadActionDontCare;
    pass.colorAttachments[0].storeAction = MTLStoreActionStore;
    id<MTLRenderCommandEncoder> encoder = s.scheduler.BeginRender(pass);
    [encoder setRenderPipelineState:s.easu];
    [encoder setFragmentBytes:info.data() length:sizeof(info) atIndex:0];
    [encoder setFragmentTexture:screen.texture atIndex:0];
    [encoder setFragmentSamplerState:s.linear atIndex:0];
    [encoder drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
    s.scheduler.EndEncoding();

    // The same part of it, from 0 to 1
    const auto part = [](float value, float from, float to) { return (value - from) / (to - from); };
    screen.texcoords = Common::Rectangle<f32>(part(all.left, y0, y1), part(all.top, x0, x1),
                                              part(all.right, y0, y1), part(all.bottom, x0, x1));
    screen.texture = fsr.texture;
    screen.rcas = true;
}

void UploadMirrorMasks(RendererMetal::State& s, const Layout::FramebufferLayout& layout) {
    bool waited = false;
    for (u32 i = 0; i < layout.num_mirrors && i < MaskLayers; ++i) {
        const auto& mirror = layout.mirrors[i];
        if (!HasMask(mirror) || mirror.mask == s.uploaded_masks[i]) {
            continue;
        }
        if (!waited) {
            // Earlier frames may still read the masks.
            s.render_manager.EndRendering();
            s.scheduler.Finish();
            waited = true;
        }
        [s.masks replaceRegion:MTLRegionMake2D(0, 0, MaskSize, MaskSize)
                   mipmapLevel:0
                         slice:i
                     withBytes:mirror.mask->data()
                   bytesPerRow:MaskSize
                 bytesPerImage:MaskBytes];
        s.uploaded_masks[i] = mirror.mask;
    }
}

/// Copies the pixels that VideoCore::GetPixelWatch wants, and passes on those that arrived.
void ReadPixels(RendererMetal::State& s, const std::array<Screen, 2>& screens) {
    const u8* const pixel_data = static_cast<const u8*>(s.pixel_buffer.contents);
    for (PixelCopy& copy : s.pixel_copies) {
        if (copy.tick == 0 || !s.scheduler.IsFree(copy.tick)) {
            continue;
        }
        const std::size_t index = &copy - s.pixel_copies.data();
        std::vector<std::optional<VideoCore::PixelColor>> colors(copy.formats.size());
        for (std::size_t i = 0; i < colors.size(); ++i) {
            if (copy.fills[i]) {
                const auto& fill = *copy.fills[i];
                colors[i] = VideoCore::PixelColor{fill.r(), fill.g(), fill.b()};
            } else if (copy.formats[i] != VideoCore::PixelFormat::Invalid) {
                colors[i] = DecodePixel(copy.formats[i],
                                        pixel_data + (index * MaxPixelSpots + i) * PixelSize);
            }
        }
        VideoCore::GetPixelWatch().Publish(copy.version, colors);
        copy.tick = 0;
    }

    u64 version = 0;
    const std::vector<VideoCore::PixelSpot> spots = VideoCore::GetPixelWatch().GetSpots(version);
    const auto free = std::ranges::find(s.pixel_copies, u64{0}, &PixelCopy::tick);
    if (spots.empty() || free == s.pixel_copies.end()) {
        return;
    }
    PixelCopy& copy = *free;
    const std::size_t index = free - s.pixel_copies.begin();
    const std::size_t count = std::min(spots.size(), MaxPixelSpots);
    copy.version = version;
    copy.formats.assign(spots.size(), VideoCore::PixelFormat::Invalid);
    copy.fills.assign(spots.size(), std::nullopt);
    id<MTLBlitCommandEncoder> blit = nil;
    for (std::size_t i = 0; i < count; ++i) {
        const VideoCore::PixelSpot& spot = spots[i];
        const Screen& screen = screens[spot.top ? 0 : 1];
        const u32 width = spot.top ? 400 : 320;
        if (spot.x >= width || spot.y >= 240) {
            continue;
        }
        if (screen.fill) {
            copy.fills[i] = screen.fill;
            continue;
        }
        const ScreenTexture& cached = screen.cached;
        if (!cached.texture || PixelBytes(cached.format) == 0) {
            continue;
        }
        // The screens lie on their side in the picture: a row of it is a column of the screen,
        // from the bottom up.
        const u32 scale = std::max(cached.res_scale, 1u);
        const Common::Rectangle<u32>& rect = cached.rect;
        const u32 image_x = rect.left + (239 - spot.y) * scale + scale / 2;
        const u32 image_y = std::min(rect.top, rect.bottom) + spot.x * scale + scale / 2;
        if (image_x >= cached.texture.width || image_y >= cached.texture.height) {
            continue;
        }
        copy.formats[i] = cached.format;
        if (!blit) {
            s.render_manager.EndRendering();
            blit = s.scheduler.BlitEncoder();
        }
        [blit copyFromTexture:cached.texture
                         sourceSlice:0
                         sourceLevel:0
                        sourceOrigin:MTLOriginMake(image_x, image_y, 0)
                          sourceSize:MTLSizeMake(1, 1, 1)
                            toBuffer:s.pixel_buffer
                   destinationOffset:(index * MaxPixelSpots + i) * PixelSize
              destinationBytesPerRow:PixelSize
            destinationBytesPerImage:PixelSize];
    }
    copy.tick = s.scheduler.CurrentTick();
}

} // namespace

void RendererMetal::SwapBuffers() {
    system.perf_stats->StartSwap();
    State& s = *state;
    s.rasterizer.FlushSwarm(); // The screens read what they copy
    s.scheduler.FrameDone();
    @autoreleasepool {
        // At most FramesInFlight frames ahead of the GPU.
        s.frame = (s.frame + 1) % FramesInFlight;
        if (PipelineCache& cache = s.rasterizer.GetPipelineCache(); cache.QueenWaits()) {
            s.scheduler.WaitWhile(s.frame_ticks[s.frame],
                                  [&cache] { cache.CollectWhileWaiting(); });
        } else {
            s.scheduler.Wait(s.frame_ticks[s.frame]);
        }

        const Layout::FramebufferLayout& window_layout = render_window.GetFramebufferLayout();
        std::array<Screen, 2> screens{};
        for (std::size_t i = 0; i < screens.size(); ++i) {
            const auto& config = pica.regs.framebuffer_config[i];
            const auto& fill = i == 0 ? pica.regs_lcd.color_fill_top : pica.regs_lcd.color_fill_bottom;
            const PAddr address = config.active_fb == 0 ? config.address_left1 : config.address_left2;
            const u32 bpp =
                Pica::BytesPerPixel(static_cast<Pica::PixelFormat>(config.color_format.Value()));
            ScreenTexture cached{};
            if (!fill.is_enabled && bpp != 0 &&
                s.rasterizer.AccelerateDisplay(config, address, config.stride / bpp, cached)) {
                screens[i].texture = cached.texture;
                screens[i].texcoords = cached.texcoords;
                screens[i].sideways = true;
                screens[i].cached = cached;
                continue;
            }
            if (fill.is_enabled) {
                screens[i].fill = fill.AsVector();
            }
            // A color fill, or a picture the GPU hasn't seen: made on the CPU.
            if (LoadScreen(pica, memory, i, s.pixels)) {
                id<MTLTexture> texture = s.screens[s.frame][i];
                [texture replaceRegion:MTLRegionMake2D(0, 0, ScreenWidths[i], ScreenHeight)
                           mipmapLevel:0
                             withBytes:s.pixels.data()
                           bytesPerRow:ScreenWidths[i] * 4];
                screens[i].texture = texture;
            }
        }
        s.render_manager.EndRendering();
        ReadPixels(s, screens);
        UploadMirrorMasks(s, window_layout);

        RequestFrameScreenshot();
        id<MTLTexture> screenshot = nil;
        if (settings.screenshot_requested.exchange(false)) {
            const Layout::FramebufferLayout& layout = settings.screenshot_framebuffer_layout;
            MTLTextureDescriptor* texture =
                [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm
                                                                   width:layout.width
                                                                  height:layout.height
                                                               mipmapped:NO];
            texture.usage = MTLTextureUsageRenderTarget;
            texture.storageMode = MTLStorageModeShared;
            screenshot = [s.device.Get() newTextureWithDescriptor:texture];
            id<MTLRenderCommandEncoder> encoder = s.scheduler.BeginRender(ClearingPass(screenshot));
            EncodePresent(s, encoder, layout, layout.width, layout.height, screens, render_window);
            s.scheduler.EndEncoding();
        }

        id<CAMetalDrawable> drawable = nil;
        id<MTLTexture> target = nil;
        int image = -1;
        if (s.presenter) {
            // Mailbox: an image the present thread isn't using (it frees them as it shows).
            Presenter& p = *s.presenter;
            const CGSize size = s.layer.drawableSize;
            {
                std::unique_lock lock{p.mutex};
                p.changed.wait(lock, [&] {
                    return std::ranges::any_of(
                        p.uses, [](Presenter::Use use) { return use == Presenter::Use::Free; });
                });
                image = static_cast<int>(std::ranges::find(p.uses, Presenter::Use::Free) -
                                         p.uses.begin());
                p.uses[image] = Presenter::Use::Drawing;
            }
            __strong id<MTLTexture>& texture = p.images[image];
            const auto width = static_cast<NSUInteger>(size.width);
            const auto height = static_cast<NSUInteger>(size.height);
            if (width > 0 && height > 0 &&
                (!texture || texture.width != width || texture.height != height)) {
                MTLTextureDescriptor* desc =
                    [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm
                                                                       width:width
                                                                      height:height
                                                                   mipmapped:NO];
                desc.usage = MTLTextureUsageRenderTarget;
                desc.storageMode = MTLStorageModePrivate;
                texture = [s.device.Get() newTextureWithDescriptor:desc];
            }
            target = texture;
            if (!target) {
                p.Shown(image); // Nothing to draw into (no size yet): free again
                image = -1;
            }
        } else {
            drawable = [s.layer nextDrawable];
            target = drawable.texture;
        }
        if (target) {
            const u32 width = static_cast<u32>(target.width);
            const u32 height = static_cast<u32>(target.height);
            // FSR for the window: the screens' places there, in the texture's orientation.
            static const bool no_fsr = std::getenv("HONEYBEE_NO_FSR") != nullptr;
            if (!no_fsr && window_layout.render_3d_mode == Settings::StereoRenderOption::Off) {
                const float scale_x = static_cast<float>(width) /
                                      static_cast<float>(std::max(window_layout.width, 1U));
                const float scale_y = static_cast<float>(height) /
                                      static_cast<float>(std::max(window_layout.height, 1U));
                const auto upscale = [&](std::size_t index, const Common::Rectangle<u32>& place) {
                    const u32 w = static_cast<u32>(static_cast<float>(place.GetWidth()) * scale_x);
                    const u32 h = static_cast<u32>(static_cast<float>(place.GetHeight()) * scale_y);
                    Upscale(s, screens[index], s.fsr[index], window_layout.is_rotated ? h : w,
                            window_layout.is_rotated ? w : h);
                };
                if (window_layout.top_screen_enabled) {
                    upscale(0, window_layout.top_screen);
                }
                if (window_layout.bottom_screen_enabled) {
                    upscale(1, window_layout.bottom_screen);
                }
            }
            id<MTLRenderCommandEncoder> encoder = s.scheduler.BeginRender(ClearingPass(target));
            EncodePresent(s, encoder, window_layout, width, height, screens, render_window);
            s.scheduler.EndEncoding();
            if (drawable) {
                WatchPresented(drawable);
                [s.scheduler.CommandBuffer() presentDrawable:drawable];
            } else {
                std::shared_ptr<Presenter> presenter = s.presenter;
                [s.scheduler.CommandBuffer() addCompletedHandler:^(id<MTLCommandBuffer>) {
                  presenter->Finished(image);
                }];
            }
        }
        s.frame_ticks[s.frame] = s.scheduler.CurrentTick();
        if (screenshot) {
            s.scheduler.Finish();
            [screenshot getBytes:settings.screenshot_bits
                     bytesPerRow:screenshot.width * 4
                      fromRegion:MTLRegionMake2D(0, 0, screenshot.width, screenshot.height)
                     mipmapLevel:0];
            settings.screenshot_complete_callback(false);
        } else {
            s.scheduler.Flush();
        }
    }
    s.rasterizer.TickFrame();
    system.perf_stats->EndSwap();
    EndFrame();

    // Drawing makes autoreleased objects (encoders, pass descriptors) on a thread with no pool of
    // its own: they're let go of once a frame, on the thread that drew them.
    static thread_local void* frame_pool = nullptr;
    if (frame_pool) {
        objc_autoreleasePoolPop(frame_pool);
    }
    frame_pool = objc_autoreleasePoolPush();
}

} // namespace Metal
