// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

// Test only: with HONEYBEE_MINI_TEST=1, how long every way to have a shader for a draw takes, to
// make it and to draw with it. Writes mini_test.txt into the log folder.

#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <UIKit/UIKit.h>
#include <algorithm>
#include <array>
#include <chrono>
#include <cstdlib>
#include <map>
#include <string>
#include <vector>
#include <fmt/format.h>
#include <os/proc.h>
#include "video_core/renderer_metal/mini_test.h"

namespace {

using namespace Metal;
using Pica::Shader::Generator::FSUniformData;
using Pica::Shader::Generator::GLSL::UberFSConfigData;
using Pica::Shader::Generator::MSL::UberDraw;
using Pica::Shader::Generator::MSL::UberStage;
namespace Binding = Pica::Shader::Generator::MSL::Binding;
namespace Pollen = MiniTest::Pollen;

constexpr int Width = 2400;
constexpr int Height = 4000;
constexpr int Layers = 4;
constexpr int Rounds = 9;
constexpr int Rows = 512; ///< Compared
constexpr MTLRenderStages FragmentStage = MTLRenderStageFragment;

using Clock = std::chrono::steady_clock;
double Ms(Clock::time_point start) {
    return std::chrono::duration<double, std::milli>(Clock::now() - start).count();
}

/// Says on the screen what is being tested.
void ShowStage(const std::string& stage) {
    NSString* text = @(("  Pollen test: " + stage + "  ").c_str());
    dispatch_async(dispatch_get_main_queue(), ^{
      static UILabel* label;
      if (!label) {
          for (UIScene* scene in UIApplication.sharedApplication.connectedScenes) {
              UIWindowScene* const windows = [scene isKindOfClass:UIWindowScene.class]
                                                 ? static_cast<UIWindowScene*>(scene)
                                                 : nil;
              UIWindow* window = windows.windows.firstObject;
              if (!window) {
                  continue;
              }
              label = [UILabel new];
              label.font = [UIFont systemFontOfSize:20 weight:UIFontWeightSemibold];
              label.textColor = UIColor.whiteColor;
              label.backgroundColor = [UIColor.blackColor colorWithAlphaComponent:0.75];
              label.layer.zPosition = 1000;
              [window addSubview:label];
              break;
          }
      }
      label.text = text;
      [label sizeToFit];
      label.center = CGPointMake(CGRectGetMidX(label.superview.bounds),
                                 CGRectGetMaxY(label.superview.bounds) - 60);
    });
}

class MiniTester {
public:
    explicit MiniTester(NSString* path_) : path{path_} {}

    void Run() {
        device = MTLCreateSystemDefaultDevice();
        queue = [device newCommandQueue];
        Out(fmt::format("{}, Metal 4 {}, free memory {} MB", device.name.UTF8String,
                        [device supportsFamily:MTLGPUFamilyMetal4], FreeMemory()));
        vertex_library = Load("mini_vertex");
        NSError* error = nil;
        compiler = [device newCompilerWithDescriptor:[MTL4CompilerDescriptor new] error:&error];
        if (!vertex_library || !compiler) {
            Out("no compiler: " + Text(error));
            return;
        }
        MakeResources();
        ShowStage("making single shaders");
        PrepareCases();
        MakeSingles();
        ShowStage("making blocks");
        MakeBlocks();
        ShowStage("linking the blocks");
        LinkBlocks();
        ShowStage("drawing");
        Draw();
        ShowStage("done");
        Out("done");
    }

private:
    /// A way to draw a case
    struct Way {
        std::string name;
        id<MTLRenderPipelineState> state;
        id<MTLVisibleFunctionTable> table = nil;
        Pollen::BlockCalls calls = {}; ///< If it has a table
    };
    struct CaseData {
        MiniTest::Case draw;
        Pollen::Mini mini;
        Pollen::Finish finish;
        Pollen::StepNumbers numbers;
        UberFSConfigData config;
        UberDraw uber_draw;  ///< For the ubershader and the draw's own
        UberDraw mini_draw;  ///< With the mini shader's numbers
        std::string lights;
        std::vector<Way> ways;
    };

    void Out(const std::string& line) {
        text += line + "\n";
        [@(text.c_str()) writeToFile:path
                          atomically:YES
                            encoding:NSUTF8StringEncoding
                               error:nil];
    }

