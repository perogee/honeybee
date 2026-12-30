// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.
// Shorter math for the color stages and the lighting against what it replaces: time and pictures.
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#include <algorithm>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <map>
#include <string>
#include <vector>
#include "math/data.h"
static const char* Vertex = R"(
#include <metal_stdlib>
using namespace metal;
struct V { float4 position [[position]]; float4 color [[user(color)]]; float2 tc0 [[user(tc0)]]; float2 tc1 [[user(tc1)]]; float2 tc2 [[user(tc2)]]; float tc0w [[user(tc0w)]]; float4 nq [[user(nq)]]; half4 nqf [[user(nqf), flat]]; float3 vw [[user(vw)]]; };
vertex V vs(uint id [[vertex_id]], uint layer [[instance_id]], constant int& away [[buffer(0)]]) {
    const float2 c = float2(float((id << 1) & 2), float(id & 2)); const float s = float(layer) * 0.013;
    V v; v.position = float4(c * 2.0 - 1.0, 0.3, 1.0); v.color = float4(0.2 + c.x * 0.4, 0.9 - c.y * 0.35, 0.4 + s, 0.3 + c.x * 0.3);
    v.tc0 = c + s; v.tc1 = c.yx * 1.3; v.tc2 = c * 0.7 + 0.1; v.tc0w = 1.0; v.nq = normalize(float4(c * 0.3, 0.2, 1.0)) * (away != 0 && id == 1 ? -1.0 : 1.0); v.nqf = half4(v.nq); v.vw = float3(c.x - 0.6, c.y - 0.4, 1.0); return v; }
)";

