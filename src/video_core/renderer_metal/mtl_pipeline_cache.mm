// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include <algorithm>
#include <array>
#include <chrono>
#include <cstdlib>
#include <cstring>
#include <span>
#include <thread>
#include <fmt/format.h>
#include "common/assert.h"
#include "common/hash.h"
#include "common/logging/log.h"
#include "common/scope_exit.h"
#include "common/settings.h"
#include "common/warm_up.h"
#include "video_core/perf_counters.h"
#include "video_core/pica/shader_setup.h"
#include "video_core/renderer_metal/mtl_blocks.h"
#include "video_core/renderer_metal/mtl_pipeline_cache.h"
#include "video_core/shader/generator/msl_shader_gen.h"
#include "video_core/shader/generator/shader_gen.h"

namespace Metal {

namespace {

using Pica::FramebufferRegs;
using Pica::Shader::Generator::MSL::LayerKind;

/// The shape of layers an ubershader is for: it takes its numbers as PrepareUberDraw gives them for
/// that.
constexpr std::optional<u32> ShapeOf(u32 index) {
    if (index < Libraries::ShapeUbershaderBase) {
        return std::nullopt;
    }
    return (index - Libraries::ShapeUbershaderBase) / 2;
}

/// fs_hash of the ubershaders' pipelines, plus the ubershader's index
constexpr u64 UberHashBase = 0x55424552'00000000ULL;

/// fs_hash of the pipelines with Pollen's shaders has these bits.
constexpr u64 PollenHashBits = 0x504F4C00'00000000ULL;

namespace Pollen = Pica::Shader::Generator::MSL::Pollen;

/// Only w-buffering and the gas fog mode need the General ubershader's depth output: otherwise
/// it's the depth the vertices already give.
bool NeedsDepthOutput(const Pica::Shader::Generator::GLSL::UberFSConfigData& uber) {
    return uber.fb[2] != 0 || uber.tex[3] == static_cast<s32>(Pica::TexturingRegs::FogMode::Gas);
}

/// The vertex interpreter's place among the vertex shaders.
constexpr u64 InterpreterHash = 0x494E5452'50000001ULL;

/// Where background compiles are started from: Metal's calls that take a completion handler can
/// still block their caller while its compiler is busy, and the drawing thread must never wait.
dispatch_queue_t BackgroundQueue() {
    static dispatch_queue_t queue = dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0);
    return queue;
}

MTLBlendOperation BlendOperation(FramebufferRegs::BlendEquation equation) {
    switch (equation) {
    case FramebufferRegs::BlendEquation::Add:
        return MTLBlendOperationAdd;
    case FramebufferRegs::BlendEquation::Subtract:
        return MTLBlendOperationSubtract;
    case FramebufferRegs::BlendEquation::ReverseSubtract:
        return MTLBlendOperationReverseSubtract;
    case FramebufferRegs::BlendEquation::Min:
        return MTLBlendOperationMin;
    case FramebufferRegs::BlendEquation::Max:
        return MTLBlendOperationMax;
    default:
        LOG_CRITICAL(Render, "Unknown blend equation {}", static_cast<u32>(equation));
        return MTLBlendOperationAdd;
    }
}

MTLBlendFactor BlendFactor(FramebufferRegs::BlendFactor factor) {
    static constexpr std::array<MTLBlendFactor, 15> table{{
        MTLBlendFactorZero,
        MTLBlendFactorOne,
        MTLBlendFactorSourceColor,
        MTLBlendFactorOneMinusSourceColor,
        MTLBlendFactorDestinationColor,
        MTLBlendFactorOneMinusDestinationColor,
        MTLBlendFactorSourceAlpha,
        MTLBlendFactorOneMinusSourceAlpha,
        MTLBlendFactorDestinationAlpha,
        MTLBlendFactorOneMinusDestinationAlpha,
        MTLBlendFactorBlendColor,
        MTLBlendFactorOneMinusBlendColor,
        MTLBlendFactorBlendAlpha,
        MTLBlendFactorOneMinusBlendAlpha,
        MTLBlendFactorSourceAlphaSaturated,
    }};
    const auto index = static_cast<std::size_t>(factor);
    if (index >= table.size()) {
        LOG_CRITICAL(Render, "Unknown blend factor {}", index);
        return MTLBlendFactorOne;
    }
    return table[index];
}

MTLCompareFunction CompareFunction(FramebufferRegs::CompareFunc func) {
    static constexpr std::array<MTLCompareFunction, 8> table{{
        MTLCompareFunctionNever,
        MTLCompareFunctionAlways,
        MTLCompareFunctionEqual,
        MTLCompareFunctionNotEqual,
        MTLCompareFunctionLess,
        MTLCompareFunctionLessEqual,
        MTLCompareFunctionGreater,
        MTLCompareFunctionGreaterEqual,
    }};
    const auto index = static_cast<std::size_t>(func);
    return index < table.size() ? table[index] : MTLCompareFunctionAlways;
}

MTLStencilOperation StencilOperation(FramebufferRegs::StencilAction action) {
    static constexpr std::array<MTLStencilOperation, 8> table{{
        MTLStencilOperationKeep,
        MTLStencilOperationZero,
        MTLStencilOperationReplace,
        MTLStencilOperationIncrementClamp,
        MTLStencilOperationDecrementClamp,
        MTLStencilOperationInvert,
        MTLStencilOperationIncrementWrap,
        MTLStencilOperationDecrementWrap,
    }};
    const auto index = static_cast<std::size_t>(action);
    return index < table.size() ? table[index] : MTLStencilOperationKeep;
}

MTLColorWriteMask WriteMask(u8 pica_mask) {
    MTLColorWriteMask mask = MTLColorWriteMaskNone;
    if (pica_mask & 1) {
        mask |= MTLColorWriteMaskRed;
    }
    if (pica_mask & 2) {
        mask |= MTLColorWriteMaskGreen;
    }
    if (pica_mask & 4) {
        mask |= MTLColorWriteMaskBlue;
    }
    if (pica_mask & 8) {
        mask |= MTLColorWriteMaskAlpha;
    }
    return mask;
}

double MsSince(std::chrono::steady_clock::time_point start) {
    return std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - start)
        .count();
}

} // Anonymous namespace

PipelineCache::PipelineCache() : finished{std::make_shared<Finished>()} {
    profile = Libraries::MakeProfile();
    // Some of them stay free for what draws wait for.
    std::size_t slots = device.Get().maximumConcurrentCompilationTaskCount;
    // For tests: HONEYBEE_COMPILE_SLOTS=<how many>
    if (const char* value = std::getenv("HONEYBEE_COMPILE_SLOTS"); value && *value) {
        slots = static_cast<std::size_t>(std::atoi(value));
    }
    queen_limit = std::clamp<std::size_t>(slots, 2, 8);
    queen_later_limit = queen_limit / 2;
    LOG_INFO(Render, "Metal: {} compiles at once, {} is the most", queen_limit, slots);

    @autoreleasepool {
        const std::string trivial = Pica::Shader::Generator::MSL::GenerateTrivialVertexShader();
        if (id<MTLLibrary> library = Prebuilt("vs_trivial", trivial)) {
            vertex_function = [library newFunctionWithName:@"vs_main"];
            Register(vertex_function, library, @"vs_main");
        }
        if (!vertex_function) {
            vertex_function = Compile(trivial, true);
        }

        // RasterizerAccelerated::HardwareVertex
        constexpr std::array<MTLVertexFormat, 8> formats{
            MTLVertexFormatFloat4, MTLVertexFormatFloat4, MTLVertexFormatFloat2,
            MTLVertexFormatFloat2, MTLVertexFormatFloat2, MTLVertexFormatFloat,
            MTLVertexFormatFloat4, MTLVertexFormatFloat3,
        };
        constexpr std::array<u32, 8> sizes{4, 4, 2, 2, 2, 1, 4, 3};
        vertex_descriptor = [MTLVertexDescriptor vertexDescriptor];
        const u32 buffer = Pica::Shader::Generator::MSL::Binding::VertexBuffers;
        u32 offset = 0;
        for (u32 i = 0; i < formats.size(); ++i) {
            vertex_descriptor.attributes[i].format = formats[i];
            vertex_descriptor.attributes[i].offset = offset;
            vertex_descriptor.attributes[i].bufferIndex = buffer;
            offset += sizes[i] * sizeof(float);
        }
        vertex_descriptor.layouts[buffer].stride = offset;
        vertex_descriptor.layouts[buffer].stepFunction = MTLVertexStepFunctionPerVertex;
    }

    use_ubershaders = Settings::values.use_ubershaders.GetValue();
    if (const char* sync = std::getenv("HONEYBEE_METAL_SYNC"); sync && *sync == '1') {
        use_ubershaders = false; // Every draw with its own shader: exact pictures
    }
    if (const char* lean = std::getenv("HONEYBEE_LEAN_DEPTH"); lean && *lean == '0') {
        lean_depth = false;
    }
    if (const char* simple = std::getenv("HONEYBEE_SIMPLE_LAYERS"); simple && *simple == '0') {
        use_shapes = false;
    }
    if (const char* plain = std::getenv("HONEYBEE_PLAIN_LAYERS"); plain && *plain == '0') {
        use_plain = false;
    }
    if (const char* open = std::getenv("HONEYBEE_OPEN_MATERIALS"); open && *open == '0') {
        use_open_materials = false;
    }
    if (const char* force = std::getenv("HONEYBEE_FORCE_UBERSHADER"); force && *force == '1') {
        force_ubershaders = true; // Every draw with an ubershader that can be
    }
    // For tests: HONEYBEE_POLLEN=0 is without it, only draws with nothing else where it can.
    if (const char* pollen = std::getenv("HONEYBEE_POLLEN"); pollen && *pollen) {
        use_pollen = *pollen != '0';
        force_pollen = std::strcmp(pollen, "only") == 0;
    }
    // For tests: HONEYBEE_POLLEN_GLUE=0 joins none, HONEYBEE_POLLEN_CALL=0 calls no blocks.
    if (const char* glue = std::getenv("HONEYBEE_POLLEN_GLUE"); glue && *glue == '0') {
        pollen_glue = false;
    }
    if (const char* call = std::getenv("HONEYBEE_POLLEN_CALL"); call && *call == '0') {
        pollen_call = false;
    }
    // For tests: HONEYBEE_POLLEN_MISSING=<n> does as if no exact one was ready for every nth.
    if (const char* missing = std::getenv("HONEYBEE_POLLEN_MISSING"); missing && *missing) {
        pollen_missing = static_cast<u64>(std::atoi(missing));
    }
    if ([device.Get() supportsFamily:MTLGPUFamilyMetal4]) {
        NSError* error = nil;
        MTL4CompilerDescriptor* compiling = [MTL4CompilerDescriptor new];
        if (const char* script = std::getenv("HONEYBEE_PIPELINE_SCRIPT"); script && *script) {
            MTL4PipelineDataSetSerializerDescriptor* what =
                [MTL4PipelineDataSetSerializerDescriptor new];
            what.configuration = MTL4PipelineDataSetSerializerConfigurationCaptureDescriptors;
            petal_script = [device.Get() newPipelineDataSetSerializerWithDescriptor:what];
            compiling.pipelineDataSetSerializer = petal_script;
        }
        const auto make = [&] {
            return [device.Get() newCompilerWithDescriptor:compiling error:&error];
        };
        finished_pipelines = FinishedPipelines(device.Get());
        petal_compiler = make();
        finish_compiler = make();
        finish_queue = dispatch_queue_create(
            "finished pipelines", dispatch_queue_attr_make_with_qos_class(
                                      DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INTERACTIVE, 0));
        for (std::size_t i = 0; i < queen_limit; ++i) {
            if (id<MTL4Compiler> compiler = make()) {
                join_compilers.push_back(compiler);
            }
        }
        join_queue = dispatch_queue_create(
            "joined shaders", dispatch_queue_attr_make_with_qos_class(
                                  DISPATCH_QUEUE_CONCURRENT, QOS_CLASS_USER_INTERACTIVE, 0));
        for (std::size_t i = 0; i < queen_limit && petal_compiler; ++i) {
            if (id<MTL4Compiler> compiler = make()) {
                petal_compilers.push_back(compiler);
            }
        }
        petal = petal_compiler != nil && finish_compiler != nil && !join_compilers.empty() &&
                !petal_compilers.empty();
        if (!petal) {
            LOG_ERROR(Render, "Metal: no Metal 4 compiler for Petal: {}",
                      error ? error.localizedDescription.UTF8String : "");
        }
    }
    use_pollen &= use_ubershaders && petal && !force_ubershaders;
    if (use_ubershaders) {
        if (use_pollen) {
            StartPollen();
            id<MTLDevice> dev = device.Get();
            const auto what = profile;
            dispatch_async(BackgroundQueue(), ^{
              BlockStore::Get().Load(dev, what);
            });
        }
        StartUbershaders();
        // Prebuilt ubershaders are there already: their pipelines start building now, during
        // the game's boot, not at its first draw.
        CollectFinished();
    }
    LOG_INFO(Render, "Metal: {} prebuilt shader libraries", prebuilt_count);
}

PipelineCache::~PipelineCache() = default;

id<MTLLibrary> PipelineCache::Prebuilt(const std::string& name, const std::string& source) {
    id<MTLLibrary> library = PrebuiltLibrary(device.Get(), name, source);
    if (library) {
        ++prebuilt_count;
    }
    return library;
}

MTLCompileOptions* PipelineCache::CompileOptions() {
    MTLCompileOptions* options = [MTLCompileOptions new];
    options.languageVersion = MTLLanguageVersion3_2;
    // Safe math, so that the GPU computes what the PICA would.
    options.mathMode = MTLMathModeSafe;
    options.preserveInvariance = YES;
    return options;
}

id<MTLFunction> PipelineCache::Compile(const std::string& source, bool vertex) {
    @autoreleasepool {
        MTLCompileOptions* options = CompileOptions();
        NSError* error = nil;
        id<MTLLibrary> library = [device.Get() newLibraryWithSource:@(source.c_str())
                                                            options:options
                                                              error:&error];
        if (!library) {
            LOG_ERROR(Render, "Metal: {} shader didn't compile: {}", vertex ? "vertex" : "fragment",
                      error.localizedDescription.UTF8String);
            return nil;
        }
        id<MTLFunction> function = [library newFunctionWithName:vertex ? @"vs_main" : @"fs_main"];
        if (vertex) {
            Register(function, library, @"vs_main");
        }
        return function;
    }
}

void PipelineCache::Register(id<MTLFunction> function, id<MTLLibrary> library, NSString* name,
                             MTLFunctionConstantValues* constants) {
    if (function && library) {
        sources.insert_or_assign((__bridge const void*)function,
                                 FunctionSource{function, library, name, constants});
    }
}

void PipelineCache::StartPollen() {
    const auto& frames = Pollen::Frames();
    const u32 first_ready = static_cast<u32>(frames.size()) + 2;
    const u32 count = first_ready + static_cast<u32>(Pollen::ReadyFinishes().size());
    ASSERT(count <= pollen_libraries.size());
    for (u32 i = 0; i < count; ++i) {
        const bool is_frame = i < frames.size();
        const std::string source =
            is_frame               ? Pollen::GenerateFrame(profile, frames[i])
            : i == frames.size() ? Pollen::GeneratePieces(profile)
            : i == frames.size() + 1
                ? Pollen::GenerateLights(profile, Pollen::LightKinds(), true)
                : Pollen::ReadyKey(profile, i - first_ready);
        const std::string name = is_frame               ? fmt::format("frame_{}", i)
                                 : i == frames.size() ? "pollen_pieces"
                                 : i == frames.size() + 1
                                     ? "pollen_lights"
                                     : fmt::format("ready_{}", i - first_ready);
        if (id<MTLLibrary> library = Prebuilt(name, source)) {
            std::scoped_lock lock{finished->mutex};
            finished->pollen_libraries.emplace_back(i, library);
            continue;
        }
        if (i >= first_ready) {
            continue; // Joining those that draws need takes less time than compiling all of them.
        }
        std::shared_ptr<Finished> shared = finished;
        @autoreleasepool {
            id<MTLDevice> dev = device.Get();
            NSString* text = @(source.c_str());
            MTLCompileOptions* options = CompileOptions();
            options.allowReferencingUndefinedSymbols = is_frame; // What's linked to it later
            dispatch_async(BackgroundQueue(), ^{
              [dev newLibraryWithSource:text
                                options:options
                      completionHandler:^(id<MTLLibrary> library, NSError* error) {
                        if (!library) {
                            LOG_ERROR(Render, "Metal: Pollen's library {} didn't compile: {}", i,
                                      error ? error.localizedDescription.UTF8String : "");
                        }
                        std::scoped_lock lock{shared->mutex};
                        shared->pollen_libraries.emplace_back(i, library);
                      }];
            });
        }
    }
}

bool PipelineCache::HasReadyPollen() const {
    if (!use_pollen) {
        return true;
    }
    return ready_found && ready_finished && std::ranges::all_of(ready_pollen, [this](u64 hash) {
        const auto shader = pollen_shaders.find(hash);
        return shader == pollen_shaders.end() ||
               std::ranges::all_of(shader->second.ready_pipelines, [this](u64 pipeline) {
                   const auto it = pipelines.find(pipeline);
                   return it != pipelines.end() && !it->second.building;
               });
    });
}

void PipelineCache::SavePipelineScript() {
    NSError* error = nil;
    NSData* text = [petal_script serializeAsPipelinesScriptWithError:&error];
    const bool written =
        [text writeToFile:@(std::getenv("HONEYBEE_PIPELINE_SCRIPT")) atomically:YES];
    LOG_INFO(Render, "Metal: a script of {} bytes, written: {} {}",
             static_cast<std::size_t>(text.length), written,
             error ? error.localizedDescription.UTF8String : "");
    petal_script = nil;
}

std::optional<u32> PipelineCache::ReadyBase(const PipelineKey& key) {
    if (key.vs_hash != 0 && key.vs_hash != InterpreterHash) {
        return std::nullopt;
    }
    const bool color = !key.shadow && key.color != VideoCore::PixelFormat::Invalid;
    return (key.vs_hash != 0 ? 1u : 0u) + (color ? 2u : 0u);
}