    static std::size_t FreeMemory() {
        return os_proc_available_memory() / (1024 * 1024);
    }

    static std::string Text(NSError* error) {
        return error ? std::string{error.localizedDescription.UTF8String}.substr(0, 600) : "?";
    }

    static NSString* PathOf(const std::string& file) {
        return [[[NSBundle mainBundle].resourcePath stringByAppendingPathComponent:@"metal"]
            stringByAppendingPathComponent:@(file.c_str())];
    }

    id<MTLLibrary> Load(const std::string& name) {
        NSError* error = nil;
        NSURL* url = [NSURL fileURLWithPath:PathOf(name + ".metallib")];
        id<MTLLibrary> library = [device newLibraryWithURL:url error:&error];
        if (!library) {
            Out(name + " didn't load: " + Text(error));
        }
        return library;
    }

    static MTL4LibraryFunctionDescriptor* Named(id<MTLLibrary> library, NSString* name) {
        MTL4LibraryFunctionDescriptor* desc = [MTL4LibraryFunctionDescriptor new];
        desc.library = library;
        desc.name = name;
        return desc;
    }

    /// A pipeline's description, with what the draws' blending decides left open
    MTL4RenderPipelineDescriptor* Describe(MTL4FunctionDescriptor* fragment) {
        MTL4RenderPipelineDescriptor* desc = [MTL4RenderPipelineDescriptor new];
        desc.vertexFunctionDescriptor = Named(vertex_library, @"vs_mini");
        desc.fragmentFunctionDescriptor = fragment;
        MTL4RenderPipelineColorAttachmentDescriptor* color = desc.colorAttachments[0];
        color.pixelFormat = MTLPixelFormatUnspecialized;
        color.writeMask = MTLColorWriteMaskUnspecialized;
        color.blendingState = MTL4BlendStateUnspecialized;
        return desc;
    }

    static void SetOutput(MTL4RenderPipelineDescriptor* desc) {
        MTL4RenderPipelineColorAttachmentDescriptor* color = desc.colorAttachments[0];
        color.pixelFormat = MTLPixelFormatRGBA8Unorm;
        color.writeMask = MTLColorWriteMaskAll;
        color.blendingState = MTL4BlendStateEnabled;
        color.sourceRGBBlendFactor = MTLBlendFactorSourceAlpha;
        color.destinationRGBBlendFactor = MTLBlendFactorOneMinusSourceAlpha;
    }

    /// Finishes an open pipeline for the draws' output.
    id<MTLRenderPipelineState> Specialize(MTL4RenderPipelineDescriptor* desc,
                                          id<MTLRenderPipelineState> open, const std::string& what,
                                          double& ms) {
        if (!open) {
            return nil;
        }
        SetOutput(desc);
        NSError* error = nil;
        const auto start = Clock::now();
        id<MTLRenderPipelineState> state =
            [compiler newRenderPipelineStateBySpecializationWithDescriptor:desc
                                                                  pipeline:open
                                                                     error:&error];
        ms = Ms(start);
        if (!state) {
            Out(what + ", finished: " + Text(error));
        }
        return state;
    }

    /// Makes an open pipeline, then the draws' from it.
    id<MTLRenderPipelineState> Make(MTL4RenderPipelineDescriptor* desc, const std::string& what,
                                    double before = 0.0) {
        NSError* error = nil;
        const auto start = Clock::now();
        id<MTLRenderPipelineState> open = [compiler newRenderPipelineStateWithDescriptor:desc
                                                                     compilerTaskOptions:nil
                                                                                   error:&error];
        const double made = Ms(start);
        if (!open) {
            Out(what + ": " + Text(error));
            return nil;
        }
        double finished = 0.0;
        id<MTLRenderPipelineState> state = Specialize(desc, open, what, finished);
        Out(fmt::format("  {:<16} {:6.1f} ms: before the pipeline {:.1f}, pipeline {:.1f}, for the "
                        "output {:.1f}",
                        what, before + made + finished, before, made, finished));
        return state;
    }