enum Way { OldWide, NewWide, LoopWide, AnyWide, ChoiceWide, OldSmall, NewSmall, OldOwn, NewOwn, Ways };
static const char* names[Ways] = {"wide before", "now", "(lights in a loop)", "(any stages)", "(any inputs)", "| small before", "now", "| own before", "now"};
int main() { @autoreleasepool {
    id<MTLDevice> device = MTLCreateSystemDefaultDevice(); id<MTLCommandQueue> queue = [device newCommandQueue];
    constexpr int Width = 2400, Height = 4000, Layers = 4, Rounds = 7, Timed = 10, Cases = 100;
    NSError* error = nil; const auto options = [](MTLMathMode mode) { MTLCompileOptions* o = [MTLCompileOptions new]; o.mathMode = mode; o.preserveInvariance = YES; return o; };
    id<MTLFunction> vs = [[device newLibraryWithSource:@(Vertex) options:options(MTLMathModeSafe) error:&error] newFunctionWithName:@"vs"]; if (!vs) { printf("%s\n", error.localizedDescription.UTF8String); return 1; }
    MTLTextureDescriptor* d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm width:Width height:Height mipmapped:NO];
    d.usage = MTLTextureUsageRenderTarget; d.storageMode = MTLStorageModePrivate; id<MTLTexture> target = [device newTextureWithDescriptor:d];
    d.width = d.height = 256; d.usage = MTLTextureUsageShaderRead; d.storageMode = MTLStorageModeShared; id<MTLTexture> image[3]; srand(5);
    for (auto& t : image) { t = [device newTextureWithDescriptor:d]; std::vector<uint32_t> p(65536); for (auto& v : p) v = uint32_t(rand()) * 2654435761u; [t replaceRegion:MTLRegionMake2D(0, 0, 256, 256) mipmapLevel:0 withBytes:p.data() bytesPerRow:1024]; }
    MTLSamplerDescriptor* sd = [MTLSamplerDescriptor new]; sd.sAddressMode = sd.tAddressMode = MTLSamplerAddressModeRepeat; id<MTLSamplerState> sharp = [device newSamplerStateWithDescriptor:sd];
    sd.minFilter = sd.magFilter = MTLSamplerMinMagFilterLinear; id<MTLSamplerState> smooth = [device newSamplerStateWithDescriptor:sd];
    id<MTLBuffer> table = [device newBufferWithLength:65536 options:MTLResourceStorageModeShared]; // Tables as the 3DS has them: 12-bit values and the way to the next one
    for (int i = 0; i < 24; ++i) { int value[257]; for (int k = 0; k < 257; ++k) value[k] = int(4095.0f * (i < 8 ? powf(k / 256.0f, 2.0f + i) : 0.2f + 0.8f * sqrtf(k / 256.0f)));
        for (int k = 0; k < 256; ++k) { float* e = (float*)table.contents + (i * 256 + k) * 2; e[0] = value[k] / 4095.0f; e[1] = floorf((value[k + 1] - value[k]) * 2047.0f / 4095.0f + 0.5f) / 2047.0f; } }
    id<MTLBuffer> back = [device newBufferWithLength:Width * 512 * 4 options:MTLResourceStorageModeShared];
    std::map<std::string, id<MTLLibrary>> libraries;
    const auto library = [&](const std::string& name, MTLMathMode mode) { auto& l = libraries[name + std::to_string(int(mode))]; if (!l) { std::string file = name; const char* kinds[3][2] = {{"loop", "#define ONE_LIGHT_LOOP\n"}, {"any", "#undef READY_STAGES\n"}, {"choice", "#undef USUAL_INPUTS\n"}}; std::string first;
        for (auto& k : kinds) if (file.size() > strlen(k[0]) && file.ends_with(k[0])) { file.resize(file.size() - strlen(k[0])); first = k[1]; }
        NSMutableString* text = [NSMutableString stringWithContentsOfFile:@(("math/" + file + ".metal").c_str()) encoding:NSUTF8StringEncoding error:&error];
        if (!first.empty()) { const NSRange at = [text rangeOfString:@"struct LightSrc"]; [text insertString:@(first.c_str()) atIndex:at.location]; }
        l = [device newLibraryWithSource:text options:options(mode) error:&error]; if (!l) { printf("%s doesn't compile: %.1500s\n", name.c_str(), error.localizedDescription.UTF8String); exit(1); } } return l; };
    std::map<std::string, id<MTLRenderPipelineState>> states;
    const auto state = [&](const std::string& name, MTLMathMode mode, const unsigned* constants, int number, bool blend) { auto& p = states[name + std::to_string(int(mode)) + "," + std::to_string(constants ? number : -1) + (blend ? "b" : "")]; if (!p) {
        MTLFunctionConstantValues* values = [MTLFunctionConstantValues new]; if (constants) [values setConstantValues:constants type:MTLDataTypeUInt withRange:NSMakeRange(0, 144)];
        MTLRenderPipelineDescriptor* q = [MTLRenderPipelineDescriptor new]; q.vertexFunction = vs; q.fragmentFunction = constants ? [library(name, mode) newFunctionWithName:@"fs_uber" constantValues:values error:&error] : [library(name, mode) newFunctionWithName:@"fs_uber"];
        MTLRenderPipelineColorAttachmentDescriptor* a = q.colorAttachments[0]; a.pixelFormat = MTLPixelFormatRGBA8Unorm; a.blendingEnabled = blend; a.sourceRGBBlendFactor = MTLBlendFactorSourceAlpha; a.destinationRGBBlendFactor = MTLBlendFactorOneMinusSourceAlpha;
        p = [device newRenderPipelineStateWithDescriptor:q error:&error]; if (!p) { printf("%s: %.1500s\n", name.c_str(), error.localizedDescription.UTF8String); exit(1); } } return p; };
    int away = 0;
    const auto draw = [&](int way, int i, id<MTLSamplerState> s, int layers, std::vector<uint8_t>* out) { @autoreleasepool {
        const bool now = way != OldWide && way != OldSmall && way != OldOwn, small = way == OldSmall || way == NewSmall, own = way == OldOwn || way == NewOwn; const MTLMathMode mode = MTLMathModeSafe; const char* change = way == LoopWide ? "loop" : way == AnyWide ? "any" : way == ChoiceWide ? "choice" : "";
        const int* kind = now ? new_kind[i] : old_kind[i]; if ((small && kind[0] == 0) || (*change && kind[2] < 2)) return -1.0;
        std::string name = std::string(now ? "new_" : "old_") + (own ? "own_" : ""); const int tier = kind[own ? 3 : 2]; const std::string lit = tier == 100 ? "ready" : tier ? "lit" + std::to_string(tier - 1) : "unlit"; const bool shape = small && kind[0] == 2;
        name += !small ? lit : shape ? "shape" + std::to_string(kind[1]) : "plain"; name += change;
        id<MTLRenderPipelineState> p = state(name, mode, own ? configs[i] : nullptr, i, !out);
        id<MTLCommandBuffer> b = [queue commandBuffer]; MTLRenderPassDescriptor* pass = [MTLRenderPassDescriptor renderPassDescriptor];
        pass.colorAttachments[0].texture = target; pass.colorAttachments[0].loadAction = MTLLoadActionClear; pass.colorAttachments[0].storeAction = MTLStoreActionStore;
        id<MTLRenderCommandEncoder> e = [b renderCommandEncoderWithDescriptor:pass]; [e setRenderPipelineState:p]; [e setVertexBytes:&away length:4 atIndex:0];
        for (int k = 0; k < 3; ++k) { [e setFragmentTexture:image[k] atIndex:k]; [e setFragmentSamplerState:s atIndex:k]; [e setFragmentBuffer:table offset:0 atIndex:1 + k]; }
        [e setFragmentBytes:now ? new_prepared[i] : old_prepared[i] length:576 atIndex:4]; if (now) [e setFragmentBytes:shape ? new_small[i] : new_draw[i] length:sizeof new_draw[0] atIndex:5]; else [e setFragmentBytes:shape ? old_small[i] : old_draw[i] length:sizeof old_draw[0] atIndex:5];
        [e setFragmentBytes:uniforms length:sizeof uniforms atIndex:0]; [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3 instanceCount:layers]; [e endEncoding];
        if (out) { id<MTLBlitCommandEncoder> c = [b blitCommandEncoder]; [c copyFromTexture:target sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0) sourceSize:MTLSizeMake(Width, 512, 1) toBuffer:back destinationOffset:0 destinationBytesPerRow:Width * 4 destinationBytesPerImage:0]; [c endEncoding]; }
        [b commit]; [b waitUntilCompleted]; if (b.status == MTLCommandBufferStatusError) printf("failed: %s\n", b.error.localizedDescription.UTF8String);
        if (out) out->assign((uint8_t*)back.contents, (uint8_t*)back.contents + back.length); return (b.GPUEndTime - b.GPUStartTime) * 1e3; } };
    printf("%s, ms for %d layers of %dx%d, middle of %d\n", device.name.UTF8String, Layers, Width, Height, Rounds);
    const char* what[Timed] = {"texture x color", "and x constant", "3 textures", "effect, 6 steps", "blend by color", "6 mixed steps", "diffuse, 3 steps", "3 tables, 3 steps", "shadow, 5 steps", "7 spots, 5 steps"};
    for (int i = 0; i < Timed; ++i) { std::vector<double> t[Ways]; for (int r = -1; r < Rounds; ++r) for (int w = 0; w < Ways; ++w) { const double v = draw(w, i, smooth, Layers, nullptr); if (r >= 0 && v > 0) t[w].push_back(v); }
        printf("%-20s", what[i]); for (int w = 0; w < Ways; ++w) if (!t[w].empty()) { std::sort(t[w].begin(), t[w].end()); printf(" %s %.1f", names[w], t[w][Rounds / 2]); } printf("\n"); fflush(stdout); }
    const auto compare = [&](const char* title, int x, int y) { long total[2] = {}, off[2] = {}, more[2] = {}; int most[2] = {}, shown = 0; for (int i = 0; i < Cases; ++i) for (int f = 0; f < 2; ++f) { std::vector<uint8_t> a, b; if (draw(x, i, f ? smooth : sharp, 1, &a) < 0 || draw(y, i, f ? smooth : sharp, 1, &b) < 0) continue;
        long n = 0, big = 0; int m = 0; for (size_t k = 0; k < a.size(); ++k) { const int v = abs(a[k] - b[k]); n += v != 0; big += v > 2; m = std::max(m, v); } const int lit = new_kind[i][2] != 0; total[lit] += long(a.size()); off[lit] += n; more[lit] += big; most[lit] = std::max(most[lit], m); if (big > 5000 && shown++ < 6) printf("  setting %d %s: %ld of %zu differ, %ld by more than 2, max %d\n", i, f ? "smooth" : "sharp", n, a.size(), big, m); }
        for (int l = 0; l < 2; ++l) printf("%s, %s: %ld of %ld values differ (%.4f%%), %ld by more than 2, max %d\n", title, l ? "lit" : "unlit", off[l], total[l], total[l] ? 100.0 * off[l] / total[l] : 0.0, more[l], most[l]); fflush(stdout); };
    compare("ubershader, before and now", OldWide, NewWide); compare("own, before and now", OldOwn, NewOwn); compare("now, ubershader and own", NewWide, NewOwn); compare("now, ubershader and small", NewWide, NewSmall); compare("now, first light by number or not", NewWide, LoopWide);
}}
