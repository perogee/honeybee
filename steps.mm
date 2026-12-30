// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.
constexpr int Constants = 1136, Buffer = 1232, Fog = 176, Reference = 4;
constexpr int Lights = 240, LightSize = 112, Position = 64, Diffuse = 32, Specular0 = 0, Specular1 = 16, Tables = 80;
// The color stages of the ubershaders, old and new, with one thing changed at a time: how long each takes, and whether they draw the same.
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#include <algorithm>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <string>
#include <vector>
#include "uber/settings.h"
static const char* Vertex = R"(
#include <metal_stdlib>
using namespace metal;
struct V { float4 position [[position]]; float4 color [[user(color)]]; float2 tc0 [[user(tc0)]]; float2 tc1 [[user(tc1)]]; float2 tc2 [[user(tc2)]]; float tc0w [[user(tc0w)]]; float4 nq [[user(nq)]]; half4 nqf [[user(nqf), flat]]; float3 vw [[user(vw)]]; };
vertex V vs(uint id [[vertex_id]], uint layer [[instance_id]], constant int& away [[buffer(0)]]) {
    const float2 c = float2(float((id << 1) & 2), float(id & 2)); const float s = float(layer) * 0.013;
    V v; v.position = float4(c * 2.0 - 1.0, 0.3, 1.0); v.color = float4(0.2 + c.x * 0.4, 0.9 - c.y * 0.35, 0.4 + s, 0.3 + c.x * 0.3);
    v.tc0 = c + s; v.tc1 = c.yx * 1.3; v.tc2 = c * 0.7 + 0.1; v.tc0w = 1.0; v.nq = normalize(float4(c * 0.3, 0.2, 1.0)) * (away != 0 && id == 1 ? -1.0 : 1.0); v.nqf = half4(v.nq); v.vw = float3(0.0, 0.0, 1.0); return v; }
)";
struct Source { float start[4], all[4], own; unsigned source, pad[2]; };
struct Stage { Source c1, c2, c3, a1, a2, a3; float color_by[4], color_more[4], alpha_by[4], alpha_more[4], color_mul, alpha_mul; unsigned how, pad; };
static_assert(sizeof(Source) == 48 && sizeof(Stage) == 368);
// What the settings choose, as factors made here instead of on the GPU
static Stage Ready(const unsigned* tev, int index, const float* constant) {
    const auto bits = [](unsigned v, int at, int n) { return (v >> at) & ((1u << n) - 1); };
    const auto is_fixed = [](unsigned s) { return !(s == 0 || (s >= 3 && s <= 5) || s == 13 || s == 15); };
    const auto source = [&](unsigned s, unsigned modifier, bool alpha) { Source o{}; const unsigned part = modifier >> 1; const bool inverted = modifier & 1; o.source = s;
        const bool known = alpha || part <= 2 || part == 4 || part == 6; const float sign = !known ? 0.0f : inverted ? -1.0f : 1.0f; float fixed_color[4] = {};
        if (s == 14) for (int i = 0; i < 4; ++i) fixed_color[i] = floorf(constant[i] * 255.0f + 0.5f);
        const int one = alpha ? (part == 0 ? 3 : int(part) - 1) : part == 2 ? 0 : part == 4 ? 1 : part == 6 ? 2 : part == 1 ? 3 : -1;
        for (int i = 0; i < 4; ++i) o.start[i] = (known && inverted ? 255.0f : 0.0f) + sign * (one >= 0 ? fixed_color[one] : fixed_color[i]);
        if (!is_fixed(s)) { if (one >= 0) o.all[one] = sign; else o.own = sign; } return o; };
    const auto by = [](unsigned op, float* a, float* b) { const bool adds = op == 2 || op == 3 || op == 9, subtracts = op == 4 || op == 5;
        a[0] = op == 0 || adds || subtracts; a[1] = op == 1 || op == 8 ? 1.0f / 255.0f : 0.0f; a[2] = adds ? 1.0f : subtracts ? -1.0f : 0.0f; a[3] = op == 3 ? -127.5f : 0.0f;
        b[0] = op == 8; b[1] = op == 4 || op == 9 ? 1.0f / 255.0f : 0.0f; b[2] = op == 8; b[3] = op == 4; };
    const auto third = [](unsigned op) { return op == 4 || op >= 8; }; const auto scale = [](unsigned v) { return v < 3 ? float(1 << v) : 1.0f; };
    unsigned c[3], a[3]; for (int i = 0; i < 3; ++i) { c[i] = bits(tev[0], i * 4, 4); a[i] = bits(tev[0], 16 + i * 4, 4); }
    const unsigned co = bits(tev[2], 0, 4), ao = bits(tev[2], 16, 4); Stage o{}; o.color_mul = scale(bits(tev[3], 0, 2)); o.alpha_mul = scale(bits(tev[3], 16, 2));
    const bool passes = !co && !ao && c[0] == 15 && a[0] == 15 && !(tev[1] & 0x700F) && o.color_mul == 1.0f && o.alpha_mul == 1.0f;
    if (index == 0) for (int i = 0; i < 2; ++i) { if (c[i] == 15) c[i] = c[2]; if (a[i] == 15) a[i] = a[2]; }
    o.c1 = source(c[0], bits(tev[1], 0, 4), false); o.c2 = source(c[1], bits(tev[1], 4, 4), false); o.c3 = source(c[2], bits(tev[1], 8, 4), false);
    o.a1 = source(a[0], bits(tev[1], 12, 3), true); o.a2 = source(a[1], bits(tev[1], 16, 3), true); o.a3 = source(a[2], bits(tev[1], 20, 3), true);
    by(co, o.color_by, o.color_more); by(ao, o.alpha_by, o.alpha_more);
    o.how = passes | (co != 0) << 1 | third(co) << 2 | (co == 6 || co == 7) << 3 | (co == 7) << 4 | (ao != 0) << 5 | third(ao) << 6; return o; }