    void PrepareCases() {
        uniforms = MiniTest::LightUniforms();
        // (Zeros would end each light early.)
        auto* const entries = static_cast<float*>(tables.contents);
        for (int i = 0; i < 24 * 256; ++i) {
            entries[i * 2] = 0.3f + 0.5f * static_cast<float>(i % 256) / 256.0f;
            entries[i * 2 + 1] = 0.5f / 256.0f;
        }
        for (const MiniTest::Case& draw : MiniTest::Cases()) {
            CaseData data{.draw = draw,
                          .mini = Pollen::Find(draw.config),
                          .finish = MiniTest::FinishOf(draw),
                          .config = draw.config};
            const auto numbers = Pollen::Numbers(data.mini, draw.config, uniforms);
            if (!numbers) {
                Out(draw.name + ": no numbers");
                continue;
            }
            data.numbers = *numbers;
            data.uber_draw = Pica::Shader::Generator::MSL::PrepareUberDraw(data.config, uniforms);
            data.mini_draw = data.uber_draw;
            data.mini_draw.stages = numbers->stages;
            if (data.finish.lit) {
                const u32 lights = Pollen::FindLights(data.config, data.uber_draw);
                data.lights = Pollen::LightName(Pollen::LightKinds()[lights]);
                data.config.light[3][3] = static_cast<s32>(lights);
            }
            cases.push_back(std::move(data));
        }
    }

    /// Everything that's made for one draw
    void MakeSingles() {
        id<MTLLibrary> pieces = Load("mini_pieces");
        id<MTLLibrary> lights = Load("mini_lights");
        id<MTLLibrary> fixed = Load("mini_fixed");
        block_library = Load("mini_blocks");
        // The first pipeline also starts the compiler.
        for (const bool first : {true, false}) {
            for (std::size_t i = 0; i < cases.size(); ++i) {
                CaseData& data = cases[i];
                const auto library = [&](const char* kind) {
                    return Load(fmt::format("mini_{}_{}", kind, i));
                };
                if (first) {
                    Make(Describe(Named(library("uber"), @"fs_uber")), "(warming up)");
                    break;
                }
                Out(fmt::format("{}: {} {}", data.draw.name, data.finish.Name(),
                                data.mini.Name()));
                const auto add = [&](const std::string& name, id<MTLRenderPipelineState> state) {
                    if (state) {
                        data.ways.push_back({name, state});
                    }
                };
                add("ready", Make(Describe(Named(library("exact"),
                                                 @(data.mini.Name().c_str()))),
                                  "ready"));
                add("ubershader", Make(Describe(Named(library("uber"), @"fs_uber")), "ubershader"));
                MTL4RenderPipelineDescriptor* own = DescribeOwn(library("own"), data.draw.config);
                add("own", Make(own, "own"));
                id<MTLLibrary> frame = CompileFrame(data.draw);
                double ms = 0.0;
                if (id<MTLLibrary> joined = Join(pieces, lights, nil, data, ms)) {
                    add("joined", Make(DescribeJoined(frame, joined), "joined", ms));
                }
                if (id<MTLLibrary> joined = Join(pieces, lights, nil, data, ms, true)) {
                    add("joined blocks", Make(DescribeJoined(frame, joined), "joined blocks", ms));
                }
                if (id<MTLLibrary> joined = Join(pieces, lights, fixed, data, ms)) {
                    add("joined, fixed", Make(DescribeJoined(frame, joined), "joined, fixed", ms));
                }
            }
        }
    }

    id<MTLLibrary> CompileFrame(const MiniTest::Case& draw) {
        MTLCompileOptions* options = [MTLCompileOptions new];
        options.languageVersion = MTLLanguageVersion3_2;
        options.mathMode = MTLMathModeSafe;
        options.preserveInvariance = YES;
        options.allowReferencingUndefinedSymbols = YES;
        NSError* error = nil;
        id<MTLLibrary> library =
            [device newLibraryWithSource:@(MiniTest::FrameOf(draw).c_str())
                                 options:options
                                   error:&error];
        if (!library) {
            Out("a frame: " + Text(error));
        }
        return library;
    }

    /// The draw's own shader: every setting is a constant.
    MTL4RenderPipelineDescriptor* DescribeOwn(id<MTLLibrary> library,
                                              const UberFSConfigData& config) {
        MTLFunctionConstantValues* values = [MTLFunctionConstantValues new];
        [values setConstantValues:&config
                             type:MTLDataTypeUInt
                        withRange:NSMakeRange(0, sizeof(config) / sizeof(u32))];
        MTL4SpecializedFunctionDescriptor* desc = [MTL4SpecializedFunctionDescriptor new];
        desc.functionDescriptor = Named(library, @"fs_uber");
        desc.constantValues = values;
        return Describe(desc);
    }