void PipelineCache::StartReadyPollen() {
    const std::size_t first = Pollen::Frames().size() + 2;
    const auto interpreter = vertex_shaders.find(InterpreterHash);
    if (!use_pollen || !ready_pollen.empty() || interpreter == vertex_shaders.end() ||
        !interpreter->second.function) {
        return;
    }
    struct Base {
        u64 hash;
        MTL4RenderPipelineDescriptor* desc;
        id<MTL4Archive> archive;
    };
    auto wanted = std::make_shared<std::vector<Base>>();
    const auto& finishes = Pollen::ReadyFinishes();
    for (const Pollen::ReadyMini& ready : Pollen::ReadyMinis()) {
        ready_pollen.push_back(0);
        id<MTLLibrary> library = pollen_libraries[first + ready.finish];
        NSString* function = @(ready.mini.Name().c_str());
        id<MTLFunction> whole = [library newFunctionWithName:function];
        if (!whole) {
            continue;
        }
        const std::string name = fmt::format("ready {} {}", ready.finish, ready.mini.Name());
        const u64 hash = (Common::ComputeHash64(name.data(), name.size()) >> 24) | PollenHashBits;
        ready_pollen.back() = hash;
        PollenShader& shader = pollen_shaders[hash];
        shader.hash = hash;
        shader.mini = ready.mini;
        shader.ready = true;
        const Pollen::Finish& finish = finishes[ready.finish];
        shader.self_blend = finish.self_blend;
        shader.tests_first = finish.opaque && !finish.depth_output && !finish.everything;
        shader.share = Pollen::PixelShare(ready.mini, finish);
        shader.whole = whole;
        Register(whole, library, function);
        for (const u64 vs_hash : {u64{0}, InterpreterHash}) {
            for (const bool color : {false, true}) {
                if (!(color ? ready.color : ready.no_color)) {
                    continue;
                }
                PipelineKey key{};
                key.fs_hash = hash;
                key.vs_hash = vs_hash;
                key.color = color ? VideoCore::PixelFormat::RGBA8 : VideoCore::PixelFormat::Invalid;
                key.depth = VideoCore::PixelFormat::D24S8;
                key.write_mask = 0xF;
                key.shadow = finishes[ready.finish].shadow ? 1 : 0;
                u64 base_hash = 0;
                bool has_color = false;
                if (MTL4RenderPipelineDescriptor* desc =
                        DescribePetal(whole, key, base_hash, has_color)) {
                    shader.ready_bases[*ReadyBase(key)] = base_hash;
                    petal_bases[base_hash].desc = desc;
                    wanted->push_back(
                        {base_hash, desc, finished_pipelines[Libraries::FinishedGroup(finish)]});
                }
            }
        }
    }
    if (std::ranges::none_of(*wanted, [](const Base& base) { return base.archive != nil; })) {
        ready_found = ready_finished = true;
        {
            std::scoped_lock lock{finished->mutex};
            finished->ready_finished = true;
        }
        CompileReadyPollen();
        return;
    }
    std::shared_ptr<Finished> shared = finished;
    dispatch_async(BackgroundQueue(), ^{
      const auto start = std::chrono::steady_clock::now();
      std::vector<std::pair<u64, id<MTLRenderPipelineState>>> found;
      found.reserve(wanted->size());
      std::size_t missing = 0;
      for (const Base& base : *wanted) {
          if (!base.archive) {
              continue;
          }
          @autoreleasepool {
              NSError* error = nil;
              if (id<MTLRenderPipelineState> state =
                      [base.archive newRenderPipelineStateWithDescriptor:base.desc error:&error]) {
                  found.emplace_back(base.hash, state);
              } else if (++missing == 1) {
                  LOG_WARNING(Render, "Metal: a pipeline didn't come with the app: {}",
                              error ? error.localizedDescription.UTF8String : "");
              }
              if (missing > 50 && found.empty()) {
                  break; // None of them will be there.
              }
          }
      }
      LOG_INFO(Render, "Metal: {} of Pollen's {} pipelines came with the app, loaded in {:.0f} ms",
               found.size(), wanted->size(),
               std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - start)
                   .count());
      std::scoped_lock lock{shared->mutex};
      shared->ready_bases = std::move(found);
      shared->ready_found = true;
    });
}

void PipelineCache::PrepareEverything() {
    struct Work {
        std::vector<std::pair<u64, MTL4RenderPipelineDescriptor*>> wanted;
        std::vector<id<MTLRenderPipelineState>> states;
        std::atomic_size_t next{};
        std::atomic_size_t running{};
        std::chrono::steady_clock::time_point start = std::chrono::steady_clock::now();
    };
    if (!use_pollen) {
        return; // The ubershaders are everything there is.
    }
    auto work = std::make_shared<Work>();
    for (const u64 hash : ready_pollen) {
        const auto shader = pollen_shaders.find(hash);
        if (shader == pollen_shaders.end()) {
            continue;
        }
        for (const u64 base_hash : shader->second.ready_bases) {
            const auto base = petal_bases.find(base_hash);
            if (base != petal_bases.end() && !base->second.state && !base->second.building) {
                work->wanted.emplace_back(base_hash, base->second.desc);
            }
        }
    }
    if (work->wanted.empty()) {
        return;
    }
    work->states.resize(work->wanted.size());
    preparing = work->wanted.size();

    MTL4PipelineDataSetSerializerDescriptor* what = [MTL4PipelineDataSetSerializerDescriptor new];
    what.configuration = MTL4PipelineDataSetSerializerConfigurationCaptureBinaries;
    id<MTL4PipelineDataSetSerializer> kept =
        [device.Get() newPipelineDataSetSerializerWithDescriptor:what];
    MTL4CompilerDescriptor* compiling = [MTL4CompilerDescriptor new];
    compiling.pipelineDataSetSerializer = kept;
    NSString* path = OwnPipelinesPath();

    std::shared_ptr<Finished> shared = finished;
    {
        std::scoped_lock lock{shared->mutex};
        ready_found = ready_finished = false;
        shared->ready_found = shared->ready_finished = false;
        shared->prepared = 0;
        shared->stop_preparing = false;
    }
    std::vector<id<MTL4Compiler>> compilers;
    for (std::size_t i = 0; i < queen_limit; ++i) {
        if (id<MTL4Compiler> compiler = [device.Get() newCompilerWithDescriptor:compiling
                                                                          error:nil]) {
            compilers.push_back(compiler);
        }
    }
    if (compilers.empty()) {
        compilers.push_back(petal_compiler);
    }
    work->running = compilers.size();
    for (id<MTL4Compiler> compiler : compilers) {
        dispatch_async(BackgroundQueue(), ^{
          for (;;) {
              const std::size_t i = work->next++;
              if (i >= work->wanted.size() || shared->stop_preparing) {
                  break;
              }
              @autoreleasepool {
                  NSError* error = nil;
                  work->states[i] =
                      [compiler newRenderPipelineStateWithDescriptor:work->wanted[i].second
                                                 compilerTaskOptions:nil
                                                               error:&error];
                  if (!work->states[i]) {
                      LOG_ERROR(Render, "Metal: a pipeline couldn't be prepared: {}",
                                error ? error.localizedDescription.UTF8String : "");
                  }
              }
              ++shared->prepared;
          }
          if (--work->running != 0) {
              return;
          }
          const bool stopped = shared->stop_preparing;
          std::vector<std::pair<u64, id<MTLRenderPipelineState>>> found;
          for (std::size_t i = 0; i < work->states.size(); ++i) {
              if (work->states[i]) {
                  found.emplace_back(work->wanted[i].first, work->states[i]);
              }
          }
          LOG_INFO(Render, "Metal: {} of {} pipelines prepared on this device in {:.1f} s",
                   found.size(), work->wanted.size(),
                   std::chrono::duration<double>(std::chrono::steady_clock::now() - work->start)
                       .count());
          {
              std::scoped_lock lock{shared->mutex};
              shared->ready_bases = std::move(found);
              shared->ready_found = true;
          }
          if (stopped || !kept) {
              return;
          }
          @autoreleasepool {
              // If it can't be kept, iOS's own cache is left for the next start.
              NSURL* url = [NSURL fileURLWithPath:path];
              NSFileManager* files = NSFileManager.defaultManager;
              NSString* folder = path.stringByDeletingLastPathComponent;
              [files createDirectoryAtPath:folder
                  withIntermediateDirectories:YES
                                   attributes:nil
                                        error:nil];
              for (NSString* old in [files contentsOfDirectoryAtPath:folder error:nil]) {
                  if ([old hasPrefix:@"pipelines-"]) { // Another version's
                      [files removeItemAtPath:[folder stringByAppendingPathComponent:old]
                                        error:nil];
                  }
              }
              NSError* error = nil;
              const bool written = [kept serializeAsArchiveAndFlushToURL:url error:&error];
              [url setResourceValue:@YES forKey:NSURLIsExcludedFromBackupKey error:nil];
              LOG_INFO(Render, "Metal: the prepared pipelines are kept: {}, {} MB {}", written,
                       [files attributesOfItemAtPath:path error:nil].fileSize >> 20,
                       error ? error.localizedDescription.UTF8String : "");
          }
        });
    }
}

void PipelineCache::StopPreparing() {
    finished->stop_preparing = true;
}

double PipelineCache::Prepared() const {
    const auto part = [](std::size_t made, std::size_t all) {
        return all == 0 ? 0.0 : static_cast<double>(made) / static_cast<double>(all);
    };
    const double rest =
        part(rest_total - rest_queue.size() - rest_in_flight.size(), rest_total);
    constexpr double RestShare = 0.1; // They're few, and many differ only in their output.
    return use_pollen ? rest * RestShare + part(finished->prepared, preparing) * (1.0 - RestShare)
                      : rest;
}

void PipelineCache::CompileReadyPollen() {
    // Only those that draws need the most: compiling all of them would take too long.
    const auto& minis = Pollen::ReadyMinis();
    const Pollen::Finish usual{};
    for (std::size_t i = 0; i < ready_pollen.size(); ++i) {
        const auto it = pollen_shaders.find(ready_pollen[i]);
        if (it == pollen_shaders.end() || minis[i].mini.steps[0].wide ||
            Pollen::ReadyFinishes()[minis[i].finish] != usual) {
            continue;
        }
        PollenShader& shader = it->second;
        for (const u64 vs_hash : {u64{0}, InterpreterHash}) {
            PipelineKey key{};
            key.fs_hash = shader.hash;
            key.vs_hash = vs_hash;
            key.color = VideoCore::PixelFormat::RGBA8;
            key.depth = VideoCore::PixelFormat::D24S8;
            key.write_mask = 0xF;
            const auto base = petal_bases.find(shader.ready_bases[*ReadyBase(key)]);
            if (base == petal_bases.end() || base->second.state) {
                continue;
            }
            const u64 hash = Common::ComputeHash64(&key, sizeof(key));
            shader.ready_pipelines.push_back(hash);
            if (pipelines.try_emplace(hash, Pipeline{nil, true}).second) {
                Build(hash, shader.whole, key);
            }
        }
    }
}

void PipelineCache::FinishReadyPollen() {
    using VideoCore::PixelFormat;
    using Factor = FramebufferRegs::BlendFactor;
    const auto output = [](PixelFormat color, u8 write_mask, Factor source = Factor::One,
                           Factor dest = Factor::Zero) {
        PipelineKey key{};
        key.color = color;
        key.write_mask = write_mask;
        if (source != Factor::One || dest != Factor::Zero) {
            key.blend_enable = 1;
            key.src_color = key.src_alpha = source;
            key.dst_color = key.dst_alpha = dest;
        }
        return key;
    };
    constexpr u8 Colors = 7;
    constexpr u8 All = 0xF;
    PipelineKey keeps_alpha =
        output(PixelFormat::RGBA8, All, Factor::SourceAlpha, Factor::OneMinusSourceAlpha);
    keeps_alpha.src_alpha = Factor::One;
    keeps_alpha.dst_alpha = Factor::Zero;
    // What most draws do with their colors, the most frequent first
    const std::vector<PipelineKey> outputs{
        output(PixelFormat::RGBA8, All),
        output(PixelFormat::RGBA8, All, Factor::SourceAlpha, Factor::OneMinusSourceAlpha),
        keeps_alpha,
        output(PixelFormat::RGBA8, Colors),
        output(PixelFormat::RGBA8, Colors, Factor::SourceAlpha, Factor::OneMinusSourceAlpha),
        output(PixelFormat::RGBA8, All, Factor::SourceAlpha, Factor::One),
        output(PixelFormat::RGB565, All),
        output(PixelFormat::RGB565, All, Factor::SourceAlpha, Factor::OneMinusSourceAlpha),
    };
    // Rarer ones
    const auto apart = [&](u8 write_mask, Factor src_color, Factor dst_color, Factor src_alpha,
                           Factor dst_alpha) {
        PipelineKey key = output(PixelFormat::RGBA8, write_mask, src_color, dst_color);
        key.blend_enable = 1;
        key.src_alpha = src_alpha;
        key.dst_alpha = dst_alpha;
        return key;
    };
    const std::vector<PipelineKey> rare{
        output(PixelFormat::RGBA8, Colors, Factor::DestAlpha, Factor::Zero),
        output(PixelFormat::RGBA8, Colors, Factor::SourceAlpha, Factor::One),
        output(PixelFormat::RGB565, All, Factor::SourceAlpha, Factor::One),
        apart(All, Factor::SourceAlpha, Factor::One, Factor::One, Factor::Zero),
        apart(All, Factor::DestAlpha, Factor::One, Factor::Zero, Factor::One),
        apart(All, Factor::One, Factor::SourceAlpha, Factor::Zero, Factor::Zero),
        apart(All, Factor::One, Factor::One, Factor::One, Factor::Zero),
        apart(All, Factor::Zero, Factor::SourceAlpha, Factor::One, Factor::Zero),
        apart(All, Factor::OneMinusSourceAlpha, Factor::SourceAlpha, Factor::SourceAlpha,
              Factor::OneMinusSourceAlpha),
        apart(All, Factor::Zero, Factor::One, Factor::One, Factor::Zero),
        apart(All, Factor::One, Factor::SourceAlpha, Factor::One, Factor::Zero),
        apart(Colors, Factor::SourceAlpha, Factor::OneMinusSourceAlpha, Factor::One, Factor::Zero),
        apart(Colors, Factor::SourceAlpha, Factor::One, Factor::One, Factor::Zero),
    };
    constexpr std::size_t MostFrequent = 2;
    // Those that blend by themselves only need the format. With them, a draw can have any output.
    const std::vector<PipelineKey> formats{
        output(PixelFormat::RGBA8, All), output(PixelFormat::RGB8, All),
        output(PixelFormat::RGB5A1, All), output(PixelFormat::RGB565, All),
        output(PixelFormat::RGBA4, All)};
    const auto& minis = Pollen::ReadyMinis();
    std::vector<PetalWaiter> waiters;
    const auto add = [&](std::size_t place, std::span<const PipelineKey> keys) {
        const auto it = pollen_shaders.find(ready_pollen[place]);
        if (it == pollen_shaders.end() || !minis[place].color) {
            return;
        }
        for (const u64 vs_hash : {u64{0}, InterpreterHash}) {
            for (PipelineKey key : keys) {
                key.fs_hash = it->first;
                key.vs_hash = vs_hash;
                const auto base = petal_bases.find(it->second.ready_bases[*ReadyBase(key)]);
                const u64 hash = Common::ComputeHash64(&key, sizeof(key));
                if (base != petal_bases.end() && base->second.state &&
                    pipelines.try_emplace(hash, Pipeline{nil, true}).second) {
                    waiters.push_back({hash, key, it->second.whole});
                }
            }
        }
    };
    const auto& finishes = Pollen::ReadyFinishes();
    for (std::size_t i = 0; i < ready_pollen.size(); ++i) {
        if (finishes[minis[i].finish].self_blend) {
            add(i, formats);
        }
    }
    for (std::size_t i = 0; i < ready_pollen.size(); ++i) {
        const Pollen::Finish& finish = finishes[minis[i].finish];
        if (!finish.self_blend) {
            add(i, finish.simple ? std::span{outputs} : std::span{outputs}.first(MostFrequent));
        }
    }
    FinishInBackground(std::move(waiters), Finishing::First);
    waiters.clear();
    std::vector<bool> has_one(finishes.size());
    for (std::size_t i = 0; i < ready_pollen.size(); ++i) {
        const u32 finish = minis[i].finish;
        if (!finishes[finish].self_blend && minis[i].color && !has_one[finish]) {
            has_one[finish] = true;
            add(i, outputs);
            add(i, rare);
        }
    }
    FinishInBackground(std::move(waiters), Finishing::Ahead);
}

void PipelineCache::FinishInBackground(std::vector<PetalWaiter> waiters, Finishing what,
                                       std::shared_ptr<FinishedSoon> soon) {
    struct Job {
        u64 hash;
        MTL4RenderPipelineDescriptor* desc;
        id<MTLRenderPipelineState> open;
    };
    auto jobs = std::make_shared<std::vector<Job>>();
    jobs->reserve(waiters.size());
    for (const PetalWaiter& waiter : waiters) {
        const PollenShader& shader = pollen_shaders.at(waiter.key.fs_hash);
        const PetalBase& base = petal_bases.at(shader.ready_bases[*ReadyBase(waiter.key)]);
        MTL4RenderPipelineDescriptor* desc = [base.desc copy];
        SetPetalOutput(desc, waiter.key);
        jobs->push_back({waiter.hash, desc, base.state});
    }
    std::shared_ptr<Finished> shared = finished;
    id<MTL4Compiler> compiler = finish_compiler;
    if (what == Finishing::Ahead) {
        // Those of draws go in between.
        dispatch_queue_t queue = finish_queue;
        dispatch_async(BackgroundQueue(), ^{
          const auto start = std::chrono::steady_clock::now();
          for (const Job& job : *jobs) {
              dispatch_sync(queue, ^{
                @autoreleasepool {
                    id<MTLRenderPipelineState> state =
                        [compiler newRenderPipelineStateBySpecializationWithDescriptor:job.desc
                                                                              pipeline:job.open
                                                                                 error:nil];
                    std::scoped_lock lock{shared->mutex};
                    shared->pipelines.emplace_back(job.hash, state);
                }
              });
          }
          const std::chrono::duration<double, std::milli> time =
              std::chrono::steady_clock::now() - start;
          LOG_INFO(Render, "Metal: {} outputs finished ahead for Pollen in {:.0f} ms", jobs->size(),
                   time.count());
        });
        return;
    }
    const bool are_first = what == Finishing::First;
    dispatch_async(finish_queue, ^{
      const auto start = std::chrono::steady_clock::now();
      std::vector<std::pair<u64, id<MTLRenderPipelineState>>> states;
      states.reserve(jobs->size());
      for (const Job& job : *jobs) {
          @autoreleasepool {
              NSError* error = nil;
              id<MTLRenderPipelineState> state =
                  [compiler newRenderPipelineStateBySpecializationWithDescriptor:job.desc
                                                                        pipeline:job.open
                                                                           error:&error];
              if (!state) {
                  LOG_ERROR(Render, "Metal: Pollen couldn't finish a pipeline: {}",
                            error ? error.localizedDescription.UTF8String : "");
              }
              states.emplace_back(job.hash, state);
          }
      }
      const std::chrono::duration<double, std::milli> time =
          std::chrono::steady_clock::now() - start;
      if (are_first) {
          LOG_INFO(Render, "Metal: {} outputs finished for Pollen in {:.0f} ms", states.size(),
                   time.count());
      } else if (time.count() > 8.0) {
          LOG_INFO(Render, "Metal: finishing {} for a draw took {:.1f} ms", states.size(),
                   time.count());
      }
      {
          std::scoped_lock lock{shared->mutex};
          shared->pipelines.insert(shared->pipelines.end(), states.begin(), states.end());
          shared->ready_finished |= are_first;
      }
      if (soon) {
          soon->state = states.front().second;
          dispatch_semaphore_signal(soon->done);
      }
    });
}

