// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include <algorithm>
#include <chrono>
#include <cstdlib>
#include <cstring>
#include <thread>
#include <fmt/format.h>
#include "common/hash.h"
#include "common/logging/log.h"
#include "common/settings.h"
#include "common/warm_up.h"
#include "video_core/perf_counters.h"
#include "video_core/pica/shader_setup.h"
#include "video_core/renderer_metal/mtl_pipeline_cache.h"
#include "video_core/shader/generator/msl_shader_gen.h"
#include "video_core/shader/generator/shader_gen.h"

namespace Metal {

namespace {

using Pica::FramebufferRegs;

/// fs_hash of the ubershaders' pipelines, plus the ubershader's index
constexpr u64 UberHashBase = 0x55424552'00000000ULL;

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

} // Anonymous namespace

PipelineCache::PipelineCache(Device& device_)
    : device{device_}, finished{std::make_shared<Finished>()} {
    profile = Libraries::MakeProfile();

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
        use_simple = false;
    }
    if (const char* open = std::getenv("HONEYBEE_OPEN_MATERIALS"); open && *open == '0') {
        use_open_materials = false;
    }
    if (const char* force = std::getenv("HONEYBEE_FORCE_UBERSHADER"); force && *force == '1') {
        force_ubershaders = true; // Every draw with an ubershader that can be
    }
    if ([device.Get() supportsFamily:MTLGPUFamilyMetal4]) {
        NSError* error = nil;
        const auto make = [&] {
            return [device.Get() newCompilerWithDescriptor:[MTL4CompilerDescriptor new]
                                                     error:&error];
        };
        petal_compiler = make();
        for (u32 i = 0; i < PetalCompilers && petal_compiler; ++i) {
            if (id<MTL4Compiler> compiler = make()) {
                petal_compilers.push_back(compiler);
            }
        }
        petal = petal_compiler != nil && !petal_compilers.empty();
        if (!petal) {
            LOG_ERROR(Render, "Metal: no Metal 4 compiler for Petal: {}",
                      error ? error.localizedDescription.UTF8String : "");
        }
    }
    if (use_ubershaders) {
        StartUbershaders();
        // Prebuilt ubershaders are there already: their pipelines start building now, during
        // the game's boot, not at its first draw.
        CollectFinished();
    }
    LOG_INFO(Render, "Metal: {} prebuilt shader libraries", prebuilt_count);
}

PipelineCache::~PipelineCache() = default;