    MTL4RenderPipelineDescriptor* DescribeJoined(id<MTLLibrary> frame, id<MTLLibrary> joined) {
        MTL4RenderPipelineDescriptor* desc = Describe(Named(frame, @"fs_uber"));
        NSMutableArray<MTL4FunctionDescriptor*>* functions = [NSMutableArray array];
        for (NSString* name in joined.functionNames) {
            [functions addObject:Named(joined, name)];
        }
        MTL4StaticLinkingDescriptor* linking = [MTL4StaticLinkingDescriptor new];
        linking.privateFunctionDescriptors = functions;
        desc.fragmentStaticLinkingDescriptor = linking;
        return desc;
    }

    /// Which pieces a mini shader takes if they have their numbers in them
    /// @param constants Each piece's vectors, nothing for those without
    static Pollen::Wiring WireFixed(const CaseData& data,
                                    std::vector<std::vector<std::array<f32, 4>>>& constants) {
        using Pollen::Wiring;
        Wiring out;
        const auto add = [&](std::string piece, std::vector<u32> inputs,
                             std::vector<std::array<f32, 4>> numbers = {}) {
            out.nodes.push_back({std::move(piece), std::move(inputs)});
            constants.push_back(std::move(numbers));
            return static_cast<u32>(Wiring::NumInputs + out.nodes.size() - 1);
        };
        u32 previous = Wiring::Zero;
        u32 buffer = Wiring::Zero;
        u32 next_buffer = Wiring::FirstBuffer;
        for (u32 at = 0, slot = 0; at < data.mini.count; ++at) {
            const Pollen::Step& step = data.mini.steps[at];
            const UberStage& stage = data.numbers.stages[at];
            std::vector<std::array<f32, 4>> numbers = {stage.start, stage.x,  stage.y,
                                                       stage.z,     stage.w,  stage.xy,
                                                       stage.xz,    stage.yz, stage.scale,
                                                       stage.shift};
            std::vector<u32> inputs;
            for (u32 source = 0; source < Pollen::NumSources; ++source) {
                const u32 times = step.wide ? step.slots[source] : step.sources >> source & 1;
                for (u32 k = 0; k < times; ++k) {
                    inputs.push_back(source == Pollen::Buffer     ? buffer
                                     : source == Pollen::Previous ? previous
                                                                  : Wiring::FirstSource + source);
                    if (step.wide) {
                        const Pollen::WideSlot& read = data.numbers.slots[slot++];
                        numbers.insert(numbers.end(),
                                       {read.color_part, read.alpha_part, read.uv, read.w});
                    }
                }
            }
            const std::size_t count = inputs.size();
            const bool wide = step.wide && count != 0;
            previous = add(fmt::format("fixed_{}{}", wide ? "wide_" : "", count),
                           std::move(inputs), std::move(numbers));
            const u32 saved = data.mini.delayed ? next_buffer : buffer;
            const bool color = (stage.how[0] & 0x4000) != 0;
            const bool alpha = (stage.how[0] & 0x8000) != 0;
            const u32 now = color && alpha ? previous
                            : color        ? add("fixed_rgb", {previous, saved})
                            : alpha        ? add("fixed_alpha", {previous, saved})
                                           : saved;
            buffer = data.mini.delayed ? next_buffer : now;
            next_buffer = now;
        }
        std::vector<u32> all = {previous};
        for (u32 input = 0; input < Wiring::NumInputs; ++input) {
            all.push_back(input);
        }
        add("piece_result", std::move(all));
        return out;
    }

