// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

// Test only: with HONEYBEE_MINI_TEST=1, how long mini shaders take to load and to draw. Writes
// mini_test.txt into the log folder.

#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <UIKit/UIKit.h>
#include <algorithm>
#include <chrono>
#include <cstdlib>
#include <map>
#include <string>
#include <vector>
#include <fmt/format.h>
#include "video_core/renderer_metal/mini_test.h"

namespace {

using namespace Metal;
using Pica::Shader::Generator::FSUniformData;
using Pica::Shader::Generator::GLSL::UberFSConfigData;
using Pica::Shader::Generator::MSL::UberDraw;
namespace Binding = Pica::Shader::Generator::MSL::Binding;

constexpr int Width = 2400;
constexpr int Height = 4000;
constexpr int Layers = 4;
constexpr int Rounds = 9;
constexpr int Rows = 512;     ///< Compared
constexpr int NumNumbers = 4; ///< A chain's kinds of numbers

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
        Out(fmt::format("{}, function pointers from render {}, Metal 4 {}",
                        device.name.UTF8String, device.supportsFunctionPointersFromRender,
                        [device supportsFamily:MTLGPUFamilyMetal4]));
        vertex_library = Load("mini_vertex");
        vertex = [vertex_library newFunctionWithName:@"vs_mini"];
        if (!vertex) {
            Out("no vertex shader");
            return;
        }
        ShowStage("loading finished shaders");
        MakeResources();
        TestLoading();
        TestOpen();
        ShowStage("making shaders");
        MakeStates();
        Compare();
        ShowStage("timing color steps");
        Time();
        ShowStage("timing lights");
        TestLights();
        ShowStage("done");
        Out("done");
    }