id<MTLLibrary> PipelineCache::Prebuilt(const std::string& name, const std::string& source) {
    @autoreleasepool {
        NSString* base =
            [[[NSBundle mainBundle].resourcePath stringByAppendingPathComponent:@"metal"]
                stringByAppendingPathComponent:@(name.c_str())];
        NSString* hash = [NSString stringWithContentsOfFile:[base stringByAppendingString:@".hash"]
                                                   encoding:NSUTF8StringEncoding
                                                      error:nil];
        if (!hash || fmt::format("{:016x}", Libraries::SourceHash(source)) != hash.UTF8String) {
            return nil; // Not there, or made from another source
        }
        NSError* error = nil;
        id<MTLLibrary> library = [device.Get()
            newLibraryWithURL:[NSURL fileURLWithPath:[base stringByAppendingString:@".metallib"]]
                        error:&error];
        if (!library) {
            LOG_ERROR(Render, "Metal: prebuilt {} didn't load: {}", name,
                      error ? error.localizedDescription.UTF8String : "");
            return nil;
        }
        ++prebuilt_count;
        return library;
    }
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
    decltype(Finished::sources) new_sources;
    decltype(Finished::petal_bases) bases;
    decltype(Finished::petal_retries) retries;
    {
        std::scoped_lock lock{finished->mutex};
        if (finished->shaders.empty() && finished->pipelines.empty() &&
            finished->ubershaders.empty() && finished->vertex_shaders.empty() &&
            finished->bloom_libraries.empty() && finished->petal_bases.empty() &&
            finished->petal_retries.empty()) {
            return;
        }
        ++arrivals;
        shaders.swap(finished->shaders);
        built.swap(finished->pipelines);
        ubers.swap(finished->ubershaders);
        vertex.swap(finished->vertex_shaders);
        libraries.swap(finished->bloom_libraries);
        new_sources.swap(finished->sources);
        bases.swap(finished->petal_bases);
        retries.swap(finished->petal_retries);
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
    const auto start = [this](id<MTLFunction> function, const std::vector<PipelineKey>& keys) {
        for (const PipelineKey& key : keys) {
            const u64 hash = Common::ComputeHash64(&key, sizeof(key));
            if (pipelines.try_emplace(hash, Pipeline{nil, true}).second) {
                Build(hash, function, key);
            }
        }
    };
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
            LOG_INFO(Render, "Metal: {} more ubershader pipelines ready after {:.0f} ms",
                     rest_total,
                     std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() -
                                                               created)
                         .count());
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
    // (Without the simple layers': PrewarmUber made the ones they mostly need.)
    for (u32 index = Libraries::TierUbershaderBase; index < Libraries::SimpleUbershaderBase;
         ++index) {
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
    constexpr std::size_t InFlight = 2;
    while (compiles_in_flight == 0 && rest_in_flight.size() < InFlight && !rest_queue.empty()) {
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
    using Pica::Shader::Generator::AttribLoadFlags;
    using Format = Pica::PipelineRegs::VertexAttributeFormat;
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
        Pica::Shader::Generator::ExtraVSConfig extra{};
        extra.use_clip_planes = 1;
        extra.separable_shader = 1;
        extra.sanitize_mul = profile.enable_accurate_mul ? 1 : 0;
        // Metal reads whole numbers as whole numbers: the shader makes them floats.
        for (u32 i = 0; i < 16; ++i) {
            const auto type = static_cast<Format>(layout.attributes[i].type);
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
    if (!shader.function) {
        return false;
    }

    current_vs = hash;
    current_layout = AddVertexLayout(layout);
    return true;
}

u64 PipelineCache::AddVertexLayout(const VertexLayout& layout) {
    const u64 layout_hash = Common::ComputeHash64(&layout, sizeof(layout)) | 1;
    if (!vertex_layouts.contains(layout_hash)) {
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
        shader.simple = use_simple && Pica::Shader::Generator::MSL::IsSimpleLayer(shader.uber);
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

void PipelineCache::PrepareMaterial(const Pica::Shader::FSConfig& config) {
    if (!use_ubershaders || !use_open_materials || config.framebuffer.shadow_rendering ||
        !Pica::Shader::Generator::MSL::IsUberShaderCompatible(config, {}, profile) ||
        Pica::Shader::Generator::MSL::ReadsDestination(config, profile)) {
        return;
    }
    Pica::Shader::Generator::GLSL::UberFSConfigData uber{};
    Pica::Shader::Generator::GLSL::PackUberFSConfig(config, profile, uber);
    if (!Pica::Shader::Generator::MSL::IsSimpleLayer(uber)) { // (Those have a shader already.)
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
    // Until then, a simple layer has an ubershader that costs less.
    const bool simple = shader != fragment_shaders.end() && shader->second.simple;
    const double weight = lit ? 4.0 : simple ? 0.5 : 1.0;
    return 1000.0 * weight * (1.0 + (draws != queen_draws.end() ? draws->second : 0)) +
           age;
}

void PipelineCache::QueenPump() {
    while (queen_running.size() < QueenLimit && !queen_queue.empty()) {
        std::size_t best = 0;
        double best_score = -1.0;
        const bool vertex_full = queen_vertex_running >= QueenVertexLimit;
        const bool later_full = queen_later.size() >= QueenLaterLimit;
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
    } base_key{(__bridge const void*)fragment, (__bridge const void*)vertex,
               (__bridge const void*)layout, color ? 1u : 0u};
    base_hash = Common::ComputeHash64(&base_key, sizeof(base_key));

    MTL4RenderPipelineDescriptor* desc = [MTL4RenderPipelineDescriptor new];
    desc.vertexFunctionDescriptor = function_descriptor(vs->second);
    desc.fragmentFunctionDescriptor = function_descriptor(fs->second);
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
    id<MTL4Compiler> compiler = NextPetalCompiler();
    id<MTLRenderPipelineState> open = base.state;
    const PetalWaiter waiting = waiter;
    dispatch_async(BackgroundQueue(), ^{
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

void PipelineCache::Build(u64 hash, id<MTLFunction> fragment, const PipelineKey& key) {
    if (petal) {
        u64 base_hash = 0;
        bool color = false;
        if (MTL4RenderPipelineDescriptor* desc = DescribePetal(fragment, key, base_hash, color)) {
            const PetalWaiter waiter{hash, key, fragment};
            PetalBase& base = petal_bases[base_hash];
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

void PipelineCache::FinishStartupWork(const std::atomic_bool& stop) {
    if (!use_ubershaders) {
        return;
    }
    const auto start = std::chrono::steady_clock::now();
    CollectFinished(); // Also starts the next ones
    while (!rest_done && !stop && std::chrono::steady_clock::now() - start < StartupWait) {
        std::this_thread::sleep_for(std::chrono::milliseconds{2});
        CollectFinished();
    }
    LOG_INFO(
        Render, "Metal: loading waited {:.0f} ms for the ubershader pipelines ({})",
        std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - start).count(),
        rest_done ? "ready" : "time limit");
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
    const Pica::Shader::Generator::GLSL::UberFSConfigData& config) const {
    using Pica::Shader::Generator::GLSL::UberVariant;
    if (lean_depth && (variant == UberVariant::LeanUnlit || variant == UberVariant::OpaqueUnlit)) {
        return Libraries::DepthUnlitUbershader(variant == UberVariant::OpaqueUnlit, self_blend);
    }
    const u32 tier = LeanTier(variant, config);
    return tier ? Libraries::DepthTierUbershader(
                      tier, variant == Pica::Shader::Generator::GLSL::UberVariant::Opaque,
                      self_blend)
                : 0;
}

u32 PipelineCache::LeanUber(Pica::Shader::Generator::GLSL::UberVariant variant, bool self_blend,
                            const Pica::Shader::Generator::GLSL::UberFSConfigData& config) {
    using Pica::Shader::Generator::GLSL::UberVariant;
    if (const u32 tier = LeanTier(variant, config)) {
        return Libraries::TierUbershader(tier, variant == UberVariant::Opaque, self_blend);
    }
    // (Only where pixels can be discarded: opaque unlit draws gain nothing.)
    if (variant == UberVariant::LeanUnlit &&
        Pica::Shader::Generator::MSL::UsesSimpleCombiners(config)) {
        return Libraries::CombinerUbershader(self_blend);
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
                depth_index = LeanDepthUber(lean_variant, self_blend, current->uber);
            }
        }
    }
    u32 index = static_cast<u32>(variant) * 2 + (self_blend ? 1 : 0);
    if (variant == Pica::Shader::Generator::GLSL::UberVariant::General &&
        (!writes_depth || !NeedsDepthOutput(current->uber))) {
        index = NumUbershaders + (self_blend ? 1 : 0);
    }
    if (lean) {
        if (const u32 lean_index = LeanUber(variant, self_blend, current->uber)) {
            index = lean_index;
        }
    }
    if (depth_index != 0) {
        index = depth_index;
    }
    if (lean && current->simple) {
        index = Libraries::SimpleUbershaderBase + (self_blend ? 1 : 0);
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
    key.fs_hash = current_hash;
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
    key.depth = VideoCore::PixelFormat::D24S8;
    key.vs_hash = current_vs;
    key.layout_hash = current_layout;
    id<MTLRenderPipelineState> state = GetUberPipeline(key, false);
    // (Never the simple layers' one: that takes other numbers.)
    return uber_given < Libraries::SimpleUbershaderBase ? state : nil;
}

void PipelineCache::UseUberPipeline() {
    using_simple = uber_given >= Libraries::SimpleUbershaderBase;
    using_ubershader = !using_simple;
    CountUberDraw();
    uber_config = current->uber;
    uber_config.fb2[2] = self_blend_state;
}

id<MTLRenderPipelineState> PipelineCache::GetPipeline(PipelineKey key) {
    CollectFinished();
    using_ubershader = false;
    using_material = false;
    using_simple = false;
    key.vs_hash = current_vs;
    key.layout_hash = current_layout;
    if (!current || !vertex_function) {
        return nil;
    }
    FragmentShader& shader = *current;
    // A draw with its vertex program on the GPU never waits for a pipeline: until its pipeline
    // is made, its vertices go through the CPU, with pipelines that are there already.
    const bool wait = key.vs_hash == 0 || !use_ubershaders;
    PipelineKey own = key;
    own.fs_hash = current_hash;
    if (force_ubershaders && shader.uber_compatible) {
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
    if (!current || !vertex_function || force_ubershaders || current->failed) {
        return false;
    }
    if (!use_ubershaders) {
        return current->function != nil; // GetPipeline waits for it.
    }
    key.vs_hash = current_vs;
    key.layout_hash = current_layout;
    key.fs_hash = current_hash;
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