    /// Joins a mini shader's steps (Pollen::Wire), or with a library for that, fixed ones.
    /// @param ms How long that took
    /// @param from_blocks From big and small blocks (Pollen::WireBlocks)
    id<MTLLibrary> Join(id<MTLLibrary> pieces, id<MTLLibrary> light_pieces, id<MTLLibrary> fixed,
                        const CaseData& data, double& ms, bool from_blocks = false) {
        const auto start = Clock::now();
        const auto inputs = [](NSUInteger count) {
            NSMutableArray<id<MTLFunctionStitchingNode>>* nodes = [NSMutableArray array];
            for (NSUInteger i = 0; i < count; ++i) {
                [nodes addObject:[[MTLFunctionStitchingInputNode alloc] initWithArgumentIndex:i]];
            }
            return nodes;
        };
        std::vector<std::vector<std::array<f32, 4>>> constants;
        const Pollen::Wiring wiring = fixed         ? WireFixed(data, constants)
                                      : from_blocks ? *Pollen::WireBlocks(data.mini)
                                                    : Pollen::Wire(data.mini);
        id<MTLLibrary> block_parts = block_library;
        constants.resize(wiring.nodes.size());
        // The pieces, those with numbers each on its own thread
        std::vector<id<MTLFunction>> made(wiring.nodes.size());
        std::vector<NSError*> errors(wiring.nodes.size());
        auto* const all_made = &made;
        auto* const all_errors = &errors;
        const auto* const all_constants = &constants;
        const auto* const nodes = &wiring.nodes;
        dispatch_apply(made.size(), dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0),
                       ^(std::size_t i) {
                         NSString* name = @((*nodes)[i].piece.c_str());
                         const auto& numbers = (*all_constants)[i];
                         if (numbers.empty()) {
                             const bool is_block = [name hasPrefix:@"block"];
                             (*all_made)[i] = [(fixed      ? fixed
                                                : is_block ? block_parts
                                                           : pieces) newFunctionWithName:name];
                             return;
                         }
                         MTLFunctionConstantValues* values = [MTLFunctionConstantValues new];
                         [values setConstantValues:numbers.data()
                                              type:MTLDataTypeFloat4
                                         withRange:NSMakeRange(0, numbers.size())];
                         MTLFunctionDescriptor* desc = [MTLFunctionDescriptor functionDescriptor];
                         desc.name = name;
                         desc.specializedName = [name stringByAppendingFormat:@"_at_%zu", i];
                         desc.constantValues = values;
                         NSError* error = nil;
                         (*all_made)[i] = [fixed newFunctionWithDescriptor:desc error:&error];
                         (*all_errors)[i] = error;
                       });
        const double pieces_ms = Ms(start);
        NSMutableArray<id<MTLFunctionStitchingNode>>* all = inputs(Pollen::Wiring::NumInputs);
        NSMutableArray<MTLFunctionStitchingFunctionNode*>* steps = [NSMutableArray array];
        NSMutableDictionary<NSString*, id<MTLFunction>>* functions =
            [NSMutableDictionary dictionary];
        for (std::size_t i = 0; i < wiring.nodes.size(); ++i) {
            if (!made[i]) {
                Out(wiring.nodes[i].piece + ": " + Text(errors[i]));
                return nil;
            }
            NSMutableArray<id<MTLFunctionStitchingNode>>* arguments = [NSMutableArray array];
            for (const u32 input : wiring.nodes[i].inputs) {
                [arguments addObject:all[input]];
            }
            NSString* name = made[i].name;
            MTLFunctionStitchingFunctionNode* node =
                [[MTLFunctionStitchingFunctionNode alloc] initWithName:name
                                                             arguments:arguments
                                                   controlDependencies:@[]];
            [all addObject:node];
            [steps addObject:node];
            functions[name] = made[i];
        }
        NSMutableArray<MTLFunctionStitchingGraph*>* graphs = [NSMutableArray array];
        MTLFunctionStitchingFunctionNode* last = steps.lastObject;
        [steps removeLastObject];
        [graphs addObject:[[MTLFunctionStitchingGraph alloc]
                              initWithFunctionName:@(Pollen::LinkedSteps)
                                             nodes:steps
                                        outputNode:last
                                        attributes:@[]]];
        if (!data.lights.empty()) {
            NSString* name = @(data.lights.c_str());
            functions[name] = [light_pieces newFunctionWithName:name];
            constexpr NSUInteger NumLightInputs = 8;
            MTLFunctionStitchingFunctionNode* node =
                [[MTLFunctionStitchingFunctionNode alloc] initWithName:name
                                                             arguments:inputs(NumLightInputs)
                                                   controlDependencies:@[]];
            [graphs addObject:[[MTLFunctionStitchingGraph alloc]
                                  initWithFunctionName:@(Pollen::LinkedLights)
                                                 nodes:@[]
                                            outputNode:node
                                            attributes:@[]]];
        }
        MTLStitchedLibraryDescriptor* desc = [MTLStitchedLibraryDescriptor new];
        desc.functionGraphs = graphs;
        desc.functions = functions.allValues;
        NSError* error = nil;
        id<MTLLibrary> library = [device newLibraryWithStitchedDescriptor:desc error:&error];
        ms = Ms(start);
        if (!library) {
            Out("joining: " + Text(error));
            return nil;
        }
        if (fixed) {
            Out(fmt::format("  (numbers put into {} pieces in {:.1f} ms, joined in {:.1f})",
                            made.size(), pieces_ms, ms - pieces_ms));
        }
        return library;
    }

