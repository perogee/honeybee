// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

// Times ways to work out the 3DS's color stages in a fragment shader: many see-through layers over
// a large picture, with one, three and six stages.
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#include <algorithm>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <string>
#include <vector>

static const char* Common = R"(
#include <metal_stdlib>
using namespace metal;
struct V { float4 position [[position]]; float4 color; float2 uv; };
struct K { float4 k[6]; };
vertex V vs(uint id [[vertex_id]], uint layer [[instance_id]]) {
    const float2 corner = float2(float((id << 1) & 2), float(id & 2));
    V v;
    v.position = float4(corner * 2.0 - 1.0, 0.0, 1.0);
    const float shift = float(layer) * 0.013;
    v.color = float4(0.2 + corner.x * 0.4 + shift * 0.3, 0.9 - corner.y * 0.35, 0.4 + shift, 0.3 + corner.x * 0.3);
    v.uv = corner + shift;
    return v;
}
#if defined(FLOOR)
#define RND(x) floor((x) + 0.5)
#elif defined(RINT)
#define RND(x) rint(x)
#else
#define RND(x) round(x)
#endif
#define ARGS V in [[stage_in]], constant K& c [[buffer(0)]], sampler s [[sampler(0)]]
)";

// The math of today's shaders, as they were before (EXTRA) and now
static const char* Now = R"(
float3 br(float3 x) { return RND(x * 255.0) * (1.0 / 255.0); }
float br(float x) { return RND(x * 255.0) * (1.0 / 255.0); }
float4 br(float4 x) { return RND(x * 255.0) * (1.0 / 255.0); }
float4 fin(float3 rgb, float a) {
    float3 x = br(clamp(rgb, float3(0.0), float3(1.0)));
    float y = br(clamp(a, 0.0, 1.0));
#ifdef EXTRA
    return float4(clamp(x * 1.0, float3(0.0), float3(1.0)), clamp(y * 1.0, 0.0, 1.0));
#else
    return float4(x, y);
#endif
}
fragment float4 fs(ARGS, texture2d<float> tex [[texture(0)]]) {
    const float4 t = tex.sample(s, in.uv), p = br(in.color);
    float4 o = fin(t.rgb * p.rgb, t.a * p.a);
#if STAGES > 1
    o = fin(mix(c.k[1].rgb, o.rgb, t.aaa), o.a * c.k[1].a);
    o = fin(fma(o.rgb, c.k[2].rgb, c.k[3].rgb), o.a);
#endif
#if STAGES > 3
    o = fin(o.rgb + p.rgb, o.a);
    o = fin(o.rgb * c.k[4].rgb, o.a * c.k[4].a);
    o = fin(mix(c.k[5].rgb, o.rgb, p.aaa), o.a);
#endif
#ifdef EXTRA
    o = br(o);
#endif
    return o;
}
)";

// Colors from 0 to 255 in 32-bit decimals. ROUND: textures are rounded to whole steps as well.
static const char* Whole = R"(
#define DIV(x) RND((x) * (1.0 / 255.0))
fragment float4 fs(ARGS, texture2d<float> tex [[texture(0)]]) {
    float4 t = tex.sample(s, in.uv) * 255.0;
#ifdef ROUND
    t = RND(t);
#endif
    const float4 p = RND(in.color * 255.0);
    float4 o = DIV(t * p);
#if STAGES > 1
    o = float4(RND(mix(c.k[1].rgb, o.rgb, t.aaa * (1.0 / 255.0))), DIV(o.a * c.k[1].a));
    o.rgb = RND(min(fma(o.rgb, c.k[2].rgb * (1.0 / 255.0), c.k[3].rgb), float3(255.0)));
#endif
#if STAGES > 3
    o.rgb = min(o.rgb + p.rgb, float3(255.0));
    o = DIV(o * c.k[4]);
    o.rgb = RND(mix(c.k[5].rgb, o.rgb, p.aaa * (1.0 / 255.0)));
#endif
    return o * (1.0 / 255.0);
}
)";

// Colors from 0 to 255 in 16-bit whole numbers
static const char* Small = R"(
ushort4 d(ushort4 x) { x += ushort4(128); return (x + (x >> 8)) >> 8; }
fragment half4 fs(ARGS, texture2d<half> tex [[texture(0)]]) {
    const ushort4 t = ushort4(tex.sample(s, in.uv) * 255.0h + 0.5h);
    const ushort4 p = ushort4(in.color * 255.0 + 0.5);
    ushort4 o = d(t * p);
#if STAGES > 1
    const ushort4 k1 = ushort4(c.k[1]), k2 = ushort4(c.k[2]), k3 = ushort4(c.k[3]);
    const ushort4 u = ushort4(t.aaa, 0);
    o = d(ushort4(o.rgb * u.rgb + k1.rgb * (ushort3(255) - u.rgb), ushort(o.a * k1.a)));
    o.rgb = min(d(o * k2).rgb + k3.rgb, ushort3(255));
#endif
#if STAGES > 3
    const ushort4 k4 = ushort4(c.k[4]), k5 = ushort4(c.k[5]);
    o.rgb = min(o.rgb + p.rgb, ushort3(255));
    o = d(o * k4);
    o.rgb = d(ushort4(o.rgb * p.aaa + k5.rgb * (ushort3(255) - p.aaa), 0)).rgb;
#endif
    return half4(o) * (1.0h / 255.0h);
}
)";

