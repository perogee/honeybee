// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.
constexpr int Constants = 1136, Buffer = 1232, Fog = 176, Reference = 4;
constexpr int Lights = 240, LightSize = 112, Position = 64, Diffuse = 32, Specular0 = 0, Specular1 = 16, Tables = 80;
// Which ways to shade fewer pixels save time: blocks of several sizes left out by the stencil test, fewer pixels with more samples, lower rasterization rates.
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#include <algorithm>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <string>
#include <vector>
#include "uber/simple.h"
static const char* Vertex = R"(
#include <metal_stdlib>
using namespace metal;
struct V { float4 position [[position]]; float4 color [[user(color)]]; float2 tc0 [[user(tc0)]]; float2 tc1 [[user(tc1)]]; float2 tc2 [[user(tc2)]]; float tc0w [[user(tc0w)]]; float4 nq [[user(nq)]]; half4 nqf [[user(nqf), flat]]; float3 vw [[user(vw)]]; };
vertex V vs(uint id [[vertex_id]], uint layer [[instance_id]], constant int& away [[buffer(0)]]) {
    const float2 c = float2(float((id << 1) & 2), float(id & 2)); const float s = float(layer) * 0.013;
    V v; v.position = float4(c * 2.0 - 1.0, 0.3, 1.0); v.color = float4(0.2 + c.x * 0.4, 0.9 - c.y * 0.35, 0.4 + s, 0.3 + c.x * 0.3);
    v.tc0 = c + s; v.tc1 = c.yx * 1.3; v.tc2 = c * 0.7 + 0.1; v.tc0w = 1.0; v.nq = normalize(float4(c * 0.3, 0.2, 1.0)) * (away != 0 && id == 1 ? -1.0 : 1.0); v.nqf = half4(v.nq); v.vw = float3(0.0, 0.0, 1.0); return v; }
)";
static const char* Marks = R"(
#include <metal_stdlib>
using namespace metal;
struct S { uint stencil [[stencil]]; };
fragment S mark(float4 p [[position]], constant uint2& u [[buffer(0)]]) {
    const uint2 b = uint2(p.xy) / u.x; bool out = u.y == 1 ? ((b.x + b.y) & 1) != 0 : ((b.x | b.y) & 1) != 0 || (u.y > 2 && (((b.x + b.y) >> 1) & 1) != 0);
    if (u.y == 4) out = p.y > 2000.0;
    S s; s.stencil = out ? 0x80 : 0; return s; }
)";
int main() { @autoreleasepool {
    id<MTLDevice> device = MTLCreateSystemDefaultDevice(); id<MTLCommandQueue> queue = [device newCommandQueue];
    constexpr int Width = 2400, Height = 4000, Layers = 4, Rounds = 7, Kinds = 2;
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
    NSString* const files[2] = {@"uber/wide0.metal", @"uber/new1.metal"}; const char* const names[2] = {"may discard", "never discards"};
    id<MTLLibrary> own = [device newLibraryWithSource:@(Marks) options:o error:&error]; if (!own) { printf("%s\n", error.localizedDescription.UTF8String); return 1; }
    const auto pipeline = [&](id<MTLFunction> f, int samples, bool depth, bool color) {
        MTLRenderPipelineDescriptor* p = [MTLRenderPipelineDescriptor new]; p.vertexFunction = vs; p.fragmentFunction = f; p.rasterSampleCount = samples;
        MTLRenderPipelineColorAttachmentDescriptor* a = p.colorAttachments[0]; a.pixelFormat = MTLPixelFormatRGBA8Unorm; a.blendingEnabled = color; if (!color) a.writeMask = MTLColorWriteMaskNone;
        a.sourceRGBBlendFactor = MTLBlendFactorSourceAlpha; a.destinationRGBBlendFactor = MTLBlendFactorOneMinusSourceAlpha;
        if (depth) p.depthAttachmentPixelFormat = p.stencilAttachmentPixelFormat = MTLPixelFormatDepth32Float_Stencil8;
        id<MTLRenderPipelineState> r = [device newRenderPipelineStateWithDescriptor:p error:&error]; if (!r) printf("%s\n", error.localizedDescription.UTF8String); return r; };
    MTLDepthStencilDescriptor* q = [MTLDepthStencilDescriptor new]; MTLStencilDescriptor* t = [MTLStencilDescriptor new]; t.depthStencilPassOperation = MTLStencilOperationReplace; q.frontFaceStencil = q.backFaceStencil = t; id<MTLDepthStencilState> write = [device newDepthStencilStateWithDescriptor:q];
    t = [MTLStencilDescriptor new]; t.stencilCompareFunction = MTLCompareFunctionEqual; t.writeMask = 0; q = [MTLDepthStencilDescriptor new]; q.frontFaceStencil = q.backFaceStencil = t; id<MTLDepthStencilState> test = [device newDepthStencilStateWithDescriptor:q];
    const auto texture = [&](int w, int h, int samples, MTLPixelFormat format, bool kept) { MTLTextureDescriptor* x = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:format width:w height:h mipmapped:NO];
        x.usage = MTLTextureUsageRenderTarget | (kept ? MTLTextureUsageShaderRead : 0); x.storageMode = kept ? MTLStorageModePrivate : MTLStorageModeMemoryless; if (samples > 1) { x.textureType = MTLTextureType2DMultisample; x.sampleCount = samples; } return [device newTextureWithDescriptor:x]; };
    id<MTLRenderPipelineState> marks = pipeline([own newFunctionWithName:@"mark"], 1, true, false); int away = 0;
    printf("%s, rate maps: %d\n", device.name.UTF8String, int([device supportsRasterizationRateMapWithLayerCount:1]));
    struct Way { const char* name; int width, height, samples; unsigned size, halvings; bool rate; };
    const Way ways[] = {{"all", 2400, 4000, 1, 0, 0}, {"half the height by stencil", 2400, 4000, 1, 1, 4}, {"blocks of 2, 1/2", 2400, 4000, 1, 2, 1}, {"blocks of 2, 1/8", 2400, 4000, 1, 2, 3}, {"blocks of 4, 1/2", 2400, 4000, 1, 4, 1}, {"blocks of 4, 1/4", 2400, 4000, 1, 4, 2}, {"blocks of 8, 1/2", 2400, 4000, 1, 8, 1}, {"blocks of 8, 1/4", 2400, 4000, 1, 8, 2}, {"blocks of 16, 1/2", 2400, 4000, 1, 16, 1}, {"blocks of 32, 1/2", 2400, 4000, 1, 32, 1},
        {"half width and height", 1200, 2000, 1, 0, 0}, {"half width and height, 4 samples kept", 1200, 2000, 4, 0, 0}, {"half width, 2 samples kept", 1200, 4000, 2, 0, 0}, {"rate map of 1/2", 2400, 4000, 1, 0, 0, true}};
    for (int k = 0; k < 2; ++k) { NSString* text = [NSString stringWithContentsOfFile:files[k] encoding:NSUTF8StringEncoding error:&error]; id<MTLLibrary> library = [device newLibraryWithSource:text options:o error:&error]; if (!library) { printf("%.900s\n", error.localizedDescription.UTF8String); continue; }
        id<MTLFunction> f = [library newFunctionWithName:@"fs_uber"]; printf("%s, ms for %d layers\n", names[k], Layers);
        for (const Way& way : ways) { @autoreleasepool { id<MTLTexture> color = texture(way.width, way.height, way.samples, MTLPixelFormatRGBA8Unorm, true); id<MTLTexture> depth = way.size ? texture(way.width, way.height, 1, MTLPixelFormatDepth32Float_Stencil8, false) : nil; id<MTLRenderPipelineState> state = pipeline(f, way.samples, depth != nil, true); if (!state) continue;
            id<MTLRasterizationRateMap> map = nil; if (way.rate) { const float half[2] = {0.5f, 0.5f}; MTLRasterizationRateLayerDescriptor* l = [[MTLRasterizationRateLayerDescriptor alloc] initWithSampleCount:MTLSizeMake(2, 2, 0) horizontal:half vertical:half]; map = [device newRasterizationRateMapWithDescriptor:[MTLRasterizationRateMapDescriptor rasterizationRateMapDescriptorWithScreenSize:MTLSizeMake(way.width, way.height, 0) layer:l]]; if (!map) { printf("  no rate map\n"); continue; } }
            std::vector<double> times; for (int r = -1; r < Rounds; ++r) { id<MTLCommandBuffer> b = [queue commandBuffer]; MTLRenderPassDescriptor* pass = [MTLRenderPassDescriptor renderPassDescriptor]; pass.colorAttachments[0].texture = color; pass.colorAttachments[0].loadAction = MTLLoadActionClear; pass.colorAttachments[0].storeAction = MTLStoreActionStore; pass.rasterizationRateMap = map;
                if (depth) { pass.depthAttachment.texture = pass.stencilAttachment.texture = depth; pass.depthAttachment.loadAction = pass.stencilAttachment.loadAction = MTLLoadActionClear; pass.depthAttachment.storeAction = pass.stencilAttachment.storeAction = MTLStoreActionDontCare; }
                id<MTLRenderCommandEncoder> e = [b renderCommandEncoderWithDescriptor:pass]; [e setVertexBytes:&away length:4 atIndex:0];
                if (depth) { const unsigned u[2] = {way.size, way.halvings}; [e setRenderPipelineState:marks]; [e setDepthStencilState:write]; [e setStencilReferenceValue:0]; [e setFragmentBytes:u length:sizeof u atIndex:0]; [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3]; [e setDepthStencilState:test]; }
                [e setRenderPipelineState:state]; for (int i = 0; i < 3; ++i) { [e setFragmentTexture:image[i] atIndex:i]; [e setFragmentSamplerState:smooth atIndex:i]; [e setFragmentBuffer:table offset:0 atIndex:1 + i]; }
                [e setFragmentBytes:settings_data[0] length:576 atIndex:4]; [e setFragmentBytes:wide_data[0] length:sizeof wide_data[0] atIndex:5]; [e setFragmentBytes:data.data() length:data.size() atIndex:0]; [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3 instanceCount:Layers]; [e endEncoding]; [b commit]; [b waitUntilCompleted];
                if (b.status == MTLCommandBufferStatusError) printf("failed: %s\n", b.error.localizedDescription.UTF8String); if (r >= 0) times.push_back((b.GPUEndTime - b.GPUStartTime) * 1e3); }
            std::sort(times.begin(), times.end()); printf("  %-40s %.2f\n", way.name, times[Rounds / 2]); } } }
}}
