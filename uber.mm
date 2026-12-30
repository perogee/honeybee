// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.
constexpr int Constants = 1136, Buffer = 1232, Fog = 176, Reference = 4;
constexpr int Lights = 240, LightSize = 112, Position = 64, Diffuse = 32, Specular0 = 0, Specular1 = 16, Tables = 80;
// Ubershaders. Compiles generated shaders before and after a change, compares their pictures and times the first ones.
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
int main() { @autoreleasepool {
    id<MTLDevice> device = MTLCreateSystemDefaultDevice(); id<MTLCommandQueue> queue = [device newCommandQueue];
    constexpr int Width = 2400, Height = 4000, Layers = 4, Rounds = 7, Kinds = 6, Settings = 45, Timed = 5; const int timed[Timed] = {0, 1, 2, 43, 44}; const char* what[Timed] = {"1 stage", "3 stages", "6 stages", "6 that multiply", "6 of an effect"};
    MTLCompileOptions* o = [MTLCompileOptions new]; o.mathMode = MTLMathModeSafe; o.preserveInvariance = YES; NSError* error = nil;
    id<MTLFunction> vs = [[device newLibraryWithSource:@(Vertex) options:o error:&error] newFunctionWithName:@"vs"]; if (!vs) { printf("%s\n", error.localizedDescription.UTF8String); return 1; }
    MTLTextureDescriptor* d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm width:Width height:Height mipmapped:NO];
    d.usage = MTLTextureUsageRenderTarget; d.storageMode = MTLStorageModePrivate; id<MTLTexture> target = [device newTextureWithDescriptor:d];
    d.pixelFormat = MTLPixelFormatDepth32Float; id<MTLTexture> deep = [device newTextureWithDescriptor:d]; d.pixelFormat = MTLPixelFormatRGBA8Unorm;
    d.width = d.height = 256; d.usage = MTLTextureUsageShaderRead; d.storageMode = MTLStorageModeShared; id<MTLTexture> image[3]; srand(5);
    for (auto& t : image) { t = [device newTextureWithDescriptor:d]; std::vector<uint32_t> p(65536); for (auto& v : p) v = uint32_t(rand()) * 2654435761u; [t replaceRegion:MTLRegionMake2D(0, 0, 256, 256) mipmapLevel:0 withBytes:p.data() bytesPerRow:1024]; }
    MTLSamplerDescriptor* sd = [MTLSamplerDescriptor new]; sd.sAddressMode = sd.tAddressMode = MTLSamplerAddressModeRepeat; id<MTLSamplerState> sharp = [device newSamplerStateWithDescriptor:sd];
    sd.minFilter = sd.magFilter = MTLSamplerMinMagFilterLinear; id<MTLSamplerState> smooth = [device newSamplerStateWithDescriptor:sd];
    std::vector<char> data(0x530); { float* k = (float*)(data.data() + Constants); for (int i = 0; i < 24; ++i) k[i] = float((i / 4 * 67 + i % 4 * 29 + 13) % 256) / 255.0f; k = (float*)(data.data() + Buffer); for (int i = 0; i < 4; ++i) k[i] = float(rand() % 256) / 255.0f; k = (float*)(data.data() + Fog); for (int i = 0; i < 3; ++i) k[i] = float(rand() % 256) / 255.0f; *(int*)(data.data() + Reference) = 100;
        for (int i = 0; i < 8; ++i) { char* l = data.data() + Lights + i * LightSize; float* v = (float*)(l + Position); v[0] = i * 0.4f - 1.5f; v[1] = 1.0f - i * 0.3f; v[2] = 1.5f;
            for (int at : {Diffuse, Specular0, Specular1}) for (int k = 0; k < 3; ++k) ((float*)(l + at))[k] = 0.10f + 0.05f * float(rand() % 4); }
        for (int i = 0; i < 24; ++i) ((int*)(data.data() + Tables))[i] = i * 256; }
    id<MTLBuffer> table = [device newBufferWithLength:65536 options:MTLResourceStorageModeShared]; // Tables as the 3DS has them: 12-bit values and the way to the next one
    d.pixelFormat = MTLPixelFormatR16Unorm; d.width = 257; d.height = 24; d.usage = MTLTextureUsageShaderRead; d.storageMode = MTLStorageModeShared; id<MTLTexture> tables = [device newTextureWithDescriptor:d];
    for (int i = 0; i < 24; ++i) { uint16_t row[257]; int value[257]; for (int k = 0; k < 257; ++k) { value[k] = int(4095.0f * powf(k / 256.0f, 2.0f + i * 3.0f)); row[k] = uint16_t(value[k] * 65535 / 4095); }
        for (int k = 0; k < 256; ++k) { float* e = (float*)table.contents + (i * 256 + k) * 2; e[0] = value[k] / 4095.0f; e[1] = floorf((value[k + 1] - value[k]) * 2047.0f / 4095.0f + 0.5f) / 2047.0f; }
        [tables replaceRegion:MTLRegionMake2D(0, i, 257, 1) mipmapLevel:0 withBytes:row bytesPerRow:sizeof(row)]; }
    id<MTLBuffer> back = [device newBufferWithLength:Width * 512 * 4 options:MTLResourceStorageModeShared];
    id<MTLRenderPipelineState> ways[2][Kinds]; const char* names[2] = {"before", "now"}; const char* files[2] = {"old", "new"}; const char* kinds[Kinds] = {"unlit", "unlit without discard", "simple", "unlit that blends", "lit", "everything"};
    for (int i = 0; i < Kinds; ++i) { printf("%s:", kinds[i]); for (int w = 0; w < 2; ++w) {
        char path[64]; snprintf(path, sizeof path, "uber/%s%d.metal", files[w], i); NSString* text = [NSString stringWithContentsOfFile:@(path) encoding:NSUTF8StringEncoding error:&error];
        CFAbsoluteTime start = CFAbsoluteTimeGetCurrent(); id<MTLLibrary> library = [device newLibraryWithSource:text options:o error:&error];
        if (!library) { printf("%s doesn't compile: %.1500s\n", path, error.localizedDescription.UTF8String); ways[w][i] = nil; continue; }
        MTLRenderPipelineDescriptor* p = [MTLRenderPipelineDescriptor new]; p.vertexFunction = vs; p.fragmentFunction = [library newFunctionWithName:@"fs_uber"];
        MTLRenderPipelineColorAttachmentDescriptor* a = p.colorAttachments[0]; a.pixelFormat = MTLPixelFormatRGBA8Unorm; a.blendingEnabled = i != 3;
        p.depthAttachmentPixelFormat = MTLPixelFormatDepth32Float; a.sourceRGBBlendFactor = MTLBlendFactorSourceAlpha; a.destinationRGBBlendFactor = MTLBlendFactorOneMinusSourceAlpha;
        const double library_ms = (CFAbsoluteTimeGetCurrent() - start) * 1e3; start = CFAbsoluteTimeGetCurrent(); ways[w][i] = [device newRenderPipelineStateWithDescriptor:p error:&error];
        if (!ways[w][i]) printf("%s: %s\n", path, error.localizedDescription.UTF8String); printf("  %s: library %.0f ms, pipeline %.0f ms, %d threads a group", names[w], library_ms, (CFAbsoluteTimeGetCurrent() - start) * 1e3, int(ways[w][i].maxTotalThreadsPerThreadgroup));
    } printf("\n"); }
    int away = 0;
    const auto draw = [&](id<MTLRenderPipelineState> state, const unsigned* settings, const unsigned* ready, id<MTLSamplerState> s, int layers, std::vector<uint8_t>* out) { @autoreleasepool {
        id<MTLCommandBuffer> b = [queue commandBuffer]; MTLRenderPassDescriptor* pass = [MTLRenderPassDescriptor renderPassDescriptor];
        pass.colorAttachments[0].texture = target; pass.colorAttachments[0].loadAction = MTLLoadActionClear; pass.colorAttachments[0].storeAction = MTLStoreActionStore;
        pass.depthAttachment.texture = deep; pass.depthAttachment.loadAction = MTLLoadActionClear; pass.depthAttachment.storeAction = MTLStoreActionDontCare;
        id<MTLRenderCommandEncoder> e = [b renderCommandEncoderWithDescriptor:pass]; [e setRenderPipelineState:state]; [e setVertexBytes:&away length:4 atIndex:0];
        for (int i = 0; i < 3; ++i) { [e setFragmentTexture:image[i] atIndex:i]; [e setFragmentSamplerState:s atIndex:i]; [e setFragmentBuffer:table offset:0 atIndex:1 + i]; }
        [e setFragmentBytes:settings length:576 atIndex:4]; char worked_out[1600] = {}; std::memcpy(worked_out + 1024, ready, 576); [e setFragmentBytes:worked_out length:sizeof worked_out atIndex:5]; [e setFragmentBytes:data.data() length:data.size() atIndex:0]; [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3 instanceCount:layers]; [e endEncoding];
        if (out) { id<MTLBlitCommandEncoder> c = [b blitCommandEncoder]; [c copyFromTexture:target sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0) sourceSize:MTLSizeMake(Width, 512, 1) toBuffer:back destinationOffset:0 destinationBytesPerRow:Width * 4 destinationBytesPerImage:0]; [c endEncoding]; }
        [b commit]; [b waitUntilCompleted]; if (b.status == MTLCommandBufferStatusError) printf("failed: %s\n", b.error.localizedDescription.UTF8String);
        if (out) out->assign((uint8_t*)back.contents, (uint8_t*)back.contents + back.length); return (b.GPUEndTime - b.GPUStartTime) * 1e3; } };
    printf("ms for %d layers of %dx%d, middle of %d\n", Layers, Width, Height, Rounds);
    const auto settings = [&](int w, int i) { return w ? new_settings[i] : old_settings[i]; };
    for (int k = 0; k < Kinds; ++k) for (int i = 0; i < Timed; ++i) { if (k == 2 && i) continue; std::vector<double> t[2]; for (int r = -1; r < Rounds; ++r) for (int w = 0; w < 2; ++w) if (ways[w][k]) { const double v = draw(ways[w][k], settings(w, timed[i]), stages[timed[i]], smooth, Layers, nullptr); if (r >= 0) t[w].push_back(v); }
        printf("%s, %s:", kinds[k], what[i]); for (int w = 0; w < 2; ++w) if (!t[w].empty()) { std::sort(t[w].begin(), t[w].end()); printf("  %s %.2f", names[w], t[w][Rounds / 2]); } printf("\n"); }
    for (int k : {0, 1, 3, 5}) { long total = 0, off = 0; int most = 0; for (int i = 0; i < Settings; ++i) for (int f = 0; f < 2; ++f) if (ways[0][k] && ways[1][k]) { std::vector<uint8_t> a, b; draw(ways[0][k], settings(0, i), stages[i], f ? smooth : sharp, 1, &a); draw(ways[1][k], settings(1, i), stages[i], f ? smooth : sharp, 1, &b); long n = 0; int m = 0; for (size_t q = 0; q < a.size(); ++q) { const int v = abs(a[q] - b[q]); n += v != 0; m = std::max(m, v); } off += n; most = std::max(most, m); total += long(a.size()); if (n > 2000) printf("setting %d, %s: %ld of %zu values differ, max %d\n", i, f ? "smooth" : "sharp", n, a.size(), m); }
        printf("%s: %ld of %ld values differ, max %d\n", kinds[k], off, total, most); }
}}
