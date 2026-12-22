// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

// Test only: what Metal offers for a native renderer with stitched shaders (HONEYBEE_METAL_PROBE=1
// writes metal_probe.txt next to the logs; a second start also tries the saved Metal 4 archive). Built standalone with -DMETAL_PROBE_MAIN for macOS.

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


// A fragment shader shaped like a lit 3DS draw: 8 lights with table lookups and 6 combiner
// stages, so compile times mean something.
NSString* const kHeavy = @R"(
#include <metal_stdlib>
using namespace metal;
struct VOut { float4 pos [[position]]; float4 color; };
struct Light { float3 dir; float3 diffuse; float3 specular; };
struct Params { Light lights[8]; float4 consts[6]; uint ops[6]; };
float lut(texture2d<float> t, sampler s, float x, uint row) {
    return t.sample(s, float2(x, (row + 0.5) / 8.0)).r;
}
float4 combine(uint op, float4 a, float4 b, float4 c) {
    switch (op) {
    case 0: return a;
    case 1: return a * b;
    case 2: return min(a + b, 1.0);
    case 3: return clamp(a + b - 0.5, 0.0, 1.0);
    case 4: return mix(b, a, c);
    case 5: return max(a - b, 0.0);
    case 6: return float4(float3(saturate(4.0 * dot(a.rgb - 0.5, b.rgb - 0.5))), a.a);
    default: return min(a * b + c, 1.0);
    }
}
fragment float4 fs_heavy(VOut in [[stage_in]], constant Params& p [[buffer(0)]],
                         texture2d<float> luts [[texture(0)]], texture2d<float> tex [[texture(1)]],
                         sampler s [[sampler(0)]]) {
    const float3 n = normalize(in.color.xyz * 2.0 - 1.0);
    float3 diffuse = 0.0, specular = 0.0;
    for (uint i = 0; i < 8; ++i) {
        const float3 l = normalize(p.lights[i].dir);
        const float3 h = normalize(l + float3(0, 0, 1));
        const float d0 = lut(luts, s, dot(n, h) * 0.5 + 0.5, 0);
        const float rr = lut(luts, s, dot(n, l) * 0.5 + 0.5, 3);
        const float rg = lut(luts, s, dot(n, l) * 0.5 + 0.5, 4);
        const float rb = lut(luts, s, dot(n, l) * 0.5 + 0.5, 5);
        const float fr = lut(luts, s, dot(l, h) * 0.5 + 0.5, 2);
        diffuse += p.lights[i].diffuse * max(dot(n, l), 0.0);
        specular += p.lights[i].specular * d0 * float3(rr, rg, rb) * fr;
    }
    const float4 t0 = tex.sample(s, in.pos.xy / 256.0);
    float4 prev = in.color;
    const float4 sources[3] = {float4(diffuse, 1.0), float4(specular, 1.0), t0};
    for (uint i = 0; i < 6; ++i) {
        prev = combine(p.ops[i], prev, sources[i % 3], p.consts[i]);
    }
    return prev;
}
)";

MTL4LibraryFunctionDescriptor* Function(id<MTLLibrary> library, NSString* name) {
    auto* descriptor = [[MTL4LibraryFunctionDescriptor alloc] init];
    descriptor.name = name;
    descriptor.library = library;
    return descriptor;
}

MTLFunctionStitchingGraph* Graph(NSString* name, NSString* first, NSString* second) {
    auto* in0 = [[MTLFunctionStitchingInputNode alloc] initWithArgumentIndex:0];
    auto* in1 = [[MTLFunctionStitchingInputNode alloc] initWithArgumentIndex:1];
    auto* in2 = [[MTLFunctionStitchingInputNode alloc] initWithArgumentIndex:2];
    auto* a = [[MTLFunctionStitchingFunctionNode alloc] initWithName:first
                                                           arguments:@[ in0, in1 ]
                                                 controlDependencies:@[]];
    auto* b = [[MTLFunctionStitchingFunctionNode alloc] initWithName:second
                                                           arguments:@[ a, in2 ]
                                                 controlDependencies:@[]];
    return [[MTLFunctionStitchingGraph alloc] initWithFunctionName:name
                                                             nodes:@[ a ]
                                                        outputNode:b
                                                        attributes:@[]];
}