int main() { @autoreleasepool {
    id<MTLDevice> device = MTLCreateSystemDefaultDevice(); id<MTLCommandQueue> queue = [device newCommandQueue];
    constexpr int Width = 2400, Height = 4000, Layers = 4, Rounds = 5, Ways = 9, Settings = 43, Timed = 4; printf("%s\n", device.name.UTF8String);
    MTLCompileOptions* o = [MTLCompileOptions new]; o.mathMode = MTLMathModeSafe; o.preserveInvariance = YES; NSError* error = nil;
    id<MTLFunction> vs = [[device newLibraryWithSource:@(Vertex) options:o error:&error] newFunctionWithName:@"vs"]; if (!vs) { printf("%s\n", error.localizedDescription.UTF8String); return 1; }
    MTLTextureDescriptor* d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm width:Width height:Height mipmapped:NO];
    d.usage = MTLTextureUsageRenderTarget; d.storageMode = MTLStorageModePrivate; id<MTLTexture> target = [device newTextureWithDescriptor:d];
    d.pixelFormat = MTLPixelFormatDepth32Float; id<MTLTexture> deep = [device newTextureWithDescriptor:d]; d.pixelFormat = MTLPixelFormatRGBA8Unorm;
    d.width = d.height = 256; d.usage = MTLTextureUsageShaderRead; d.storageMode = MTLStorageModeShared; id<MTLTexture> image[3]; srand(5);
    for (auto& t : image) { t = [device newTextureWithDescriptor:d]; std::vector<uint32_t> p(65536); for (auto& v : p) v = uint32_t(rand()) * 2654435761u; [t replaceRegion:MTLRegionMake2D(0, 0, 256, 256) mipmapLevel:0 withBytes:p.data() bytesPerRow:1024]; }
    MTLSamplerDescriptor* sd = [MTLSamplerDescriptor new]; sd.sAddressMode = sd.tAddressMode = MTLSamplerAddressModeRepeat; id<MTLSamplerState> sharp = [device newSamplerStateWithDescriptor:sd];
    sd.minFilter = sd.magFilter = MTLSamplerMinMagFilterLinear; id<MTLSamplerState> smooth = [device newSamplerStateWithDescriptor:sd];
    std::vector<char> data(0x530); { float* k = (float*)(data.data() + Constants); for (int i = 0; i < 24; ++i) k[i] = float(rand() % 256) / 255.0f; k = (float*)(data.data() + Buffer); for (int i = 0; i < 4; ++i) k[i] = float(rand() % 256) / 255.0f; k = (float*)(data.data() + Fog); for (int i = 0; i < 3; ++i) k[i] = float(rand() % 256) / 255.0f; *(int*)(data.data() + Reference) = 100;
        for (int i = 0; i < 8; ++i) { char* l = data.data() + Lights + i * LightSize; float* v = (float*)(l + Position); v[0] = i * 0.4f - 1.5f; v[1] = 1.0f - i * 0.3f; v[2] = 1.5f;
            for (int at : {Diffuse, Specular0, Specular1}) for (int k = 0; k < 3; ++k) ((float*)(l + at))[k] = 0.10f + 0.05f * float(rand() % 4); }
        for (int i = 0; i < 24; ++i) ((int*)(data.data() + Tables))[i] = i * 256; }
    id<MTLBuffer> table = [device newBufferWithLength:65536 options:MTLResourceStorageModeShared]; // Tables as the 3DS has them: 12-bit values and the way to the next one
    d.pixelFormat = MTLPixelFormatR16Unorm; d.width = 257; d.height = 24; d.usage = MTLTextureUsageShaderRead; d.storageMode = MTLStorageModeShared; id<MTLTexture> tables = [device newTextureWithDescriptor:d];
    for (int i = 0; i < 24; ++i) { uint16_t row[257]; int value[257]; for (int k = 0; k < 257; ++k) { value[k] = int(4095.0f * powf(k / 256.0f, 2.0f + i * 3.0f)); row[k] = uint16_t(value[k] * 65535 / 4095); }
        for (int k = 0; k < 256; ++k) { float* e = (float*)table.contents + (i * 256 + k) * 2; e[0] = value[k] / 4095.0f; e[1] = floorf((value[k + 1] - value[k]) * 2047.0f / 4095.0f + 0.5f) / 2047.0f; }
        [tables replaceRegion:MTLRegionMake2D(0, i, 257, 1) mipmapLevel:0 withBytes:row bytesPerRow:sizeof(row)]; }
    id<MTLBuffer> back = [device newBufferWithLength:Width * 512 * 4 options:MTLResourceStorageModeShared];
    const char* names[Ways] = {"old", "old, no short stages", "old, no short stages, stages known by number", "new", "new, in a loop", "new, jumps for sources", "new, factors from the CPU", "new, factors from the CPU, jumps", "new, factors from the CPU, in a loop"};
    id<MTLRenderPipelineState> ways[Ways];
    for (int w = 0; w < Ways; ++w) { char path[64]; snprintf(path, sizeof path, "uber/v%d.metal", w); NSString* text = [NSString stringWithContentsOfFile:@(path) encoding:NSUTF8StringEncoding error:&error];
        id<MTLLibrary> library = [device newLibraryWithSource:text options:o error:&error]; if (!library) { printf("%s doesn't compile: %.1500s\n", path, error.localizedDescription.UTF8String); ways[w] = nil; continue; }
        MTLRenderPipelineDescriptor* p = [MTLRenderPipelineDescriptor new]; p.vertexFunction = vs; p.fragmentFunction = [library newFunctionWithName:@"fs_uber"];
        MTLRenderPipelineColorAttachmentDescriptor* a = p.colorAttachments[0]; a.pixelFormat = MTLPixelFormatRGBA8Unorm; a.blendingEnabled = YES;
        p.depthAttachmentPixelFormat = MTLPixelFormatDepth32Float; a.sourceRGBBlendFactor = MTLBlendFactorSourceAlpha; a.destinationRGBBlendFactor = MTLBlendFactorOneMinusSourceAlpha;
        ways[w] = [device newRenderPipelineStateWithDescriptor:p error:&error]; if (!ways[w]) printf("%s: %s\n", path, error.localizedDescription.UTF8String); }
    const char lights[1024] = {};
    int away = 0;
    const auto draw = [&](id<MTLRenderPipelineState> state, const unsigned* settings, id<MTLSamplerState> s, int layers, std::vector<uint8_t>* out) { @autoreleasepool {
        id<MTLCommandBuffer> b = [queue commandBuffer]; MTLRenderPassDescriptor* pass = [MTLRenderPassDescriptor renderPassDescriptor];
        pass.colorAttachments[0].texture = target; pass.colorAttachments[0].loadAction = MTLLoadActionClear; pass.colorAttachments[0].storeAction = MTLStoreActionStore;
        pass.depthAttachment.texture = deep; pass.depthAttachment.loadAction = MTLLoadActionClear; pass.depthAttachment.storeAction = MTLStoreActionDontCare;
        id<MTLRenderCommandEncoder> e = [b renderCommandEncoderWithDescriptor:pass]; [e setRenderPipelineState:state]; [e setVertexBytes:&away length:4 atIndex:0];
        for (int i = 0; i < 3; ++i) { [e setFragmentTexture:image[i] atIndex:i]; [e setFragmentSamplerState:s atIndex:i]; [e setFragmentBuffer:table offset:0 atIndex:1 + i]; }
        [e setFragmentBytes:settings length:576 atIndex:4]; { Stage ready[6]; for (int i = 0; i < 6; ++i) ready[i] = Ready(settings + i * 4, i, (const float*)(data.data() + Constants) + i * 4); [e setFragmentBytes:ready length:sizeof ready atIndex:6]; } [e setFragmentBytes:lights length:sizeof lights atIndex:5]; [e setFragmentBytes:data.data() length:data.size() atIndex:0]; [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3 instanceCount:layers]; [e endEncoding];
        if (out) { id<MTLBlitCommandEncoder> c = [b blitCommandEncoder]; [c copyFromTexture:target sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0) sourceSize:MTLSizeMake(Width, 512, 1) toBuffer:back destinationOffset:0 destinationBytesPerRow:Width * 4 destinationBytesPerImage:0]; [c endEncoding]; }
        [b commit]; [b waitUntilCompleted]; if (b.status == MTLCommandBufferStatusError) printf("failed: %s\n", b.error.localizedDescription.UTF8String);
        if (out) out->assign((uint8_t*)back.contents, (uint8_t*)back.contents + back.length); return (b.GPUEndTime - b.GPUStartTime) * 1e3; } };
    printf("ms for %d layers of %dx%d, middle of %d\n", Layers, Width, Height, Rounds);
    // Six stages that only multiply, as most do
    unsigned simple[2][144]; std::memcpy(simple[0], old_settings[2], 576); std::memcpy(simple[1], new_settings[2], 576);
    for (int i = 0; i < 6; ++i) { const unsigned s = i ? 15 : 3, stage[3] = {s | 14u << 4 | 3u << 8 | s << 16 | 14u << 20 | 3u << 24, 0, 1u | 1u << 16}; const unsigned code = i ? 3 : 1;
        for (auto& k : simple) { std::memcpy(k + i * 4, stage, 12); k[i * 4 + 3] = 0; } simple[0][i * 4 + 3] = code << 2 | 2u << 5 | 1u << 8 | code << 18 | 2u << 21 | 1u << 24 | 1u << 31; }
    const auto settings = [&](int w, int i) { return i == Settings ? simple[w != 0] : w ? new_settings[i] : old_settings[i]; };
    const int timed[Timed] = {0, 1, 2, Settings}; double result[Ways][Timed] = {};
    for (int k = 0; k < Timed; ++k) { std::vector<double> t[Ways]; for (int r = -1; r < Rounds; ++r) for (int w = 0; w < Ways; ++w) if (ways[w]) { const double v = draw(ways[w], settings(w, timed[k]), smooth, Layers, nullptr); if (r >= 0) t[w].push_back(v); }
        for (int w = 0; w < Ways; ++w) if (!t[w].empty()) { std::sort(t[w].begin(), t[w].end()); result[w][k] = t[w][Rounds / 2]; } }
    printf("%-46s %9s %9s %9s %9s\n", "", "1 stage", "3", "6", "6 simple");
    for (int w = 0; w < Ways; ++w) printf("%-46s %9.2f %9.2f %9.2f %9.2f\n", names[w], result[w][0], result[w][1], result[w][2], result[w][3]);
    for (int w = 1; w < Ways; ++w) if (ways[0] && ways[w]) { long total = 0, off = 0; int most = 0; for (int i = 0; i <= Settings; ++i) { std::vector<uint8_t> a, b; draw(ways[0], settings(0, i), smooth, 1, &a); draw(ways[w], settings(w, i), smooth, 1, &b); for (size_t q = 0; q < a.size(); ++q) { const int v = abs(a[q] - b[q]); off += v != 0; most = std::max(most, v); } total += long(a.size()); }
        printf("%s: %ld of %ld values differ, max %d\n", names[w], off, total, most); }
}}