    /// Every block the cases call
    void MakeBlocks() {
        std::vector<double> times;
        for (const Pollen::Mini& block : MiniTest::CalledBlocks()) {
            MTL4BinaryFunctionDescriptor* desc = [MTL4BinaryFunctionDescriptor new];
            desc.name = @(Pollen::BlockName(block).c_str());
            desc.functionDescriptor = Named(block_library, desc.name);
            NSError* error = nil;
            const auto start = Clock::now();
            id<MTL4BinaryFunction> made = [compiler newBinaryFunctionWithDescriptor:desc
                                                                compilerTaskOptions:nil
                                                                              error:&error];
            times.push_back(Ms(start));
            if (!made) {
                Out(Pollen::BlockName(block) + ": " + Text(error));
                continue;
            }
            blocks.emplace(block, made);
        }
        std::sort(times.begin(), times.end());
        Out(fmt::format("{} blocks: {:.2f} ms each ({:.2f} to {:.2f})", times.size(),
                        times[times.size() / 2], times.front(), times.back()));
    }

    /// Adds a pipeline that calls blocks.
    /// @param fixed It's only for as many calls as the case has.
    void LinkWay(CaseData& data, id<MTLLibrary> library, bool small_only, bool fixed) {
        const auto calls = MiniTest::CallsOf(data.mini, small_only);
        const std::string name =
            fmt::format("{} calls{}", calls.count, fixed ? ", no more" : "");
        // Its own blocks are the only ones in its table.
        Way way{.name = name, .calls = calls};
        NSMutableArray<id<MTL4BinaryFunction>>* functions = [NSMutableArray array];
        std::vector<u32> places;
        for (u32 i = 0; i < calls.count; ++i) {
            const u32 block = calls.calls[i].block;
            const auto place = std::ranges::find(places, block);
            way.calls.calls[i].block = static_cast<u32>(place - places.begin());
            if (place == places.end()) {
                const auto it = blocks.find(Pollen::Blocks()[block]);
                if (it == blocks.end()) {
                    Out(name + ": a block is missing");
                    return;
                }
                places.push_back(block);
                [functions addObject:it->second];
            }
        }
        MTLFunctionConstantValues* values = [MTLFunctionConstantValues new];
        if (fixed) {
            [values setConstantValue:&calls.count type:MTLDataTypeUInt atIndex:0];
        }
        MTL4SpecializedFunctionDescriptor* special = [MTL4SpecializedFunctionDescriptor new];
        special.functionDescriptor = Named(library, @"fs_uber");
        special.constantValues = values;
        MTL4RenderPipelineDescriptor* desc = Describe(special);
        desc.supportFragmentBinaryLinking = YES;
        MTL4RenderPipelineDynamicLinkingDescriptor* linking =
            [MTL4RenderPipelineDynamicLinkingDescriptor new];
        linking.fragmentLinkingDescriptor.maxCallStackDepth = 1;
        linking.fragmentLinkingDescriptor.binaryLinkedFunctions = functions;
        NSError* error = nil;
        auto start = Clock::now();
        id<MTLRenderPipelineState> open = [compiler newRenderPipelineStateWithDescriptor:desc
                                                                dynamicLinkingDescriptor:linking
                                                                     compilerTaskOptions:nil
                                                                                   error:&error];
        const double made = Ms(start);
        if (!open) {
            Out(name + ": " + Text(error));
            return;
        }
        double finished = 0.0;
        way.state = Specialize(desc, open, name, finished);
        if (!way.state) {
            return;
        }
        start = Clock::now();
        MTLVisibleFunctionTableDescriptor* size = [MTLVisibleFunctionTableDescriptor new];
        size.functionCount = functions.count;
        way.table = [way.state newVisibleFunctionTableWithDescriptor:size stage:FragmentStage];
        for (NSUInteger i = 0; i < functions.count; ++i) {
            [way.table setFunction:[way.state functionHandleWithBinaryFunction:functions[i]
                                                                         stage:FragmentStage]
                           atIndex:i];
        }
        Out(fmt::format("  {:<26} pipeline {:.1f} ms, for the output {:.1f}, table {:.2f}", name,
                        made, finished, Ms(start)));
        data.ways.push_back(way);
    }

