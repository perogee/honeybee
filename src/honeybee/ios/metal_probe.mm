// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

// Test only: what Metal offers for a native renderer with stitched shaders (HONEYBEE_METAL_PROBE=1
// writes metal_probe.txt next to the logs). Built standalone with -DMETAL_PROBE_MAIN for macOS.

#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#include <chrono>
#include <cstdio>
#include <string>

namespace {

std::string g_out;

void Out(NSString* line) {
    g_out += line.UTF8String;
    g_out += "\n";
}

using Clock = std::chrono::steady_clock;
double Ms(Clock::time_point start) {
    return std::chrono::duration<double, std::milli>(Clock::now() - start).count();
}

NSString* const kPieces = @R"(
#include <metal_stdlib>
using namespace metal;
[[stitchable]] float4 tev_modulate(float4 a, float4 b) { return a * b; }
[[stitchable]] float4 tev_add_clamp(float4 a, float4 b) { return min(a + b, float4(1.0)); }
[[stitchable]] float4 tev_subtract(float4 a, float4 b) { return max(a - b, float4(0.0)); }
[[stitchable]] float4 tev_lerp(float4 a, float4 b, float4 t) { return mix(b, a, t); }
)";

NSString* const kLinked = @R"(
#include <metal_stdlib>
using namespace metal;
struct VOut { float4 pos [[position]]; float4 color; };
extern float4 combine(float4 a, float4 b, float4 c);
fragment float4 fs_linked(VOut in [[stage_in]]) {
    return combine(in.color, float4(0.5), float4(0.1, 0.2, 0.3, 0.0));
}
)";

NSString* const kRender = @R"(
#include <metal_stdlib>
using namespace metal;
struct VOut { float4 pos [[position]]; float4 color; };
vertex VOut vs(uint id [[vertex_id]]) {
    const float2 p = float2((id << 1) & 2, id & 2);
    return VOut{float4(p * 2.0 - 1.0, 0.0, 1.0), float4(0.5, 0.25, 1.0, 1.0)};
}
fragment float4 fs_direct(VOut in [[stage_in]]) {
    return min(in.color * float4(0.5) + float4(0.1, 0.2, 0.3, 0.0), float4(1.0));
}
)";

API_AVAILABLE(ios(15.0), macos(12.0))
id<MTLFunction> Stitch(id<MTLDevice> device, NSArray<id<MTLFunction>>* pieces, NSString* name,
                       NSString* first, NSString* second, NSError** error) {
    auto* in0 = [[MTLFunctionStitchingInputNode alloc] initWithArgumentIndex:0];
    auto* in1 = [[MTLFunctionStitchingInputNode alloc] initWithArgumentIndex:1];
    auto* in2 = [[MTLFunctionStitchingInputNode alloc] initWithArgumentIndex:2];
    auto* a = [[MTLFunctionStitchingFunctionNode alloc] initWithName:first
                                                           arguments:@[ in0, in1 ]
                                                 controlDependencies:@[]];
    auto* b = [[MTLFunctionStitchingFunctionNode alloc] initWithName:second
                                                           arguments:@[ a, in2 ]
                                                 controlDependencies:@[]];
    auto* graph = [[MTLFunctionStitchingGraph alloc] initWithFunctionName:name
                                                                    nodes:@[ a ]
                                                               outputNode:b
                                                               attributes:@[]];
    auto* descriptor = [[MTLStitchedLibraryDescriptor alloc] init];
    descriptor.functionGraphs = @[ graph ];
    descriptor.functions = pieces;
    id<MTLLibrary> library = [device newLibraryWithStitchedDescriptor:descriptor error:error];
    return library ? [library newFunctionWithName:name] : nil;
}