private:
    struct Way {
        std::string name;
        id<MTLRenderPipelineState> state;
        id<MTLVisibleFunctionTable> table;
        std::array<u32, 6> calls{};
        int numbers = 0; ///< Which of the chain's draws it takes: 1 is for the ubershaders
    };

    void Out(const std::string& line) {
        text += line + "\n";
        [@(text.c_str()) writeToFile:path
                          atomically:YES
                            encoding:NSUTF8StringEncoding
                               error:nil];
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

    MTLRenderPipelineDescriptor* Describe(id<MTLFunction> fragment, bool blend = false) {
        MTLRenderPipelineDescriptor* desc = [MTLRenderPipelineDescriptor new];
        desc.vertexFunction = vertex;
        desc.fragmentFunction = fragment;
        MTLRenderPipelineColorAttachmentDescriptor* color = desc.colorAttachments[0];
        color.pixelFormat = MTLPixelFormatRGBA8Unorm;
        if (blend) {
            color.blendingEnabled = YES;
            color.sourceRGBBlendFactor = MTLBlendFactorSourceAlpha;
            color.destinationRGBBlendFactor = MTLBlendFactorOneMinusSourceAlpha;
        }
        return desc;
    }

    void Summary(const std::string& what, std::vector<double> times, int failed) {
        if (times.empty()) {
            Out(fmt::format("{}: none, {} failed", what, failed));
            return;
        }
        const double first = times[0];
        double sum = 0.0;
        for (const double t : times) {
            sum += t;
        }
        std::sort(times.begin(), times.end());
        Out(fmt::format("{}: {} made, {} failed, first {:.2f} ms, middle {:.2f}, longest {:.2f}, "
                        "all {:.1f}",
                        what, times.size(), failed, first, times[times.size() / 2], times.back(),
                        sum));
    }

    /// Pipelines with finished code against ones the device compiles
    void TestLoading() {
        id<MTLLibrary> library = Load("mini_short");
        if (!library) {
            return;
        }
        NSError* error = nil;
        MTLBinaryArchiveDescriptor* where = [MTLBinaryArchiveDescriptor new];
        where.url = [NSURL fileURLWithPath:PathOf("mini_ready.binary.metallib")];
        auto start = Clock::now();
        id<MTLBinaryArchive> archive = [device newBinaryArchiveWithDescriptor:where error:&error];
        Out(archive ? fmt::format("archive opened in {:.2f} ms", Ms(start))
                    : "archive didn't open: " + Text(error));
        const auto minis = MiniTest::ShortOnes();
        const auto make = [&](std::size_t from, MTLPipelineOption option, bool blend,
                              const std::string& what) {
            std::vector<double> times;
            int failed = 0;
            for (std::size_t i = from; i < minis.size(); i += 2) {
                @autoreleasepool {
                    id<MTLFunction> function =
                        [library newFunctionWithName:@(minis[i].name.c_str())];
                    MTLRenderPipelineDescriptor* desc = Describe(function, blend);
                    if (option != MTLPipelineOptionNone) {
                        desc.binaryArchives = @[ archive ];
                    }
                    NSError* problem = nil;
                    const auto begin = Clock::now();
                    id<MTLRenderPipelineState> state =
                        [device newRenderPipelineStateWithDescriptor:desc
                                                             options:option
                                                          reflection:nil
                                                               error:&problem];
                    const double ms = Ms(begin);
                    if (state) {
                        times.push_back(ms);
                    } else if (failed++ == 0) {
                        Out("  " + minis[i].name + ": " + Text(problem));
                    }
                }
            }
            Summary(what, times, failed);
        };
        if (archive) {
            make(0, MTLPipelineOptionFailOnBinaryArchiveMiss, false, "with finished code");
            make(0, MTLPipelineOptionFailOnBinaryArchiveMiss, true,
                 "with finished code, but blended");
        }
        make(1, MTLPipelineOptionNone, false, "compiled here");
        make(1, MTLPipelineOptionNone, true, "compiled here before, now blended");

        start = Clock::now();
        id<MTL4Archive> newer =
            [device newArchiveWithURL:[NSURL fileURLWithPath:PathOf("mini_ready.binary.metallib")]
                                error:&error];
        Out(newer ? fmt::format("Metal 4 opened the archive in {:.2f} ms", Ms(start))
                  : "Metal 4 didn't open the archive: " + Text(error));
        if (newer) {
            std::vector<double> times;
            int failed = 0;
            for (std::size_t i = 0; i < minis.size(); i += 2) {
                MTL4RenderPipelineDescriptor* desc = [MTL4RenderPipelineDescriptor new];
                desc.vertexFunctionDescriptor = Named(vertex_library, @"vs_mini");
                desc.fragmentFunctionDescriptor = Named(library, @(minis[i].name.c_str()));
                desc.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA8Unorm;
                NSError* problem = nil;
                const auto begin = Clock::now();
                id<MTLRenderPipelineState> state =
                    [newer newRenderPipelineStateWithDescriptor:desc error:&problem];
                if (state) {
                    times.push_back(Ms(begin));
                } else if (failed++ == 0) {
                    Out("  Metal 4 " + minis[i].name + ": " + Text(problem));
                }
            }
            Summary("Metal 4 with finished code", times, failed);
        }
    }

    /// Pipelines with their format and blending left open, which each draw's are made from
    void TestOpen() {
        id<MTLLibrary> library = Load("mini_short");
        NSError* error = nil;
        MTL4PipelineDataSetSerializerDescriptor* what =
            [MTL4PipelineDataSetSerializerDescriptor new];
        what.configuration = MTL4PipelineDataSetSerializerConfigurationCaptureDescriptors;
        id<MTL4PipelineDataSetSerializer> script =
            [device newPipelineDataSetSerializerWithDescriptor:what];
        MTL4CompilerDescriptor* compiling = [MTL4CompilerDescriptor new];
        compiling.pipelineDataSetSerializer = script;
        id<MTL4Compiler> compiler = [device newCompilerWithDescriptor:compiling error:&error];
        if (!library || !compiler) {
            Out("no open pipelines: " + Text(error));
            return;
        }
        id<MTL4Archive> archive =
            [device newArchiveWithURL:[NSURL fileURLWithPath:PathOf("mini_open.binary.metallib")]
                                error:&error];
        if (!archive) {
            Out("no finished code for open pipelines: " + Text(error));
        }
        const auto minis = MiniTest::ShortOnes();
        for (const bool finished : {true, false}) {
            if (finished && !archive) {
                continue;
            }
            std::vector<double> made, blended, again;
            int failed = 0, failed_later = 0;
            // (Those with finished code are the even ones.)
            for (std::size_t i = finished ? 0 : 1; i < minis.size(); i += 2) {
                MTL4RenderPipelineDescriptor* desc = [MTL4RenderPipelineDescriptor new];
                desc.vertexFunctionDescriptor = Named(vertex_library, @"vs_mini");
                desc.fragmentFunctionDescriptor = Named(library, @(minis[i].name.c_str()));
                MTL4RenderPipelineColorAttachmentDescriptor* color = desc.colorAttachments[0];
                color.pixelFormat = MTLPixelFormatUnspecialized;
                color.writeMask = MTLColorWriteMaskUnspecialized;
                color.blendingState = MTL4BlendStateUnspecialized;
                NSError* problem = nil;
                auto start = Clock::now();
                id<MTLRenderPipelineState> open =
                    finished ? [archive newRenderPipelineStateWithDescriptor:desc error:&problem]
                             : [compiler newRenderPipelineStateWithDescriptor:desc
                                                          compilerTaskOptions:nil
                                                                        error:&problem];
                if (!open) {
                    if (failed++ == 0) {
                        Out("  open " + minis[i].name + ": " + Text(problem));
                    }
                    continue;
                }
                made.push_back(Ms(start));
                color.pixelFormat = MTLPixelFormatRGBA8Unorm;
                color.writeMask = MTLColorWriteMaskAll;
                color.blendingState = MTL4BlendStateEnabled;
                color.sourceRGBBlendFactor = MTLBlendFactorSourceAlpha;
                color.destinationRGBBlendFactor = MTLBlendFactorOneMinusSourceAlpha;
                for (const bool other : {false, true}) {
                    if (other) {
                        color.pixelFormat = MTLPixelFormatB5G6R5Unorm;
                        color.blendingState = MTL4BlendStateDisabled;
                    }
                    start = Clock::now();
                    if ([compiler newRenderPipelineStateBySpecializationWithDescriptor:desc
                                                                              pipeline:open
                                                                                 error:&problem]) {
                        (other ? again : blended).push_back(Ms(start));
                    } else if (failed_later++ == 0) {
                        Out("  from the open " + minis[i].name + ": " + Text(problem));
                    }
                }
            }
            const std::string kind = finished ? "with finished code" : "compiled here";
            Summary("open pipelines " + kind, made, failed);
            Summary("  from those, blended", blended, failed_later);
            Summary("  from those, another format", again, failed_later);
        }
        NSData* text = [script serializeAsPipelinesScriptWithError:&error];
        if (!text) {
            Out("no script: " + Text(error));
            return;
        }
        [text writeToFile:[path.stringByDeletingLastPathComponent
                              stringByAppendingPathComponent:@"mini_open.mtl4-json"]
               atomically:YES];
        Out(fmt::format("a script of {} bytes", static_cast<std::size_t>(text.length)));
    }

    /// Lights in a mini shader against ones it calls
    void TestLights() {
        const auto cases = MiniTest::LightCases();
        uniforms = MiniTest::LightUniforms();
        // (Zeros would end each light early.)
        auto* const entries = static_cast<float*>(unused.contents);
        for (int i = 0; i < 24 * 256; ++i) {
            entries[i * 2] = 0.3f + 0.5f * static_cast<float>(i % 256) / 256.0f;
            entries[i * 2 + 1] = 0.5f / 256.0f;
        }
        id<MTLLibrary> library = Load("mini_light_blocks");
        NSMutableArray<id<MTLFunction>>* functions = [NSMutableArray array];
        std::vector<double> times;
        int failed = 0;
        for (const u32 kind : MiniTest::Pollen::LightKinds()) {
            MTLFunctionDescriptor* desc = [MTLFunctionDescriptor functionDescriptor];
            desc.name = @(MiniTest::Pollen::LightName(kind).c_str());
            desc.options = MTLFunctionOptionCompileToBinary;
            NSError* error = nil;
            const auto start = Clock::now();
            id<MTLFunction> function = [library newFunctionWithDescriptor:desc error:&error];
            if (!function) {
                Out(MiniTest::Pollen::LightName(kind) + ": " + Text(error));
                return;
            }
            times.push_back(Ms(start));
            [functions addObject:function];
        }
        Summary("blocks for lights", times, failed);
        MTLLinkedFunctions* linked = [MTLLinkedFunctions new];
        linked.binaryFunctions = functions;
        for (std::size_t i = 0; i < cases.size(); ++i) {
            UberFSConfigData config = cases[i].config;
            UberDraw draw = Pica::Shader::Generator::MSL::PrepareUberDraw(config, uniforms);
            config.light[3][3] =
                static_cast<s32>(MiniTest::Pollen::FindLights(config, draw));
            const auto mini = MiniTest::Pollen::Find(cases[i].config);
            const auto numbers = MiniTest::Pollen::Numbers(mini, cases[i].config, uniforms);
            if (!numbers) {
                Out(cases[i].name + ": no numbers");
                continue;
            }
            draw.stages = numbers->stages;
            std::vector<u8> first;
            for (const char* kind : {"asks", "built_in", "called", "none"}) {
                const std::string name = fmt::format("mini_light_{}_{}", i, kind);
                id<MTLLibrary> shaders = Load(name);
                MTLRenderPipelineDescriptor* desc =
                    Describe([shaders newFunctionWithName:@(mini.Name().c_str())], true);
                const bool called = std::string{kind} == "called";
                if (called) {
                    desc.fragmentLinkedFunctions = linked;
                }
                Way way{name, Build(desc, name)};
                if (!way.state) {
                    continue;
                }
                if (called) {
                    MTLVisibleFunctionTableDescriptor* size =
                        [MTLVisibleFunctionTableDescriptor new];
                    size.functionCount = functions.count;
                    constexpr MTLRenderStages Stage = MTLRenderStageFragment;
                    way.table = [way.state newVisibleFunctionTableWithDescriptor:size stage:Stage];
                    for (NSUInteger k = 0; k < functions.count; ++k) {
                        id<MTLFunctionHandle> handle =
                            [way.state functionHandleWithFunction:functions[k] stage:Stage];
                        [way.table setFunction:handle atIndex:k];
                    }
                }
                const auto bind = [&](id<MTLRenderCommandEncoder> encoder) {
                    [encoder setFragmentBytes:&config
                                       length:sizeof(config)
                                      atIndex:Binding::UberConfig];
                    [encoder setFragmentBytes:&draw length:sizeof(draw) atIndex:Binding::UberDraw];
                    if (!numbers->slots.empty()) {
                        [encoder setFragmentBytes:numbers->slots.data()
                                           length:numbers->slots.size() *
                                                  sizeof(MiniTest::Pollen::WideSlot)
                                          atIndex:Binding::WideSlots];
                    }
                    if (way.table) {
                        [encoder setFragmentVisibleFunctionTable:way.table
                                                   atBufferIndex:Binding::LightBlocks];
                    }
                };
                std::vector<u8> picture;
                if (DrawWith(way, bind, &picture) < 0.0) {
                    continue;
                }
                std::size_t differ = 0;
                if (first.empty()) {
                    first = picture;
                }
                for (std::size_t k = 0; k < first.size(); ++k) {
                    differ += first[k] != picture[k];
                }
                std::vector<double> drawn;
                for (int round = -1; round < Rounds; ++round) {
                    const double ms = DrawWith(way, bind, nullptr);
                    if (round >= 0 && ms >= 0.0) {
                        drawn.push_back(ms);
                    }
                }
                if (drawn.empty()) {
                    continue;
                }
                std::sort(drawn.begin(), drawn.end());
                const std::size_t middle = (Rows / 2 * Width + Width / 2) * 4;
                Out(fmt::format("{:<18} {:<9} {:6.2f}  ({:.2f} to {:.2f}), {} values differ, a "
                                "pixel is {} {} {}",
                                cases[i].name, kind, drawn[drawn.size() / 2], drawn.front(),
                                drawn.back(), differ, picture[middle], picture[middle + 1],
                                picture[middle + 2]));
            }
        }
    }

    static MTL4LibraryFunctionDescriptor* Named(id<MTLLibrary> library, NSString* name) {
        MTL4LibraryFunctionDescriptor* desc = [MTL4LibraryFunctionDescriptor new];
        desc.library = library;
        desc.name = name;
        return desc;
    }

    id<MTLRenderPipelineState> Build(MTLRenderPipelineDescriptor* desc, const std::string& what) {
        NSError* error = nil;
        const auto start = Clock::now();
        id<MTLRenderPipelineState> state = [device newRenderPipelineStateWithDescriptor:desc
                                                                                  error:&error];
        Out(state ? fmt::format("{} made in {:.1f} ms", what, Ms(start))
                  : what + ": " + Text(error));
        return state;
    }

    void MakeStates() {
        const auto& chains = MiniTest::Chains();
        id<MTLLibrary> whole = Load("mini_whole");
        id<MTLLibrary> blocks = Load("mini_blocks");
        id<MTLLibrary> pollen = Load("mini_pollen");
        id<MTLLibrary> ready =
            Load(fmt::format("uber_{}", Libraries::CombinerUbershader(true, false)));
        id<MTLLibrary> any = Load(fmt::format(
            "uber_{}",
            2 * static_cast<u32>(Pica::Shader::Generator::GLSL::UberVariant::OpaqueUnlit)));
        id<MTLRenderPipelineState> ready_state =
            Build(Describe([ready newFunctionWithName:@"fs_uber"], true), "ubershader, ready steps");
        id<MTLRenderPipelineState> any_state =
            Build(Describe([any newFunctionWithName:@"fs_uber"], true), "ubershader, any steps");
        MakeTables(blocks);
        CompileLinked();
        ways.resize(chains.size());
        for (std::size_t i = 0; i < chains.size(); ++i) {
            const auto& chain = chains[i];
            const auto add = [&](const std::string& name, id<MTLRenderPipelineState> state,
                                 int numbers = 0) {
                if (state) {
                    ways[i].push_back({name, state, nil, {}, numbers});
                }
            };
            for (const char* kind : {"whole", "fixed"}) {
                const std::string name = std::string{kind} + "_" + chain.name;
                add(std::string{kind} == "whole" ? "one shader" : "numbers fixed too",
                    Build(Describe([whole newFunctionWithName:@(name.c_str())], true), name));
            }
            add("merged", Link(blocks, chain));
            const std::size_t steps = chain.steps.size();
            AddCalled(i, chain, steps / 2, 2, "called, 2 steps each");
            if (steps == 6) {
                AddCalled(i, chain, 6, 1, "called, 1 step each");
            }
            add("ubershader, ready steps", ready_state, 1);
            add("ubershader, any steps", any_state, 1);
            const auto add_pollen = [&](MiniTest::PollenKind kind, const std::string& name) {
                const std::string function = MiniTest::PollenOf(chain, kind).Name();
                add(name,
                    Build(Describe([pollen newFunctionWithName:@(function.c_str())], true),
                          function),
                    2 + static_cast<int>(kind));
            };
            add_pollen(MiniTest::PollenKind::Sums, "Pollen");
            add_pollen(MiniTest::PollenKind::Wide, "Pollen, wide steps");
        }
    }

    /// The pipelines that call blocks, each with a table of all of them
    void MakeTables(id<MTLLibrary> blocks) {
        const auto all = MiniTest::Blocks();
        NSMutableArray<id<MTLFunction>>* functions = [NSMutableArray array];
        for (const auto& block : all) {
            MTLFunctionDescriptor* desc = [MTLFunctionDescriptor functionDescriptor];
            desc.name = @(block.name.c_str());
            desc.options = MTLFunctionOptionCompileToBinary;
            NSError* error = nil;
            const auto start = Clock::now();
            id<MTLFunction> function = [blocks newFunctionWithDescriptor:desc error:&error];
            if (!function) {
                Out(block.name + ": " + Text(error));
                return;
            }
            block_index[block.name] = static_cast<u32>(functions.count);
            Out(fmt::format("  {} compiled in {:.1f} ms", block.name, Ms(start)));
            [functions addObject:function];
        }
        MTLLinkedFunctions* linked = [MTLLinkedFunctions new];
        linked.binaryFunctions = functions;
        for (const int calls : {1, 3, 6}) {
            const std::string name = fmt::format("called_{}", calls);
            MTLRenderPipelineDescriptor* desc =
                Describe([blocks newFunctionWithName:@(name.c_str())], true);
            desc.fragmentLinkedFunctions = linked;
            id<MTLRenderPipelineState> state = Build(desc, name);
            if (!state) {
                continue;
            }
            MTLVisibleFunctionTableDescriptor* size = [MTLVisibleFunctionTableDescriptor new];
            size.functionCount = functions.count;
            id<MTLVisibleFunctionTable> table =
                [state newVisibleFunctionTableWithDescriptor:size stage:MTLRenderStageFragment];
            for (NSUInteger i = 0; i < functions.count; ++i) {
                [table setFunction:[state functionHandleWithFunction:functions[i]
                                                               stage:MTLRenderStageFragment]
                           atIndex:i];
            }
            tables[calls] = {state, table};
        }
    }

    void AddCalled(std::size_t index, const MiniTest::Chain& chain, std::size_t calls,
                   std::size_t each, const std::string& name) {
        const auto it = tables.find(static_cast<int>(calls));
        if (it == tables.end()) {
            return;
        }
        Way way{name, it->second.first, it->second.second};
        for (std::size_t i = 0; i < calls; ++i) {
            way.calls[i] = block_index.at(MiniTest::BlockName(chain.steps, i * each, each));
        }
        ways[index].push_back(way);
    }

    /// The shader whose blocks are put in on the device
    void CompileLinked() {
        NSError* error = nil;
        NSString* source = [NSString stringWithContentsOfFile:PathOf("mini_linked.metal")
                                                     encoding:NSUTF8StringEncoding
                                                        error:&error];
        if (!source) {
            Out("no shader to link");
            return;
        }
        MTLCompileOptions* options = [MTLCompileOptions new];
        options.mathMode = MTLMathModeSafe;
        options.preserveInvariance = YES;
        options.allowReferencingUndefinedSymbols = YES;
        id<MTLLibrary> library = [device newLibraryWithSource:source options:options error:&error];
        linked_shader = [library newFunctionWithName:@"linked"];
        if (!linked_shader) {
            Out("the shader to link didn't compile: " + Text(error));
        }
        NSString* names = [NSString stringWithContentsOfFile:PathOf("mini_names.txt")
                                                    encoding:NSUTF8StringEncoding
                                                       error:nil];
        for (NSString* name in [names componentsSeparatedByString:@"\n"]) {
            if (name.length != 0) {
                linked_names.push_back(name.UTF8String);
            }
        }
        if (linked_names.size() != 3) {
            // How C++ writes them, if the build couldn't look.
            linked_names.clear();
            for (int i = 0; i < 3; ++i) {
                linked_names.push_back(fmt::format(
                    "_Z13linked_block{}Dv4_fS_S_S_S_S_PU11MTLconstantK9UberStage", i));
            }
        }
        Out("linked by the name " + linked_names[0]);
    }

    id<MTLRenderPipelineState> Link(id<MTLLibrary> blocks, const MiniTest::Chain& chain) {
        if (!linked_shader || chain.steps.size() != 6) {
            return nil;
        }
        NSMutableArray<MTLFunctionStitchingGraph*>* graphs = [NSMutableArray array];
        NSMutableArray<id<MTLFunction>>* functions = [NSMutableArray array];
        for (std::size_t i = 0; i < 3; ++i) {
            NSString* block = @(MiniTest::BlockName(chain.steps, i * 2, 2).c_str());
            NSMutableArray<id<MTLFunctionStitchingNode>>* inputs = [NSMutableArray array];
            for (NSUInteger k = 0; k < 7; ++k) {
                [inputs addObject:[[MTLFunctionStitchingInputNode alloc] initWithArgumentIndex:k]];
            }
            MTLFunctionStitchingFunctionNode* node =
                [[MTLFunctionStitchingFunctionNode alloc] initWithName:block
                                                             arguments:inputs
                                                   controlDependencies:@[]];
            [graphs addObject:[[MTLFunctionStitchingGraph alloc]
                                  initWithFunctionName:@(linked_names[i].c_str())
                                                 nodes:@[]
                                            outputNode:node
                                            attributes:@[]]];
            [functions addObject:[blocks newFunctionWithName:block]];
        }
        MTLStitchedLibraryDescriptor* desc = [MTLStitchedLibraryDescriptor new];
        desc.functionGraphs = graphs;
        desc.functions = functions;
        NSError* error = nil;
        const auto start = Clock::now();
        id<MTLLibrary> library = [device newLibraryWithStitchedDescriptor:desc error:&error];
        if (!library) {
            Out("stitching: " + Text(error));
            return nil;
        }
        Out(fmt::format("stitched in {:.2f} ms", Ms(start)));
        NSMutableArray<id<MTLFunction>>* made = [NSMutableArray array];
        for (const std::string& name : linked_names) {
            id<MTLFunction> function = [library newFunctionWithName:@(name.c_str())];
            if (function) {
                [made addObject:function];
            }
        }
        MTLLinkedFunctions* linked = [MTLLinkedFunctions new];
        linked.privateFunctions = made;
        MTLRenderPipelineDescriptor* pipeline = Describe(linked_shader, true);
        pipeline.fragmentLinkedFunctions = linked;
        return Build(pipeline, "merged " + chain.name);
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
        unused = [device newBufferWithLength:65536 options:MTLResourceStorageModeShared];
        back = [device newBufferWithLength:Width * Rows * 4 options:MTLResourceStorageModeShared];
        const auto& chains = MiniTest::Chains();
        for (const auto& chain : chains) {
            using MiniTest::PollenKind;
            using MiniTest::PollenNumbers;
            for (const auto& numbers : {MiniTest::Numbers(chain, false),
                                        MiniTest::Numbers(chain, true),
                                        PollenNumbers(chain, PollenKind::Sums),
                                        PollenNumbers(chain, PollenKind::Wide)}) {
                id<MTLBuffer> buffer = [device newBufferWithLength:sizeof(UberDraw)
                                                           options:MTLResourceStorageModeShared];
                static_cast<UberDraw*>(buffer.contents)->stages = numbers;
                draws.push_back(buffer);
            }
            UberFSConfigData config{};
            config.fb = {1, 0, 0, 3}; // No alpha or scissor test, the color as it is
            config.fb2[3] = static_cast<s32>(chain.steps.size());
            for (const auto& step : chain.steps) {
                for (const char c : step) {
                    config.tex2[3] |= c >= '0' && c <= '2' ? 1 << (c - '0') : 0;
                }
            }
            configs.push_back(config);
            slots.push_back(MiniTest::WideSlots(chain));
        }
    }

    double Draw(std::size_t index, const Way& way, std::vector<u8>* out = nullptr) {
        const auto bind = [&](id<MTLRenderCommandEncoder> encoder) {
            [encoder setFragmentBytes:&configs[index]
                               length:sizeof(UberFSConfigData)
                              atIndex:Binding::UberConfig];
            [encoder setFragmentBuffer:draws[index * NumNumbers + way.numbers]
                                offset:0
                               atIndex:Binding::UberDraw];
            [encoder setFragmentBytes:slots[index].data()
                               length:slots[index].size() * sizeof(MiniTest::Pollen::WideSlot)
                              atIndex:Binding::WideSlots];
            if (way.table) {
                [encoder setFragmentVisibleFunctionTable:way.table
                                           atBufferIndex:Pica::Shader::Generator::MSL::
                                                             MiniTableBinding];
                [encoder setFragmentBytes:way.calls.data()
                                   length:sizeof(way.calls)
                                  atIndex:Pica::Shader::Generator::MSL::MiniCallsBinding];
            }
        };
        return DrawWith(way, bind, out);
    }

    template <typename Bind>
    double DrawWith(const Way& way, const Bind& bind, std::vector<u8>* out) {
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
                [encoder setFragmentBuffer:unused offset:0 atIndex:at];
            }
            bind(encoder);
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

    /// Every way has to give the same picture.
    void Compare() {
        for (std::size_t i = 0; i < ways.size(); ++i) {
            std::vector<u8> first;
            for (const Way& way : ways[i]) {
                if (way.numbers > 2) {
                    continue; // (These draw something else.)
                }
                std::vector<u8> picture;
                if (Draw(i, way, &picture) < 0.0) {
                    continue;
                }
                if (first.empty()) {
                    first = picture;
                    const std::size_t middle = (Rows / 2 * Width + Width / 2) * 4;
                    Out(fmt::format("{}: a pixel is {} {} {} {}", MiniTest::Chains()[i].name,
                                    first[middle], first[middle + 1], first[middle + 2],
                                    first[middle + 3]));
                    continue;
                }
                std::size_t differ = 0;
                int most = 0;
                for (std::size_t k = 0; k < first.size(); ++k) {
                    const int off = std::abs(int{first[k]} - int{picture[k]});
                    differ += off != 0;
                    most = std::max(most, off);
                }
                Out(fmt::format("  {}: {} of {} values differ, by up to {}", way.name, differ,
                                first.size(), most));
            }
        }
    }

    void Time() {
        Out(fmt::format("GPU ms for {} layers of {}x{}, the middle of {}", Layers, Width, Height,
                        Rounds));
        for (std::size_t i = 0; i < ways.size(); ++i) {
            std::vector<std::vector<double>> times(ways[i].size());
            for (int round = -1; round < Rounds; ++round) {
                for (std::size_t w = 0; w < ways[i].size(); ++w) {
                    const double ms = Draw(i, ways[i][w]);
                    if (round >= 0 && ms >= 0.0) {
                        times[w].push_back(ms);
                    }
                }
            }
            for (std::size_t w = 0; w < ways[i].size(); ++w) {
                auto& t = times[w];
                if (!t.empty()) {
                    std::sort(t.begin(), t.end());
                    Out(fmt::format("{:<8} {:<26} {:6.2f}  ({:.2f} to {:.2f})",
                                    MiniTest::Chains()[i].name, ways[i][w].name, t[t.size() / 2],
                                    t.front(), t.back()));
                }
            }
        }
    }

    NSString* path;
    std::string text;
    id<MTLDevice> device;
    id<MTLCommandQueue> queue;
    id<MTLLibrary> vertex_library;
    id<MTLFunction> vertex;
    id<MTLFunction> linked_shader;
    std::vector<std::string> linked_names;
    std::map<std::string, u32> block_index;
    std::map<int, std::pair<id<MTLRenderPipelineState>, id<MTLVisibleFunctionTable>>> tables;
    std::vector<std::vector<Way>> ways;
    id<MTLTexture> target;
    std::array<id<MTLTexture>, 3> images;
    id<MTLSamplerState> sampler;
    id<MTLBuffer> unused;
    id<MTLBuffer> back;
    std::vector<id<MTLBuffer>> draws;
    std::vector<UberFSConfigData> configs;
    std::vector<std::vector<MiniTest::Pollen::WideSlot>> slots;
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