// Today's math in 16-bit decimals (not always the same colors)
static const char* Half = R"(
half4 br(half4 x) { return round(x * 255.0h) * (1.0h / 255.0h); }
half4 fin(half3 rgb, half a) { return br(saturate(half4(rgb, a))); }
fragment half4 fs(ARGS, texture2d<half> tex [[texture(0)]]) {
    const half4 t = tex.sample(s, in.uv), p = br(half4(in.color));
    half4 o = fin(t.rgb * p.rgb, t.a * p.a);
#if STAGES > 1
    const half4 k1 = half4(c.k[1]), k2 = half4(c.k[2]), k3 = half4(c.k[3]);
    o = fin(mix(k1.rgb, o.rgb, t.aaa), o.a * k1.a);
    o = fin(fma(o.rgb, k2.rgb, k3.rgb), o.a);
#endif
#if STAGES > 3
    const half4 k4 = half4(c.k[4]), k5 = half4(c.k[5]);
    o = fin(o.rgb + p.rgb, o.a);
    o = fin(o.rgb * k4.rgb, o.a * k4.a);
    o = fin(mix(k5.rgb, o.rgb, p.aaa), o.a);
#endif
    return o;
}
)";

// Nothing but the texture: what every way has to do at least
static const char* Least = R"(
fragment float4 fs(ARGS, texture2d<float> tex [[texture(0)]]) { return tex.sample(s, in.uv); }
)";