bool PipelineCache::MayWait(double longest) {
    constexpr double PerFrame = 1.5;
    const u64 frame = VideoCore::g_perf_counters.frames_presented.load();
    if (finish_frame != frame) {
        finish_frame = frame;
        finish_waited = 0.0;
    }
    return finish_waited + longest <= PerFrame;
}

bool PipelineCache::WaitFor(dispatch_semaphore_t done, double longest) {
    const auto start = std::chrono::steady_clock::now();
    const bool is_done =
        dispatch_semaphore_wait(
            done, dispatch_time(DISPATCH_TIME_NOW, static_cast<s64>(longest * 1e6))) == 0;
    finish_waited += MsSince(start);
    return is_done;
}

id<MTLRenderPipelineState> PipelineCache::FinishForDraw(const PetalWaiter& waiter) {
    constexpr double Longest = 0.4;
    if (!MayWait(Longest)) {
        FinishInBackground({waiter}, Finishing::Draw);
        return nil;
    }
    const auto soon = std::make_shared<FinishedSoon>();
    soon->done = dispatch_semaphore_create(0);
    FinishInBackground({waiter}, Finishing::Draw, soon);
    if (!WaitFor(soon->done, Longest)) {
        LOG_INFO(Render, "Metal: a draw's output isn't there at once: format {}, mask {}, blend {}",
                 static_cast<u32>(waiter.key.color), waiter.key.write_mask,
                 waiter.key.blend_enable != 0);
        return nil;
    }
    return soon->state;
}

PipelineCache::PollenShader* PipelineCache::FindReadyPollen(const PipelineKey& key,
                                                            bool self_blend, bool* fits) {
    const auto place = ReadyBase(key);
    if (!place || !SuitsPollen()) {
        return nullptr;
    }
    const bool has_depth = key.depth != VideoCore::PixelFormat::Invalid;
    PollenOf(has_depth);
    const u32 color = *place / 2; // Without one there's nothing to blend with.
    const auto& ready = current->pollen_ready[has_depth ? 1 : 0][color + (self_blend ? color : 0)];
    const auto it = ready.hash != 0 ? pollen_shaders.find(ready.hash) : pollen_shaders.end();
    if (it == pollen_shaders.end()) {
        return nullptr;
    }
    if (fits) {
        *fits = ready.fits;
    }
    const auto base = petal_bases.find(it->second.ready_bases[*place]);
    return base != petal_bases.end() && base->second.state ? &it->second : nullptr;
}

id<MTLRenderPipelineState> PipelineCache::UsePollen(const PollenShader& shader, bool fits,
                                                    id<MTLRenderPipelineState> state) {
    if (state) {
        using_pollen = &shader;
        pollen_fits = fits;
        pollen_state = state;
    }
    return state;
}

id<MTLRenderPipelineState> PipelineCache::GetReadyPollen(PipelineKey key, PollenShader& shader) {
    key.fs_hash = shader.hash;
    const PetalBase& base = petal_bases.at(shader.ready_bases[*ReadyBase(key)]);
    if (*ReadyBase(key) < 2) { // No color output: the open pipeline is the draw's own.
        return base.state;
    }
    key.depth = VideoCore::PixelFormat::Invalid; // The same with every depth format
    key.layout_hash = 0;
    if (shader.self_blend) {
        const auto color = key.color;
        const u64 vs_hash = key.vs_hash;
        key = PipelineKey{};
        key.fs_hash = shader.hash;
        key.color = color;
        key.write_mask = 0xF;
        key.vs_hash = vs_hash;
    }
    const u64 hash = Common::ComputeHash64(&key, sizeof(key));
    const auto [it, is_new] = pipelines.try_emplace(hash, Pipeline{nil, true});
    if (is_new) {
        if (id<MTLRenderPipelineState> state = FinishForDraw({hash, key, shader.whole})) {
            it->second = Pipeline{state, false};
        }
    }
    return it->second.state;
}

u64 PipelineCache::PollenOf(bool has_depth) {
    std::optional<u64>& known = current->pollen[has_depth ? 1 : 0];
    if (known) {
        return *known;
    }
    known = 0;
    for (const bool has_color : {false, true}) {
        current->pollen_configs[has_color ? 1 : 0] = Pollen::Needed(current->uber, has_color);
    }
    const auto& [no_color, config] = current->pollen_configs;
    const Pollen::Finish finish = Pollen::FindFinish(config, profile, false, has_depth);
    const Pollen::Mini mini = Pollen::Find(config);
    const Pollen::Finish blends = Pollen::FindFinish(config, profile, !finish.shadow, has_depth);
    const Pollen::Finish depth_only = Pollen::FindFinish(no_color, profile, false, has_depth);
    const Pollen::Mini depth_steps = Pollen::Find(no_color);
    for (u32 place = 0; place < 3; ++place) {
        const Pollen::Finish& wanted = place == 0 ? depth_only : place == 1 ? finish : blends;
        const Pollen::Mini& steps = place == 0 ? depth_steps : mini;
        if (const auto ready = Pollen::FindReady(steps, wanted, place != 0);
            ready && *ready < ready_pollen.size()) {
            const bool fits = Pollen::Fits(*ready, steps, wanted) &&
                              (pollen_missing == 0 || *ready % pollen_missing != 0);
            current->pollen_ready[has_depth ? 1 : 0][place] = {ready_pollen[*ready], fits};
            if (place == 1 && !fits) {
                LOG_INFO(Render, "Metal: Pollen makes {} {}, until then draws have {}",
                         finish.Name(), mini.Name(), Pollen::ReadyMinis()[*ready].mini.Name());
            }
        }
    }
    const auto frame = Pollen::FindFrame(finish);
    if (!frame) {
        return 0;
    }
    std::string name = fmt::format("{} {}", *frame, mini.Name());
    std::string lights;
    if (Pollen::Frames()[*frame].lit) {
        // Its lights' colors change from draw to draw: those that are black now, too.
        Pica::Shader::Generator::FSUniformData uniforms{};
        for (auto& light : uniforms.light_src) {
            light.diffuse = light.ambient = {1.0f, 1.0f, 1.0f};
            light.specular_0 = light.specular_1 = {1.0f, 1.0f, 1.0f};
        }
        auto prepared = config;
        const auto draw = Pica::Shader::Generator::MSL::PrepareUberDraw(prepared, uniforms);
        lights = Pollen::LightName(Pollen::LightKinds()[Pollen::FindLights(prepared, draw)]);
        name += " " + lights;
    }
    const u64 hash = (Common::ComputeHash64(name.data(), name.size()) >> 24) | PollenHashBits;
    known = hash;
    const auto [it, is_new] = pollen_shaders.try_emplace(hash);
    if (is_new) {
        it->second.hash = hash;
        it->second.mini = mini;
        it->second.frame = *frame;
        it->second.tests_first = finish.opaque && !finish.depth_output && !finish.everything;
        it->second.share = Pollen::PixelShare(mini, finish);
        if (!lights.empty()) {
            it->second.linked.push_back({nil, @(lights.c_str())}); // Until it's joined
        }
    }
    return hash;
}

void PipelineCache::JoinPollen(PollenShader& shader, const PipelineKey& key, bool ahead) {
    const std::size_t num_frames = Pollen::Frames().size();
    id<MTLLibrary> pieces = pollen_libraries[num_frames];
    id<MTLLibrary> light_pieces = pollen_libraries[num_frames + 1];
    if (!pollen_frames[shader.frame] || !pieces || !light_pieces) {
        return; // Later
    }
    u64 base_hash = 0;
    bool color = false;
    MTL4RenderPipelineDescriptor* const desc =
        DescribePetal(pollen_frames[shader.frame], key, base_hash, color);
    PetalBase& base = petal_bases[base_hash];
    if (!desc || base.building || base.state) {
        return;
    }
    shader.joining = true;
    shader.holds_queen = !ahead;
    shader.wanted_since = std::chrono::steady_clock::now();
    ++(ahead ? joining_ahead : joining);
    if (const auto place = ReadyBase(key)) {
        shader.ready_bases[*place] = base_hash;
    }
    base.building = true;
    base.desc = desc;
    const u64 pipeline = Common::ComputeHash64(&key, sizeof(key));
    pipelines.insert_or_assign(pipeline, Pipeline{nil, true});
    base.waiting.push_back({pipeline, key, pollen_frames[shader.frame]});

    std::shared_ptr<Finished> shared = finished;
    id<MTLDevice> dev = device.Get();
    id<MTL4Compiler> compiler = NextJoinCompiler();
    const u64 hash = shader.hash;
    const Pollen::Mini mini = shader.mini;
    NSString* const lights = shader.linked.empty() ? nil : shader.linked[0].second;
    const auto asked = std::chrono::steady_clock::now();
    const auto join = [dev, mini, lights, pieces, light_pieces](
                          const Pollen::Wiring& wiring, NSError** error) -> id<MTLLibrary> {
        const auto inputs = [](NSUInteger count) {
            NSMutableArray<id<MTLFunctionStitchingNode>>* nodes = [NSMutableArray array];
            for (NSUInteger i = 0; i < count; ++i) {
                [nodes addObject:[[MTLFunctionStitchingInputNode alloc] initWithArgumentIndex:i]];
            }
            return nodes;
        };
        NSMutableArray<MTLFunctionStitchingGraph*>* graphs = [NSMutableArray array];
        NSMutableArray<id<MTLFunction>>* functions = [NSMutableArray array];
        const auto add_graph = [&](const char* name,
                                   NSArray<MTLFunctionStitchingFunctionNode*>* nodes) {
            NSArray* before = [nodes subarrayWithRange:NSMakeRange(0, nodes.count - 1)];
            MTLFunctionStitchingFunctionNode* last = nodes.lastObject;
            [graphs addObject:[[MTLFunctionStitchingGraph alloc] initWithFunctionName:@(name)
                                                                                nodes:before
                                                                           outputNode:last
                                                                           attributes:@[]]];
        };

        NSMutableArray<id<MTLFunctionStitchingNode>>* all = inputs(Pollen::Wiring::NumInputs);
        NSMutableArray<MTLFunctionStitchingFunctionNode*>* steps = [NSMutableArray array];
        NSMutableSet<NSString*>* names = [NSMutableSet set];
        for (const auto& node : wiring.nodes) {
            NSMutableArray<id<MTLFunctionStitchingNode>>* arguments = [NSMutableArray array];
            for (const u32 input : node.inputs) {
                [arguments addObject:all[input]];
            }
            NSString* name = @(node.piece.c_str());
            MTLFunctionStitchingFunctionNode* made =
                [[MTLFunctionStitchingFunctionNode alloc] initWithName:name
                                                             arguments:arguments
                                                   controlDependencies:@[]];
            [all addObject:made];
            [steps addObject:made];
            if (![names containsObject:name]) {
                [names addObject:name];
                id<MTLFunction> function = [name hasPrefix:@"block"]
                                               ? BlockStore::Get().Function(name)
                                               : [pieces newFunctionWithName:name];
                if (function) {
                    [functions addObject:function];
                }
            }
        }
        add_graph(Pollen::LinkedSteps, steps);
        if (lights) {
            if (id<MTLFunction> function = [light_pieces newFunctionWithName:lights]) {
                [functions addObject:function];
            }
            constexpr NSUInteger NumLightInputs = 8;
            add_graph(Pollen::LinkedLights,
                      @[ [[MTLFunctionStitchingFunctionNode alloc]
                                 initWithName:lights
                                    arguments:inputs(NumLightInputs)
                          controlDependencies:@[]] ]);
        }
        MTLStitchedLibraryDescriptor* desc = [MTLStitchedLibraryDescriptor new];
        desc.functionGraphs = graphs;
        desc.functions = functions;
        // (Not the call that comes back at once: Metal puts those behind all others that wait.)
        return [dev newLibraryWithStitchedDescriptor:desc error:error];
    };
    dispatch_async(join_queue, ^{
      @autoreleasepool {
          const auto text = [](NSError* error) {
              return error ? error.localizedDescription.UTF8String : "";
          };
          NSError* error = nil;
          id<MTLLibrary> library = nil;
          const auto blocks =
              BlockStore::Get().IsLoaded() ? Pollen::WireBlocks(mini) : std::nullopt;
          if (blocks) {
              library = join(*blocks, &error);
              if (!library) {
                  LOG_ERROR(Render, "Metal: Pollen couldn't join {} from blocks: {}", mini.Name(),
                            text(error));
              }
          }
          const bool from_blocks = library != nil;
          if (!library) {
              library = join(Pollen::Wire(mini), &error);
          }
          const double joined = MsSince(asked);
          id<MTLRenderPipelineState> state = nil;
          if (library) {
              NSMutableArray<MTL4FunctionDescriptor*>* functions = [NSMutableArray array];
              for (const char* name : {Pollen::LinkedSteps, Pollen::LinkedLights}) {
                  if (name == Pollen::LinkedLights && !lights) {
                      continue;
                  }
                  MTL4LibraryFunctionDescriptor* function = [MTL4LibraryFunctionDescriptor new];
                  function.library = library;
                  function.name = @(name);
                  [functions addObject:function];
              }
              MTL4StaticLinkingDescriptor* linking = [MTL4StaticLinkingDescriptor new];
              linking.privateFunctionDescriptors = functions;
              desc.fragmentStaticLinkingDescriptor = linking;
              state = [compiler newRenderPipelineStateWithDescriptor:desc
                                                 compilerTaskOptions:nil
                                                               error:&error];
          }
          if (state) {
              LOG_INFO(Render,
                       "Metal: {} joined from {} after {:.1f} ms, its pipeline after {:.1f}",
                       mini.Name(), from_blocks ? "blocks" : "pieces", joined, MsSince(asked));
          } else {
              LOG_ERROR(Render, "Metal: Pollen couldn't join {}: {}", mini.Name(), text(error));
          }
          std::scoped_lock lock{shared->mutex};
          shared->pollen_joined.emplace_back(hash, library);
          shared->petal_bases.emplace_back(base_hash, state);
      }
    });
}

id<MTLRenderPipelineState> PipelineCache::GetPollenPipeline(PipelineKey key) {
    if (!SuitsPollen()) {
        return nil;
    }
    const bool has_color = !key.shadow && key.color != VideoCore::PixelFormat::Invalid;
    const bool self_blend = has_color && (current->reads_destination || reads_color);
    if (!self_blend) {
        bool fits = false;
        PollenShader* const ready = FindReadyPollen(key, false, &fits);
        // If none fits, blocks draw what it takes until that's joined, and a bigger one only until
        // the blocks are there. Without a color there's always one that can, and the joined ones
        // are for draws with all their stages.
        if ((!ready || !fits) && (has_color || key.shadow)) {
            if (id<MTLRenderPipelineState> state = GetJoinedPollen(key)) {
                return state;
            }
            if (id<MTLRenderPipelineState> state = has_color ? GetCalledPollen(key) : nil) {
                return state;
            }
        }
        if (ready) {
            if (id<MTLRenderPipelineState> state =
                    UsePollen(*ready, fits, GetReadyPollen(key, *ready))) {
                return state;
            }
        }
    }
    // One that blends by itself: for what pipelines can't do, and until the draw's is finished
    if (PollenShader* const blends = has_color ? FindReadyPollen(key, true) : nullptr) {
        return UsePollen(*blends, self_blend, GetReadyPollen(key, *blends));
    }
    return nil;
}

id<MTLRenderPipelineState> PipelineCache::GetJoinedPollen(PipelineKey key) {
    key.fs_hash = PollenOf(key.depth != VideoCore::PixelFormat::Invalid);
    if (key.fs_hash == 0) {
        return nil;
    }
    PollenShader& shader = pollen_shaders.at(key.fs_hash);
    if (!pollen_glue || shader.failed) {
        return nil;
    }
    const u64 hash = Common::ComputeHash64(&key, sizeof(key));
    const auto it = pipelines.find(hash);
    if (it != pipelines.end()) {
        if (it->second.state && !shader.drawn) {
            shader.drawn = true;
            LOG_INFO(Render, "Metal: Pollen's {} joined after {:.1f} ms, there after {:.1f}",
                     shader.mini.Name(), shader.joined_ms, MsSince(shader.wanted_since));
        }
        return UsePollen(shader, true, it->second.state);
    }
    if (!shader.linked.empty() && shader.linked[0].first) {
        pipelines.emplace(hash, Pipeline{nil, true});
        const auto place = ReadyBase(key);
        const auto base = petal_bases.find(place ? shader.ready_bases[*place] : 0);
        const bool has_color = !key.shadow && key.color != VideoCore::PixelFormat::Invalid;
        if (has_color && base != petal_bases.end() && base->second.state) {
            // Only its output is new, so it's there at once.
            id<MTLRenderPipelineState> state = FinishForDraw({hash, key, nil});
            if (state) {
                pipelines[hash] = Pipeline{state, false};
            }
            return UsePollen(shader, true, state);
        }
        Build(hash, pollen_frames[shader.frame], key);
        return nil;
    }
    if (shader.joining && !shader.holds_queen) {
        shader.holds_queen = true;
        joining_ahead -= std::min<std::size_t>(joining_ahead, 1);
        ++joining;
    }
    if (!shader.joining) {
        JoinPollen(shader, key);
    } else if (std::ranges::find(shader.keys, key) == shader.keys.end()) {
        shader.keys.push_back(key); // Started once it's joined
    }
    return nil;
}

void PipelineCache::DescribeOpen(MTL4RenderPipelineDescriptor* desc, MTLVertexDescriptor* layout,
                                 bool color) {
    desc.vertexDescriptor = layout;
    desc.inputPrimitiveTopology = MTLPrimitiveTopologyClassTriangle;
    desc.rasterSampleCount = 1;
    MTL4RenderPipelineColorAttachmentDescriptor* attachment = desc.colorAttachments[0];
    if (color) {
        attachment.pixelFormat = MTLPixelFormatUnspecialized;
        attachment.writeMask = MTLColorWriteMaskUnspecialized;
        attachment.blendingState = MTL4BlendStateUnspecialized;
    } else {
        attachment.pixelFormat = MTLPixelFormatInvalid;
    }
}

MTL4RenderPipelineDescriptor* PipelineCache::DescribeCaller(u32 frame, bool interpreted,
                                                            bool single) {
    id<MTLLibrary> library = BlockStore::Get().Caller(frame);
    id<MTLFunction> vertex =
        interpreted ? vertex_shaders[InterpreterHash].function : vertex_function;
    const auto source = sources.find((__bridge const void*)vertex);
    if (!library || !vertex || source == sources.end()) {
        return nil;
    }
    MTL4LibraryFunctionDescriptor* vertices = [MTL4LibraryFunctionDescriptor new];
    vertices.library = source->second.library;
    vertices.name = source->second.name;
    MTL4LibraryFunctionDescriptor* pixels = [MTL4LibraryFunctionDescriptor new];
    pixels.library = library;
    pixels.name = @"fs_uber";
    MTLFunctionConstantValues* values = [MTLFunctionConstantValues new];
    if (single) {
        const u32 calls = 1;
        [values setConstantValue:&calls type:MTLDataTypeUInt atIndex:0];
    }
    MTL4SpecializedFunctionDescriptor* special = [MTL4SpecializedFunctionDescriptor new];
    special.functionDescriptor = pixels;
    special.constantValues = values;
    MTL4RenderPipelineDescriptor* desc = [MTL4RenderPipelineDescriptor new];
    desc.vertexFunctionDescriptor = vertices;
    desc.fragmentFunctionDescriptor = special;
    desc.supportFragmentBinaryLinking = YES;
    DescribeOpen(desc, interpreted ? nil : vertex_descriptor, true);
    return desc;
}