    void LinkBlocks() {
        for (std::size_t i = 0; i < cases.size(); ++i) {
            CaseData& data = cases[i];
            Out(data.draw.name);
            id<MTLLibrary> library = Load(fmt::format("mini_caller_{}", i));
            for (const bool fixed : {false, true}) {
                LinkWay(data, library, false, fixed);
            }
            if (MiniTest::CallsOf(data.mini, true).count !=
                MiniTest::CallsOf(data.mini, false).count) {
                LinkWay(data, library, true, false);
            }
        }
    }

    void MakeResources() {
        MTLTextureDescriptor* desc =
            [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
                                                               width:Width
                                                              height:Height
                                                           mipmapped:NO];
        desc.usage = MTLTextureUsageRenderTarget;
        desc.storageMode = MTLStorageModePrivate;
        target = [device newTextureWithDescriptor:desc];
        desc.width = desc.height = 256;
        desc.usage = MTLTextureUsageShaderRead;
        desc.storageMode = MTLStorageModeShared;
        u32 random = 5;
        for (auto& image : images) {
            image = [device newTextureWithDescriptor:desc];
            std::vector<u32> pixels(256 * 256);
            for (u32& pixel : pixels) {
                random = random * 1664525u + 1013904223u;
                pixel = random ^ (random >> 15);
            }
            [image replaceRegion:MTLRegionMake2D(0, 0, 256, 256)
                     mipmapLevel:0
                       withBytes:pixels.data()
                     bytesPerRow:1024];
        }
        MTLSamplerDescriptor* smooth = [MTLSamplerDescriptor new];
        smooth.minFilter = smooth.magFilter = MTLSamplerMinMagFilterLinear;
        smooth.sAddressMode = smooth.tAddressMode = MTLSamplerAddressModeRepeat;
        sampler = [device newSamplerStateWithDescriptor:smooth];
        tables = [device newBufferWithLength:65536 options:MTLResourceStorageModeShared];
        back = [device newBufferWithLength:Width * Rows * 4 options:MTLResourceStorageModeShared];
    }

