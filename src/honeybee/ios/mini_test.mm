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
#include <atomic>
#include <chrono>
#include <cstdlib>
#include <memory>
#include <optional>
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
        ShowStage("making 9865 blocks");
        MakeBlocks();
        ShowStage("linking the blocks");
        LinkBlocks();
        ShowStage("saving the blocks");
        SaveBlocks();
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
        std::vector<u32> places = {}; ///< Where its table has the case's blocks, if not all
        bool small_only = false;      ///< Only single steps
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
                id<MTLLibrary> frame = library("frame");
                double ms = 0.0;
                if (id<MTLLibrary> joined = Join(pieces, lights, nil, data, ms)) {
                    add("joined", Make(DescribeJoined(frame, joined), "joined", ms));
                }
                if (id<MTLLibrary> joined = Join(pieces, lights, fixed, data, ms)) {
                    add("joined, fixed", Make(DescribeJoined(frame, joined), "joined, fixed", ms));
                }
            }
        }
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
    id<MTLLibrary> Join(id<MTLLibrary> pieces, id<MTLLibrary> light_pieces, id<MTLLibrary> fixed,
                        const CaseData& data, double& ms) {
        const auto start = Clock::now();
        const auto inputs = [](NSUInteger count) {
            NSMutableArray<id<MTLFunctionStitchingNode>>* nodes = [NSMutableArray array];
            for (NSUInteger i = 0; i < count; ++i) {
                [nodes addObject:[[MTLFunctionStitchingInputNode alloc] initWithArgumentIndex:i]];
            }
            return nodes;
        };
        std::vector<std::vector<std::array<f32, 4>>> constants;
        const Pollen::Wiring wiring =
            fixed ? WireFixed(data, constants) : Pollen::Wire(data.mini);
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
                             (*all_made)[i] = [(fixed ? fixed : pieces) newFunctionWithName:name];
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

    MTL4BinaryFunctionDescriptor* DescribeBlock(std::size_t i) {
        MTL4BinaryFunctionDescriptor* desc = [MTL4BinaryFunctionDescriptor new];
        desc.name = @(Pollen::BlockName(Pollen::Blocks()[i]).c_str());
        desc.functionDescriptor =
            Named(block_libraries[i / MiniTest::BlocksPerLibrary()], desc.name);
        return desc;
    }

    /// Every block, on all threads
    void MakeBlocks() {
        const auto start = Clock::now();
        for (u32 i = 0; i < MiniTest::NumBlockLibraries; ++i) {
            id<MTLLibrary> library = Load(fmt::format("mini_blocks_{}", i));
            if (!library) {
                return;
            }
            block_libraries.push_back(library);
        }
        Out(fmt::format("the blocks' libraries loaded in {:.1f} ms", Ms(start)));
        // What Metal writes about them, for the build to finish them with the next time
        MTL4PipelineDataSetSerializerDescriptor* what =
            [MTL4PipelineDataSetSerializerDescriptor new];
        what.configuration = MTL4PipelineDataSetSerializerConfigurationCaptureDescriptors;
        few_script = [device newPipelineDataSetSerializerWithDescriptor:what];
        what.configuration = MTL4PipelineDataSetSerializerConfigurationCaptureBinaries;
        all_binaries = [device newPipelineDataSetSerializerWithDescriptor:what];
        NSError* error = nil;
        MTL4CompilerDescriptor* compiling = [MTL4CompilerDescriptor new];
        compiling.pipelineDataSetSerializer = few_script;
        few_compiler = [device newCompilerWithDescriptor:compiling error:&error];
        compiling = [MTL4CompilerDescriptor new];
        compiling.pipelineDataSetSerializer = all_binaries;
        id<MTL4Compiler> all_compiler = [device newCompilerWithDescriptor:compiling error:&error];
        if (!few_compiler || !all_compiler) {
            Out("no compiler that writes them down: " + Text(error));
            return;
        }
        blocks.resize(Pollen::Blocks().size());
        std::vector<double> times;
        for (std::size_t i = 0; i < 12; ++i) {
            const std::size_t at = i * 797;
            const auto begin = Clock::now();
            id<MTL4BinaryFunction> block =
                [compiler newBinaryFunctionWithDescriptor:DescribeBlock(at)
                                      compilerTaskOptions:nil
                                                    error:&error];
            if (!block) {
                Out("a block: " + Text(error));
                blocks.clear();
                return;
            }
            times.push_back(Ms(begin));
        }
        std::sort(times.begin(), times.end());
        Out(fmt::format("one block: {:.2f} ms ({:.2f} to {:.2f})", times[times.size() / 2],
                        times.front(), times.back()));
        const auto begin = Clock::now();
        auto* const made = &blocks;
        auto failed = std::make_shared<std::atomic<u32>>(0);
        constexpr std::size_t PerJob = 32;
        dispatch_apply((blocks.size() + PerJob - 1) / PerJob,
                       dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0),
                       ^(std::size_t job) {
                         @autoreleasepool {
                             const std::size_t end =
                                 std::min((job + 1) * PerJob, made->size());
                             for (std::size_t i = job * PerJob; i < end; ++i) {
                                 NSError* problem = nil;
                                 (*made)[i] =
                                     [all_compiler newBinaryFunctionWithDescriptor:DescribeBlock(i)
                                                               compilerTaskOptions:nil
                                                                             error:&problem];
                                 if (!(*made)[i]) {
                                     ++*failed;
                                 }
                             }
                         }
                       });
        Out(fmt::format("{} blocks made in {:.0f} ms on all threads, {} failed, free memory {} MB",
                        blocks.size(), Ms(begin), failed->load(), FreeMemory()));
        if (failed->load() != 0) {
            blocks.clear();
        }
    }

    /// A pipeline that calls blocks
    /// @param which The blocks linked to it
    /// @param later They're only added to one that was made without them.
    std::optional<Way> LinkWay(const std::string& name, id<MTLLibrary> library,
                               const std::vector<u32>& which, bool later,
                               id<MTL4Compiler> with) {
        NSMutableArray<id<MTL4BinaryFunction>>* functions = [NSMutableArray array];
        for (const u32 i : which) {
            [functions addObject:blocks[i]];
        }
        MTL4RenderPipelineDescriptor* desc = Describe(Named(library, @"fs_uber"));
        desc.supportFragmentBinaryLinking = YES;
        MTL4RenderPipelineDynamicLinkingDescriptor* linking =
            [MTL4RenderPipelineDynamicLinkingDescriptor new];
        linking.fragmentLinkingDescriptor.maxCallStackDepth = 1;
        if (!later) {
            linking.fragmentLinkingDescriptor.binaryLinkedFunctions = functions;
        }
        NSError* error = nil;
        auto start = Clock::now();
        id<MTLRenderPipelineState> open = [with newRenderPipelineStateWithDescriptor:desc
                                                           dynamicLinkingDescriptor:linking
                                                                compilerTaskOptions:nil
                                                                              error:&error];
        const double made = Ms(start);
        if (!open) {
            Out(name + ": " + Text(error));
            return std::nullopt;
        }
        double finished = 0.0;
        id<MTLRenderPipelineState> state = Specialize(desc, open, name, finished);
        double added = 0.0;
        if (later && state) {
            MTL4RenderPipelineBinaryFunctionsDescriptor* more =
                [MTL4RenderPipelineBinaryFunctionsDescriptor new];
            more.fragmentAdditionalBinaryFunctions = functions;
            start = Clock::now();
            state = [state newRenderPipelineStateWithBinaryFunctions:more error:&error];
            added = Ms(start);
            if (!state) {
                Out(name + ", adding blocks: " + Text(error));
            }
        }
        if (!state) {
            return std::nullopt;
        }
        start = Clock::now();
        MTLVisibleFunctionTableDescriptor* size = [MTLVisibleFunctionTableDescriptor new];
        size.functionCount = which.size();
        id<MTLVisibleFunctionTable> table =
            [state newVisibleFunctionTableWithDescriptor:size stage:FragmentStage];
        std::size_t missing = 0;
        for (std::size_t i = 0; i < which.size(); ++i) {
            id<MTLFunctionHandle> handle =
                [state functionHandleWithBinaryFunction:blocks[which[i]] stage:FragmentStage];
            missing += handle == nil;
            [table setFunction:handle atIndex:i];
        }
        Out(fmt::format("{:<24} {:5} blocks: pipeline {:.1f} ms, for the output {:.1f}, blocks "
                        "added {:.1f}, table {:.2f}, {} missing",
                        name, which.size(), made, finished, added, Ms(start), missing));
        if (missing != 0) {
            return std::nullopt;
        }
        return Way{name, state, table};
    }

    static Pollen::BlockCalls CallsOf(const CaseData& data, bool small_only) {
        if (!small_only) {
            return Pollen::Split(data.mini);
        }
        Pollen::BlockCalls out{.delayed = data.mini.delayed ? 1u : 0u};
        for (u32 at = 0, slot = 0; at < data.mini.count; ++at) {
            Pollen::Mini one{.count = 1};
            one.steps[0] = data.mini.steps[at];
            const auto part = Pollen::Split(one);
            out.calls[out.count++] = {part.calls[0].block, at, slot};
            for (u32 source = 0; source < Pollen::NumSources && one.steps[0].wide; ++source) {
                slot += one.steps[0].slots[source];
            }
        }
        return out;
    }

    void LinkBlocks() {
        if (blocks.empty()) {
            return;
        }
        std::vector<u32> all(blocks.size());
        for (u32 i = 0; i < all.size(); ++i) {
            all[i] = i;
        }
        const std::vector<u32> small{all.begin(), all.begin() + Pollen::NumSmallBlocks};
        for (std::size_t i = 0; i < cases.size(); ++i) {
            CaseData& data = cases[i];
            id<MTLLibrary> library = Load(fmt::format("mini_caller_{}", i));
            if (i == 0 || data.finish.lit) {
                if (i == 0) {
                    LinkWay("warming up", library, small, false, compiler);
                }
                LinkWay("small ones", library, small, false, compiler);
                shared[data.finish.lit] = LinkWay("all", library, all, false, compiler);
                LinkWay("all, added later", library, all, true, compiler);
                Out(fmt::format("free memory {} MB", FreeMemory()));
            }
            for (const bool small_only : {false, true}) {
                const auto calls = CallsOf(data, small_only);
                std::vector<u32> needed;
                for (u32 k = 0; k < calls.count; ++k) {
                    needed.push_back(calls.calls[k].block);
                }
                if (shared[data.finish.lit]) {
                    Way way = *shared[data.finish.lit];
                    way.name = fmt::format("{} {} calls", small_only ? "small," : "blocks,",
                                           calls.count);
                    way.small_only = small_only;
                    data.ways.push_back(way);
                }
                std::vector<u32> once = needed;
                std::sort(once.begin(), once.end());
                once.erase(std::unique(once.begin(), once.end()), once.end());
                // (The compiler that writes a script takes part here.)
                for (const bool later : {false, true}) {
                    auto way = LinkWay(later ? "those needed, later" : "those needed", library,
                                       once, later, i == 0 ? few_compiler : compiler);
                    if (way && !later) {
                        way->name = fmt::format("{} {} calls, alone",
                                                small_only ? "small," : "blocks,", calls.count);
                        way->places = once;
                        way->small_only = small_only;
                        data.ways.push_back(*way);
                    }
                }
            }
        }
        // A few of them for the script
        for (const u32 i : {0u, 5000u}) {
            NSError* error = nil;
            if (![few_compiler newBinaryFunctionWithDescriptor:DescribeBlock(i)
                                           compilerTaskOptions:nil
                                                         error:&error]) {
                Out("a block for the script: " + Text(error));
            }
        }
    }

    /// Whether finished blocks can be kept, and how quickly they come back. Also those the build
    /// finished, if it could.
    void SaveBlocks() {
        if (blocks.empty()) {
            return;
        }
        NSString* folder = path.stringByDeletingLastPathComponent;
        NSError* error = nil;
        if (NSData* script = [few_script serializeAsPipelinesScriptWithError:&error]) {
            [script writeToFile:[folder stringByAppendingPathComponent:@"mini_blocks.mtl4-json"]
                     atomically:YES];
        } else {
            Out("no script: " + Text(error));
        }
        std::vector<std::pair<std::string, NSURL*>> files;
        NSURL* saved = [NSURL
            fileURLWithPath:[NSTemporaryDirectory()
                                stringByAppendingPathComponent:@"mini_blocks.metallib"]];
        const auto start = Clock::now();
        if ([all_binaries serializeAsArchiveAndFlushToURL:saved error:&error]) {
            NSNumber* bytes = nil;
            [saved getResourceValue:&bytes forKey:NSURLFileSizeKey error:nil];
            Out(fmt::format("saved in {:.0f} ms, {:.1f} MB", Ms(start),
                            bytes.doubleValue / 1e6));
            files.emplace_back("saved here", saved);
        } else {
            Out("not saved: " + Text(error));
        }
        for (const char* name : {"blocks", "guess1", "guess2", "guess3", "guess4", "guess5"}) {
            NSString* file = PathOf(fmt::format("mini_finished_{}.metallib", name));
            if ([NSFileManager.defaultManager fileExistsAtPath:file]) {
                files.emplace_back(name, [NSURL fileURLWithPath:file]);
            }
        }
        for (const auto& [name, url] : files) {
            const auto opening = Clock::now();
            id<MTL4Archive> archive = [device newArchiveWithURL:url error:&error];
            if (!archive) {
                Out(name + " didn't open: " + Text(error));
                continue;
            }
            const double opened = Ms(opening);
            const auto taking = Clock::now();
            std::size_t found = 0;
            for (std::size_t i = 0; i < blocks.size(); ++i) {
                @autoreleasepool {
                    found += [archive newBinaryFunctionWithDescriptor:DescribeBlock(i)
                                                                error:&error] != nil;
                }
                if (i == 20 && found == 0) {
                    break;
                }
            }
            Out(fmt::format("{}: opened in {:.1f} ms, {} blocks taken in {:.0f} ms{}", name, opened,
                            found, Ms(taking), found == 0 ? ", " + Text(error) : ""));
        }
        [NSFileManager.defaultManager removeItemAtURL:saved error:nil];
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
                Pollen::BlockCalls calls = CallsOf(data, way.small_only);
                for (u32 i = 0; i < calls.count && !way.places.empty(); ++i) {
                    calls.calls[i].block = static_cast<u32>(
                        std::ranges::find(way.places, calls.calls[i].block) - way.places.begin());
                }
                [encoder setFragmentBytes:&calls length:sizeof(calls) atIndex:Binding::BlockCalls];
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
    id<MTL4Compiler> few_compiler; ///< Writes few_script
    id<MTL4PipelineDataSetSerializer> few_script;
    id<MTL4PipelineDataSetSerializer> all_binaries;
    id<MTLLibrary> vertex_library;
    std::vector<id<MTLLibrary>> block_libraries;
    std::vector<id<MTL4BinaryFunction>> blocks; ///< Pollen::Blocks
    std::array<std::optional<Way>, 2> shared;   ///< With all blocks, unlit and lit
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