void ReadPixel(id<MTLDevice> device, id<MTLRenderPipelineState> pipeline, NSString* what) {
    auto* texture_desc =
        [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
                                                           width:16
                                                          height:16
                                                       mipmapped:NO];
    texture_desc.usage = MTLTextureUsageRenderTarget;
    texture_desc.storageMode = MTLStorageModePrivate;
    id<MTLTexture> target = [device newTextureWithDescriptor:texture_desc];
    id<MTLBuffer> readback = [device newBufferWithLength:16 * 16 * 4
                                                 options:MTLResourceStorageModeShared];
    id<MTLCommandQueue> queue = [device newCommandQueue];
    id<MTLCommandBuffer> commands = [queue commandBuffer];
    auto* pass = [MTLRenderPassDescriptor renderPassDescriptor];
    pass.colorAttachments[0].texture = target;
    pass.colorAttachments[0].loadAction = MTLLoadActionClear;
    pass.colorAttachments[0].storeAction = MTLStoreActionStore;
    id<MTLRenderCommandEncoder> encoder = [commands renderCommandEncoderWithDescriptor:pass];
    [encoder setRenderPipelineState:pipeline];
    [encoder drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
    [encoder endEncoding];
    id<MTLBlitCommandEncoder> blit = [commands blitCommandEncoder];
    [blit copyFromTexture:target
                     sourceSlice:0
                     sourceLevel:0
                    sourceOrigin:MTLOriginMake(0, 0, 0)
                      sourceSize:MTLSizeMake(16, 16, 1)
                        toBuffer:readback
               destinationOffset:0
          destinationBytesPerRow:16 * 4
        destinationBytesPerImage:16 * 16 * 4];
    [blit endEncoding];
    const auto start = Clock::now();
    [commands commit];
    [commands waitUntilCompleted];
    const auto* px = static_cast<const uint8_t*>(readback.contents) + (8 * 16 + 8) * 4;
    Out([NSString stringWithFormat:@"%@ pixel: %u %u %u %u (expected 89 83 204 128), %.2f ms, %@",
                                   what, px[0], px[1], px[2], px[3], Ms(start),
                                   commands.error ? commands.error.localizedDescription : @"ok"]);
}

} // namespace