void ProbeMetal4(id<MTLDevice> device, NSString* folder) {
    Out([NSString stringWithFormat:@"Metal 4 family: %d",
                                   [device supportsFamily:MTLGPUFamilyMetal4]]);
    if (![device supportsFamily:MTLGPUFamilyMetal4]) {
        return;
    }
    NSError* error = nil;
    NSURL* archive_url = [NSURL fileURLWithPath:[folder stringByAppendingPathComponent:
                                                            @"metal_probe.mtl4archive"]];

    // Saved GPU code from an earlier start, as the app would ship it.
    auto* heavy_desc = [[MTL4RenderPipelineDescriptor alloc] init];
    auto start = Clock::now();
    id<MTL4Archive> old_archive = [device newArchiveWithURL:archive_url error:&error];
    Out([NSString stringWithFormat:@"archive from an earlier start: %@ (%.1f ms)",
                                   old_archive ? @"found" : @"none", Ms(start)]);

    auto* serializer_desc = [[MTL4PipelineDataSetSerializerDescriptor alloc] init];
    serializer_desc.configuration = MTL4PipelineDataSetSerializerConfigurationCaptureDescriptors |
                                    MTL4PipelineDataSetSerializerConfigurationCaptureBinaries;
    id<MTL4PipelineDataSetSerializer> serializer =
        [device newPipelineDataSetSerializerWithDescriptor:serializer_desc];
    auto* compiler_desc = [[MTL4CompilerDescriptor alloc] init];
    compiler_desc.pipelineDataSetSerializer = serializer;
    id<MTL4Compiler> compiler = [device newCompilerWithDescriptor:compiler_desc error:&error];
    if (!compiler) {
        Out([NSString stringWithFormat:@"Metal 4 compiler: %@", error.localizedDescription]);
        return;
    }

    auto* options = [[MTLCompileOptions alloc] init];
    auto library = [&](NSString* source, bool undefined) -> id<MTLLibrary> {
        auto* desc = [[MTL4LibraryDescriptor alloc] init];
        desc.source = source;
        options.allowReferencingUndefinedSymbols = undefined;
        desc.options = options;
        const auto t = Clock::now();
        NSError* e = nil;
        id<MTLLibrary> result = [compiler newLibraryWithDescriptor:desc error:&e];
        Out([NSString stringWithFormat:@"  library: %.1f ms %@", Ms(t),
                                       result ? @"ok" : e.localizedDescription]);
        return result;
    };
    id<MTLLibrary> pieces = library(kPieces, false);
    id<MTLLibrary> render = library(kRender, false);
    id<MTLLibrary> linked = library(kLinked, true);
    id<MTLLibrary> heavy = library(kHeavy, false);
    if (!pieces || !render || !linked || !heavy) {
        return;
    }

    heavy_desc.vertexFunctionDescriptor = Function(render, @"vs");
    heavy_desc.fragmentFunctionDescriptor = Function(heavy, @"fs_heavy");
    heavy_desc.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA8Unorm;
    if (old_archive) {
        start = Clock::now();
        id<MTLRenderPipelineState> from_archive =
            [old_archive newRenderPipelineStateWithDescriptor:heavy_desc error:&error];
        Out([NSString stringWithFormat:@"heavy pipeline from the archive: %.1f ms %@", Ms(start),
                                       from_archive ? @"ok" : error.localizedDescription]);
    }
    start = Clock::now();
    id<MTLRenderPipelineState> heavy_pipeline =
        [compiler newRenderPipelineStateWithDescriptor:heavy_desc
                                   compilerTaskOptions:nil
                                                 error:&error];
    Out([NSString stringWithFormat:@"heavy pipeline compiled: %.1f ms %@", Ms(start),
                                   heavy_pipeline ? @"ok" : error.localizedDescription]);

    // Plain pipeline through the Metal 4 compiler, drawn with the older command path.
    auto* plain = [[MTL4RenderPipelineDescriptor alloc] init];
    plain.vertexFunctionDescriptor = Function(render, @"vs");
    plain.fragmentFunctionDescriptor = Function(render, @"fs_direct");
    plain.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA8Unorm;
    start = Clock::now();
    id<MTLRenderPipelineState> plain_pipeline =
        [compiler newRenderPipelineStateWithDescriptor:plain compilerTaskOptions:nil error:&error];
    Out([NSString stringWithFormat:@"plain pipeline: %.1f ms %@", Ms(start),
                                   plain_pipeline ? @"ok" : error.localizedDescription]);
    if (plain_pipeline) {
        ReadPixel(device, plain_pipeline, @"Metal 4 plain");
    }

    // Flexible: compile once with the output left open, then make blend and format variants.
    heavy_desc.colorAttachments[0].pixelFormat = MTLPixelFormatUnspecialized;
    heavy_desc.colorAttachments[0].writeMask = MTLColorWriteMaskUnspecialized;
    heavy_desc.colorAttachments[0].blendingState = MTL4BlendStateUnspecialized;
    start = Clock::now();
    id<MTLRenderPipelineState> flexible =
        [compiler newRenderPipelineStateWithDescriptor:heavy_desc
                                   compilerTaskOptions:nil
                                                 error:&error];
    Out([NSString stringWithFormat:@"heavy flexible pipeline: %.1f ms %@", Ms(start),
                                   flexible ? @"ok" : error.localizedDescription]);
    if (flexible) {
        const MTLBlendFactor factors[] = {MTLBlendFactorOne, MTLBlendFactorSourceAlpha,
                                          MTLBlendFactorOneMinusSourceAlpha, MTLBlendFactorZero,
                                          MTLBlendFactorDestinationColor};
        const MTLPixelFormat formats[] = {MTLPixelFormatRGBA8Unorm, MTLPixelFormatBGRA8Unorm,
                                          MTLPixelFormatRGB10A2Unorm, MTLPixelFormatRGBA16Float};
        double total = 0, first = 0;
        int made = 0;
        for (int i = 0; i < 40; ++i) {
            auto* color = heavy_desc.colorAttachments[0];
            color.pixelFormat = formats[i % 4];
            color.writeMask = (i & 4) ? MTLColorWriteMaskAll : MTLColorWriteMaskRed |
                                                                 MTLColorWriteMaskGreen |
                                                                 MTLColorWriteMaskBlue;
            color.blendingState = (i % 5) ? MTL4BlendStateEnabled : MTL4BlendStateDisabled;
            color.sourceRGBBlendFactor = factors[i % 5];
            color.destinationRGBBlendFactor = factors[(i / 5) % 5];
            start = Clock::now();
            id<MTLRenderPipelineState> variant =
                [compiler newRenderPipelineStateBySpecializationWithDescriptor:heavy_desc
                                                                      pipeline:flexible
                                                                         error:&error];
            const double ms = Ms(start);
            if (!variant) {
                Out([NSString stringWithFormat:@"specialization failed: %@",
                                               error.localizedDescription]);
                break;
            }
            total += ms;
            first = made == 0 ? ms : first;
            ++made;
        }
        if (made) {
            Out([NSString stringWithFormat:@"%d specialized variants: first %.2f ms, average "
                                           @"%.2f ms",
                                           made, first, total / made]);
        }
    }

    // Stitched through the Metal 4 compiler.
    NSArray<NSArray<NSString*>*>* orders = @[
        @[ @"tev_modulate", @"tev_add_clamp" ], @[ @"tev_add_clamp", @"tev_subtract" ],
        @[ @"tev_subtract", @"tev_modulate" ], @[ @"tev_modulate", @"tev_subtract" ]
    ];
    NSArray* piece_functions = @[
        Function(pieces, @"tev_modulate"), Function(pieces, @"tev_add_clamp"),
        Function(pieces, @"tev_subtract")
    ];
    double stitched_total = 0, stitched_first = 0;
    int stitched = 0;
    for (int i = 0; i < 4; ++i) {
        auto* stitched_function = [[MTL4StitchedFunctionDescriptor alloc] init];
        stitched_function.functionGraph = Graph(@"_Z7combineDv4_fS_S_", orders[i][0], orders[i][1]);
        stitched_function.functionDescriptors = piece_functions;
        auto* linking = [[MTL4StaticLinkingDescriptor alloc] init];
        linking.privateFunctionDescriptors = @[ stitched_function ];
        auto* desc = [[MTL4RenderPipelineDescriptor alloc] init];
        desc.vertexFunctionDescriptor = Function(render, @"vs");
        desc.fragmentFunctionDescriptor = Function(linked, @"fs_linked");
        desc.fragmentStaticLinkingDescriptor = linking;
        desc.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA8Unorm;
        start = Clock::now();
        id<MTLRenderPipelineState> pipeline =
            [compiler newRenderPipelineStateWithDescriptor:desc compilerTaskOptions:nil
                                                     error:&error];
        const double ms = Ms(start);
        if (!pipeline) {
            Out([NSString stringWithFormat:@"Metal 4 stitched pipeline failed: %@",
                                           error.localizedDescription]);
            break;
        }
        if (i == 0) {
            stitched_first = ms;
            ReadPixel(device, pipeline, @"Metal 4 stitched");
        }
        stitched_total += ms;
        ++stitched;
    }
    if (stitched) {
        Out([NSString stringWithFormat:@"%d Metal 4 stitched pipelines (all different): first "
                                       @"%.2f ms, average %.2f ms",
                                       stitched, stitched_first, stitched_total / stitched]);
    }

    // Save what was compiled: the archive for the next start, and the script an offline
    // compile (metal-tt) would take.
    start = Clock::now();
    const bool saved = [serializer serializeAsArchiveAndFlushToURL:archive_url error:&error];
    Out([NSString stringWithFormat:@"archive saved: %@ (%.1f ms)",
                                   saved ? @"ok" : error.localizedDescription, Ms(start)]);
    NSData* script = [serializer serializeAsPipelinesScriptWithError:&error];
    if (script) {
        [script writeToFile:[folder stringByAppendingPathComponent:@"metal_probe_pipelines.json"]
                 atomically:YES];
    }
    Out([NSString stringWithFormat:@"pipelines script: %@",
                                   script ? [NSString stringWithFormat:@"%lu bytes",
                                                                       script.length]
                                          : error.localizedDescription]);
}

} // namespace

std::string RunMetalProbe(const std::string& folder) {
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
    ProbeMetal4(device, @(folder.c_str()));
    return g_out;
}

#ifdef METAL_PROBE_MAIN
int main() {
    @autoreleasepool {
        std::fputs(RunMetalProbe(NSTemporaryDirectory().fileSystemRepresentation).c_str(), stdout);
    }
    return 0;
}
#endif
