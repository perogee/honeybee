// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.
constexpr int Constants = 1136, Buffer = 1232, Fog = 176, Reference = 4;
// Compiles generated shaders before and after a change, compares their pictures and times the first ones.
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#include <algorithm>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <string>
#include <vector>
static const char* Vertex = R"(
#include <metal_stdlib>
using namespace metal;
struct V { float4 position [[position]]; float4 color [[user(color)]]; float2 tc0 [[user(tc0)]]; float2 tc1 [[user(tc1)]]; float2 tc2 [[user(tc2)]]; float tc0w [[user(tc0w)]]; float4 nq [[user(nq)]]; float3 vw [[user(vw)]]; };
vertex V vs(uint id [[vertex_id]], uint layer [[instance_id]]) {
    const float2 c = float2(float((id << 1) & 2), float(id & 2)); const float s = float(layer) * 0.013;
    V v; v.position = float4(c * 2.0 - 1.0, 0.3, 1.0); v.color = float4(0.2 + c.x * 0.4, 0.9 - c.y * 0.35, 0.4 + s, 0.3 + c.x * 0.3);
    v.tc0 = c + s; v.tc1 = c.yx * 1.3; v.tc2 = c * 0.7 + 0.1; v.tc0w = 1.0; v.nq = float4(0.0, 0.0, 0.0, 1.0); v.vw = float3(0.0, 0.0, 1.0); return v; }
)";
int main() { @autoreleasepool {
    id<MTLDevice> device = MTLCreateSystemDefaultDevice(); id<MTLCommandQueue> queue = [device newCommandQueue];
    constexpr int Width = 2400, Height = 4000, Layers = 24, Rounds = 9, Shaders = 46, Timed = 6;
    MTLCompileOptions* o = [MTLCompileOptions new]; o.mathMode = MTLMathModeSafe; o.preserveInvariance = YES; NSError* error = nil;
    id<MTLFunction> vs = [[device newLibraryWithSource:@(Vertex) options:o error:&error] newFunctionWithName:@"vs"]; if (!vs) { printf("%s\n", error.localizedDescription.UTF8String); return 1; }
    MTLTextureDescriptor* d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm width:Width height:Height mipmapped:NO];
    d.usage = MTLTextureUsageRenderTarget; d.storageMode = MTLStorageModePrivate; id<MTLTexture> target = [device newTextureWithDescriptor:d];
    d.pixelFormat = MTLPixelFormatDepth32Float; id<MTLTexture> deep = [device newTextureWithDescriptor:d]; d.pixelFormat = MTLPixelFormatRGBA8Unorm;
    d.width = d.height = 256; d.usage = MTLTextureUsageShaderRead; d.storageMode = MTLStorageModeShared; id<MTLTexture> image[3]; srand(5);
    for (auto& t : image) { t = [device newTextureWithDescriptor:d]; std::vector<uint32_t> p(65536); for (auto& v : p) v = uint32_t(rand()) * 2654435761u; [t replaceRegion:MTLRegionMake2D(0, 0, 256, 256) mipmapLevel:0 withBytes:p.data() bytesPerRow:1024]; }
    MTLSamplerDescriptor* sd = [MTLSamplerDescriptor new]; sd.sAddressMode = sd.tAddressMode = MTLSamplerAddressModeRepeat; id<MTLSamplerState> sharp = [device newSamplerStateWithDescriptor:sd];
    sd.minFilter = sd.magFilter = MTLSamplerMinMagFilterLinear; id<MTLSamplerState> smooth = [device newSamplerStateWithDescriptor:sd];
    std::vector<char> data(0x530); { float* k = (float*)(data.data() + Constants); for (int i = 0; i < 24; ++i) k[i] = float(rand() % 256) / 255.0f; k = (float*)(data.data() + Buffer); for (int i = 0; i < 4; ++i) k[i] = float(rand() % 256) / 255.0f; k = (float*)(data.data() + Fog); for (int i = 0; i < 3; ++i) k[i] = float(rand() % 256) / 255.0f; *(int*)(data.data() + Reference) = 100; }
    id<MTLBuffer> table = [device newBufferWithLength:65536 options:MTLResourceStorageModeShared]; for (int i = 0; i < 16384; ++i) ((float*)table.contents)[i] = float(rand() % 256) / 255.0f * 0.7f;
    id<MTLBuffer> back = [device newBufferWithLength:Width * 512 * 4 options:MTLResourceStorageModeShared];
    std::vector<id<MTLRenderPipelineState>> ways[3]; const char* names[3] = {"before", "Hive", "Hive, no size step"};
    for (int i = 0; i < Shaders; ++i) for (int w = 0; w < (i < Timed ? 3 : 2); ++w) {
        char path[64]; snprintf(path, sizeof path, "hive/%s%02d.metal", w ? "new" : "old", i); NSString* text = [NSString stringWithContentsOfFile:@(path) encoding:NSUTF8StringEncoding error:&error];
        if (w == 2) for (int u = 0; u < 3; ++u) { const std::string n = std::to_string(u); text = [text stringByReplacingOccurrencesOfString:@(("level(getLod(texcoord" + n + " * vec2(tex" + n + ".get_width(), tex" + n + ".get_height())) + tex_lod_bias[" + n + "])").c_str()) withString:@"level(0.0)"]; }
        id<MTLLibrary> library = [device newLibraryWithSource:text options:o error:&error];
        if (!library) { printf("%s doesn't compile: %.1500s\n", path, error.localizedDescription.UTF8String); ways[w].push_back(nil); continue; }
        MTLRenderPipelineDescriptor* p = [MTLRenderPipelineDescriptor new]; p.vertexFunction = vs; p.fragmentFunction = [library newFunctionWithName:@"fs_main"];
        MTLRenderPipelineColorAttachmentDescriptor* a = p.colorAttachments[0]; a.pixelFormat = MTLPixelFormatRGBA8Unorm; a.blendingEnabled = i < Timed;
        p.depthAttachmentPixelFormat = MTLPixelFormatDepth32Float; a.sourceRGBBlendFactor = MTLBlendFactorSourceAlpha; a.destinationRGBBlendFactor = MTLBlendFactorOneMinusSourceAlpha;
        id<MTLRenderPipelineState> state = [device newRenderPipelineStateWithDescriptor:p error:&error]; if (!state) printf("%s: %s\n", path, error.localizedDescription.UTF8String); ways[w].push_back(state);
    }
    const auto draw = [&](id<MTLRenderPipelineState> state, id<MTLSamplerState> s, int layers, std::vector<uint8_t>* out) { @autoreleasepool {
        id<MTLCommandBuffer> b = [queue commandBuffer]; MTLRenderPassDescriptor* pass = [MTLRenderPassDescriptor renderPassDescriptor];
        pass.colorAttachments[0].texture = target; pass.colorAttachments[0].loadAction = MTLLoadActionClear; pass.colorAttachments[0].storeAction = MTLStoreActionStore;
        pass.depthAttachment.texture = deep; pass.depthAttachment.loadAction = MTLLoadActionClear; pass.depthAttachment.storeAction = MTLStoreActionDontCare;
        id<MTLRenderCommandEncoder> e = [b renderCommandEncoderWithDescriptor:pass]; [e setRenderPipelineState:state];
        for (int i = 0; i < 3; ++i) { [e setFragmentTexture:image[i] atIndex:i]; [e setFragmentSamplerState:s atIndex:i]; [e setFragmentBuffer:table offset:0 atIndex:1 + i]; }
        [e setFragmentBytes:data.data() length:data.size() atIndex:0]; [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3 instanceCount:layers]; [e endEncoding];
        if (out) { id<MTLBlitCommandEncoder> c = [b blitCommandEncoder]; [c copyFromTexture:target sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0) sourceSize:MTLSizeMake(Width, 512, 1) toBuffer:back destinationOffset:0 destinationBytesPerRow:Width * 4 destinationBytesPerImage:0]; [c endEncoding]; }
        [b commit]; [b waitUntilCompleted]; if (b.status == MTLCommandBufferStatusError) printf("failed: %s\n", b.error.localizedDescription.UTF8String);
        if (out) out->assign((uint8_t*)back.contents, (uint8_t*)back.contents + back.length); return (b.GPUEndTime - b.GPUStartTime) * 1e3; } };
    printf("ms for %d layers of %dx%d, middle of %d\n", Layers, Width, Height, Rounds);
    for (int i = 0; i < Timed; ++i) { std::vector<double> t[3]; for (int r = -1; r < Rounds; ++r) for (int w = 0; w < 3; ++w) if (ways[w][i]) { const double v = draw(ways[w][i], smooth, Layers, nullptr); if (r >= 0) t[w].push_back(v); }
        printf("shader %d (%d stages):", i, i < 2 ? 1 : i < 4 ? 3 : 6); for (int w = 0; w < 3; ++w) if (!t[w].empty()) { std::sort(t[w].begin(), t[w].end()); printf("  %s %.2f", names[w], t[w][Rounds / 2]); } printf("\n"); }
    long total = 0, off[2] = {}; int most[2] = {}, worst = 0;
    for (int i = 0; i < Shaders; ++i) if (ways[0][i] && ways[1][i]) for (int f = 0; f < 2; ++f) { std::vector<uint8_t> a, b; draw(ways[0][i], f ? smooth : sharp, 1, &a); draw(ways[1][i], f ? smooth : sharp, 1, &b); long n = 0; int m = 0; for (size_t k = 0; k < a.size(); ++k) { const int v = abs(a[k] - b[k]); n += v != 0; m = std::max(m, v); } off[f] += n; most[f] = std::max(most[f], m); total += f ? 0 : long(a.size()); if (n > 2000) printf("shader %d, %s: %ld of %zu values differ, max %d\n", i, f ? "smooth" : "sharp", n, a.size(), m); }
    printf("all: %ld values; sharp %ld differ (max %d), smooth %ld (max %d)\n", total, off[0], most[0], off[1], most[1]);
}}