void PipelineCache::PrepareBlocks(const std::function<bool()>& stop) {
    if (!use_pollen) {
        return;
    }
    BlockStore& store = BlockStore::Get();
    store.Load(device.Get(), profile);
    NSMutableArray<MTL4RenderPipelineDescriptor*>* callers = [NSMutableArray array];
    for (u32 frame = 0; frame < Pollen::Frames().size(); ++frame) {
        for (const bool interpreted : {false, true}) {
            for (const bool single : {false, true}) {
                if (MTL4RenderPipelineDescriptor* desc =
                        DescribeCaller(frame, interpreted, single)) {
                    [callers addObject:desc];
                }
            }
        }
    }
    // The menus need something, too.
    store.Finish(callers, std::max<std::size_t>(queen_limit - 1, 1), stop);
}

bool PipelineCache::WantsBlocks() const {
    return use_pollen && !BlockStore::Get().IsFinished();
}

id<MTLRenderPipelineState> PipelineCache::GetCalledPollen(PipelineKey key, bool is_drawn) {
    if (!pollen_call || !ReadyBase(key) || !BlockStore::Get().IsLoaded()) {
        return nil;
    }
    const u64 fs_hash = PollenOf(key.depth != VideoCore::PixelFormat::Invalid);
    if (fs_hash == 0) {
        return nil;
    }
    const PollenShader& shader = pollen_shaders.at(fs_hash);
    key.fs_hash = fs_hash;
    key.depth = VideoCore::PixelFormat::Invalid; // The same with every depth format
    key.layout_hash = 0;
    const u64 hash = Common::ComputeHash64(&key, sizeof(key));
    const auto [it, is_new] = called.try_emplace(hash);
    if (is_new) {
        Called wanted;
        wanted.calls = Pollen::Split(shader.mini);
        wanted.share = Pollen::CallsShare(wanted.calls);
        MTL4RenderPipelineDescriptor* desc =
            wanted.calls.count == 0
                ? nil
                : DescribeCaller(shader.frame, key.vs_hash != 0, wanted.calls.count == 1);
        if (!desc) {
            return nil; // Never
        }
        // Its own blocks are the only ones in its table.
        std::vector<u32> blocks;
        for (u32 i = 0; i < wanted.calls.count; ++i) {
            u32& block = wanted.calls.calls[i].block;
            const auto place = std::ranges::find(blocks, block);
            const u32 at = static_cast<u32>(place - blocks.begin());
            if (place == blocks.end()) {
                blocks.push_back(block);
            }
            block = at;
        }
        MTL4RenderPipelineDescriptor* output = [desc copy];
        SetPetalOutput(output, key);
        const auto soon = std::make_shared<Called>(wanted);
        dispatch_semaphore_t done = dispatch_semaphore_create(0);
        std::shared_ptr<Finished> shared = finished;
        id<MTL4Compiler> compiler = NextJoinCompiler();
        const auto asked = std::chrono::steady_clock::now();
        const std::string name = shader.mini.Name();
        dispatch_async(join_queue, ^{
          @autoreleasepool {
              BlockStore& store = BlockStore::Get();
              NSMutableArray<id<MTL4BinaryFunction>>* functions = [NSMutableArray array];
              for (const u32 block : blocks) {
                  if (id<MTL4BinaryFunction> function = store.Take(block, compiler)) {
                      [functions addObject:function];
                  }
              }
              const double taken = MsSince(asked);
              MTL4RenderPipelineDynamicLinkingDescriptor* linking =
                  [MTL4RenderPipelineDynamicLinkingDescriptor new];
              linking.fragmentLinkingDescriptor.maxCallStackDepth = 1;
              linking.fragmentLinkingDescriptor.binaryLinkedFunctions = functions;
              NSError* error = nil;
              id<MTLRenderPipelineState> open = nil;
              bool kept = false;
              if (functions.count == blocks.size()) {
                  open = [store.Callers() newRenderPipelineStateWithDescriptor:desc
                                                      dynamicLinkingDescriptor:linking
                                                                         error:&error];
                  kept = open != nil;
                  if (!open) {
                      open = [compiler newRenderPipelineStateWithDescriptor:desc
                                                   dynamicLinkingDescriptor:linking
                                                        compilerTaskOptions:nil
                                                                      error:&error];
                  }
              }
              id<MTLRenderPipelineState> state =
                  open ? [compiler newRenderPipelineStateBySpecializationWithDescriptor:output
                                                                               pipeline:open
                                                                                  error:&error]
                       : nil;
              if (state) {
                  MTLVisibleFunctionTableDescriptor* size = [MTLVisibleFunctionTableDescriptor new];
                  size.functionCount = functions.count;
                  constexpr MTLRenderStages Stage = MTLRenderStageFragment;
                  soon->table = [state newVisibleFunctionTableWithDescriptor:size stage:Stage];
                  for (NSUInteger i = 0; i < functions.count; ++i) {
                      [soon->table setFunction:[state functionHandleWithBinaryFunction:functions[i]
                                                                                 stage:Stage]
                                       atIndex:i];
                  }
                  soon->state = state;
                  LOG_INFO(Render,
                           "Metal: {} has its {} blocks after {:.1f} ms, its caller {} after "
                           "{:.1f}",
                           name, blocks.size(), taken, kept ? "found" : "made", MsSince(asked));
              } else {
                  LOG_ERROR(Render, "Metal: no blocks for {}: {}", name,
                            error ? error.localizedDescription.UTF8String : "");
              }
              {
                  std::scoped_lock lock{shared->mutex};
                  shared->called.emplace_back(hash, *soon);
              }
              dispatch_semaphore_signal(done);
          }
        });
        it->second.soon = soon;
        it->second.done = done;
    }
    if (!is_drawn) {
        return nil;
    }
    if (it->second.soon) {
        constexpr double Longest = 0.8;
        if (!MayWait(Longest) || !WaitFor(it->second.done, Longest)) {
            return nil;
        }
        const Called made = *it->second.soon;
        it->second = made;
    }
    if (!it->second.state) {
        return nil;
    }
    id<MTLRenderPipelineState> state = UsePollen(shader, true, it->second.state);
    using_called = &it->second;
    return state;
}

bool PipelineCache::IsJoined(u64 fs_hash) const {
    const auto it = pollen_shaders.find(fs_hash);
    return it != pollen_shaders.end() && !it->second.ready;
}

void PipelineCache::StartUbershaders() {
    using Pica::Shader::Generator::GLSL::UberVariant;
    for (u32 variant = 0; variant < Libraries::NumBloomLibraries; ++variant) {
        const std::string source = Libraries::BloomLibrary(profile, variant);
        if (id<MTLLibrary> library = Prebuilt(fmt::format("bloom_{}", variant), source)) {
            std::scoped_lock lock{finished->mutex};
            finished->bloom_libraries.emplace_back(variant, library);
            continue;
        }
        std::shared_ptr<Finished> shared = finished;
        @autoreleasepool {
            id<MTLDevice> dev = device.Get();
            NSString* text = @(source.c_str());
            MTLCompileOptions* options = CompileOptions();
            dispatch_async(BackgroundQueue(), ^{
              [dev newLibraryWithSource:text
                                options:options
                      completionHandler:^(id<MTLLibrary> library, NSError* error) {
                        if (!library) {
                            LOG_ERROR(Render, "Metal: Bloom library {} didn't compile: {}", variant,
                                      error ? error.localizedDescription.UTF8String : "");
                        }
                        std::scoped_lock lock{shared->mutex};
                        shared->bloom_libraries.emplace_back(variant, library);
                      }];
            });
        }
    }
    vertex_shaders[InterpreterHash].compiling = true;
    const std::string interpreter = Pica::Shader::Generator::MSL::GenerateVertexInterpreterShader();
    id<MTLLibrary> interpreter_library = Prebuilt("vs_interpreter", interpreter);
    if (id<MTLFunction> function = [interpreter_library newFunctionWithName:@"vs_main"]) {
        Register(function, interpreter_library, @"vs_main");
        std::scoped_lock lock{finished->mutex};
        finished->vertex_shaders.emplace_back(InterpreterHash, function);
    } else {
        CompileInBackground(InterpreterHash, interpreter, true);
    }
    for (u32 index = 0; index < NumUberFunctions; ++index) {
        const std::string source = Libraries::Ubershader(profile, index);
        id<MTLLibrary> library = Prebuilt(fmt::format("uber_{}", index), source);
        if (id<MTLFunction> function = [library newFunctionWithName:@"fs_uber"]) {
            Register(function, library, @"fs_uber");
            std::scoped_lock lock{finished->mutex};
            finished->ubershaders.emplace_back(index, function);
            continue;
        }
        std::shared_ptr<Finished> shared = finished;
        @autoreleasepool {
            id<MTLDevice> dev = device.Get();
            NSString* text = @(source.c_str());
            MTLCompileOptions* options = CompileOptions();
            dispatch_async(BackgroundQueue(), ^{
              [dev newLibraryWithSource:text
                                options:options
                      completionHandler:^(id<MTLLibrary> library, NSError* error) {
                        id<MTLFunction> function =
                            library ? [library newFunctionWithName:@"fs_uber"] : nil;
                        if (!function) {
                            LOG_ERROR(Render, "Metal: ubershader {} didn't compile: {}", index,
                                      error ? error.localizedDescription.UTF8String : "");
                        }
                        std::scoped_lock lock{shared->mutex};
                        shared->ubershaders.emplace_back(index, function);
                        if (function) {
                            shared->sources.push_back({function, library, @"fs_uber"});
                        }
                      }];
            });
        }
    }
}

void PipelineCache::CollectFinished() {
    decltype(Finished::shaders) shaders;
    decltype(Finished::pipelines) built;
    decltype(Finished::ubershaders) ubers;
    decltype(Finished::vertex_shaders) vertex;
    decltype(Finished::bloom_libraries) libraries;
    decltype(Finished::pollen_libraries) pollen_parts;
    decltype(Finished::pollen_joined) joined;
    decltype(Finished::called) new_called;
    decltype(Finished::sources) new_sources;
    decltype(Finished::petal_bases) bases;
    decltype(Finished::petal_retries) retries;
    decltype(Finished::ready_bases) found;
    bool new_found = false;
    {
        std::scoped_lock lock{finished->mutex};
        if (finished->shaders.empty() && finished->pipelines.empty() &&
            finished->ubershaders.empty() && finished->vertex_shaders.empty() &&
            finished->bloom_libraries.empty() && finished->petal_bases.empty() &&
            finished->petal_retries.empty() && finished->pollen_libraries.empty() &&
            finished->pollen_joined.empty() && finished->called.empty() &&
            (ready_found || !finished->ready_found) &&
            (ready_finished || !finished->ready_finished)) {
            return;
        }
        ++arrivals;
        shaders.swap(finished->shaders);
        built.swap(finished->pipelines);
        ubers.swap(finished->ubershaders);
        vertex.swap(finished->vertex_shaders);
        libraries.swap(finished->bloom_libraries);
        pollen_parts.swap(finished->pollen_libraries);
        joined.swap(finished->pollen_joined);
        new_called.swap(finished->called);
        new_sources.swap(finished->sources);
        bases.swap(finished->petal_bases);
        retries.swap(finished->petal_retries);
        found.swap(finished->ready_bases);
        new_found = finished->ready_found && !ready_found;
        ready_finished = finished->ready_finished;
    }
    for (const FunctionSource& source : new_sources) {
        Register(source.function, source.library, source.name, source.constants);
    }
    for (const auto& entry : shaders) {
        QueenDone(QueenFragment, entry.first);
    }
    for (const auto& entry : vertex) {
        QueenDone(QueenVertex, entry.first);
    }
    for (const auto& entry : built) {
        QueenDone(QueenPipeline, entry.first);
    }
    for (const auto& entry : bases) {
        QueenDone(QueenPetalBase, entry.first);
    }
    const auto start = [this](id<MTLFunction> function, const std::vector<PipelineKey>& keys) {
        for (const PipelineKey& key : keys) {
            const u64 hash = Common::ComputeHash64(&key, sizeof(key));
            if (pipelines.try_emplace(hash, Pipeline{nil, true}).second) {
                Build(hash, function, key);
            }
        }
    };
    for (auto& [hash, library] : joined) {
        PollenShader& shader = pollen_shaders.at(hash);
        std::size_t& others = shader.holds_queen ? joining : joining_ahead;
        others -= std::min<std::size_t>(others, 1);
        shader.failed = library == nil;
        shader.joined_ms = MsSince(shader.wanted_since);
        const bool lit = !shader.linked.empty();
        shader.linked.clear();
        if (library) {
            shader.linked.emplace_back(library, @(Pollen::LinkedSteps));
            if (lit) {
                shader.linked.emplace_back(library, @(Pollen::LinkedLights));
            }
            for (const auto& [from, name] : shader.linked) {
                if (![from.functionNames containsObject:name]) {
                    LOG_ERROR(Render, "Metal: {} isn't in what Pollen joined, only {}",
                              name.UTF8String,
                              [from.functionNames componentsJoinedByString:@", "].UTF8String);
                }
            }
            start(pollen_frames[shader.frame], shader.keys);
        }
        shader.keys.clear();
    }
    // (Only those: more of a joined shader's pipelines take no time to speak of.)
    if (!joined.empty()) {
        QueenPump();
    }
    for (auto& [base_hash, state] : bases) {
        const auto it = petal_bases.find(base_hash);
        if (it == petal_bases.end()) {
            continue;
        }
        PetalBase& base = it->second;
        base.building = false;
        if (!base.state) {
            base.state = state;
        }
        base.failed = base.state == nil;
        std::vector<PetalWaiter> waiting;
        waiting.swap(base.waiting);
        for (const PetalWaiter& waiter : waiting) {
            if (base.failed) {
                PetalFallback(waiter);
            } else if (!waiter.key.shadow && waiter.key.color != VideoCore::PixelFormat::Invalid) {
                PetalSpecialize(base, waiter);
            } else {
                // No color output: the open pipeline is the draw's own (picked up next time).
                std::scoped_lock lock{finished->mutex};
                finished->pipelines.emplace_back(waiter.hash, base.state);
            }
        }
    }
    for (const PetalWaiter& waiter : retries) {
        PetalFallback(waiter);
    }
    for (auto& [variant, library] : libraries) {
        bloom_libraries[variant] = library;
    }
    // Each background compile gives one shader back.
    compiles_in_flight -= std::min<std::size_t>(compiles_in_flight, shaders.size() + vertex.size());
    if (!startup_ready && std::ranges::all_of(ubershaders, [](id f) { return f != nil; }) &&
        std::ranges::all_of(bloom_libraries, [](id l) { return l != nil; }) &&
        vertex_shaders[InterpreterHash].function) {
        startup_ready = true;
        LOG_INFO(
            Render, "Metal: startup shaders ready after {:.0f} ms",
            std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - created)
                .count());
    }
    for (auto& [hash, function] : vertex) {
        const auto it = vertex_shaders.find(hash);
        if (it != vertex_shaders.end()) {
            it->second.compiling = false;
            it->second.function = function;
            it->second.failed = function == nil;
        }
    }
    for (auto& [hash, one] : new_called) {
        called[hash] = one;
    }
    for (auto& [index, library] : pollen_parts) {
        pollen_libraries[index] = library;
        if (index < Pollen::Frames().size() && library) {
            pollen_frames[index] = [library newFunctionWithName:@"fs_uber"];
            Register(pollen_frames[index], library, @"fs_uber");
        }
    }
    if (ready_pollen.empty()) {
        StartReadyPollen();
    }
    if (new_found) {
        ready_found = true;
        for (auto& [base_hash, state] : found) {
            petal_bases.at(base_hash).state = state;
        }
        FinishReadyPollen();
        CompileReadyPollen();
    }
    for (auto& [hash, function] : shaders) {
        if (const auto material = materials.find(hash); material != materials.end()) {
            material->second.function = function;
            material->second.failed = function == nil;
            if (function) {
                start(function, material->second.keys);
            }
            if (function && use_open_materials && petal) {
                // The open pipelines: a draw only needs its formats and blending added then.
                for (const u64 vs_hash : {u64{0}, InterpreterHash}) {
                    PipelineKey key{};
                    key.fs_hash = hash;
                    key.vs_hash = vs_hash;
                    key.color = VideoCore::PixelFormat::RGBA8;
                    key.depth = VideoCore::PixelFormat::D24S8;
                    key.write_mask = 0xF;
                    const auto vertex_shader = vertex_shaders.find(vs_hash);
                    if (vs_hash == 0 ||
                        (vertex_shader != vertex_shaders.end() && vertex_shader->second.function)) {
                        start(function, {key});
                    }
                }
            }
            continue;
        }
        const auto it = fragment_shaders.find(hash);
        if (it == fragment_shaders.end() || !it->second.compiling) {
            continue;
        }
        if (!function && it->second.bloom) {
            // Couldn't be specialized: its own source, then.
            it->second.bloom = false;
            CompileInBackground(hash, FragmentSource(it->second.config));
            continue;
        }
        it->second.compiling = false;
        it->second.function = function;
        it->second.failed = function == nil;
        if (function) {
            start(function, it->second.wanted);
        }
        it->second.wanted.clear();
    }
    for (auto& [hash, state] : built) {
        pipelines.insert_or_assign(hash, Pipeline{state, false});
        prewarming.erase(hash);
        if (rest_in_flight.erase(hash) && rest_in_flight.empty() && rest_queue.empty()) {
            rest_done = true;
            LOG_INFO(Render,
                     "Metal: {} more ubershader pipelines ready after {:.0f} ms, {} open ones came "
                     "with the app, {} didn't",
                     rest_total,
                     std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() -
                                                               created)
                         .count(),
                     finished_found, finished_missing);
        }
    }
    const auto interpreter = vertex_shaders.find(InterpreterHash);
    const bool have_interpreter =
        interpreter != vertex_shaders.end() && interpreter->second.function;
    for (auto& [index, function] : ubers) {
        ubershaders[index] = function;
        if (!function) {
            continue;
        }
        PrewarmUber(index, 0);
        if (have_interpreter) {
            PrewarmUber(index, InterpreterHash);
        }
    }
    if (have_interpreter && !interpreter_prewarmed) {
        interpreter_prewarmed = true;
        for (u32 index = 0; index < NumUberFunctions; ++index) {
            if (ubershaders[index]) {
                PrewarmUber(index, InterpreterHash);
            }
        }
    }
    if (interpreter_prewarmed && !rest_prewarmed && prewarming.empty() && startup_ready) {
        rest_prewarmed = true;
        QueueUberRest();
    }
    if (!rest_queue.empty()) {
        PumpUberRest();
    }
    if (petal_script && IsPrepared()) {
        SavePipelineScript();
    }
}