std::string RunMetalProbe() {
    g_out.clear();
    id<MTLDevice> device = MTLCreateSystemDefaultDevice();
    if (!device) {
        return "no Metal device\n";
    }
    Out([NSString stringWithFormat:@"device: %@", device.name]);
    NSMutableString* families = [NSMutableString string];
    for (int f = MTLGPUFamilyApple1; f <= MTLGPUFamilyApple1 + 8; ++f) {
        if ([device supportsFamily:static_cast<MTLGPUFamily>(f)]) {
            [families appendFormat:@" Apple%d", static_cast<int>(f - MTLGPUFamilyApple1 + 1)];
        }
    }
    Out([NSString stringWithFormat:@"families:%@", families]);
    if (@available(iOS 14.0, macOS 11.0, *)) {
        Out([NSString stringWithFormat:@"function pointers %d, dynamic libraries %d",
                                       device.supportsFunctionPointers,
                                       device.supportsDynamicLibraries]);
    }
    if (@available(iOS 15.0, macOS 12.0, *)) {
        Out([NSString stringWithFormat:@"function pointers from render %d, render dynamic "
                                       @"libraries %d",
                                       device.supportsFunctionPointersFromRender,
                                       device.supportsRenderDynamicLibraries]);
    } else {
        Out(@"stitching needs iOS 15");
        return g_out;
    }
    if (@available(iOS 15.0, macOS 12.0, *)) {
        NSError* error = nil;
        auto* options = [[MTLCompileOptions alloc] init];
        options.languageVersion = MTLLanguageVersion2_4;

        auto start = Clock::now();
        id<MTLLibrary> pieces = [device newLibraryWithSource:kPieces options:options error:&error];
        Out([NSString stringWithFormat:@"pieces library: %.1f ms %@", Ms(start),
                                       pieces ? @"ok" : error.localizedDescription]);
        start = Clock::now();
        id<MTLLibrary> render = [device newLibraryWithSource:kRender options:options error:&error];
        Out([NSString stringWithFormat:@"render library: %.1f ms %@", Ms(start),
                                       render ? @"ok" : error.localizedDescription]);
        if (!pieces || !render) {
            return g_out;
        }
        id<MTLLibrary> linked_library = nil;
        if (@available(iOS 16.0, macOS 13.0, *)) {
            auto* linked_options = [[MTLCompileOptions alloc] init];
            linked_options.languageVersion = MTLLanguageVersion2_4;
            linked_options.allowReferencingUndefinedSymbols = YES;
            start = Clock::now();
            linked_library = [device newLibraryWithSource:kLinked options:linked_options
                                                     error:&error];
            Out([NSString stringWithFormat:@"linked library: %.1f ms %@", Ms(start),
                                           linked_library ? @"ok" : error.localizedDescription]);
        } else {
            Out(@"linked library from source needs iOS 16");
        }
        NSArray<id<MTLFunction>>* functions = @[
            [pieces newFunctionWithName:@"tev_modulate"],
            [pieces newFunctionWithName:@"tev_add_clamp"],
            [pieces newFunctionWithName:@"tev_subtract"],
        ];
        id<MTLFunction> vs = [render newFunctionWithName:@"vs"];

        // The same result without linking, as a normal pipeline.
        auto* direct_desc = [[MTLRenderPipelineDescriptor alloc] init];
        direct_desc.vertexFunction = vs;
        direct_desc.fragmentFunction = [render newFunctionWithName:@"fs_direct"];
        direct_desc.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA8Unorm;
        start = Clock::now();
        id<MTLRenderPipelineState> direct =
            [device newRenderPipelineStateWithDescriptor:direct_desc error:&error];
        Out([NSString stringWithFormat:@"direct pipeline: %.1f ms %@", Ms(start),
                                       direct ? @"ok" : error.localizedDescription]);
        if (direct) {
            ReadPixel(device, direct, @"direct");
        }

        // Stitched: combine = add_clamp(modulate(a, b), c), linked into the fragment shader.
        NSArray<NSArray<NSString*>*>* orders = @[
            @[ @"tev_modulate", @"tev_add_clamp" ], @[ @"tev_add_clamp", @"tev_subtract" ],
            @[ @"tev_subtract", @"tev_modulate" ], @[ @"tev_modulate", @"tev_subtract" ]
        ];
        double stitch_ms = 0, pipeline_ms = 0;
        int made = 0;
        const bool can_link = linked_library && device.supportsFunctionPointersFromRender;
        if (!can_link) {
            Out(@"stitched pipelines skipped");
        }
        // The fragment shader refers to the C++ name; try the plain one and the mangled one.
        NSString* name = @"combine";
        for (int i = 0; can_link && i < 20; ++i) {
            NSArray<NSString*>* order = orders[i % 4];
            start = Clock::now();
            id<MTLFunction> combine = Stitch(device, functions, name, order[0], order[1], &error);
            stitch_ms += Ms(start);
            if (!combine) {
                Out([NSString stringWithFormat:@"stitching failed: %@", error.localizedDescription]);
                break;
            }
            auto* desc = [[MTLRenderPipelineDescriptor alloc] init];
            desc.vertexFunction = vs;
            desc.fragmentFunction = [linked_library newFunctionWithName:@"fs_linked"];
            desc.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA8Unorm;
            auto* linked = [[MTLLinkedFunctions alloc] init];
            linked.privateFunctions = @[ combine ];
            desc.fragmentLinkedFunctions = linked;
            // A different write mask every other round, so the driver can't reuse a pipeline.
            desc.colorAttachments[0].writeMask =
                (i & 1) ? MTLColorWriteMaskAll : (MTLColorWriteMaskAll & ~MTLColorWriteMaskAlpha);
            start = Clock::now();
            id<MTLRenderPipelineState> pipeline =
                [device newRenderPipelineStateWithDescriptor:desc error:&error];
            pipeline_ms += Ms(start);
            if (!pipeline && i == 0 && [name isEqualToString:@"combine"]) {
                Out([NSString stringWithFormat:@"linked pipeline as %@ failed: %@", name,
                                               error.localizedDescription]);
                name = @"_Z7combineDv4_fS_S_";
                stitch_ms = pipeline_ms = 0;
                i = -1;
                continue;
            }
            if (!pipeline) {
                Out([NSString stringWithFormat:@"linked pipeline as %@ failed: %@", name,
                                               error.localizedDescription]);
                break;
            }
            ++made;
            if (i == 0) {
                ReadPixel(device, pipeline, [@"stitched as " stringByAppendingString:name]);
            }
        }
        if (made) {
            Out([NSString stringWithFormat:@"%d stitched pipelines: stitching %.2f ms, pipeline "
                                           @"%.2f ms each",
                                           made, stitch_ms / made, pipeline_ms / made]);
        }
        if (@available(iOS 14.0, macOS 11.0, *)) {
            auto* archive_desc = [[MTLBinaryArchiveDescriptor alloc] init];
            id<MTLBinaryArchive> archive = [device newBinaryArchiveWithDescriptor:archive_desc
                                                                            error:&error];
            Out([NSString stringWithFormat:@"binary archive: %@",
                                           archive ? @"ok" : error.localizedDescription]);
        }
    }
    return g_out;
}

#ifdef METAL_PROBE_MAIN
int main() {
    @autoreleasepool {
        std::fputs(RunMetalProbe().c_str(), stdout);
    }
    return 0;
}
#endif
