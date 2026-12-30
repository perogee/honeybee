// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.
constexpr int Constants = 1136, Buffer = 1232, Fog = 176, Reference = 4;
constexpr int Lights = 240, LightSize = 112, Position = 64, Diffuse = 32, Specular0 = 0, Specular1 = 16, Tables = 80;
// The ubershader for plain layers against the one it stands in for, and leaving out blocks of pixels.
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#include <algorithm>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <string>
#include <vector>
#include "uber/plain.h"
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
    constexpr int Width = 2400, Height = 4000, Layers = 4, Rounds = 7, Kinds = 2, Settings = 60;
    MTLCompileOptions* o = [MTLCompileOptions new]; o.mathMode = MTLMathModeSafe; o.preserveInvariance = YES; NSError* error = nil;
    id<MTLFunction> vs = [[device newLibraryWithSource:@(Vertex) options:o error:&error] newFunctionWithName:@"vs"]; if (!vs) { printf("%s\n", error.localizedDescription.UTF8String); return 1; }
    MTLTextureDescriptor* d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm width:Width height:Height mipmapped:NO];
    d.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead; d.storageMode = MTLStorageModePrivate; id<MTLTexture> target = [device newTextureWithDescriptor:d];
    d.pixelFormat = MTLPixelFormatDepth32Float_Stencil8; d.usage = MTLTextureUsageRenderTarget; d.storageMode = MTLStorageModeMemoryless; id<MTLTexture> deep = [device newTextureWithDescriptor:d]; d.pixelFormat = MTLPixelFormatRGBA8Unorm;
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
    id<MTLRenderPipelineState> ways[2][Kinds]; const char* names[2] = {"before", "now"}; const char* files[2] = {"wide", "plain"}; const char* kinds[Kinds] = {"unlit", "blends in the shader"};
    for (int i = 0; i < Kinds; ++i) { printf("%s:", kinds[i]); for (int w = 0; w < 2; ++w) {
        char path[64]; snprintf(path, sizeof path, "uber/%s%d.metal", files[w], i); NSString* text = [NSString stringWithContentsOfFile:@(path) encoding:NSUTF8StringEncoding error:&error];
        CFAbsoluteTime start = CFAbsoluteTimeGetCurrent(); id<MTLLibrary> library = [device newLibraryWithSource:text options:o error:&error];
        if (!library) { printf("%s doesn't compile: %.1500s\n", path, error.localizedDescription.UTF8String); ways[w][i] = nil; continue; }
        MTLRenderPipelineDescriptor* p = [MTLRenderPipelineDescriptor new]; p.vertexFunction = vs; p.fragmentFunction = [library newFunctionWithName:@"fs_uber"];
        MTLRenderPipelineColorAttachmentDescriptor* a = p.colorAttachments[0]; a.pixelFormat = MTLPixelFormatRGBA8Unorm; a.blendingEnabled = i != 1;
        p.depthAttachmentPixelFormat = p.stencilAttachmentPixelFormat = MTLPixelFormatDepth32Float_Stencil8; a.sourceRGBBlendFactor = MTLBlendFactorSourceAlpha; a.destinationRGBBlendFactor = MTLBlendFactorOneMinusSourceAlpha;
        const double library_ms = (CFAbsoluteTimeGetCurrent() - start) * 1e3; start = CFAbsoluteTimeGetCurrent(); ways[w][i] = [device newRenderPipelineStateWithDescriptor:p error:&error];
        if (!ways[w][i]) printf("%s: %s\n", path, error.localizedDescription.UTF8String); printf("  %s: library %.0f ms, pipeline %.0f ms, %d threads a group", names[w], library_ms, (CFAbsoluteTimeGetCurrent() - start) * 1e3, int(ways[w][i].maxTotalThreadsPerThreadgroup));
    } printf("\n"); }
    id<MTLRenderPipelineState> marks = nil; id<MTLDepthStencilState> write, test[3];
    { MTLDepthStencilDescriptor* q = [MTLDepthStencilDescriptor new]; MTLStencilDescriptor* t = [MTLStencilDescriptor new]; t.depthStencilPassOperation = MTLStencilOperationReplace; q.frontFaceStencil = q.backFaceStencil = t; write = [device newDepthStencilStateWithDescriptor:q];
      for (int i = 0; i < 3; ++i) { t = [MTLStencilDescriptor new]; t.stencilCompareFunction = MTLCompareFunctionEqual; t.readMask = 0x80 >> i; t.writeMask = 0; q = [MTLDepthStencilDescriptor new]; q.frontFaceStencil = q.backFaceStencil = t; test[i] = [device newDepthStencilStateWithDescriptor:q]; } }
    int away = 0;
    MTLTextureDescriptor* gd = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm width:Width height:Height mipmapped:NO]; gd.usage = MTLTextureUsageShaderRead; gd.storageMode = MTLStorageModePrivate; id<MTLTexture> gaps = [device newTextureWithDescriptor:gd]; id<MTLRenderPipelineState> fill = nil;
    { id<MTLLibrary> library = [device newLibraryWithSource:[NSString stringWithContentsOfFile:@"uber/blit.metal" encoding:NSUTF8StringEncoding error:&error] options:o error:&error]; if (!library) printf("blit.metal: %.1500s\n", error.localizedDescription.UTF8String);
      MTLRenderPipelineDescriptor* p = [MTLRenderPipelineDescriptor new]; p.vertexFunction = [library newFunctionWithName:@"blit_vertex"]; p.fragmentFunction = [library newFunctionWithName:@"fill_gaps"]; p.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA8Unorm; fill = library ? [device newRenderPipelineStateWithDescriptor:p error:&error] : nil;
      p.fragmentFunction = [library newFunctionWithName:@"mark_blocks"]; p.colorAttachments[0].writeMask = MTLColorWriteMaskNone; p.depthAttachmentPixelFormat = p.stencilAttachmentPixelFormat = MTLPixelFormatDepth32Float_Stencil8; marks = library ? [device newRenderPipelineStateWithDescriptor:p error:&error] : nil; printf("fill: %s, marks: %s\n", fill ? "ok" : "none", marks ? "ok" : "none"); }
    const auto draw = [&](id<MTLRenderPipelineState> state, const unsigned* settings, const unsigned* ready, unsigned halvings, id<MTLSamplerState> s, int layers, std::vector<uint8_t>* out) { @autoreleasepool {
        id<MTLCommandBuffer> b = [queue commandBuffer]; MTLRenderPassDescriptor* pass = [MTLRenderPassDescriptor renderPassDescriptor];
        pass.colorAttachments[0].texture = target; pass.colorAttachments[0].loadAction = MTLLoadActionClear; pass.colorAttachments[0].storeAction = MTLStoreActionStore;
        pass.depthAttachment.texture = pass.stencilAttachment.texture = deep; pass.depthAttachment.loadAction = pass.stencilAttachment.loadAction = MTLLoadActionClear; pass.depthAttachment.storeAction = pass.stencilAttachment.storeAction = MTLStoreActionDontCare;
        id<MTLRenderCommandEncoder> e = [b renderCommandEncoderWithDescriptor:pass]; if (halvings) { const float rects[8] = {-1, 1, 1, -1, 0, 0, 1, 1}; const unsigned mark = 0xE0; [e setRenderPipelineState:marks]; [e setDepthStencilState:write]; [e setVertexBytes:rects length:sizeof rects atIndex:0]; [e setFragmentBytes:&mark length:4 atIndex:0]; [e drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4]; [e setDepthStencilState:test[halvings - 1]]; } [e setRenderPipelineState:state]; [e setVertexBytes:&away length:4 atIndex:0];
        for (int i = 0; i < 3; ++i) { [e setFragmentTexture:image[i] atIndex:i]; [e setFragmentSamplerState:s atIndex:i]; [e setFragmentBuffer:table offset:0 atIndex:1 + i]; }
        [e setFragmentBytes:settings length:576 atIndex:4]; unsigned worked_out[sizeof wide_data[0] / 4]; std::memcpy(worked_out, ready, sizeof worked_out); [e setFragmentBytes:worked_out length:sizeof worked_out atIndex:5]; [e setFragmentBytes:data.data() length:data.size() atIndex:0]; [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3 instanceCount:layers]; [e endEncoding];
        if (out && fill && halvings) { id<MTLBlitCommandEncoder> c = [b blitCommandEncoder]; [c copyFromTexture:target toTexture:gaps]; [c endEncoding]; pass.colorAttachments[0].loadAction = MTLLoadActionLoad; pass.depthAttachment.texture = pass.stencilAttachment.texture = nil; e = [b renderCommandEncoderWithDescriptor:pass]; const float rects[8] = {-1, 1, 1, -1, 0, 0, 1, 1}; const unsigned size[4] = {Width, Height, halvings, 0}; [e setRenderPipelineState:fill]; [e setVertexBytes:rects length:sizeof rects atIndex:0]; [e setFragmentBytes:size length:sizeof size atIndex:0]; [e setFragmentTexture:gaps atIndex:0]; [e drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4]; [e endEncoding]; }
        if (out) { id<MTLBlitCommandEncoder> c = [b blitCommandEncoder]; [c copyFromTexture:target sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0) sourceSize:MTLSizeMake(Width, 512, 1) toBuffer:back destinationOffset:0 destinationBytesPerRow:Width * 4 destinationBytesPerImage:0]; [c endEncoding]; }
        [b commit]; [b waitUntilCompleted]; if (b.status == MTLCommandBufferStatusError) printf("failed: %s\n", b.error.localizedDescription.UTF8String);
        if (out) out->assign((uint8_t*)back.contents, (uint8_t*)back.contents + back.length); return (b.GPUEndTime - b.GPUStartTime) * 1e3; } };
    printf("ms for %d layers of %dx%d, middle of %d\n", Layers, Width, Height, Rounds);
    const auto numbers = [&](int w, int i) { return w ? simple_data[i] : wide_data[i]; };
    for (int k = 0; k < Kinds; ++k) for (int i = 0; i < 4; ++i) { std::vector<double> t[2]; for (int r = -1; r < Rounds; ++r) for (int w = 0; w < 2; ++w) if (ways[w][k]) { const double v = draw(ways[w][k], settings_data[i], numbers(w, i), 0, smooth, Layers, nullptr); if (r >= 0) t[w].push_back(v); }
        printf("%s, %s:", kinds[k], i == 0 ? "2 steps" : i == 1 ? "3 steps" : i == 2 ? "5 steps" : "6 steps"); for (int w = 0; w < 2; ++w) if (!t[w].empty()) { std::sort(t[w].begin(), t[w].end()); printf("  %s %.2f", files[w], t[w][Rounds / 2]); } printf("\n"); }
    if (ways[0][0]) for (unsigned h = 0; h < 4; ++h) { std::vector<double> t; for (int r = -1; r < Rounds; ++r) { const double v = draw(ways[0][0], settings_data[0], wide_data[0], h, smooth, Layers, nullptr); if (r >= 0) t.push_back(v); } std::sort(t.begin(), t.end()); printf("halved %u times: %.2f\n", h, t[Rounds / 2]); }
    if (ways[0][0] && fill) { std::vector<uint8_t> whole, a, b; draw(ways[0][0], settings_data[0], wide_data[0], 0, smooth, 1, &whole); id<MTLRenderPipelineState> keep = fill; for (unsigned h = 1; h < 4; ++h) { fill = nil; draw(ways[0][0], settings_data[0], wide_data[0], h, smooth, 1, &a); fill = keep; draw(ways[0][0], settings_data[0], wide_data[0], h, smooth, 1, &b); long drawn = 0, wrong = 0, moved = 0, empty = 0, sum = 0; for (size_t q = 0; q < a.size(); q += 4) { const auto same = [&](const std::vector<uint8_t>& x, const std::vector<uint8_t>& y) { return !std::memcmp(&x[q], &y[q], 4); }; const int bx = int(q / 4 % Width) / 2, by = int(q / 4 / Width) / 2; const bool left = h == 1 ? (bx + by) & 1 : ((bx | by) & 1) || (h > 2 && (((bx + by) >> 1) & 1)); drawn += !left; wrong += left ? (a[q] | a[q + 1] | a[q + 2]) != 0 : !same(a, whole); moved += !left && !same(a, b); empty += left && !(b[q] | b[q + 1] | b[q + 2]) && (whole[q] | whole[q + 1] | whole[q + 2]); sum += abs(b[q] - whole[q]); } printf("halved %u times: %ld of %zu pixels drawn, %ld wrong ones, %ld changed by filling, %ld empty after it, off by %.2f on average\n", h, drawn, a.size() / 4, wrong, moved, empty, double(sum) / (a.size() / 4)); } }
    for (int k = 0; k < Kinds; ++k) { long total = 0, off = 0; int most = 0; for (int i = 0; i < Settings; ++i) for (int f = 0; f < 2; ++f) if (ways[0][k] && ways[1][k]) { std::vector<uint8_t> a, b; draw(ways[0][k], settings_data[i], wide_data[i], 0, f ? smooth : sharp, 1, &a); draw(ways[1][k], settings_data[i], simple_data[i], 0, f ? smooth : sharp, 1, &b); long n = 0; int m = 0; for (size_t q = 0; q < a.size(); ++q) { const int v = abs(a[q] - b[q]); n += v != 0; m = std::max(m, v); } off += n; most = std::max(most, m); total += long(a.size()); if (n > 2000) printf("setting %d, %s: %ld of %zu values differ, max %d\n", i, f ? "smooth" : "sharp", n, a.size(), m); }
        printf("%s: %ld of %ld values differ, max %d\n", kinds[k], off, total, most); }
}}