int main() {
    @autoreleasepool {
        id<MTLDevice> device = MTLCreateSystemDefaultDevice();
        printf("GPU: %s\n", device.name.UTF8String);
        id<MTLCommandQueue> queue = [device newCommandQueue];
        constexpr int Width = 2400, Height = 4000, Layers = 24, Rounds = 9;
        struct Way { const char* name; const char* defines; const char* text; int scale; };
        const Way ways[] = {
            {"texture only", "", Least, 0},
            {"before", "#define EXTRA\n", Now, 0},
            {"now", "", Now, 0},
            {"now, floor", "#define FLOOR\n", Now, 0},
            {"now, rint", "#define RINT\n", Now, 0},
            {"whole numbers", "", Whole, 1},
            {"whole numbers, floor", "#define FLOOR\n", Whole, 1},
            {"whole numbers, rint", "#define RINT\n", Whole, 1},
        };
        MTLTextureDescriptor* d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm width:Width height:Height mipmapped:NO];
        d.usage = MTLTextureUsageRenderTarget; d.storageMode = MTLStorageModePrivate;
        id<MTLTexture> target = [device newTextureWithDescriptor:d];
        d.width = d.height = 256; d.usage = MTLTextureUsageShaderRead; d.storageMode = MTLStorageModeShared;
        id<MTLTexture> image = [device newTextureWithDescriptor:d];
        std::vector<uint32_t> pixels(256 * 256); srand(5);
        for (auto& p : pixels) p = uint32_t(rand()) * 2654435761u;
        [image replaceRegion:MTLRegionMake2D(0, 0, 256, 256) mipmapLevel:0 withBytes:pixels.data() bytesPerRow:1024];
        id<MTLBuffer> back = [device newBufferWithLength:Width * 512 * 4 options:MTLResourceStorageModeShared];
        id<MTLSamplerState> samplers[2];
        for (int i = 0; i < 2; ++i) {
            MTLSamplerDescriptor* s = [MTLSamplerDescriptor new];
            s.minFilter = s.magFilter = i ? MTLSamplerMinMagFilterLinear : MTLSamplerMinMagFilterNearest;
            s.sAddressMode = s.tAddressMode = MTLSamplerAddressModeRepeat;
            samplers[i] = [device newSamplerStateWithDescriptor:s];
        }
        for (int stages : {1, 3, 6}) {
            printf("\n%d stage%s: ms for %d layers of %dx%d (middle of %d runs, fastest)\n", stages, stages > 1 ? "s" : "", Layers, Width, Height, Rounds);
            std::vector<id<MTLRenderPipelineState>> blended, plain; std::vector<std::vector<double>> times(std::size(ways));
            for (const Way& way : ways) {
                MTLCompileOptions* o = [MTLCompileOptions new];
                o.mathMode = MTLMathModeSafe; o.preserveInvariance = YES;
                NSError* error = nil;
                const std::string text = std::string("#define STAGES ") + std::to_string(stages) + "\n" + way.defines + Common + way.text;
                id<MTLLibrary> library = [device newLibraryWithSource:@(text.c_str()) options:o error:&error];
                if (!library) { printf("%s: %s\n", way.name, error.localizedDescription.UTF8String); return 1; }
                for (bool blend : {true, false}) {
                    MTLRenderPipelineDescriptor* p = [MTLRenderPipelineDescriptor new];
                    p.vertexFunction = [library newFunctionWithName:@"vs"]; p.fragmentFunction = [library newFunctionWithName:@"fs"];
                    MTLRenderPipelineColorAttachmentDescriptor* a = p.colorAttachments[0];
                    a.pixelFormat = MTLPixelFormatRGBA8Unorm; a.blendingEnabled = blend;
                    a.sourceRGBBlendFactor = MTLBlendFactorSourceAlpha; a.destinationRGBBlendFactor = MTLBlendFactorOneMinusSourceAlpha;
                    a.sourceAlphaBlendFactor = MTLBlendFactorOne; a.destinationAlphaBlendFactor = MTLBlendFactorOneMinusSourceAlpha;
                    id<MTLRenderPipelineState> state = [device newRenderPipelineStateWithDescriptor:p error:&error];
                    if (!state) { printf("%s: %s\n", way.name, error.localizedDescription.UTF8String); return 1; }
                    (blend ? blended : plain).push_back(state);
                }
            }
            const auto draw = [&](size_t i, bool blend, int filter, int layers, bool read) {
                @autoreleasepool {
                    float k[24]; srand(9);
                    for (float& v : k) { const float n = float(rand() % 256); v = ways[i].scale ? n : n / 255.0f; }
                    if (ways[i].scale == 0) for (float& v : k) v = roundf(v * 255.0f) * (1.0f / 255.0f);
                    id<MTLCommandBuffer> b = [queue commandBuffer];
                    MTLRenderPassDescriptor* pass = [MTLRenderPassDescriptor renderPassDescriptor];
                    pass.colorAttachments[0].texture = target; pass.colorAttachments[0].loadAction = MTLLoadActionClear;
                    pass.colorAttachments[0].storeAction = MTLStoreActionStore;
                    id<MTLRenderCommandEncoder> e = [b renderCommandEncoderWithDescriptor:pass];
                    [e setRenderPipelineState:(blend ? blended : plain)[i]];
                    [e setFragmentTexture:image atIndex:0]; [e setFragmentSamplerState:samplers[filter] atIndex:0];
                    [e setFragmentBytes:k length:sizeof(k) atIndex:0];
                    [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3 instanceCount:layers];
                    [e endEncoding];
                    if (read) {
                        id<MTLBlitCommandEncoder> c = [b blitCommandEncoder];
                        [c copyFromTexture:target sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0) sourceSize:MTLSizeMake(Width, 512, 1)
                                  toBuffer:back destinationOffset:0 destinationBytesPerRow:Width * 4 destinationBytesPerImage:0];
                        [c endEncoding];
                    }
                    [b commit]; [b waitUntilCompleted];
                    if (b.status == MTLCommandBufferStatusError) printf("failed: %s\n", b.error.localizedDescription.UTF8String);
                    return (b.GPUEndTime - b.GPUStartTime) * 1e3;
                }
            };
            for (int round = -1; round < Rounds; ++round)
                for (size_t i = 0; i < std::size(ways); ++i) {
                    const double t = draw(i, true, 1, Layers, false);
                    if (round >= 0) times[i].push_back(t);
                }
            std::vector<uint8_t> now[2];
            for (int filter : {0, 1}) { draw(2, false, filter, 1, true); now[filter].assign((uint8_t*)back.contents, (uint8_t*)back.contents + back.length); }
            for (size_t i = 0; i < std::size(ways); ++i) {
                std::sort(times[i].begin(), times[i].end());
                printf("%-26s %7.2f %7.2f", ways[i].name, times[i][Rounds / 2], times[i][0]);
                if (i) for (int filter : {0, 1}) {
                    draw(i, false, filter, 1, true);
                    const uint8_t* p = (const uint8_t*)back.contents; size_t off = 0; int most = 0;
                    for (size_t n = 0; n < back.length; n += 4) { int m = 0; for (int c = 0; c < 4; ++c) m = std::max(m, abs(p[n + c] - now[filter][n + c])); off += m != 0; most = std::max(most, m); }
                    printf("  %s: %.3f%% of pixels differ, max %d", filter ? "smoothed" : "sharp", 100.0 * off / (back.length / 4), most);
                }
                printf("\n");
            }
        }
    }
}