void PipelineCache::Prewarm(const PipelineKey& key, u32 index) {
    const u64 hash = Common::ComputeHash64(&key, sizeof(key));
    if (!pipelines.contains(hash)) {
        pipelines.emplace(hash, Pipeline{nil, true});
        prewarming.insert(hash);
        // (The first ones all at once: nothing draws before they're ready.)
        Build(hash, ubershaders[index], key);
    }
}

void PipelineCache::QueueUberRest() {
    // Most likely first: RGB565 (whole scenes, effects), depth alone, then the rarer formats; the
    // smaller variants before General. Trivial (CPU) and interpreter vertices for each.
    using VideoCore::PixelFormat;
    struct Target {
        PixelFormat color, depth;
    };
    static constexpr std::array<Target, 9> targets{{
        {PixelFormat::RGB565, PixelFormat::Invalid},
        {PixelFormat::RGB565, PixelFormat::D24S8},
        {PixelFormat::Invalid, PixelFormat::D24S8},
        {PixelFormat::RGBA4, PixelFormat::Invalid},
        {PixelFormat::RGB5A1, PixelFormat::Invalid},
        {PixelFormat::RGB8, PixelFormat::Invalid},
        {PixelFormat::RGBA4, PixelFormat::D24S8},
        {PixelFormat::RGB5A1, PixelFormat::D24S8},
        {PixelFormat::RGB8, PixelFormat::D24S8},
    }};
    std::vector<u32> indices{2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 0, 1};
    for (u32 index = Libraries::TierUbershaderBase; index < Libraries::NumUbershaders; ++index) {
        indices.push_back(index);
    }
    for (const Target& target : targets) {
        for (const u32 index : indices) {
            const bool color = target.color != PixelFormat::Invalid;
            const bool depth = target.depth != PixelFormat::Invalid;
            const bool self_blend = Libraries::UbershaderSelfBlends(index);
            // Self-blending needs a color target; General with a depth output (0, 1) a depth
            // buffer.
            if ((self_blend && !color) || (Libraries::UbershaderWritesDepth(index) && !depth) ||
                !ubershaders[index]) {
                continue;
            }
            for (const u64 vs_hash : {u64{0}, InterpreterHash}) {
                PipelineKey key{};
                key.fs_hash = UberHashBase + index;
                key.write_mask = 0xF;
                key.vs_hash = vs_hash;
                key.color = target.color;
                key.depth = target.depth;
                const u64 hash = Common::ComputeHash64(&key, sizeof(key));
                if (!pipelines.contains(hash)) {
                    pipelines.emplace(hash, Pipeline{nil, true});
                    rest_queue.push_back({key, index});
                }
            }
        }
    }
    rest_total = rest_queue.size();
    PumpUberRest();
}

void PipelineCache::PumpUberRest() {
    // A few at a time: a pipeline a draw needs now is made after the ones Metal already has.
    // None while the game's own shaders compile: those end ubershader draws, which cost far more
    // GPU time.
    const std::size_t in_flight = alone ? queen_limit * 2 : 2;
    while (compiles_in_flight == 0 && rest_in_flight.size() < in_flight && !rest_queue.empty()) {
        const auto [key, index] = rest_queue.front();
        rest_queue.pop_front();
        const u64 hash = Common::ComputeHash64(&key, sizeof(key));
        const auto it = pipelines.find(hash);
        if (it != pipelines.end() && it->second.state) {
            continue; // A draw needed it first.
        }
        rest_in_flight.insert(hash);
        @autoreleasepool {
            Build(hash, ubershaders[index], key);
        }
    }
}

void PipelineCache::PrewarmUber(u32 index, u64 vs_hash) {
    // The pipelines most draws will want, so they're there when they do.
    if (index == ShadowUbershader) {
        PipelineKey key{};
        key.fs_hash = UberHashBase + index;
        key.shadow = 1;
        key.write_mask = 0xF;
        key.vs_hash = vs_hash;
        Prewarm(key, index);
        return;
    }
    if (Libraries::IsOpenShape(index)) {
        return; // With the rest
    }
    // And RGB565 without depth, which games draw effects into right as they start.
    struct Target {
        VideoCore::PixelFormat color, depth;
    };
    for (const auto [color, depth] :
         {Target{VideoCore::PixelFormat::RGBA8, VideoCore::PixelFormat::D24S8},
          Target{VideoCore::PixelFormat::RGBA8, VideoCore::PixelFormat::Invalid},
          Target{VideoCore::PixelFormat::RGB565, VideoCore::PixelFormat::Invalid}}) {
        if (Libraries::UbershaderWritesDepth(index) && depth == VideoCore::PixelFormat::Invalid) {
            continue; // Writes the depth: never used without a depth buffer
        }
        PipelineKey key{};
        key.fs_hash = UberHashBase + index;
        key.color = color;
        key.depth = depth;
        key.write_mask = 0xF;
        key.vs_hash = vs_hash;
        Prewarm(key, index);
    }
}

const Pica::Shader::Generator::PicaVSConfig* PipelineCache::UseVertexInterpreter() {
    const auto it = vertex_shaders.find(InterpreterHash);
    if (it == vertex_shaders.end() || !it->second.function || !vs_config) {
        return nullptr;
    }
    current_vs = InterpreterHash;
    current_layout = 0;
    ++queen_vs_draws[vs_config->Hash()];
    return &*vs_config;
}

void PipelineCache::CompileInBackground(u64 hash, const std::string& source, bool vertex) {
    ++compiles_in_flight;
    std::shared_ptr<Finished> shared = finished;
    @autoreleasepool {
        id<MTLDevice> dev = device.Get();
        NSString* text = @(source.c_str());
        MTLCompileOptions* options = CompileOptions();
        QueenDispatch(vertex ? QueenVertex : QueenFragment, hash, hash, ^{
          [dev
              newLibraryWithSource:text
                           options:options
                 completionHandler:^(id<MTLLibrary> library, NSError* error) {
                   id<MTLFunction> function =
                       library ? [library newFunctionWithName:vertex ? @"vs_main" : @"fs_main"]
                               : nil;
                   if (!function) {
                       LOG_ERROR(Render, "Metal: shader {:016x} didn't compile: {}", hash,
                                 error ? error.localizedDescription.UTF8String : "");
                   }
                   std::scoped_lock lock{shared->mutex};
                   (vertex ? shared->vertex_shaders : shared->shaders).emplace_back(hash, function);
                   if (function && vertex) {
                       shared->sources.push_back({function, library, @"vs_main"});
                   }
                 }];
        });
    }
}

namespace {

MTLVertexFormat VertexFormat(u8 type, u8 size) {
    using Format = Pica::PipelineRegs::VertexAttributeFormat;
    static constexpr std::array<std::array<MTLVertexFormat, 4>, 4> table{{
        {MTLVertexFormatChar, MTLVertexFormatChar2, MTLVertexFormatChar3, MTLVertexFormatChar4},
        {MTLVertexFormatUChar, MTLVertexFormatUChar2, MTLVertexFormatUChar3, MTLVertexFormatUChar4},
        {MTLVertexFormatShort, MTLVertexFormatShort2, MTLVertexFormatShort3, MTLVertexFormatShort4},
        {MTLVertexFormatFloat, MTLVertexFormatFloat2, MTLVertexFormatFloat3, MTLVertexFormatFloat4},
    }};
    static_assert(static_cast<u32>(Format::BYTE) == 0 && static_cast<u32>(Format::UBYTE) == 1 &&
                  static_cast<u32>(Format::SHORT) == 2 && static_cast<u32>(Format::FLOAT) == 3);
    return table[type & 3][std::clamp<u8>(size, 1, 4) - 1];
}

} // Anonymous namespace

bool PipelineCache::UseProgrammableVertexShader(const Pica::RegsInternal& regs,
                                                Pica::ShaderSetup& setup,
                                                const VertexLayout& layout) {
    CollectFinished();

    Pica::Shader::Generator::PicaVSConfig config{regs, setup};
    config.state.used_input_vertex_attributes = 16;
    for (u32 i = 0; i < 16; ++i) {
        auto& attribute = config.state.input_vertex_attributes[i];
        attribute.location = static_cast<u8>(i);
        attribute.type = layout.attributes[i].type;
        attribute.size = layout.attributes[i].size;
    }
    vs_config = config;
    const u64 hash = config.Hash();
    auto [it, is_new] = vertex_shaders.try_emplace(hash);
    VertexShader& shader = it->second;
    if (is_new) {
        VideoCore::Bump(VideoCore::g_perf_counters.new_vs_configs);
        AddVertexShader(hash, setup, config);
    }
    if (noted && noted->programs.insert(hash).second) {
        const auto code = std::span{setup.GetProgramCode()}.first(setup.GetBiggestProgramSize());
        const auto swizzles =
            std::span{setup.GetSwizzleData()}.first(setup.GetBiggestSwizzleSize());
        noted->list.programs.push_back(
            {config, {code.begin(), code.end()}, {swizzles.begin(), swizzles.end()}});
    }
    if (!shader.function) {
        return false;
    }

    current_vs = hash;
    current_layout = AddVertexLayout(layout);
    return true;
}

void PipelineCache::AddVertexShader(u64 hash, const Pica::ShaderSetup& setup,
                                    const Pica::Shader::Generator::PicaVSConfig& config) {
    using Pica::Shader::Generator::AttribLoadFlags;
    using Format = Pica::PipelineRegs::VertexAttributeFormat;
    VertexShader& shader = vertex_shaders[hash];
    Pica::Shader::Generator::ExtraVSConfig extra{};
    extra.use_clip_planes = 1;
    extra.separable_shader = 1;
    extra.sanitize_mul = profile.enable_accurate_mul ? 1 : 0;
    // Metal reads whole numbers as whole numbers: the shader makes them floats.
    for (u32 i = 0; i < 16; ++i) {
        const auto type = static_cast<Format>(config.state.input_vertex_attributes[i].type);
        extra.load_flags[i] = type == Format::FLOAT   ? AttribLoadFlags::Float
                              : type == Format::UBYTE ? AttribLoadFlags::Uint
                                                      : AttribLoadFlags::Sint;
    }
    const std::string source =
        Pica::Shader::Generator::MSL::GenerateVertexShader(setup, config, extra);
    if (source.empty()) {
        shader.failed = true;
    } else if (use_ubershaders) {
        shader.compiling = true;
        CompileInBackground(hash, source, true);
    } else {
        shader.function = Compile(source, true);
        shader.failed = shader.function == nil;
    }
}

u64 PipelineCache::AddVertexLayout(const VertexLayout& layout) {
    const u64 layout_hash = Common::ComputeHash64(&layout, sizeof(layout)) | 1;
    if (!vertex_layouts.contains(layout_hash)) {
        known_layouts.emplace(layout_hash, layout);
        MTLVertexDescriptor* desc = [MTLVertexDescriptor vertexDescriptor];
        for (u32 i = 0; i < 16; ++i) {
            const auto& attribute = layout.attributes[i];
            desc.attributes[i].format = VertexFormat(attribute.type, attribute.size);
            desc.attributes[i].offset = attribute.offset;
            desc.attributes[i].bufferIndex =
                Pica::Shader::Generator::MSL::Binding::VertexBuffers + attribute.binding;
        }
        for (u32 i = 0; i < layout.binding_count; ++i) {
            const u32 buffer = Pica::Shader::Generator::MSL::Binding::VertexBuffers + i;
            if (layout.strides[i] == 0) {
                // Every vertex reads the first element; Metal still wants a stride.
                desc.layouts[buffer].stepFunction = MTLVertexStepFunctionConstant;
                desc.layouts[buffer].stepRate = 0;
                desc.layouts[buffer].stride = sizeof(float) * 4;
            } else {
                desc.layouts[buffer].stepFunction = MTLVertexStepFunctionPerVertex;
                desc.layouts[buffer].stride = layout.strides[i];
            }
        }
        vertex_layouts.emplace(layout_hash, desc);
    }
    return layout_hash;
}

namespace {
// The GPU's times of the first pictures with a configuration say what it takes after that.
constexpr u64 NewFrames = 4;
} // Anonymous namespace

bool PipelineCache::IsNew(u64 frame) {
    if (!current->first_frame) {
        current->first_frame = frame;
    }
    return frame - *current->first_frame < NewFrames;
}

std::optional<PipelineCache::Known> PipelineCache::LastShare(const Pica::Shader::FSConfig& config,
                                                             u64 frame) const {
    const auto it = fragment_shaders.find(config.Hash());
    if (it == fragment_shaders.end() || !(it->second.config == config)) {
        return std::nullopt;
    }
    const FragmentShader& shader = it->second;
    if (!shader.last_share && !shader.function) {
        return std::nullopt;
    }
    return Known{shader.last_share.value_or(0.0),
                 frame - shader.first_frame.value_or(frame) < NewFrames};
}

std::optional<double> PipelineCache::ExpectedShare(const Pica::Shader::FSConfig& config,
                                                   bool has_depth) {
    if (!use_pollen || !ready_found) {
        return std::nullopt;
    }
    const auto [it, is_new] =
        expected_shares.try_emplace(Common::HashCombine(config.Hash(), has_depth ? 1 : 0));
    if (is_new) {
        Pica::Shader::Generator::GLSL::UberFSConfigData uber{};
        Pica::Shader::Generator::GLSL::PackUberFSConfig(config, profile, uber);
        uber = Pollen::Needed(uber, true);
        const auto finish = Pollen::FindFinish(uber, profile, false, has_depth);
        if (const auto ready = Pollen::FindReady(Pollen::Find(uber), finish, true)) {
            const Pollen::ReadyMini& mini = Pollen::ReadyMinis()[*ready];
            it->second = Pollen::PixelShare(mini.mini, Pollen::ReadyFinishes()[mini.finish]);
        }
    }
    return it->second;
}

void PipelineCache::UseFragmentShader(const Pica::Shader::FSConfig& config) {
    CollectFinished();
    const u64 hash = config.Hash();
    if (current && hash == current_hash && current->config == config) {
        return;
    }
    auto it = fragment_shaders.find(hash);
    if (it == fragment_shaders.end() || !(it->second.config == config)) {
        AddFragmentShader(config, hash);
        it = fragment_shaders.find(hash);
    }
    current = &it->second;
    current_hash = hash;
    current_reads_destination = current->reads_destination;
}

u32 PipelineCache::BloomIndex(
    const Pica::Shader::FSConfig& config,
    const Pica::Shader::Generator::GLSL::UberFSConfigData& uber) const {
    using Pica::Shader::Generator::GLSL::UberVariant;
    const auto variant = Pica::Shader::Generator::GLSL::GetUberVariant(uber, profile, false);
    if (const u32 lean = LeanBloom(variant, uber); lean != ~0u) {
        return lean;
    }
    const bool general_depth = variant == UberVariant::General && NeedsDepthOutput(uber) &&
                               !config.framebuffer.no_depth_output;
    if (const auto lean_variant = LeanDepthVariant(uber, false);
        lean_depth && lean_variant != UberVariant::General) {
        // Only the W-buffer made it General.
        if (!general_depth) {
            const u32 lean = LeanBloom(lean_variant, uber);
            return lean != ~0u ? lean : static_cast<u32>(lean_variant);
        }
        if (uber.light[0][0] == 0) {
            return Libraries::BloomLeanDepthLibrary(0);
        }
        if (const u32 tier = LeanTier(lean_variant, uber)) {
            return Libraries::BloomLeanDepthLibrary(tier);
        }
    }
    return general_depth ? Libraries::BloomDepthLibrary : static_cast<u32>(variant);
}

void PipelineCache::AddFragmentShader(const Pica::Shader::FSConfig& config, u64 hash) {
    FragmentShader shader{
        .config = config,
        .function = nil,
        .reads_destination = Pica::Shader::Generator::MSL::ReadsDestination(config, profile),
    };
    shader.uber_compatible =
        use_ubershaders &&
        Pica::Shader::Generator::MSL::IsUberShaderCompatible(config, {}, profile);
    if (shader.uber_compatible) {
        Pica::Shader::Generator::GLSL::PackUberFSConfig(config, profile, shader.uber);
        shader.light_tier = Pica::Shader::Generator::MSL::UberLightingTier(shader.uber);
        shader.stages_ready = Pica::Shader::Generator::MSL::StagesReady(shader.uber);
        shader.layer = Pica::Shader::Generator::MSL::GetLayer(shader.uber);
        shader.layer.plain &= use_plain;
        if (shader.layer.kind == LayerKind::Shape ? !use_shapes : !shader.layer.plain) {
            shader.layer.kind = shader.layer.plain ? LayerKind::Plain : LayerKind::Any;
        }
        shader.compiling = true;
        const u32 bloom_index = BloomIndex(config, shader.uber);
        id<MTLLibrary> library = bloom_libraries[bloom_index];
        // Bloom's libraries have no shadow rendering.
        if (library && !shader.reads_destination && !config.framebuffer.shadow_rendering) {
            shader.bloom = true;
            shader.material = AddMaterial(shader.uber, bloom_index);
            SpecializeInBackground(hash, shader.uber, library);
        } else {
            CompileInBackground(hash, FragmentSource(config));
        }
    } else {
        shader.function = Compile(FragmentSource(config), false);
        shader.failed = shader.function == nil;
    }
    fragment_shaders.insert_or_assign(hash, std::move(shader));
}

void PipelineCache::PreparePollen(const Pica::Shader::FSConfig& config) {
    if (!use_pollen || !pollen_glue || !ready_found ||
        !Pica::Shader::Generator::MSL::IsUberShaderCompatible(config, {}, profile) ||
        Pica::Shader::Generator::MSL::ReadsDestination(config, profile)) {
        return;
    }
    FragmentShader guess{.config = config, .function = nil, .uber_compatible = true};
    Pica::Shader::Generator::GLSL::PackUberFSConfig(config, profile, guess.uber);
    FragmentShader* const last = std::exchange(current, &guess);
    SCOPE_EXIT({ current = last; });
    const auto interpreter = vertex_shaders.find(InterpreterHash);
    PipelineKey key{}; // As most draws have it
    key.color = VideoCore::PixelFormat::RGBA8;
    key.depth = VideoCore::PixelFormat::D24S8;
    key.write_mask = 0xF;
    if (interpreter != vertex_shaders.end() && interpreter->second.function) {
        key.vs_hash = InterpreterHash;
    }
    bool fits = false;
    if (FindReadyPollen(key, false, &fits) && fits) {
        return;
    }
    key.fs_hash = PollenOf(true);
    if (key.fs_hash == 0) {
        return;
    }
    PollenShader& shader = pollen_shaders.at(key.fs_hash);
    if (!shader.joining && !shader.failed) {
        JoinPollen(shader, key, true);
    }
}