    /// @param out The picture's first rows, instead of the time for all layers
    double DrawWay(const CaseData& data, const Way& way, std::vector<u8>* out) {
        @autoreleasepool {
            id<MTLCommandBuffer> commands = [queue commandBuffer];
            MTLRenderPassDescriptor* pass = [MTLRenderPassDescriptor renderPassDescriptor];
            pass.colorAttachments[0].texture = target;
            pass.colorAttachments[0].loadAction = MTLLoadActionClear;
            pass.colorAttachments[0].storeAction = MTLStoreActionStore;
            id<MTLRenderCommandEncoder> encoder =
                [commands renderCommandEncoderWithDescriptor:pass];
            [encoder setRenderPipelineState:way.state];
            [encoder setFragmentBytes:&uniforms
                               length:sizeof(uniforms)
                              atIndex:Binding::FSUniforms];
            for (const unsigned at : {Binding::LutLF, Binding::LutRG, Binding::LutRGBA}) {
                [encoder setFragmentBuffer:tables offset:0 atIndex:at];
            }
            const bool whole = way.name == "ubershader" || way.name == "own";
            const UberDraw& numbers = whole ? data.uber_draw : data.mini_draw;
            [encoder setFragmentBytes:&data.config
                               length:sizeof(data.config)
                              atIndex:Binding::UberConfig];
            [encoder setFragmentBytes:&numbers length:sizeof(numbers) atIndex:Binding::UberDraw];
            std::vector<Pollen::WideSlot> slots = data.numbers.slots;
            slots.resize(std::max<std::size_t>(slots.size(), 1));
            [encoder setFragmentBytes:slots.data()
                               length:slots.size() * sizeof(slots[0])
                              atIndex:Binding::WideSlots];
            if (way.table) {
                [encoder setFragmentBytes:&way.calls
                                   length:sizeof(way.calls)
                                  atIndex:Binding::BlockCalls];
                [encoder setFragmentVisibleFunctionTable:way.table atBufferIndex:Binding::Blocks];
            }
            for (NSUInteger i = 0; i < images.size(); ++i) {
                [encoder setFragmentTexture:images[i] atIndex:i];
                [encoder setFragmentSamplerState:sampler atIndex:i];
            }
            // (All blend: else the GPU would only draw the last layer.)
            const int layers = out ? 1 : Layers;
            for (int i = 0; i < layers; ++i) {
                [encoder drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
            }
            [encoder endEncoding];
            if (out) {
                id<MTLBlitCommandEncoder> copy = [commands blitCommandEncoder];
                [copy copyFromTexture:target
                                 sourceSlice:0
                                 sourceLevel:0
                                sourceOrigin:MTLOriginMake(0, 0, 0)
                                  sourceSize:MTLSizeMake(Width, Rows, 1)
                                    toBuffer:back
                           destinationOffset:0
                      destinationBytesPerRow:Width * 4
                    destinationBytesPerImage:0];
                [copy endEncoding];
            }
            [commands commit];
            [commands waitUntilCompleted];
            if (commands.status == MTLCommandBufferStatusError) {
                Out(way.name + " failed: " + Text(commands.error));
                return -1.0;
            }
            if (out) {
                const u8* bytes = static_cast<const u8*>(back.contents);
                out->assign(bytes, bytes + back.length);
            }
            return (commands.GPUEndTime - commands.GPUStartTime) * 1000.0;
        }
    }

    void Draw() {
        Out(fmt::format("GPU ms for {} layers of {}x{}, the middle of {}", Layers, Width, Height,
                        Rounds));
        for (const CaseData& data : cases) {
            std::vector<std::vector<double>> times(data.ways.size());
            for (int round = -1; round < Rounds; ++round) {
                for (std::size_t w = 0; w < data.ways.size(); ++w) {
                    const double ms = DrawWay(data, data.ways[w], nullptr);
                    if (round >= 0 && ms >= 0.0) {
                        times[w].push_back(ms);
                    }
                }
            }
            std::vector<u8> first;
            for (std::size_t w = 0; w < data.ways.size(); ++w) {
                std::vector<u8> picture;
                auto& t = times[w];
                if (DrawWay(data, data.ways[w], &picture) < 0.0 || t.empty()) {
                    continue;
                }
                std::sort(t.begin(), t.end());
                if (first.empty()) {
                    first = picture;
                    const std::size_t middle = (Rows / 2 * Width + Width / 2) * 4;
                    Out(fmt::format("{}: a pixel is {} {} {}", data.draw.name, first[middle],
                                    first[middle + 1], first[middle + 2]));
                }
                std::size_t differ = 0;
                int most = 0;
                for (std::size_t k = 0; k < first.size(); ++k) {
                    const int off = std::abs(int{first[k]} - int{picture[k]});
                    differ += off != 0;
                    most = std::max(most, off);
                }
                Out(fmt::format("  {:<24} {:6.2f}  ({:.2f} to {:.2f}), {} values differ, by up to "
                                "{}",
                                data.ways[w].name, t[t.size() / 2], t.front(), t.back(), differ,
                                most));
            }
        }
    }

    NSString* path;
    std::string text;
    id<MTLDevice> device;
    id<MTLCommandQueue> queue;
    id<MTL4Compiler> compiler;
    id<MTLLibrary> vertex_library;
    id<MTLLibrary> block_library;
    std::map<Pollen::Mini, id<MTL4BinaryFunction>> blocks;
    std::vector<CaseData> cases;
    id<MTLTexture> target;
    std::array<id<MTLTexture>, 3> images;
    id<MTLSamplerState> sampler;
    id<MTLBuffer> tables;
    id<MTLBuffer> back;
    FSUniformData uniforms{};
};

} // Anonymous namespace

void StartMiniTest(NSString* folder) {
    const char* const value = std::getenv("HONEYBEE_MINI_TEST");
    if (!value || *value != '1') {
        return;
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC),
                   dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
                     MiniTester{[folder stringByAppendingPathComponent:@"mini_test.txt"]}.Run();
                   });
}