void PipelineCache::PrepareDraw(const Pica::Shader::FSConfig& config, PipelineKey key,
                                FramebufferRegs::LogicOp logic_op, bool arrays) {
    UseFragmentShader(config);
    const bool has_color = !key.shadow && key.color != VideoCore::PixelFormat::Invalid;
    const auto material = materials.find(current->material);
    if (!SuitsPollen() || !has_color || current->function ||
        (material != materials.end() && material->second.function)) {
        return;
    }
    SetBlendState(key, logic_op);
    if (current->reads_destination || reads_color) {
        return;
    }
    const auto interpreter = vertex_shaders.find(InterpreterHash);
    if (arrays && interpreter != vertex_shaders.end() && interpreter->second.function) {
        key.vs_hash = InterpreterHash;
    }
    bool fits = false;
    if (FindReadyPollen(key, false, &fits) && fits) {
        return;
    }
    GetJoinedPollen(key);
    GetCalledPollen(key, false);
}

void PipelineCache::PrepareMaterial(const Pica::Shader::FSConfig& config) {
    if (!use_ubershaders || !use_open_materials || config.framebuffer.shadow_rendering ||
        !Pica::Shader::Generator::MSL::IsUberShaderCompatible(config, {}, profile) ||
        Pica::Shader::Generator::MSL::ReadsDestination(config, profile)) {
        return;
    }
    Pica::Shader::Generator::GLSL::UberFSConfigData uber{};
    Pica::Shader::Generator::GLSL::PackUberFSConfig(config, profile, uber);
    // (Layers of the first shape, a texture and a color, hardly gain from one.)
    const auto layer = Pica::Shader::Generator::MSL::GetLayer(uber);
    if (layer.kind != LayerKind::Shape ||
        layer.shape >= Pica::Shader::Generator::MSL::NumOneStepShapes) {
        const u64 hash = AddMaterial(uber, BloomIndex(config, uber));
        if (hash != 0) {
            --materials.at(hash).shaders; // Not the game's yet
        }
    }
}

u32 PipelineCache::MaterialLibrary(
    u32 bloom_index, const Pica::Shader::Generator::GLSL::UberFSConfigData& config) {
    using Pica::Shader::Generator::GLSL::UberVariant;
    // Its draws may have an alpha test or not.
    if (bloom_index == static_cast<u32>(UberVariant::Opaque)) {
        return static_cast<u32>(UberVariant::Lean);
    }
    if (bloom_index == static_cast<u32>(UberVariant::OpaqueUnlit)) {
        return Pica::Shader::Generator::MSL::UsesSimpleCombiners(config)
                   ? Libraries::BloomCombinerLibrary()
                   : static_cast<u32>(UberVariant::LeanUnlit);
    }
    if (bloom_index >= Libraries::BloomTierBase && bloom_index < Libraries::BloomCombinerBase) {
        return Libraries::BloomTierBase + ((bloom_index - Libraries::BloomTierBase) & ~1u);
    }
    return bloom_index;
}

u64 PipelineCache::AddMaterial(const Pica::Shader::Generator::GLSL::UberFSConfigData& config,
                               u32 bloom_index) {
    if (use_open_materials) {
        bloom_index = MaterialLibrary(bloom_index, config);
    }
    id<MTLLibrary> library = bloom_libraries[Libraries::NumBloomKinds + bloom_index];
    struct {
        Pica::Shader::Generator::GLSL::UberFSConfigData uber;
        u32 library;
    } key{config, bloom_index};
    if (!library || !Pica::Shader::Generator::MSL::ClearSceneSettings(key.uber)) {
        return 0;
    }
    if (use_open_materials) {
        Pica::Shader::Generator::MSL::ClearDrawSettings(key.uber);
    }
    const u64 hash = Common::ComputeHash64(&key, sizeof(key));
    const auto [it, is_new] = materials.try_emplace(hash);
    ++it->second.shaders;
    if (is_new) {
        it->second.uber = key.uber;
        SpecializeInBackground(hash, key.uber, library);
    }
    return hash;
}

id<MTLRenderPipelineState> PipelineCache::GetMaterialPipeline(PipelineKey key) {
    if (current->material == 0) {
        return nil;
    }
    Material& material = materials.at(current->material);
    if (material.failed) {
        return nil;
    }
    key.fs_hash = current->material;
    const u64 hash = Common::ComputeHash64(&key, sizeof(key));
    if (const auto it = pipelines.find(hash); it != pipelines.end()) {
        return it->second.state;
    }
    if (material.function) {
        pipelines.emplace(hash, Pipeline{nil, true});
        Build(hash, material.function, key);
    } else if (std::ranges::find(material.keys, key) == material.keys.end()) {
        material.keys.push_back(key); // Started once the shader is there
    }
    return nil;
}

void PipelineCache::CountUberDraw() {
    ++queen_draws[current_hash];
    if (current->material != 0) {
        ++queen_draws[current->material];
    }
}

MTLFunctionDescriptor* PipelineCache::DescribeBloom(
    const Pica::Shader::Generator::GLSL::UberFSConfigData& config) {
    std::array<u32, sizeof(config) / sizeof(u32)> words{};
    std::memcpy(words.data(), &config, sizeof(config));
    MTLFunctionConstantValues* values = [MTLFunctionConstantValues new];
    [values setConstantValues:words.data()
                         type:MTLDataTypeUInt
                    withRange:NSMakeRange(0, words.size())];
    MTLFunctionDescriptor* desc = [MTLFunctionDescriptor functionDescriptor];
    desc.name = @"fs_uber";
    desc.constantValues = values;
    return desc;
}

void PipelineCache::SpecializeInBackground(
    u64 hash, const Pica::Shader::Generator::GLSL::UberFSConfigData& config,
    id<MTLLibrary> library) {
    ++compiles_in_flight;
    std::shared_ptr<Finished> shared = finished;
    const bool open = use_open_materials && materials.contains(hash); // Petal needs its source.
    @autoreleasepool {
        MTLFunctionDescriptor* desc = DescribeBloom(config);
        QueenDispatch(QueenFragment, hash, hash, ^{
          [library newFunctionWithDescriptor:desc
                           completionHandler:^(id<MTLFunction> function, NSError* error) {
                             if (!function) {
                                 LOG_ERROR(Render, "Metal: Bloom shader {:016x} failed: {}", hash,
                                           error ? error.localizedDescription.UTF8String : "");
                             }
                             std::scoped_lock lock{shared->mutex};
                             shared->shaders.emplace_back(hash, function);
                             if (open && function) {
                                 shared->sources.push_back(
                                     {function, library, @"fs_uber", desc.constantValues});
                             }
                           }];
        });
    }
}

void PipelineCache::SetBlendState(const PipelineKey& key, FramebufferRegs::LogicOp logic_op) {
    const bool blend = key.blend_enable != 0;
    const auto copy = FramebufferRegs::LogicOp::Copy;
    const auto logic = blend ? copy : logic_op; // Only without blending
    uber_self_blend = blend || logic != copy || key.write_mask != 0xF;
    uber_logic_op = logic != copy;
    using LogicOp = FramebufferRegs::LogicOp;
    constexpr std::array WithoutIt{LogicOp::Clear, LogicOp::Set, LogicOp::Copy,
                                   LogicOp::CopyInverted, LogicOp::NoOp};
    reads_color = std::ranges::find(WithoutIt, logic) == WithoutIt.end();
    const u32 factors =
        blend ? (static_cast<u32>(key.src_color) | static_cast<u32>(key.dst_color) << 4 |
                 static_cast<u32>(key.color_eq) << 8 | static_cast<u32>(key.src_alpha) << 11 |
                 static_cast<u32>(key.dst_alpha) << 15 | static_cast<u32>(key.alpha_eq) << 19)
              : 0;
    self_blend_state = Pica::Shader::Generator::GLSL::PackSelfBlendState(
        factors, static_cast<u32>(logic), key.write_mask, blend);
}

MTLRenderPipelineDescriptor* PipelineCache::Describe(id<MTLFunction> fragment,
                                                     const PipelineKey& key) {
    MTLRenderPipelineDescriptor* desc = [MTLRenderPipelineDescriptor new];
    desc.vertexFunction = vertex_function;
    desc.vertexDescriptor = vertex_descriptor;
    if (key.vs_hash != 0) {
        desc.vertexFunction = vertex_shaders.at(key.vs_hash).function;
        // The interpreter reads the vertices itself.
        desc.vertexDescriptor = key.layout_hash ? vertex_layouts.at(key.layout_hash) : nil;
    }
    desc.fragmentFunction = fragment;
    if (const auto pollen = pollen_shaders.find(key.fs_hash); pollen != pollen_shaders.end()) {
        NSMutableArray<id<MTLFunction>>* functions = [NSMutableArray array];
        for (const auto& [library, name] : pollen->second.linked) {
            if (id<MTLFunction> function = [library newFunctionWithName:name]) {
                [functions addObject:function];
            }
        }
        MTLLinkedFunctions* linked = [MTLLinkedFunctions new];
        linked.privateFunctions = functions;
        desc.fragmentLinkedFunctions = linked;
    }
    desc.inputPrimitiveTopology = MTLPrimitiveTopologyClassTriangle;
    desc.rasterSampleCount = 1;
    if (!key.shadow && key.color != VideoCore::PixelFormat::Invalid) {
        MTLRenderPipelineColorAttachmentDescriptor* color = desc.colorAttachments[0];
        color.pixelFormat = device.GetTraits(key.color).native;
        color.writeMask = WriteMask(key.write_mask);
        if (key.blend_enable) {
            color.blendingEnabled = YES;
            color.rgbBlendOperation = BlendOperation(key.color_eq);
            color.alphaBlendOperation = BlendOperation(key.alpha_eq);
            color.sourceRGBBlendFactor = BlendFactor(key.src_color);
            color.destinationRGBBlendFactor = BlendFactor(key.dst_color);
            color.sourceAlphaBlendFactor = BlendFactor(key.src_alpha);
            color.destinationAlphaBlendFactor = BlendFactor(key.dst_alpha);
        }
    }
    if (!key.shadow && key.depth != VideoCore::PixelFormat::Invalid) {
        const FormatTraits& traits = device.GetTraits(key.depth);
        desc.depthAttachmentPixelFormat = traits.native;
        if (traits.has_stencil) {
            desc.stencilAttachmentPixelFormat = traits.native;
        }
    }
    return desc;
}

id<MTLRenderPipelineState> PipelineCache::BuildNow(MTLRenderPipelineDescriptor* desc) {
    NSError* error = nil;
    id<MTLRenderPipelineState> state = [device.Get() newRenderPipelineStateWithDescriptor:desc
                                                                                    error:&error];
    if (!state) {
        LOG_ERROR(Render, "Metal: pipeline failed: {}", error.localizedDescription.UTF8String);
    }
    return state;
}

void PipelineCache::QueenDispatch(u32 kind, u64 hash, u64 owner, dispatch_block_t start,
                                  bool urgent) {
    if (urgent) {
        dispatch_async(BackgroundQueue(), start);
        return;
    }
    queen_queue.push_back({kind, hash, owner, start, std::chrono::steady_clock::now()});
    QueenPump();
}

void PipelineCache::QueenDone(u32 kind, u64 hash) {
    queen_later.erase(QueenId(kind, hash));
    if (queen_running.erase(QueenId(kind, hash))) {
        if (kind == QueenVertex && queen_vertex_running > 0) {
            --queen_vertex_running;
        }
        QueenPump();
    }
}

bool PipelineCache::IsForLater(const QueenJob& job) const {
    const auto it = materials.find(job.owner);
    return it != materials.end() && (it->second.shaders < 2 || !queen_draws.contains(job.owner));
}

double PipelineCache::QueenScore(const QueenJob& job) const {
    if (IsForLater(job)) {
        return 0.5; // After everything else, however long it waits
    }
    // Waiting raises a job slowly, so nothing waits forever.
    const double age =
        std::chrono::duration<double>(std::chrono::steady_clock::now() - job.since).count() * 100.0;
    if ((job.kind == QueenPipeline || job.kind == QueenPetalBase) &&
        (prewarming.contains(job.hash) || rest_in_flight.contains(job.hash))) {
        return 1.0 + age; // Prewarming: nothing draws with it yet
    }
    if (job.kind == QueenVertex) {
        const auto it = queen_vs_draws.find(job.owner);
        return 300.0 * (1.0 + (it != queen_vs_draws.end() ? it->second : 0)) + age;
    }
    if (const auto it = pollen_shaders.find(job.owner); it != pollen_shaders.end()) {
        // Quickly made, and draws that wait for it cost far more; or nothing draws with it yet
        return (it->second.ready ? 500.0 : 1e7) + age;
    }
    if (job.owner >= UberHashBase && job.owner < UberHashBase + 0x100) {
        return 1500.0 + age; // An ubershader's pipeline: ends blending in the shader
    }
    if (const auto it = materials.find(job.owner); it != materials.end()) {
        // Several of a scene's shaders at once come before each of them; else it's for later.
        return 1000.0 * (it->second.uber.light[0][0] != 0 ? 4.0 : 1.0) *
                   (1.0 + queen_draws.at(job.owner)) +
               age;
    }
    const auto shader = fragment_shaders.find(job.owner);
    const bool lit = shader != fragment_shaders.end() && shader->second.config.lighting.enable;
    const auto draws = queen_draws.find(job.owner);
    // Until then, a shape of layers has an ubershader that costs less.
    const bool shape =
        shader != fragment_shaders.end() && shader->second.layer.kind == LayerKind::Shape;
    const double weight = lit ? 4.0 : shape ? 0.5 : 1.0;
    return 1000.0 * weight * (1.0 + (draws != queen_draws.end() ? draws->second : 0)) +
           age;
}

void PipelineCache::QueenPump() {
    // Draws wait for the shaders that are joined, and those take twice as long with others.
    if (joining != 0 && !loading) {
        return;
    }
    while (queen_running.size() < queen_limit && !queen_queue.empty()) {
        std::size_t best = 0;
        double best_score = -1.0;
        // While the game loads, nothing else waits.
        const bool vertex_full = !loading && queen_vertex_running >= QueenVertexLimit;
        const bool later_full = queen_later.size() >= queen_later_limit;
        for (std::size_t i = 0; i < queen_queue.size(); ++i) {
            if ((vertex_full && queen_queue[i].kind == QueenVertex) ||
                (later_full && IsForLater(queen_queue[i]))) {
                continue;
            }
            const double score = QueenScore(queen_queue[i]);
            if (score > best_score) {
                best = i;
                best_score = score;
            }
        }
        if (best_score < 0.0) {
            break; // Only vertex shaders or some for later, and enough of those are building
        }
        QueenJob job = std::move(queen_queue[best]);
        queen_queue[best] = std::move(queen_queue.back());
        queen_queue.pop_back();
        queen_running.insert(QueenId(job.kind, job.hash));
        if (IsForLater(job)) {
            queen_later.insert(QueenId(job.kind, job.hash));
        }
        if (job.kind == QueenVertex) {
            ++queen_vertex_running;
        }
        dispatch_async(BackgroundQueue(), job.start);
    }
    Common::WarmUp::SetQueenBusy(!queen_running.empty() || !queen_queue.empty());
}

MTL4RenderPipelineDescriptor* PipelineCache::DescribePetal(id<MTLFunction> fragment,
                                                           const PipelineKey& key, u64& base_hash,
                                                           bool& color) {
    id<MTLFunction> vertex = vertex_function;
    MTLVertexDescriptor* layout = vertex_descriptor;
    if (key.vs_hash != 0) {
        vertex = vertex_shaders.at(key.vs_hash).function;
        layout = key.layout_hash ? vertex_layouts.at(key.layout_hash) : nil;
    }
    const auto fs = sources.find((__bridge const void*)fragment);
    const auto vs = sources.find((__bridge const void*)vertex);
    if (!fragment || !vertex || fs == sources.end() || vs == sources.end()) {
        return nil; // Not an ubershader: made the usual way
    }
    const auto function_descriptor =
        [](const FunctionSource& source) -> MTL4FunctionDescriptor* {
        MTL4LibraryFunctionDescriptor* named = [MTL4LibraryFunctionDescriptor new];
        named.library = source.library;
        named.name = source.name;
        if (!source.constants) {
            return named;
        }
        MTL4SpecializedFunctionDescriptor* specialized = [MTL4SpecializedFunctionDescriptor new];
        specialized.functionDescriptor = named;
        specialized.constantValues = source.constants;
        return specialized;
    };
    color = !key.shadow && key.color != VideoCore::PixelFormat::Invalid;
    struct {
        const void* fragment;
        const void* vertex;
        const void* layout;
        u64 color;
        u64 linked;
    } base_key{(__bridge const void*)fragment, (__bridge const void*)vertex,
               (__bridge const void*)layout, color ? 1u : 0u, 0};
    const auto pollen = pollen_shaders.find(key.fs_hash);
    if (pollen != pollen_shaders.end()) {
        base_key.linked = key.fs_hash;
    }
    base_hash = Common::ComputeHash64(&base_key, sizeof(base_key));

    MTL4RenderPipelineDescriptor* desc = [MTL4RenderPipelineDescriptor new];
    desc.vertexFunctionDescriptor = function_descriptor(vs->second);
    desc.fragmentFunctionDescriptor = function_descriptor(fs->second);
    if (pollen != pollen_shaders.end() && !pollen->second.linked.empty()) {
        NSMutableArray<MTL4FunctionDescriptor*>* functions = [NSMutableArray array];
        for (const auto& [library, name] : pollen->second.linked) {
            MTL4LibraryFunctionDescriptor* function = [MTL4LibraryFunctionDescriptor new];
            function.library = library;
            function.name = name;
            [functions addObject:function];
        }
        MTL4StaticLinkingDescriptor* linking = [MTL4StaticLinkingDescriptor new];
        linking.privateFunctionDescriptors = functions;
        desc.fragmentStaticLinkingDescriptor = linking;
    }
    DescribeOpen(desc, layout, color);
    return desc;
}

void PipelineCache::SetPetalOutput(MTL4RenderPipelineDescriptor* desc, const PipelineKey& key) {
    MTL4RenderPipelineColorAttachmentDescriptor* color = desc.colorAttachments[0];
    color.pixelFormat = device.GetTraits(key.color).native;
    color.writeMask = WriteMask(key.write_mask);
    if (key.blend_enable) {
        color.blendingState = MTL4BlendStateEnabled;
        color.rgbBlendOperation = BlendOperation(key.color_eq);
        color.alphaBlendOperation = BlendOperation(key.alpha_eq);
        color.sourceRGBBlendFactor = BlendFactor(key.src_color);
        color.destinationRGBBlendFactor = BlendFactor(key.dst_color);
        color.sourceAlphaBlendFactor = BlendFactor(key.src_alpha);
        color.destinationAlphaBlendFactor = BlendFactor(key.dst_alpha);
    } else {
        color.blendingState = MTL4BlendStateDisabled;
    }
}

void PipelineCache::PetalSpecialize(const PetalBase& base, const PetalWaiter& waiter) {
    MTL4RenderPipelineDescriptor* desc = [base.desc copy];
    SetPetalOutput(desc, waiter.key);
    std::shared_ptr<Finished> shared = finished;
    const bool joined = IsJoined(waiter.key.fs_hash);
    id<MTL4Compiler> compiler = joined ? NextJoinCompiler() : NextPetalCompiler();
    id<MTLRenderPipelineState> open = base.state;
    const PetalWaiter waiting = waiter;
    dispatch_async(joined ? join_queue : BackgroundQueue(), ^{
      [compiler
          newRenderPipelineStateBySpecializationWithDescriptor:desc
                                                      pipeline:open
                                             completionHandler:^(id<MTLRenderPipelineState> state,
                                                                 NSError* error) {
                                               std::scoped_lock lock{shared->mutex};
                                               if (state) {
                                                   shared->pipelines.emplace_back(waiting.hash,
                                                                                  state);
                                                   return;
                                               }
                                               LOG_ERROR(
                                                   Render, "Metal: Petal couldn't specialize: {}",
                                                   error ? error.localizedDescription.UTF8String
                                                         : "");
                                               shared->petal_retries.push_back(waiting);
                                             }];
    });
}

void PipelineCache::PetalFallback(const PetalWaiter& waiter) {
    @autoreleasepool {
        BuildInBackground(waiter.hash, Describe(waiter.fragment, waiter.key), waiter.key.fs_hash);
    }
}

void PipelineCache::TakeFinished(PetalBase& base, MTL4RenderPipelineDescriptor* desc,
                                 const PipelineKey& key) {
    const bool is_ubershader = (key.fs_hash >> 32) == (UberHashBase >> 32);
    id<MTL4Archive> archive = finished_pipelines[Libraries::UbershaderGroup];
    if (!archive || base.state || base.building || base.failed || !is_ubershader ||
        (key.vs_hash != 0 && key.vs_hash != InterpreterHash) ||
        (finished_found == 0 && finished_missing > 20)) {
        return;
    }
    base.state = [archive newRenderPipelineStateWithDescriptor:desc error:nil];
    ++(base.state ? finished_found : finished_missing);
    if (base.state) {
        base.desc = desc;
    }
}

void PipelineCache::Build(u64 hash, id<MTLFunction> fragment, const PipelineKey& key) {
    if (petal) {
        u64 base_hash = 0;
        bool color = false;
        if (MTL4RenderPipelineDescriptor* desc = DescribePetal(fragment, key, base_hash, color)) {
            const PetalWaiter waiter{hash, key, fragment};
            PetalBase& base = petal_bases[base_hash];
            TakeFinished(base, desc, key);
            if (base.failed) {
                PetalFallback(waiter);
            } else if (base.state) {
                if (color) {
                    PetalSpecialize(base, waiter);
                } else {
                    std::scoped_lock lock{finished->mutex};
                    finished->pipelines.emplace_back(hash, base.state);
                }
            } else {
                base.waiting.push_back(waiter);
                if (!base.building) {
                    base.building = true;
                    base.desc = desc;
                    std::shared_ptr<Finished> shared = finished;
                    if (IsJoined(key.fs_hash)) {
                        id<MTL4Compiler> joiner = NextJoinCompiler();
                        const auto asked = std::chrono::steady_clock::now();
                        dispatch_async(join_queue, ^{
                          const double waited = MsSince(asked);
                          NSError* error = nil;
                          id<MTLRenderPipelineState> state =
                              [joiner newRenderPipelineStateWithDescriptor:desc
                                                       compilerTaskOptions:nil
                                                                     error:&error];
                          LOG_INFO(Render,
                                   "Metal: a joined shader's pipeline waited {:.1f} ms, done after "
                                   "{:.1f} {}",
                                   waited, MsSince(asked),
                                   error ? error.localizedDescription.UTF8String : "");
                          std::scoped_lock lock{shared->mutex};
                          shared->petal_bases.emplace_back(base_hash, state);
                        });
                        return;
                    }
                    id<MTL4Compiler> compiler = NextPetalCompiler();
                    QueenDispatch(
                        QueenPetalBase, base_hash, key.fs_hash,
                        ^{
                          [compiler
                              newRenderPipelineStateWithDescriptor:desc
                                               compilerTaskOptions:nil
                                                 completionHandler:^(
                                                     id<MTLRenderPipelineState> state,
                                                     NSError* error) {
                                                   if (!state) {
                                                       LOG_ERROR(Render,
                                                                 "Metal: Petal pipeline "
                                                                 "failed: {}",
                                                                 error ? error.localizedDescription
                                                                             .UTF8String
                                                                       : "");
                                                   }
                                                   std::scoped_lock lock{shared->mutex};
                                                   shared->petal_bases.emplace_back(base_hash,
                                                                                    state);
                                                 }];
                        },
                        prewarming.contains(hash));
                }
            }
            return;
        }
    }
    @autoreleasepool {
        BuildInBackground(hash, Describe(fragment, key), key.fs_hash);
    }
}

id<MTLRenderPipelineState> PipelineCache::BuildNowFor(id<MTLFunction> fragment,
                                                      const PipelineKey& key) {
    if (petal) {
        u64 base_hash = 0;
        bool color = false;
        if (MTL4RenderPipelineDescriptor* desc = DescribePetal(fragment, key, base_hash, color)) {
            PetalBase& base = petal_bases[base_hash];
            TakeFinished(base, desc, key);
            if (!base.state && !base.failed) {
                NSError* error = nil;
                base.state = [petal_compiler newRenderPipelineStateWithDescriptor:desc
                                                              compilerTaskOptions:nil
                                                                            error:&error];
                if (!base.desc) {
                    base.desc = desc;
                }
                if (!base.state) {
                    LOG_ERROR(Render, "Metal: Petal pipeline failed: {}",
                              error ? error.localizedDescription.UTF8String : "");
                    base.failed = !base.building;
                }
            }
            if (base.state) {
                if (!color) {
                    return base.state;
                }
                MTL4RenderPipelineDescriptor* variant = [base.desc copy];
                SetPetalOutput(variant, key);
                NSError* error = nil;
                id<MTLRenderPipelineState> state =
                    [petal_compiler newRenderPipelineStateBySpecializationWithDescriptor:variant
                                                                                pipeline:base.state
                                                                                   error:&error];
                if (state) {
                    return state;
                }
                LOG_ERROR(Render, "Metal: Petal couldn't specialize: {}",
                          error ? error.localizedDescription.UTF8String : "");
            }
        }
    }
    @autoreleasepool {
        return BuildNow(Describe(fragment, key));
    }
}

void PipelineCache::BuildInBackground(u64 hash, MTLRenderPipelineDescriptor* desc, u64 owner) {
    std::shared_ptr<Finished> shared = finished;
    id<MTLDevice> dev = device.Get();
    QueenDispatch(
        QueenPipeline, hash, owner,
        ^{
          [dev newRenderPipelineStateWithDescriptor:desc
                                  completionHandler:^(id<MTLRenderPipelineState> state,
                                                      NSError* error) {
                                    if (!state) {
                                        LOG_ERROR(Render, "Metal: pipeline failed: {}",
                                                  error ? error.localizedDescription.UTF8String
                                                        : "");
                                    }
                                    std::scoped_lock lock{shared->mutex};
                                    shared->pipelines.emplace_back(hash, state);
                                  }];
        },
        prewarming.contains(hash));
}

void PipelineCache::FinishStartupWork(
    const std::atomic_bool& stop, const std::function<void(std::size_t, std::size_t)>& progress) {
    if (!use_ubershaders) {
        return;
    }
    const auto start = std::chrono::steady_clock::now();
    const std::size_t listed = loading ? loading->list.shaders.size() : 0;
    CollectFinished(); // Also starts the next ones
    bool in_list = ContinueLoading();
    std::size_t told = 0;
    while ((!rest_done || in_list || (use_pollen && !ready_finished)) && !stop &&
           std::chrono::steady_clock::now() - start < StartupWait) {
        std::this_thread::sleep_for(std::chrono::milliseconds{2});
        CollectFinished();
        in_list = ContinueLoading();
        if (in_list && progress && loading->next == listed) {
            const std::size_t made = loading->made * listed / loading->pipelines.size();
            if (made != told) {
                told = made;
                progress(made, listed);
            }
        }
    }
    loading.reset(); // What isn't there yet is made while the game runs.
    if (rest_done && uber_time == 0.0 && !stop) {
        MeasureUbershaders();
    }
    LOG_INFO(
        Render, "Metal: loading waited {:.0f} ms for {} listed shaders and the ubershaders ({})",
        std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - start).count(),
        listed, rest_done && !in_list ? "ready" : "time limit");
}

void PipelineCache::ForgetGame() {
    current = nullptr;
    current_hash = 0;
    current_reads_destination = false;
    using_ubershader = using_material = false;
    using_pollen = nullptr;
    using_called = nullptr;
    pollen_state = nil;
    using_shape.reset();
    vs_config.reset();
    UseTrivialVertexShader();
    queen_draws.clear();
    queen_vs_draws.clear();
    noted.reset();
    loading.reset();
}

void PipelineCache::StartShaderList() {
    if (use_ubershaders) {
        noted = std::make_unique<Noted>();
    }
}

void PipelineCache::Note(const PipelineKey& key) {
    if (!noted->pipelines.insert(Common::ComputeHash64(&key, sizeof(key))).second) {
        return;
    }
    ShaderList& list = noted->list;
    const auto [it, is_new] = noted->shaders.try_emplace(key.fs_hash, list.shaders.size());
    if (is_new) {
        list.shaders.push_back({current->config, {}});
    }
    list.shaders[it->second].keys.push_back(key);
    if (key.layout_hash != 0 && noted->layouts.insert(key.layout_hash).second) {
        list.layouts.push_back(known_layouts.at(key.layout_hash));
    }
}

void PipelineCache::SaveShaderList(const std::string& path, const std::atomic_bool& stop) {
    if (!noted) {
        return;
    }
    // The system keeps what's made, so the game's start only has to look it up.
    constexpr std::chrono::seconds Longest{60};
    const auto start = std::chrono::steady_clock::now();
    CollectFinished();
    while (IsCompiling() && !stop && std::chrono::steady_clock::now() - start < Longest) {
        std::this_thread::sleep_for(std::chrono::milliseconds{2});
        CollectFinished();
    }
    // Pipelines with the vertex interpreter or without the program only stood in for the ones with
    // the program's own shader, if there are such.
    for (auto& shader : noted->list.shaders) {
        const auto has_program = [](const PipelineKey& key) {
            return key.vs_hash != 0 && key.vs_hash != InterpreterHash;
        };
        const std::vector<PipelineKey> all = shader.keys;
        std::erase_if(shader.keys, [&](const PipelineKey& key) {
            return !has_program(key) && std::ranges::any_of(all, [&](PipelineKey other) {
                if (!has_program(other)) {
                    return false;
                }
                other.vs_hash = key.vs_hash;
                other.layout_hash = key.layout_hash;
                return other == key;
            });
        });
    }
    const auto& list = noted->list;
    const bool written = list.Write(path);
    LOG_INFO(Render, "Metal: {} shaders and {} vertex programs {}", list.shaders.size(),
             list.programs.size(), written ? "listed" : "couldn't be listed");
    noted.reset();
}

void PipelineCache::LoadShaderList(const std::string& path) {
    if (!use_ubershaders) {
        return;
    }
    auto list = ShaderList::Read(path);
    if (!list) {
        return;
    }
    loading = std::make_unique<Loading>(Loading{.list = std::move(*list)});
    const auto setup = std::make_unique<Pica::ShaderSetup>();
    for (const ShaderList::Program& program : loading->list.programs) {
        const u64 hash = program.config.Hash();
        if (vertex_shaders.contains(hash)) {
            continue;
        }
        Pica::ProgramCode code{};
        Pica::SwizzleData swizzles{};
        std::ranges::copy(program.code, code.begin());
        std::ranges::copy(program.swizzles, swizzles.begin());
        setup->UpdateProgramCode(code);
        setup->UpdateSwizzleData(swizzles);
        AddVertexShader(hash, *setup, program.config);
    }
    for (const VertexLayout& layout : loading->list.layouts) {
        AddVertexLayout(layout);
    }
}

bool PipelineCache::ContinueLoading() {
    if (!loading) {
        return false;
    }
    // Pipelines need their vertex shader, and shaders are made from Bloom's libraries.
    const auto is_compiling = [this](const ShaderList::Program& program) {
        const auto it = vertex_shaders.find(program.config.Hash());
        return it != vertex_shaders.end() && it->second.compiling;
    };
    if (!startup_ready || std::ranges::any_of(loading->list.programs, is_compiling)) {
        return true;
    }
    if (loading->next < loading->list.shaders.size()) {
        // One each time, as one that no ubershader can stand in for is made right here.
        const ShaderList::Shader& listed = loading->list.shaders[loading->next++];
        const u64 hash = listed.config.Hash();
        if (!fragment_shaders.contains(hash)) {
            AddFragmentShader(listed.config, hash);
        }
        FragmentShader& shader = fragment_shaders.at(hash);
        for (PipelineKey key : listed.keys) {
            key.fs_hash = hash;
            const auto vertex_shader = vertex_shaders.find(key.vs_hash);
            if (key.vs_hash != 0 &&
                (vertex_shader == vertex_shaders.end() || !vertex_shader->second.function ||
                 (key.layout_hash != 0 && !vertex_layouts.contains(key.layout_hash)))) {
                continue;
            }
            const u64 pipeline = Common::ComputeHash64(&key, sizeof(key));
            loading->pipelines.push_back(pipeline);
            if (shader.compiling) {
                if (std::ranges::find(shader.wanted, key) == shader.wanted.end()) {
                    shader.wanted.push_back(key);
                }
            } else if (shader.function &&
                       pipelines.try_emplace(pipeline, Pipeline{nil, true}).second) {
                Build(pipeline, shader.function, key);
            }
        }
        return true;
    }
    const auto is_there = [this](u64 hash) {
        const auto it = pipelines.find(hash);
        return it != pipelines.end() && !it->second.building;
    };
    while (loading->made < loading->pipelines.size() &&
           (is_there(loading->pipelines[loading->made]) || !IsCompiling())) {
        ++loading->made;
    }
    return loading->made < loading->pipelines.size();
}

void PipelineCache::MeasureUbershaders() {
    using Pica::Shader::Generator::GLSL::UberVariant;
    namespace MSL = Pica::Shader::Generator::MSL;
    namespace Binding = MSL::Binding;
    // For tests: HONEYBEE_GPU_TEST=0
    if (const char* value = std::getenv("HONEYBEE_GPU_TEST"); value && *value == '0') {
        return;
    }
    constexpr NSUInteger Side = 2048;
    constexpr int Passes = 4;
    constexpr int Rounds = 4; // The GPU only speeds up once it has work.
    PipelineKey key{};
    key.fs_hash = UberHashBase + static_cast<u32>(UberVariant::OpaqueUnlit) * 2;
    key.color = VideoCore::PixelFormat::RGBA8;
    key.write_mask = 0xF;
    const auto it = pipelines.find(Common::ComputeHash64(&key, sizeof(key)));
    if (it == pipelines.end() || !it->second.state) {
        return;
    }
    @autoreleasepool {
        id<MTLDevice> dev = device.Get();
        // Two stages: a texture times the vertex color, then times a constant
        Pica::Shader::Generator::GLSL::UberFSConfigData config{};
        config.fb = {1, 0, 0, 3};
        config.fb2[3] = 2;
        config.tex2[3] = 1;
        constexpr u32 Multiply = 1 | 1 << 16;
        constexpr u32 PassOn = 15 | 15 << 16;
        config.tev.fill({PassOn, 0, 0, 0});
        config.tev[0] = {3 << 4 | 3 << 20, 0, Multiply, 0};
        config.tev[1] = {15 | 14 << 4 | 15 << 16 | 14 << 20, 0, Multiply, 0};
        auto settings = std::make_unique<Pica::Shader::Generator::FSUniformData>();
        settings->const_color[1] = {0.5f, 0.5f, 0.5f, 1.0f};
        const auto numbers = MSL::PrepareUberDraw(config, *settings);
        const auto buffer = [dev](const void* data, std::size_t size) {
            return [dev newBufferWithBytes:data
                                    length:size
                                   options:MTLResourceStorageModeShared];
        };
        id<MTLBuffer> empty = [dev newBufferWithLength:16384 options:MTLResourceStorageModeShared];
        id<MTLBuffer> uniforms = buffer(settings.get(), sizeof(*settings));
        id<MTLBuffer> uber = buffer(&config, sizeof(config));
        id<MTLBuffer> draw = buffer(&numbers, sizeof(numbers));
        // RasterizerAccelerated::HardwareVertex, for one triangle over all of it
        constexpr std::size_t Floats = 22;
        std::array<float, Floats * 3> vertices{};
        for (std::size_t i = 0; i < 3; ++i) {
            float* const vertex = vertices.data() + i * Floats;
            const float x = i == 1 ? 3.0f : -1.0f;
            const float y = i == 2 ? 3.0f : -1.0f;
            const std::array<float, 10> start{x, y, -0.5f, 1.0f, 1.0f, 0.8f, 0.6f, 1.0f, x, y};
            std::ranges::copy(start, vertex);
        }
        // Clip plane, viewport, depth's scale and offset; the plane
        struct {
            u32 enable_clip = 0;
            u32 flip = 0;
            float depth_scale = -1.0f;
            float depth_offset = 0.0f;
            std::array<float, 4> clip{};
        } const vertex_settings{};
        MTLTextureDescriptor* const small =
            [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
                                                               width:64
                                                              height:64
                                                           mipmapped:NO];
        small.usage = MTLTextureUsageShaderRead;
        small.storageMode = MTLStorageModeShared;
        id<MTLTexture> texture = [dev newTextureWithDescriptor:small];
        const std::vector<u32> pixels(64 * 64, 0xFFC08040);
        [texture replaceRegion:MTLRegionMake2D(0, 0, 64, 64)
                   mipmapLevel:0
                     withBytes:pixels.data()
                   bytesPerRow:64 * 4];
        id<MTLSamplerState> sampler =
            [dev newSamplerStateWithDescriptor:[MTLSamplerDescriptor new]];
        MTLTextureDescriptor* const big =
            [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
                                                               width:Side
                                                              height:Side
                                                           mipmapped:NO];
        big.usage = MTLTextureUsageRenderTarget;
        big.storageMode = MTLStorageModePrivate;
        id<MTLTexture> target = [dev newTextureWithDescriptor:big];
        double quickest = 0.0;
        for (int round = 0; round < Rounds; ++round) {
            id<MTLCommandBuffer> commands = [device.Queue() commandBuffer];
            for (int i = 0; i < Passes; ++i) {
                MTLRenderPassDescriptor* const pass =
                    [MTLRenderPassDescriptor renderPassDescriptor];
                pass.colorAttachments[0].texture = target;
                pass.colorAttachments[0].loadAction = MTLLoadActionDontCare;
                pass.colorAttachments[0].storeAction = MTLStoreActionStore;
                id<MTLRenderCommandEncoder> encoder =
                    [commands renderCommandEncoderWithDescriptor:pass];
                [encoder setRenderPipelineState:it->second.state];
                [encoder setVertexBytes:vertices.data()
                                 length:sizeof(vertices)
                                atIndex:Binding::VertexBuffers];
                [encoder setVertexBytes:&vertex_settings
                                 length:sizeof(vertex_settings)
                                atIndex:Binding::VSUniforms];
                [encoder setFragmentBuffer:uniforms offset:0 atIndex:Binding::FSUniforms];
                for (const u32 table : {Binding::LutLF, Binding::LutRG, Binding::LutRGBA}) {
                    [encoder setFragmentBuffer:empty offset:0 atIndex:table];
                }
                [encoder setFragmentBuffer:uber offset:0 atIndex:Binding::UberConfig];
                [encoder setFragmentBuffer:draw offset:0 atIndex:Binding::UberDraw];
                for (NSUInteger unit = 0; unit < 3; ++unit) {
                    [encoder setFragmentTexture:texture atIndex:unit];
                    [encoder setFragmentSamplerState:sampler atIndex:unit];
                }
                [encoder drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
                [encoder endEncoding];
            }
            [commands commit];
            [commands waitUntilCompleted];
            if (commands.status != MTLCommandBufferStatusCompleted) {
                return; // The app isn't in front.
            }
            const double time = (commands.GPUEndTime - commands.GPUStartTime) * 1000.0 /
                                (static_cast<double>(Side * Side) * Passes / 1e6);
            quickest = round == 0 ? time : std::min(quickest, time);
        }
        uber_time = quickest;
        LOG_INFO(Render, "Metal: a million pixels with an ubershader take {:.3f} ms", uber_time);
    }
}

std::string PipelineCache::FragmentSource(const Pica::Shader::FSConfig& config) const {
    return Pica::Shader::Generator::MSL::GenerateFragmentShader(config, profile);
}

u32 PipelineCache::LeanTier(Pica::Shader::Generator::GLSL::UberVariant variant,
                            const Pica::Shader::Generator::GLSL::UberFSConfigData& config) {
    using Pica::Shader::Generator::GLSL::UberVariant;
    if (variant != UberVariant::Lean && variant != UberVariant::Opaque) {
        return 0;
    }
    return Pica::Shader::Generator::MSL::LightingTier(config);
}

Pica::Shader::Generator::GLSL::UberVariant PipelineCache::LeanDepthVariant(
    const Pica::Shader::Generator::GLSL::UberFSConfigData& uber, bool self_blend) const {
    if (uber.fb[2] == 0) {
        return Pica::Shader::Generator::GLSL::UberVariant::General;
    }
    auto plain = uber;
    plain.fb[2] = 0;
    return Pica::Shader::Generator::GLSL::GetUberVariant(plain, profile, self_blend);
}

u32 PipelineCache::LeanDepthUber(
    Pica::Shader::Generator::GLSL::UberVariant variant, bool self_blend,
    const FragmentShader& shader) const {
    using Pica::Shader::Generator::GLSL::UberVariant;
    if (lean_depth && shader.stages_ready &&
        (variant == UberVariant::LeanUnlit || variant == UberVariant::OpaqueUnlit)) {
        return Libraries::DepthUnlitUbershader(variant == UberVariant::OpaqueUnlit, self_blend);
    }
    const bool lit = variant == UberVariant::Lean || variant == UberVariant::Opaque;
    return lit && shader.light_tier != 0
               ? Libraries::DepthTierUbershader(shader.light_tier, variant == UberVariant::Opaque,
                                                self_blend)
               : 0;
}

u32 PipelineCache::LeanUber(Pica::Shader::Generator::GLSL::UberVariant variant, bool self_blend,
                            const FragmentShader& shader) {
    using Pica::Shader::Generator::GLSL::UberVariant;
    if (shader.light_tier != 0 &&
        (variant == UberVariant::Lean || variant == UberVariant::Opaque)) {
        return Libraries::TierUbershader(shader.light_tier, variant == UberVariant::Opaque,
                                         self_blend);
    }
    if (shader.stages_ready &&
        (variant == UberVariant::LeanUnlit || variant == UberVariant::OpaqueUnlit)) {
        return Libraries::CombinerUbershader(variant == UberVariant::OpaqueUnlit, self_blend);
    }
    return 0;
}

u32 PipelineCache::LeanBloom(Pica::Shader::Generator::GLSL::UberVariant variant,
                             const Pica::Shader::Generator::GLSL::UberFSConfigData& config) {
    using Pica::Shader::Generator::GLSL::UberVariant;
    if (const u32 tier = LeanTier(variant, config)) {
        return Libraries::BloomTierLibrary(tier, variant == UberVariant::Opaque);
    }
    if (variant == UberVariant::LeanUnlit &&
        Pica::Shader::Generator::MSL::UsesSimpleCombiners(config)) {
        return Libraries::BloomCombinerLibrary();
    }
    return ~0u;
}

bool PipelineCache::UberKey(const PipelineKey& key, PipelineKey& uber_key,
                            __strong id<MTLFunction>& function, bool fixed_blend, bool lean) const {
    // Without a color attachment there's nothing to blend with.
    const bool self_blend = !fixed_blend && uber_self_blend &&
                            key.color != VideoCore::PixelFormat::Invalid && !key.shadow;
    using Pica::Shader::Generator::GLSL::UberVariant;
    auto variant =
        Pica::Shader::Generator::GLSL::GetUberVariant(current->uber, profile, false);
    const bool writes_depth = key.depth != VideoCore::PixelFormat::Invalid &&
                              !current->config.framebuffer.no_depth_output;
    // The W-buffer alone made it General: a lean one works out that depth too, and the lean lit
    // tiers and unlit ones have versions that write it.
    u32 depth_index = 0;
    if (lean && !key.shadow && variant == UberVariant::General) {
        const auto lean_variant = LeanDepthVariant(current->uber, false);
        if (lean_variant != UberVariant::General) {
            if (!writes_depth) {
                variant = lean_variant;
            } else {
                depth_index = LeanDepthUber(lean_variant, self_blend, *current);
            }
        }
    }
    u32 index = static_cast<u32>(variant) * 2 + (self_blend ? 1 : 0);
    if (variant == Pica::Shader::Generator::GLSL::UberVariant::General &&
        (!writes_depth || !NeedsDepthOutput(current->uber))) {
        index = NumUbershaders + (self_blend ? 1 : 0);
    }
    if (lean) {
        if (const u32 lean_index = LeanUber(variant, self_blend, *current)) {
            index = lean_index;
        }
    }
    if (depth_index != 0) {
        index = depth_index;
    }
    if (const auto& layer = current->layer; lean) {
        if (layer.kind == LayerKind::Shape && !self_blend) {
            index = Libraries::ShapeUbershader(layer.shape, layer.opaque);
        } else if (layer.plain) {
            index = Libraries::PlainUbershaderBase + (self_blend ? 1 : 0);
        }
    }
    if (key.shadow) {
        index = ShadowUbershader;
    }
    function = ubershaders[index];
    if (!function) {
        return false;
    }
    // Unless it's fixed_blend, the pipeline neither blends nor masks: the shader does that, or the
    // draw needs neither.
    uber_key = PipelineKey{};
    if (fixed_blend) {
        uber_key = key;
        uber_key.fs_hash = 0;
    }
    uber_key.fs_hash = UberHashBase + index;
    uber_key.shadow = key.shadow;
    if (!key.shadow) { // Shadow rendering has neither attachment
        uber_key.color = key.color;
        uber_key.depth = key.depth;
    }
    uber_key.write_mask = fixed_blend ? key.write_mask : 0xF;
    uber_key.vs_hash = key.vs_hash;
    uber_key.layout_hash = key.layout_hash;
    return true;
}

id<MTLRenderPipelineState> PipelineCache::GetUberPipeline(const PipelineKey& key, bool wait) {
    PipelineKey uber_key;
    id<MTLFunction> function;
    // Blending in the shader makes the GPU finish overlapping pixels one after another, which is
    // slow: blending and masking in the pipeline instead, once that pipeline is made. Only logic
    // ops other than copy, clear and set need the shader.
    if (uber_self_blend && !uber_logic_op && !key.shadow &&
        key.color != VideoCore::PixelFormat::Invalid && UberKey(key, uber_key, function, true)) {
        const u64 hash = Common::ComputeHash64(&uber_key, sizeof(uber_key));
        const auto it = pipelines.find(hash);
        if (it != pipelines.end() && it->second.state) {
            uber_given = static_cast<u32>(uber_key.fs_hash - UberHashBase);
            return it->second.state;
        }
        if (it == pipelines.end()) {
            @autoreleasepool {
                pipelines.insert_or_assign(hash, Pipeline{nil, true});
                Build(hash, function, uber_key);
            }
        }
        // Meanwhile (or if it failed), the shader blends.
    }
    if (!UberKey(key, uber_key, function)) {
        return nil;
    }
    uber_given = static_cast<u32>(uber_key.fs_hash - UberHashBase);
    u64 hash = Common::ComputeHash64(&uber_key, sizeof(uber_key));
    if (uber_key.fs_hash - UberHashBase >= Libraries::TierUbershaderBase) {
        // A lean one: until its pipeline is made (in the background), the wider one it stands in
        // for, so a lean ubershader never makes a draw wait.
        const auto lean_it = pipelines.find(hash);
        if (lean_it != pipelines.end() && lean_it->second.state) {
            return lean_it->second.state;
        }
        if (lean_it == pipelines.end()) {
            @autoreleasepool {
                pipelines.insert_or_assign(hash, Pipeline{nil, true});
                Build(hash, function, uber_key);
            }
        }
        if (!UberKey(key, uber_key, function, false, false)) {
            return nil;
        }
        uber_given = static_cast<u32>(uber_key.fs_hash - UberHashBase);
        hash = Common::ComputeHash64(&uber_key, sizeof(uber_key));
    }
    if (const auto it = pipelines.find(hash); it != pipelines.end()) {
        if (it->second.state || (it->second.building && !wait)) {
            return it->second.state;
        }
    }
    @autoreleasepool {
        if (!wait) {
            pipelines.insert_or_assign(hash, Pipeline{nil, true});
            Build(hash, function, uber_key);
            return nil;
        }
        // Its first draw with these formats: made now (far quicker than compiling a shader).
        const auto start = std::chrono::steady_clock::now();
        id<MTLRenderPipelineState> state = BuildNowFor(function, uber_key);
        LOG_INFO(Render, "Metal: waited {:.1f} ms for an ubershader pipeline",
                 std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - start)
                     .count());
        pipelines.insert_or_assign(hash, Pipeline{state, false});
        return state;
    }
}

id<MTLRenderPipelineState> PipelineCache::WaitForShader(PipelineKey key) {
    const auto start = std::chrono::steady_clock::now();
    FragmentShader& shader = *current;
    if (!shader.function) {
        // A compile in the background may still finish later; it's then the same shader.
        shader.function = Compile(FragmentSource(shader.config), false);
        shader.compiling = false;
        shader.wanted.clear();
        shader.failed = shader.function == nil;
        if (shader.failed) {
            return nil;
        }
    }
    key = OwnKey(key);
    const u64 hash = Common::ComputeHash64(&key, sizeof(key));
    @autoreleasepool {
        id<MTLRenderPipelineState> state = BuildNowFor(shader.function, key);
        pipelines.insert_or_assign(hash, Pipeline{state, false});
        if (use_ubershaders) {
            LOG_INFO(
                Render, "Metal: waited {:.1f} ms for shader {:016x}",
                std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - start)
                    .count(),
                current_hash);
        }
        return state;
    }
}

id<MTLRenderPipelineState> PipelineCache::GetMarkedPipeline(PipelineKey key) {
    if (using_pollen) {
        return pollen_state; // Metal 4's pipelines are the same with any depth buffer.
    }
    key.depth = VideoCore::PixelFormat::D24S8;
    key.vs_hash = current_vs;
    key.layout_hash = current_layout;
    const u32 given = uber_given;
    id<MTLRenderPipelineState> state = GetUberPipeline(key, false);
    if (!state || ShapeOf(uber_given) != ShapeOf(given)) {
        uber_given = given; // (One for another shape of layers takes other numbers.)
        return nil;
    }
    return state;
}

void PipelineCache::UseUberPipeline() {
    using_shape = ShapeOf(uber_given);
    using_ubershader = !using_shape;
    CountUberDraw();
    uber_config = current->uber;
    uber_config.fb2[2] = self_blend_state;
}

PipelineKey PipelineCache::OwnKey(PipelineKey key) const {
    key.fs_hash = current_hash;
    if (!current->reads_destination) {
        return key;
    }
    // Pipelines leave out the factors of the smaller or larger color, so the shader does all of it.
    using Equation = FramebufferRegs::BlendEquation;
    using Factor = FramebufferRegs::BlendFactor;
    const auto is_done = [&key](Equation& equation, Factor& source, Factor& dest) {
        const bool picks = equation == Equation::Min || equation == Equation::Max;
        if (key.blend_enable && picks && (source != Factor::One || dest != Factor::One)) {
            equation = Equation::Add;
            source = Factor::One;
            dest = Factor::Zero;
        }
    };
    is_done(key.color_eq, key.src_color, key.dst_color);
    is_done(key.alpha_eq, key.src_alpha, key.dst_alpha);
    return key;
}

id<MTLRenderPipelineState> PipelineCache::GetPipeline(PipelineKey key) {
    CollectFinished();
    using_ubershader = false;
    using_material = false;
    using_pollen = nullptr;
    using_called = nullptr;
    using_shape.reset();
    key.vs_hash = current_vs;
    key.layout_hash = current_layout;
    if (!current || !vertex_function) {
        return nil;
    }
    FragmentShader& shader = *current;
    // A draw with its vertex program on the GPU never waits for a pipeline: until its pipeline
    // is made, its vertices go through the CPU, with pipelines that are there already.
    const bool wait = key.vs_hash == 0 || !use_ubershaders;
    const PipelineKey own = OwnKey(key);
    if (noted) {
        Note(own);
    }
    const auto pollen = [&]() -> id<MTLRenderPipelineState> {
        id<MTLRenderPipelineState> state = GetPollenPipeline(key);
        if (state) {
            CountUberDraw();
            const bool has_color = key.shadow || key.color != VideoCore::PixelFormat::Invalid;
            uber_config = shader.pollen_configs[has_color ? 1 : 0];
            if (using_pollen->self_blend) {
                uber_config.fb2[2] = self_blend_state;
            }
        }
        return state;
    };
    // With the vertex interpreter it can have one of Pollen's shaders right away. That's better
    // than an ubershader with its own vertex shader, once that's made.
    const auto interpret = [&] {
        PipelineKey interpreted = key;
        interpreted.vs_hash = InterpreterHash;
        return key.vs_hash != 0 && key.vs_hash != InterpreterHash &&
               FindReadyPollen(interpreted, current->reads_destination || reads_color);
    };
    if (force_pollen) {
        if (interpret()) {
            return nil;
        }
        if (id<MTLRenderPipelineState> state = pollen()) {
            return state;
        }
    }
    if ((force_ubershaders || force_pollen) && shader.uber_compatible) {
        if (id<MTLRenderPipelineState> state = GetUberPipeline(key, wait)) {
            UseUberPipeline();
            return state;
        }
    }
    if (shader.function) {
        const u64 hash = Common::ComputeHash64(&own, sizeof(own));
        const auto it = pipelines.find(hash);
        if (it != pipelines.end() && (it->second.state || !it->second.building)) {
            return it->second.state; // nil if it failed
        }
        if (it == pipelines.end()) {
            @autoreleasepool {
                if (!shader.uber_compatible && wait) {
                    id<MTLRenderPipelineState> state = BuildNowFor(shader.function, own);
                    pipelines.emplace(hash, Pipeline{state, false});
                    return state;
                }
                pipelines.emplace(hash, Pipeline{nil, true});
                Build(hash, shader.function, own);
            }
        }
    } else if (shader.failed) {
        return nil;
    } else if (shader.compiling && std::ranges::find(shader.wanted, own) == shader.wanted.end()) {
        shader.wanted.push_back(own);
    }
    if (shader.uber_compatible) {
        if (id<MTLRenderPipelineState> state = GetMaterialPipeline(key)) {
            using_material = true;
            uber_config = shader.uber;
            return state;
        }
        if (interpret()) {
            return nil;
        }
        if (id<MTLRenderPipelineState> state = pollen()) {
            return state;
        }
        if (id<MTLRenderPipelineState> state = GetUberPipeline(key, wait)) {
            UseUberPipeline();
            return state;
        }
    }
    if (!wait) {
        return nil;
    }
    return WaitForShader(key);
}

bool PipelineCache::HasOwnPipeline(PipelineKey key) {
    if (!current || !vertex_function || force_ubershaders || force_pollen || current->failed) {
        return false;
    }
    if (!use_ubershaders) {
        return current->function != nil; // GetPipeline waits for it.
    }
    key.vs_hash = current_vs;
    key.layout_hash = current_layout;
    key = OwnKey(key);
    if (!current->function) {
        if (current->compiling &&
            std::ranges::find(current->wanted, key) == current->wanted.end()) {
            current->wanted.push_back(key);
        }
        return false;
    }
    const u64 hash = Common::ComputeHash64(&key, sizeof(key));
    if (const auto it = pipelines.find(hash); it != pipelines.end()) {
        return it->second.state != nil;
    }
    pipelines.emplace(hash, Pipeline{nil, true});
    Build(hash, current->function, key);
    return false;
}

id<MTLDepthStencilState> PipelineCache::GetDepthStencil(const DepthStencilKey& key) {
    const u64 hash = Common::ComputeHash64(&key, sizeof(key));
    if (auto it = depth_stencil_states.find(hash); it != depth_stencil_states.end()) {
        return it->second;
    }
    @autoreleasepool {
        MTLDepthStencilDescriptor* desc = [MTLDepthStencilDescriptor new];
        if (key.depth_test) {
            desc.depthCompareFunction = CompareFunction(key.depth_func);
            desc.depthWriteEnabled = key.depth_write ? YES : NO;
        }
        if (key.stencil_test) {
            MTLStencilDescriptor* stencil = [MTLStencilDescriptor new];
            stencil.stencilCompareFunction = CompareFunction(key.stencil_func);
            stencil.stencilFailureOperation = StencilOperation(key.stencil_fail);
            stencil.depthFailureOperation = StencilOperation(key.depth_fail);
            stencil.depthStencilPassOperation = StencilOperation(key.depth_pass);
            stencil.readMask = key.read_mask;
            stencil.writeMask = key.write_mask;
            desc.frontFaceStencil = stencil;
            desc.backFaceStencil = stencil;
        }
        id<MTLDepthStencilState> state = [device.Get() newDepthStencilStateWithDescriptor:desc];
        depth_stencil_states.emplace(hash, state);
        return state;
    }
}

} // namespace Metal
