// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include <algorithm>
#include <chrono>
#include <cstdlib>
#include <string_view>
#include <cstring>
#include <random>
#include <thread>
#include <fmt/format.h>
#include "common/file_util.h"
#include "common/hash.h"
#include "common/scm_rev.h"
#include "common/settings.h"
#include "video_core/perf_counters.h"
#include "video_core/pica/shader_setup.h"
#include "video_core/shader/generator/shader_gen.h"
#include "common/logging/log.h"
#include "video_core/renderer_metal/mtl_pipeline_cache.h"
#include "video_core/shader/generator/msl_shader_gen.h"

namespace Metal {

namespace {

using Pica::FramebufferRegs;

/// fs_hash of the ubershaders' pipelines, plus the ubershader's index
constexpr u64 UberHashBase = 0x55424552'00000000ULL;

/// Only w-buffering and the gas fog mode need the General ubershader's depth output: otherwise
/// it's the depth the vertices already give.
bool NeedsDepthOutput(const Pica::Shader::Generator::GLSL::UberFSConfigData& uber) {
    return uber.fb[2] != 0 ||
           uber.tex[3] == static_cast<s32>(Pica::TexturingRegs::FogMode::Gas);
}

/// The vertex interpreter's place among the vertex shaders.
constexpr u64 InterpreterHash = 0x494E5452'50000001ULL;

/// Where background compiles are started from: Metal's calls that take a completion handler can
/// still block their caller while its compiler is busy, and the drawing thread must never wait.
/// HONEYBEE_METAL_COMPILE_QOS=utility or background: compiles at a lower priority, which iOS
/// tends to run on the efficiency cores (Metal's compiler service takes the priority it's asked
/// with), leaving the performance cores to the emulation.
qos_class_t CompileQos() {
    static const qos_class_t qos = [] {
        const char* value = std::getenv("HONEYBEE_METAL_COMPILE_QOS");
        const std::string_view name = value ? value : "";
        return name == "utility"      ? QOS_CLASS_UTILITY
               : name == "background" ? QOS_CLASS_BACKGROUND
                                      : QOS_CLASS_USER_INITIATED;
    }();
    return qos;
}

dispatch_queue_t BackgroundQueue() {
    static dispatch_queue_t queue = dispatch_get_global_queue(CompileQos(), 0);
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
    if (const char* prebuilt = std::getenv("HONEYBEE_METAL_PREBUILT"); prebuilt && *prebuilt == '0') {
        use_prebuilt = false;
    }

    @autoreleasepool {
        const std::string trivial = Pica::Shader::Generator::MSL::GenerateTrivialVertexShader();
        if (id<MTLLibrary> library = Prebuilt("vs_trivial", trivial)) {
            vertex_function = [library newFunctionWithName:@"vs_main"];
            Register(vertex_function, library, @"vs_main");
        }
        if (!vertex_function) {
            vertex_function = Compile(trivial, "vs_main");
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
    if (const char* force = std::getenv("HONEYBEE_FORCE_UBERSHADER"); force && *force == '1') {
        use_ubershaders = true;
        force_ubershaders = true;
    }
    if (const char* general = std::getenv("HONEYBEE_METAL_UBER_GENERAL"); general && *general == '1') {
        uber_general = true;
    }
    if (const char* filtered = std::getenv("HONEYBEE_METAL_LUT_FILTERED"); filtered && *filtered == '1') {
        lut_filtered = true;
        uber_defines += "#define LUT_FILTERED\n";
    }
    if (const char* texel = std::getenv("HONEYBEE_METAL_LUT_TEXEL");
        texel && *texel == '1' && !lut_filtered) {
        lut_texel = true;
        uber_defines += "#define LUT_TEXEL\n";
    }
    if (const char* packed = std::getenv("HONEYBEE_METAL_LUT_PACKED");
        packed && *packed == '1' && !lut_filtered && !lut_texel) {
        lut_packed = true;
        uber_defines += "#define LUT_PACKED\n";
    }
    if (const char* light_half = std::getenv("HONEYBEE_METAL_LIGHT_HALF"); light_half && *light_half == '1') {
        uber_defines += "#define LIGHT_HALF\n";
    }
    if (const char* defines = std::getenv("HONEYBEE_METAL_UBER_DEFINES")) {
        std::string list = defines;
        for (std::size_t start = 0; start < list.size();) {
            const std::size_t end = std::min(list.find(',', start), list.size());
            if (end > start) {
                uber_defines += "#define " + list.substr(start, end - start) + "\n";
            }
            start = end + 1;
        }
        LOG_WARNING(Render, "Metal: ubershaders with:\n{}", uber_defines);
    }
    if (const char* fixed = std::getenv("HONEYBEE_METAL_UBER_FIXED_BLEND"); fixed && *fixed == '0') {
        uber_fixed_blend = false;
    }
    if (const char* timing = std::getenv("HONEYBEE_METAL_DRAW_TIMING"); timing && (*timing == '2' || *timing == '3')) {
        timing_setups = true;
    }
    if (const char* log = std::getenv("HONEYBEE_METAL_UBER_LOG"); log && *log == '1') {
        uber_log = true;
    }
    if (const char* order = std::getenv("HONEYBEE_METAL_VS_ORDER"); order && *order == '1') {
        defer_vertex = true;
    }
    if (const char* bloom = std::getenv("HONEYBEE_METAL_BLOOM"); bloom && *bloom == '0') {
        use_bloom = false; // Every configuration compiles its own source
    }
    // On unless a switch is "0": Jelly (and its reading only the inputs a program uses), Queen,
    // the lean lit and simple-combiner ubershaders.
    const auto on_unless_zero = [](const char* name) {
        const char* value = std::getenv(name);
        return !(value && *value == '0');
    };
    if (on_unless_zero("HONEYBEE_METAL_JELLY")) {
        jelly = true;
        const char* select = std::getenv("HONEYBEE_METAL_JELLY_SELECT");
        jelly_inputs = on_unless_zero("HONEYBEE_METAL_JELLY_INPUTS");
        jelly_select = select && *select == '1';
        LOG_INFO(Render, "Metal: Jelly on (inputs it reads only: {}, registers by switch: {})",
                 jelly_inputs, jelly_select);
    }
    if (on_unless_zero("HONEYBEE_METAL_QUEEN")) {
        queen = true;
        if (const char* limit = std::getenv("HONEYBEE_METAL_QUEEN_LIMIT")) {
            queen_limit = static_cast<std::size_t>(std::clamp(std::atoi(limit), 1, 64));
        }
        LOG_INFO(Render, "Metal: Queen on ({} at a time)", queen_limit);
        if (const char* wait = std::getenv("HONEYBEE_METAL_QUEEN_WAIT"); wait && *wait == '1') {
            queen_wait = true;
            LOG_INFO(Render, "Metal: Queen works while the frame waits for the GPU");
        }
        if (const char* vertex = std::getenv("HONEYBEE_METAL_QUEEN_VERTEX"); vertex && *vertex) {
            queen_vertex_max = static_cast<u32>(std::clamp(std::atoi(vertex), 0, 64));
            LOG_INFO(Render, "Metal: Queen builds at most {} vertex shaders at once",
                     queen_vertex_max);
        }
        if (const char* budget = std::getenv("HONEYBEE_METAL_QUEEN_BUDGET");
            budget && *budget == '1') {
            queen_budget = true;
            LOG_INFO(Render, "Metal: Queen keeps to the frame budget");
        }
    }
    if (on_unless_zero("HONEYBEE_METAL_LEAN_LIGHTING")) {
        light_tiers = 3;
        if (const char* tiers = std::getenv("HONEYBEE_METAL_LIGHT_TIERS")) {
            light_tiers = static_cast<u32>(std::atoi(tiers)) & 3;
        }
        LOG_INFO(Render, "Metal: lean lit ubershaders on (tiers {:02b})", light_tiers);
        if (const char* wbuffer = std::getenv("HONEYBEE_METAL_LEAN_WBUFFER");
            wbuffer && *wbuffer == '1') {
            lean_wbuffer = true;
            LOG_INFO(Render, "Metal: W-buffered lit draws use the lean lit ubershaders");
        }
    }
    if (on_unless_zero("HONEYBEE_METAL_LEAN_COMBINERS")) {
        lean_combiners = true;
        LOG_INFO(Render, "Metal: simple-combiner ubershaders on");
    }
    if (const char* value = std::getenv("HONEYBEE_METAL_INTERP_ALWAYS"); value && *value == '1') {
        interpreter_always = true;
    }
    // Petal for ubershader pipelines by default (Dark Moon: startup queue done at 4.5 s instead
    // of 7.1, pictures identical); HONEYBEE_METAL_PETAL=0 off, =2 for every pipeline.
    const char* petal_env = std::getenv("HONEYBEE_METAL_PETAL");
    const char petal_choice = petal_env && *petal_env ? *petal_env : '1';
    if (petal_choice == '1' || petal_choice == '2') {
        u32 count = 4;
        if (const char* compilers = std::getenv("HONEYBEE_METAL_PETAL_COMPILERS")) {
            count = std::clamp(std::atoi(compilers), 1, 16);
        }
        if ([device.Get() supportsFamily:MTLGPUFamilyMetal4]) {
            NSError* error = nil;
            for (u32 i = 0; i <= count; ++i) {
                id<MTL4Compiler> compiler =
                    [device.Get() newCompilerWithDescriptor:[MTL4CompilerDescriptor new]
                                                      error:&error];
                if (!compiler) {
                    break;
                }
                if (i == 0) {
                    petal_compiler = compiler;
                } else {
                    petal_compilers.push_back(compiler);
                }
            }
            petal = petal_compiler != nil && !petal_compilers.empty();
            if (!petal) {
                LOG_ERROR(Render, "Metal: no Metal 4 compiler for Petal: {}",
                          error ? error.localizedDescription.UTF8String : "");
            }
        }
        petal_mode = petal ? static_cast<u32>(petal_choice - '0') : 0;
        LOG_INFO(Render, "Metal: Petal {} ({} compilers)",
                 petal ? (petal_mode == 1 ? "for ubershaders" : "for every pipeline")
                       : "unavailable",
                 petal_compilers.size());
    }
    if (const char* defines = std::getenv("HONEYBEE_METAL_FS_DEFINES")) {
        std::string list = defines;
        for (std::size_t start = 0; start < list.size();) {
            const std::size_t end = std::min(list.find(',', start), list.size());
            if (end > start) {
                fs_defines += "#define " + list.substr(start, end - start) + "\n";
            }
            start = end + 1;
        }
        LOG_WARNING(Render, "Metal: specialized fragment shaders with:\n{}", fs_defines);
    }
    {
        // How many compiles Metal says it runs at once (a property iOS may not have).
        NSObject* dev = (NSObject*)device.Get();
        const SEL count = NSSelectorFromString(@"maximumConcurrentCompilationTaskCount");
        const long tasks =
            [dev respondsToSelector:count] ? [[dev valueForKey:@"maximumConcurrentCompilationTaskCount"]
                                                 longValue]
                                           : -1;
        LOG_INFO(Render, "Metal: compiles at priority {}, Metal runs {} at once (-1: not said)",
                 static_cast<int>(CompileQos()), tasks);
    }
    async_shaders = use_ubershaders;
    if (use_ubershaders) {
        StartUbershaders();
        // Prebuilt ubershaders are there already: their pipelines start building now, during
        // the game's boot, not at its first draw.
        CollectFinished();
    }
    LOG_INFO(Render, "Metal: {} prebuilt shader libraries", prebuilt_count);
}

PipelineCache::~PipelineCache() = default;

id<MTLLibrary> PipelineCache::CompileLibrary(const std::string& source) {
    @autoreleasepool {
        NSError* error = nil;
        id<MTLLibrary> library = [device.Get() newLibraryWithSource:@(source.c_str())
                                                             options:CompileOptions()
                                                               error:&error];
        if (!library) {
            LOG_ERROR(Render, "Metal: shader didn't compile: {}",
                      error.localizedDescription.UTF8String);
        }
        return library;
    }
}

id<MTLLibrary> PipelineCache::Prebuilt(const std::string& name, const std::string& source) {
    if (!use_prebuilt) {
        return nil;
    }
    @autoreleasepool {
        NSString* base = [[[NSBundle mainBundle].resourcePath
            stringByAppendingPathComponent:@"metal"] stringByAppendingPathComponent:@(name.c_str())];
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

id<MTLFunction> PipelineCache::Compile(const std::string& source, const char* name) {
    SlowScope slow{"Compile"};
    @autoreleasepool {
        MTLCompileOptions* options = CompileOptions();
        NSError* error = nil;
        id<MTLLibrary> library = [device.Get() newLibraryWithSource:@(source.c_str())
                                                             options:options
                                                               error:&error];
        if (!library) {
            LOG_ERROR(Render, "Metal: shader {} didn't compile: {}", name,
                      error.localizedDescription.UTF8String);
            return nil;
        }
        id<MTLFunction> function = [library newFunctionWithName:@(name)];
        Register(function, library, @(name));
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
    for (u32 variant = 0; variant < Libraries::NumBloomLibraries && use_bloom; ++variant) {
        const std::string source = uber_defines + Libraries::BloomLibrary(profile, variant);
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
                                   LOG_ERROR(Render, "Metal: Bloom library {} didn't compile: {}",
                                             variant,
                                             error ? error.localizedDescription.UTF8String : "");
                               }
                               std::scoped_lock lock{shared->mutex};
                               shared->bloom_libraries.emplace_back(variant, library);
                             }];
            });
        }
    }
    vertex_shaders[InterpreterHash].compiling = true;
    const std::string interpreter = Pica::Shader::Generator::MSL::GenerateVertexInterpreterShader(
        jelly, jelly_inputs, jelly_select);
    id<MTLLibrary> interpreter_library =
        Prebuilt(jelly ? Libraries::JellyLibrary(jelly_inputs, jelly_select) : "vs_interpreter",
                 interpreter);
    if (id<MTLFunction> function = [interpreter_library newFunctionWithName:@"vs_main"]) {
        Register(function, interpreter_library, @"vs_main");
        std::scoped_lock lock{finished->mutex};
        finished->vertex_shaders.emplace_back(InterpreterHash, function);
    } else {
        CompileInBackground(InterpreterHash, interpreter, true);
    }
    for (u32 index = 0; index < NumUberFunctions; ++index) {
        const std::string source = uber_defines + Libraries::Ubershader(profile, index);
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
                         shared->sources.push_back({function, library, @"fs_uber", nil});
                     }
                   }];
            });
        }
    }
}

void PipelineCache::CollectFinished() {
    if (const u64 frames = VideoCore::g_perf_counters.frames_presented.load(
            std::memory_order_relaxed);
        frames != queen_frame_seen) {
        queen_frame_seen = frames;
        QueenFrame();
    }
    decltype(Finished::shaders) shaders;
    decltype(Finished::pipelines) built;
    decltype(Finished::ubershaders) ubers;
    decltype(Finished::vertex_shaders) vertex;
    decltype(Finished::bloom_libraries) libraries;
    decltype(Finished::sources) new_sources;
    decltype(Finished::petal_bases) bases;
    decltype(Finished::petal_retries) retries;
    decltype(Finished::petal_retry_functions) retry_functions;
    {
        std::scoped_lock lock{finished->mutex};
        if (finished->shaders.empty() && finished->pipelines.empty() &&
            finished->ubershaders.empty() && finished->vertex_shaders.empty() &&
            finished->bloom_libraries.empty() && finished->petal_bases.empty() &&
            finished->petal_retries.empty()) {
            if (!deferred_vertex.empty()) {
                StartDeferredVertex(); // (Those waiting a second by now)
            }
            return;
        }
        shaders.swap(finished->shaders);
        built.swap(finished->pipelines);
        ubers.swap(finished->ubershaders);
        vertex.swap(finished->vertex_shaders);
        libraries.swap(finished->bloom_libraries);
        new_sources.swap(finished->sources);
        bases.swap(finished->petal_bases);
        retries.swap(finished->petal_retries);
        retry_functions.swap(finished->petal_retry_functions);
    }
    for (const FunctionSource& source : new_sources) {
        Register(source.function, source.library, source.name, source.constants);
    }
    if (queen) {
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
    for (std::size_t i = 0; i < retries.size(); ++i) {
        PetalFallback(PetalWaiter{retries[i].first, retries[i].second, retry_functions[i]});
    }
    for (auto& [variant, library] : libraries) {
        bloom_libraries[variant] = library;
    }
    // Each background compile gives one shader back.
    compiles_in_flight -=
        std::min<std::size_t>(compiles_in_flight, shaders.size() + vertex.size());
    fragment_jobs -= std::min(fragment_jobs, shaders.size());
    for (const auto& entry : built) {
        if (!prewarming.contains(entry.first) && !rest_in_flight.contains(entry.first) &&
            draw_pipeline_jobs > 0) {
            --draw_pipeline_jobs;
        }
    }
    if (!startup_logged && std::ranges::all_of(ubershaders, [](id f) { return f != nil; }) &&
        std::ranges::all_of(bloom_libraries, [](id l) { return l != nil; }) &&
        vertex_shaders[InterpreterHash].function) {
        startup_logged = true;
        LOG_INFO(Render, "Metal: startup shaders ready after {:.0f} ms",
                 std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() -
                                                           created)
                     .count());
    }
    if (SlowScope::Enabled()) {
        for (const auto& entry : vertex) {
            LogReady(started_vs, entry.first, "vertex shader");
        }
        for (const auto& entry : shaders) {
            LogReady(started_fs, entry.first, "fragment shader");
        }
        for (const auto& entry : built) {
            LogReady(started_pipelines, entry.first,
                     rest_in_flight.contains(entry.first)  ? "queued ubershader pipeline"
                     : prewarming.contains(entry.first)    ? "startup ubershader pipeline"
                                                           : "pipeline");
        }
    }
    for (auto& [hash, function] : vertex) {
        const auto it = vertex_shaders.find(hash);
        if (it != vertex_shaders.end()) {
            it->second.compiling = false;
            it->second.function = function;
            it->second.failed = function == nil;
        }
    }
    for (auto& [hash, function] : shaders) {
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
        if (!function || !UberEnabled(index)) {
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
            if (ubershaders[index] && UberEnabled(index)) {
                PrewarmUber(index, InterpreterHash);
            }
        }
    }
    if (interpreter_prewarmed && !rest_prewarmed && prewarming.empty() && startup_logged) {
        rest_prewarmed = true;
        QueueUberRest();
    }
    if (!rest_queue.empty()) {
        PumpUberRest();
    }
    if (!deferred_vertex.empty()) {
        StartDeferredVertex();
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
        if (UberEnabled(index)) {
            indices.push_back(index);
        }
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

bool PipelineCache::InterpreterReady() const {
    const auto it = vertex_shaders.find(InterpreterHash);
    return it != vertex_shaders.end() && it->second.function;
}

void PipelineCache::StartDeferredVertex() {
    const auto now = std::chrono::steady_clock::now();
    const bool all = fragment_jobs == 0 && draw_pipeline_jobs == 0;
    std::size_t started = 0;
    while (!deferred_vertex.empty() &&
           (all || now - deferred_vertex.front().since >= std::chrono::seconds{1})) {
        const DeferredVertex& vertex = deferred_vertex.front();
        CompileInBackground(vertex.hash, vertex.source, true);
        deferred_vertex.pop_front();
        ++started;
    }
    if (started && SlowScope::Enabled()) {
        LOG_INFO(Render, "Metal: {} vertex shaders start ({})", started,
                 all ? "draws' shaders ready" : "waited a second");
    }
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
    // And RGB565 without depth, which games draw effects into right as they start (Luigi's
    // Mansion and MGS3D waited 100-400 ms for these).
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
    SlowScope slow{"UseVertexInterpreter"};
    const auto it = vertex_shaders.find(InterpreterHash);
    if (it == vertex_shaders.end() || !it->second.function || !vs_config) {
        return nullptr;
    }
    current_vs = InterpreterHash;
    current_layout = 0;
    if (queen) {
        ++queen_vs_draws[vs_config->Hash()];
    }
    return &*vs_config;
}

void PipelineCache::LogReady(Started& started, u64 hash, const char* what) {
    const auto it = started.find(hash);
    if (it == started.end()) {
        return;
    }
    const double ms =
        std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - it->second)
            .count();
    started.erase(it);
    LOG_INFO(Render,
             "Metal ready: {} {:016x} after {:.0f} ms ({} vertex, {} fragment, {} pipelines "
             "still in flight)",
             what, hash, ms, started_vs.size(), started_fs.size(), started_pipelines.size());
}

void PipelineCache::CompileInBackground(u64 hash, const std::string& source, bool vertex) {
    ++compiles_in_flight;
    if (!vertex) {
        ++fragment_jobs;
    }
    if (SlowScope::Enabled()) {
        (vertex ? started_vs : started_fs).insert_or_assign(hash, std::chrono::steady_clock::now());
    }
    std::shared_ptr<Finished> shared = finished;
    @autoreleasepool {
        id<MTLDevice> dev = device.Get();
        NSString* text = @(source.c_str());
        MTLCompileOptions* options = CompileOptions();
        QueenDispatch(vertex ? QueenVertex : QueenFragment, hash, hash, ^{
          [dev newLibraryWithSource:text
                                   options:options
                         completionHandler:^(id<MTLLibrary> library, NSError* error) {
                           id<MTLFunction> function =
                               library ? [library newFunctionWithName:vertex ? @"vs_main"
                                                                             : @"fs_main"]
                                       : nil;
                           if (!function) {
                               LOG_ERROR(Render, "Metal: shader {:016x} didn't compile: {}", hash,
                                         error ? error.localizedDescription.UTF8String : "");
                           }
                           std::scoped_lock lock{shared->mutex};
                           (vertex ? shared->vertex_shaders : shared->shaders)
                               .emplace_back(hash, function);
                           if (function) {
                               shared->sources.push_back(
                                   {function, library, vertex ? @"vs_main" : @"fs_main", nil});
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
        {MTLVertexFormatUChar, MTLVertexFormatUChar2, MTLVertexFormatUChar3,
         MTLVertexFormatUChar4},
        {MTLVertexFormatShort, MTLVertexFormatShort2, MTLVertexFormatShort3,
         MTLVertexFormatShort4},
        {MTLVertexFormatFloat, MTLVertexFormatFloat2, MTLVertexFormatFloat3,
         MTLVertexFormatFloat4},
    }};
    static_assert(static_cast<u32>(Format::BYTE) == 0 && static_cast<u32>(Format::UBYTE) == 1 &&
                  static_cast<u32>(Format::SHORT) == 2 && static_cast<u32>(Format::FLOAT) == 3);
    return table[type & 3][std::clamp<u8>(size, 1, 4) - 1];
}

} // Anonymous namespace

bool PipelineCache::UseProgrammableVertexShader(const Pica::RegsInternal& regs,
                                                Pica::ShaderSetup& setup,
                                                const VertexLayout& layout) {
    SlowScope slow{"UseProgrammableVertexShader"};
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
    if (interpreter_always && async_shaders) {
        return false; // For picture checks of the interpreter
    }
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
        if (game_list && !source.empty()) {
            ListRecord('V', &hash, sizeof(hash), source.data(), source.size());
        }
        if (source.empty()) {
            shader.failed = true;
        } else if (async_shaders) {
            shader.compiling = true;
            if (defer_vertex && (fragment_jobs > 0 || draw_pipeline_jobs > 0) &&
                InterpreterReady()) {
                deferred_vertex.push_back({hash, source, std::chrono::steady_clock::now()});
            } else {
                CompileInBackground(hash, source, true);
            }
        } else {
            shader.function = Compile(source, "vs_main");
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

void PipelineCache::AddVertexShader(u64 hash, const std::string& source) {
    auto [it, is_new] = vertex_shaders.try_emplace(hash);
    if (!is_new) {
        return;
    }
    foreseen.insert(hash);
    it->second.compiling = true;
    CompileInBackground(hash, source, true);
}

u64 PipelineCache::AddVertexLayout(const VertexLayout& layout) {
    const u64 layout_hash = Common::ComputeHash64(&layout, sizeof(layout)) | 1;
    if (!vertex_layouts.contains(layout_hash)) {
        if (game_list && !game_list_loading) {
            ListRecord('L', &layout, sizeof(layout));
        }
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
    SlowScope slow{"UseFragmentShader"};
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

void PipelineCache::AddFragmentShader(const Pica::Shader::FSConfig& config, u64 hash) {
    if (game_list_loading) {
        foreseen.insert(hash);
    } else if (game_list) {
        ListRecord('F', &config, sizeof(config));
    }
    {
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
        }
        if (!(shader.uber_compatible && force_ubershaders)) {
            const std::string source =
                FragmentSource(config);
            if (shader.uber_compatible) {
                shader.compiling = true;
                const auto variant = Pica::Shader::Generator::GLSL::GetUberVariant(
                    shader.uber, profile, false);
                const bool general_depth =
                    variant == Pica::Shader::Generator::GLSL::UberVariant::General &&
                    NeedsDepthOutput(shader.uber) && !config.framebuffer.no_depth_output;
                using Pica::Shader::Generator::GLSL::UberVariant;
                u32 bloom_index = general_depth ? Libraries::BloomDepthLibrary
                                                : static_cast<u32>(variant);
                if (const u32 lean = LeanBloom(variant, shader.uber); lean != ~0u) {
                    bloom_index = lean;
                }
                id<MTLLibrary> library = bloom_libraries[bloom_index];
                // Bloom's libraries have no shadow rendering.
                if (library && !shader.reads_destination && !config.framebuffer.shadow_rendering) {
                    shader.bloom = true;
                    if (petal_mode == 2) {
                        shader.function = PetalBloomHandle(shader, library);
                        shader.compiling = false;
                    } else {
                        SpecializeInBackground(hash, shader, library);
                    }
                } else {
                    CompileInBackground(hash, source);
                }
            } else if (game_list_loading && async_shaders) {
                shader.compiling = true; // Nothing waits on it yet
                CompileInBackground(hash, source);
            } else {
                shader.function = Compile(source, "fs_main");
                shader.failed = shader.function == nil;
            }
        }
        fragment_shaders.insert_or_assign(hash, std::move(shader));
    }
}

void PipelineCache::SpecializeInBackground(u64 hash, const FragmentShader& shader,
                                           id<MTLLibrary> library) {
    VideoCore::Bump(VideoCore::g_perf_counters.bloom_shaders);
    ++compiles_in_flight;
    ++fragment_jobs;
    if (SlowScope::Enabled()) {
        started_fs.insert_or_assign(hash, std::chrono::steady_clock::now());
    }
    std::array<u32, sizeof(shader.uber) / sizeof(u32)> words{};
    std::memcpy(words.data(), &shader.uber, sizeof(shader.uber));
    std::shared_ptr<Finished> shared = finished;
    @autoreleasepool {
        MTLFunctionConstantValues* values = [MTLFunctionConstantValues new];
        [values setConstantValues:words.data()
                             type:MTLDataTypeUInt
                        withRange:NSMakeRange(0, words.size())];
        MTLFunctionDescriptor* desc = [MTLFunctionDescriptor functionDescriptor];
        desc.name = @"fs_uber";
        desc.constantValues = values;
        QueenDispatch(QueenFragment, hash, hash, ^{
          [library newFunctionWithDescriptor:desc
                         completionHandler:^(id<MTLFunction> function, NSError* error) {
                           if (!function) {
                               LOG_ERROR(Render, "Metal: Bloom shader {:016x} failed: {}", hash,
                                         error ? error.localizedDescription.UTF8String : "");
                           }
                           std::scoped_lock lock{shared->mutex};
                           shared->shaders.emplace_back(hash, function);
                           if (function) {
                               shared->sources.push_back({function, library, @"fs_uber", values});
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
    SlowScope slow{"BuildNow"};
    NSError* error = nil;
    id<MTLRenderPipelineState> state =
        [device.Get() newRenderPipelineStateWithDescriptor:desc error:&error];
    if (!state) {
        LOG_ERROR(Render, "Metal: pipeline failed: {}", error.localizedDescription.UTF8String);
    }
    return state;
}

void PipelineCache::QueenDispatch(u32 kind, u64 hash, u64 owner, dispatch_block_t start,
                                  bool urgent) {
    if (!queen || urgent) {
        dispatch_async(BackgroundQueue(), start);
        return;
    }
    queen_queue.push_back({kind, hash, owner, start, std::chrono::steady_clock::now()});
    QueenPump();
}

void PipelineCache::QueenDone(u32 kind, u64 hash) {
    if (queen && queen_running.erase(QueenId(kind, hash))) {
        if (kind == QueenVertex && queen_vertex_running > 0) {
            --queen_vertex_running;
        }
        QueenPump();
    }
}

double PipelineCache::QueenScore(const QueenJob& job) const {
    // Waiting raises a job slowly, so nothing waits forever.
    const double age = std::chrono::duration<double>(std::chrono::steady_clock::now() - job.since)
                           .count() *
                       100.0;
    if ((job.kind == QueenPipeline || job.kind == QueenPetalBase) &&
        (prewarming.contains(job.hash) || rest_in_flight.contains(job.hash))) {
        return 1.0 + age; // Prewarming: nothing draws with it yet
    }
    if (foreseen.contains(job.owner)) {
        // From the game list: below prewarming, in the order the game first used them (the
        // first queued has waited longest), until a draw wants it.
        const bool drawn = job.kind == QueenVertex ? queen_vs_draws.contains(job.owner)
                                                   : queen_draws.contains(job.owner);
        if (!drawn) {
            return 0.5 + age;
        }
    }
    if (job.kind == QueenVertex) {
        const auto it = queen_vs_draws.find(job.owner);
        return 300.0 * (1.0 + (it != queen_vs_draws.end() ? it->second : 0)) + age;
    }
    if (job.owner >= UberHashBase && job.owner < UberHashBase + 0x100) {
        return 1500.0 + age; // An ubershader's pipeline: ends blending in the shader
    }
    const auto shader = fragment_shaders.find(job.owner);
    const bool lit = shader != fragment_shaders.end() && shader->second.config.lighting.enable;
    const auto draws = queen_draws.find(job.owner);
    return 1000.0 * (lit ? 4.0 : 1.0) * (1.0 + (draws != queen_draws.end() ? draws->second : 0)) +
           age;
}

void PipelineCache::QueenPump() {
    static constexpr std::array<const char*, 4> names{"fragment shader", "vertex shader",
                                                      "pipeline", "Petal pipeline"};
    while (queen_running.size() < queen_limit && !queen_queue.empty()) {
        std::size_t best = 0;
        double best_score = -1.0;
        const bool vertex_full = queen_vertex_max != 0 && queen_vertex_running >= queen_vertex_max;
        for (std::size_t i = 0; i < queen_queue.size(); ++i) {
            if (vertex_full && queen_queue[i].kind == QueenVertex) {
                continue;
            }
            const double score = QueenScore(queen_queue[i]);
            if (score > best_score) {
                best = i;
                best_score = score;
            }
        }
        if (best_score < 0.0 || (queen_tight && best_score < 100.0)) {
            break; // Prewarming and the game list wait for a frame with room
        }
        QueenJob job = std::move(queen_queue[best]);
        queen_queue[best] = std::move(queen_queue.back());
        queen_queue.pop_back();
        queen_running.insert(QueenId(job.kind, job.hash));
        if (job.kind == QueenVertex) {
            ++queen_vertex_running;
        }
        if (SlowScope::Enabled()) {
            LOG_INFO(Render, "Queen: starts {} {:016x} (score {:.0f}, waited {:.0f} ms, {} queued, "
                             "{} running)",
                     names[job.kind], job.hash, best_score,
                     std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() -
                                                               job.since)
                         .count(),
                     queen_queue.size(), queen_running.size());
        }
        dispatch_async(BackgroundQueue(), job.start);
    }
}

void PipelineCache::QueenFrame() {
    if (queen_budget) {
        // Emulation work in the frame just done: its time less the waits for the GPU (present,
        // downloads) and the frame limiter's sleep.
        const auto& c = VideoCore::g_perf_counters;
        const u64 idle = c.swap_us.load(std::memory_order_relaxed) +
                         c.vk_wait_us.load(std::memory_order_relaxed) +
                         c.limiter_sleep_us.load(std::memory_order_relaxed);
        const auto now = std::chrono::steady_clock::now();
        if (queen_last_frame != std::chrono::steady_clock::time_point{}) {
            const double frame_us =
                std::chrono::duration<double, std::micro>(now - queen_last_frame).count();
            const double busy = frame_us - static_cast<double>(idle - queen_last_idle);
            queen_tight = busy > 0.8 * 16'715.0;
        }
        queen_last_frame = now;
        queen_last_idle = idle;
    }
    if (!foreseen_pipelines.empty()) {
        BuildForeseen();
    }
    if (queen && !queen_queue.empty()) {
        QueenPump();
    }
}

void PipelineCache::ListRecord(u8 type, const void* data, std::size_t size, const void* extra,
                               std::size_t extra_size) {
    const u32 total = static_cast<u32>(size + extra_size);
    std::fwrite(&type, 1, 1, game_list);
    std::fwrite(&total, sizeof(total), 1, game_list);
    std::fwrite(data, 1, size, game_list);
    if (extra_size) {
        std::fwrite(extra, 1, extra_size, game_list);
    }
    std::fflush(game_list);
}

namespace {

/// A game list's header. A list from another build still gives its fragment configurations and
/// pipelines without a vertex program (made from those at runtime): only the vertex programs'
/// source is the build's own.
struct GameListHeader {
    char magic[4];
    u32 version;
    u64 config_hash;
    u64 build_hash; ///< 0 in a list shipped with the app
    u32 key_size;
    u32 layout_size;

    bool SameLayout(const GameListHeader& other) const {
        return std::memcmp(magic, other.magic, 4) == 0 && version == other.version &&
               config_hash == other.config_hash && key_size == other.key_size &&
               layout_size == other.layout_size;
    }
};

std::vector<u8> ReadWholeFile(const std::string& path) {
    std::vector<u8> data;
    if (std::FILE* in = std::fopen(path.c_str(), "rb")) {
        std::fseek(in, 0, SEEK_END);
        data.resize(static_cast<std::size_t>(std::max(0L, std::ftell(in))));
        std::fseek(in, 0, SEEK_SET);
        data.resize(std::fread(data.data(), 1, data.size(), in));
        std::fclose(in);
    }
    return data;
}

} // Anonymous namespace

std::size_t PipelineCache::ReadList(const std::vector<u8>& data, bool partial,
                                    std::array<u32, 4>& counts) {
    game_list_loading = true;
    std::size_t at = sizeof(GameListHeader);
    std::size_t good = at;
    while (at + 5 <= data.size()) {
        const u8 type = data[at];
        u32 size;
        std::memcpy(&size, &data[at + 1], 4);
        const u8* body = &data[at + 5];
        if (at + 5 + size > data.size()) {
            break; // Cut short when the app stopped
        }
        if (type == 'F' && size == sizeof(Pica::Shader::FSConfig)) {
            alignas(Pica::Shader::FSConfig) std::array<u8, sizeof(Pica::Shader::FSConfig)> raw;
            std::memcpy(raw.data(), body, size);
            const auto& config = *reinterpret_cast<const Pica::Shader::FSConfig*>(raw.data());
            const u64 hash = config.Hash();
            if (!fragment_shaders.contains(hash)) {
                AddFragmentShader(config, hash);
                ++counts[0];
            }
        } else if (type == 'V' && size > 8) {
            if (!partial) {
                u64 hash;
                std::memcpy(&hash, body, 8);
                AddVertexShader(hash,
                                std::string(reinterpret_cast<const char*>(body + 8), size - 8));
                ++counts[1];
            }
        } else if (type == 'L' && size == sizeof(VertexLayout)) {
            if (!partial) {
                VertexLayout layout;
                std::memcpy(&layout, body, size);
                AddVertexLayout(layout);
                ++counts[2];
            }
        } else if (type == 'P' && size == sizeof(PipelineKey)) {
            PipelineKey key;
            std::memcpy(&key, body, size);
            // A vertex program on the GPU has a layout; the interpreter and the CPU path don't.
            if ((!partial || key.layout_hash == 0) &&
                listed_pipelines.insert(Common::ComputeHash64(&key, sizeof(key))).second) {
                foreseen_pipelines.push_back(key);
                ++counts[3];
            }
        } else {
            break;
        }
        at += 5 + size;
        good = at;
    }
    game_list_loading = false;
    return good;
}

void PipelineCache::OpenGameList(u64 program_id) {
    static const bool enabled = [] {
        const char* value = std::getenv("HONEYBEE_METAL_GAME_LIST");
        return value && *value == '1';
    }();
    // HONEYBEE_METAL_BUNDLED_LISTS=1: also the list shipped with the app for the game, if any
    // (metal_lists in the app; tools/metal-lists/bundle.py makes one from a player's list).
    static const bool bundled = [] {
        const char* value = std::getenv("HONEYBEE_METAL_BUNDLED_LISTS");
        return value && *value == '1';
    }();
    if ((!enabled && !bundled) || game_list || program_id == 0) {
        return;
    }
    const std::string name = fmt::format("{:016X}.list", program_id);
    const u64 settings = Common::ComputeHash64(fs_defines.data(), fs_defines.size()) ^
                         (u64{profile.enable_accurate_mul} << 1) ^ (u64{use_ubershaders} << 2);
    const GameListHeader header{{'H', 'B', 'G', 'L'},
                                1,
                                Pica::Shader::FSConfig::StructHash(),
                                Common::ComputeHash64(Common::g_scm_rev,
                                                      std::strlen(Common::g_scm_rev)) ^
                                    settings,
                                sizeof(PipelineKey),
                                sizeof(VertexLayout)};
    const auto header_of = [](const std::vector<u8>& data) {
        GameListHeader read{};
        if (data.size() >= sizeof(GameListHeader)) {
            std::memcpy(&read, data.data(), sizeof(read));
        }
        return read;
    };
    std::array<u32, 4> counts{};
    if (bundled) {
        std::string path;
        @autoreleasepool {
            path = [[[[NSBundle mainBundle].resourcePath
                stringByAppendingPathComponent:@"metal_lists"]
                stringByAppendingPathComponent:@(name.c_str())] UTF8String];
        }
        const std::vector<u8> data = ReadWholeFile(path);
        if (!data.empty() && header_of(data).SameLayout(header)) {
            ReadList(data, true, counts);
            LOG_INFO(Render, "Metal: shipped list for {}: {} fragment shaders, {} pipelines",
                     name, counts[0], counts[3]);
        }
    }
    if (!enabled) {
        return;
    }
    const std::string dir = FileUtil::GetUserPath(FileUtil::UserPath::ShaderDir) + "metal_lists/";
    FileUtil::CreateFullPath(dir);
    const std::string path = dir + name;
    const std::vector<u8> data = ReadWholeFile(path);
    const GameListHeader read = header_of(data);
    const bool same_layout = read.SameLayout(header);
    const bool same_build = same_layout && read.build_hash == header.build_hash;
    counts = {};
    std::size_t good = sizeof(GameListHeader);
    if (same_layout) {
        good = ReadList(data, !same_build, counts);
    }
    // Written again from what was read (anything after a record cut short is dropped; from
    // another build, only the records that still hold), or new.
    game_list = std::fopen(path.c_str(), "wb");
    if (game_list) {
        std::fwrite(&header, sizeof(header), 1, game_list);
        if (same_build) {
            std::fwrite(data.data() + sizeof(header), 1, good - sizeof(header), game_list);
        }
        std::fflush(game_list);
        if (same_layout && !same_build) {
            // What was kept goes back in, as this build's.
            for (const auto& [hash, shader] : fragment_shaders) {
                if (foreseen.contains(hash)) {
                    ListRecord('F', &shader.config, sizeof(shader.config));
                }
            }
            for (const PipelineKey& key : foreseen_pipelines) {
                ListRecord('P', &key, sizeof(key));
            }
        }
    }
    LOG_INFO(Render,
             "Metal: game list {}: {} fragment shaders, {} vertex programs, {} layouts, "
             "{} pipelines to build ahead{}",
             name, counts[0], counts[1], counts[2], counts[3],
             same_build || data.empty() ? "" : " (from another build: shaders and pipelines only)");
}

void PipelineCache::BuildForeseen() {
    std::erase_if(foreseen_pipelines, [&](const PipelineKey& key) {
        const auto fs = fragment_shaders.find(key.fs_hash);
        if (fs == fragment_shaders.end() || fs->second.failed) {
            return true;
        }
        if (!fs->second.function) {
            return false; // Not compiled yet
        }
        if (key.vs_hash != 0) {
            const auto vs = vertex_shaders.find(key.vs_hash);
            if (vs == vertex_shaders.end() || vs->second.failed) {
                return true;
            }
            if (!vs->second.function) {
                return false;
            }
            if (key.layout_hash && !vertex_layouts.contains(key.layout_hash)) {
                return true;
            }
        } else if (!vertex_function) {
            return false;
        }
        const u64 hash = Common::ComputeHash64(&key, sizeof(key));
        if (!pipelines.contains(hash)) {
            pipelines.emplace(hash, Pipeline{nil, true});
            @autoreleasepool {
                Build(hash, fs->second.function, key);
            }
        }
        return true;
    });
}

void PipelineCache::CountDrawPipeline(u64 hash) {
    if (!prewarming.contains(hash) && !rest_in_flight.contains(hash)) {
        ++draw_pipeline_jobs;
    }
    if (SlowScope::Enabled()) {
        started_pipelines.insert_or_assign(hash, std::chrono::steady_clock::now());
    }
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
        return nil;
    }
    if (petal_mode == 1 && (fs->second.constants || ![fs->second.name isEqualToString:@"fs_uber"])) {
        return nil; // Not an ubershader: the usual way
    }
    const auto function_descriptor = [](const FunctionSource& source) -> MTL4FunctionDescriptor* {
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
    id<MTLFunction> fragment = waiter.fragment;
    const u64 hash = waiter.hash;
    const PipelineKey key = waiter.key;
    dispatch_async(BackgroundQueue(), ^{
      [compiler newRenderPipelineStateBySpecializationWithDescriptor:desc
                                                            pipeline:open
                                                   completionHandler:^(
                                                       id<MTLRenderPipelineState> state,
                                                       NSError* error) {
                                                     std::scoped_lock lock{shared->mutex};
                                                     if (state) {
                                                         shared->pipelines.emplace_back(hash,
                                                                                        state);
                                                         return;
                                                     }
                                                     LOG_ERROR(
                                                         Render,
                                                         "Metal: Petal couldn't specialize: {}",
                                                         error ? error.localizedDescription
                                                                     .UTF8String
                                                               : "");
                                                     shared->petal_retries.emplace_back(hash, key);
                                                     shared->petal_retry_functions.push_back(
                                                         fragment);
                                                   }];
    });
}

void PipelineCache::PetalFallback(const PetalWaiter& waiter) {
    @autoreleasepool {
        BuildInBackground(waiter.hash, Describe(LegacyFunction(waiter.fragment), waiter.key),
                          waiter.key.fs_hash);
    }
}

id<MTLFunction> PipelineCache::PetalBloomHandle(const FragmentShader& shader,
                                                id<MTLLibrary> library) {
    VideoCore::Bump(VideoCore::g_perf_counters.bloom_shaders);
    std::array<u32, sizeof(shader.uber) / sizeof(u32)> words{};
    std::memcpy(words.data(), &shader.uber, sizeof(shader.uber));
    MTLFunctionConstantValues* values = [MTLFunctionConstantValues new];
    [values setConstantValues:words.data()
                         type:MTLDataTypeUInt
                    withRange:NSMakeRange(0, words.size())];
    // Only ever looked up (DescribePetal, LegacyFunction), never given to Metal.
    id<MTLFunction> handle = (id<MTLFunction>)[NSObject new];
    Register(handle, library, @"fs_uber", values);
    petal_legacy.emplace((__bridge const void*)handle, nil);
    return handle;
}

id<MTLFunction> PipelineCache::LegacyFunction(id<MTLFunction> fragment) {
    const auto it = petal_legacy.find((__bridge const void*)fragment);
    if (it == petal_legacy.end()) {
        return fragment;
    }
    if (!it->second) {
        SlowScope slow{"Petal stand-in specialized"};
        const FunctionSource& source = sources.at((__bridge const void*)fragment);
        NSError* error = nil;
        it->second = [source.library newFunctionWithName:source.name
                                          constantValues:source.constants
                                                   error:&error];
        if (!it->second) {
            LOG_ERROR(Render, "Metal: Bloom shader failed: {}",
                      error ? error.localizedDescription.UTF8String : "");
        }
    }
    return it->second;
}

void PipelineCache::Build(u64 hash, id<MTLFunction> fragment, const PipelineKey& key) {
    CountDrawPipeline(hash);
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
                    QueenDispatch(QueenPetalBase, base_hash, key.fs_hash, ^{
                      [compiler newRenderPipelineStateWithDescriptor:desc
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
                    }, prewarming.contains(hash));
                }
            }
            return;
        }
    }
    @autoreleasepool {
        BuildInBackground(hash, Describe(LegacyFunction(fragment), key), key.fs_hash);
    }
}

id<MTLRenderPipelineState> PipelineCache::BuildNowFor(id<MTLFunction> fragment,
                                                      const PipelineKey& key) {
    if (petal) {
        SlowScope slow{"Petal BuildNow"};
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
        return BuildNow(Describe(LegacyFunction(fragment), key));
    }
}

void PipelineCache::BuildInBackground(u64 hash, MTLRenderPipelineDescriptor* desc, u64 owner) {
    std::shared_ptr<Finished> shared = finished;
    id<MTLDevice> dev = device.Get();
    QueenDispatch(QueenPipeline, hash, owner, ^{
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
    }, prewarming.contains(hash));
}

void PipelineCache::FinishStartupWork(const std::atomic_bool& stop) {
    static const u32 level = [] {
        const char* value = std::getenv("HONEYBEE_METAL_BOOT_WAIT");
        return value && *value ? static_cast<u32>(std::atoi(value)) : 2u;
    }();
    static const auto limit = std::chrono::milliseconds{[] {
        const char* value = std::getenv("HONEYBEE_METAL_BOOT_WAIT_MS");
        return value && *value ? std::atoll(value) : 15000LL;
    }()};
    if (level == 0) {
        return;
    }
    const auto start = std::chrono::steady_clock::now();
    const auto done = [&] {
        CollectFinished(); // Also starts the next ones
        return level >= 2 ? rest_done : startup_logged;
    };
    bool ready = done();
    while (!ready && !stop && std::chrono::steady_clock::now() - start < limit) {
        std::this_thread::sleep_for(std::chrono::milliseconds{2});
        ready = done();
    }
    LOG_INFO(Render, "Metal: loading waited {:.0f} ms for {} ({})",
             std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - start)
                 .count(),
             level >= 2 ? "every ubershader pipeline" : "the startup set",
             ready ? "ready" : "time limit");
}

std::string PipelineCache::FragmentSource(const Pica::Shader::FSConfig& config) const {
    return fs_defines + Pica::Shader::Generator::MSL::GenerateFragmentShader(config, profile);
}

u32 PipelineCache::DepthTierUber(
    Pica::Shader::Generator::GLSL::UberVariant variant, bool self_blend,
    const Pica::Shader::Generator::GLSL::UberFSConfigData& config) const {
    using Pica::Shader::Generator::GLSL::UberVariant;
    if (variant != UberVariant::Lean && variant != UberVariant::Opaque) {
        return 0;
    }
    for (u32 tier = Pica::Shader::Generator::MSL::LightingTier(config); tier != 0 && tier <= 2;
         ++tier) {
        if ((light_tiers >> (tier - 1) & 1) != 0) {
            return Libraries::DepthTierUbershader(tier, variant == UberVariant::Opaque,
                                                  self_blend);
        }
    }
    return 0;
}

u32 PipelineCache::LeanUber(Pica::Shader::Generator::GLSL::UberVariant variant, bool self_blend,
                            const Pica::Shader::Generator::GLSL::UberFSConfigData& config) const {
    using Pica::Shader::Generator::GLSL::UberVariant;
    namespace MSL = Pica::Shader::Generator::MSL;
    if (light_tiers && (variant == UberVariant::Lean || variant == UberVariant::Opaque)) {
        // A configuration of tier t fits tiers t to 3: the narrowest of those that's on.
        for (u32 tier = MSL::LightingTier(config); tier != 0 && tier <= 2; ++tier) {
            if ((light_tiers >> (tier - 1) & 1) != 0) {
                return Libraries::TierUbershader(tier, variant == UberVariant::Opaque, self_blend);
            }
        }
    }
    // (Only where pixels can be discarded: opaque unlit draws gained nothing.)
    if (lean_combiners && variant == UberVariant::LeanUnlit && MSL::UsesSimpleCombiners(config)) {
        return Libraries::CombinerUbershader(self_blend);
    }
    return 0;
}

u32 PipelineCache::LeanBloom(Pica::Shader::Generator::GLSL::UberVariant variant,
                             const Pica::Shader::Generator::GLSL::UberFSConfigData& config) const {
    using Pica::Shader::Generator::GLSL::UberVariant;
    namespace MSL = Pica::Shader::Generator::MSL;
    if (light_tiers && (variant == UberVariant::Lean || variant == UberVariant::Opaque)) {
        for (u32 tier = MSL::LightingTier(config); tier != 0 && tier <= 2; ++tier) {
            if ((light_tiers >> (tier - 1) & 1) != 0) {
                return Libraries::BloomTierLibrary(tier, variant == UberVariant::Opaque);
            }
        }
    }
    if (lean_combiners && variant == UberVariant::LeanUnlit && MSL::UsesSimpleCombiners(config)) {
        return Libraries::BloomCombinerLibrary();
    }
    return ~0u;
}

bool PipelineCache::UberKey(const PipelineKey& key, PipelineKey& uber_key,
                            __strong id<MTLFunction>& function, bool fixed_blend,
                            bool lean) const {
    // Without a color attachment there's nothing to blend with.
    const bool self_blend = !fixed_blend && uber_self_blend &&
                            key.color != VideoCore::PixelFormat::Invalid && !key.shadow;
    using Pica::Shader::Generator::GLSL::UberVariant;
    auto variant =
        Pica::Shader::Generator::GLSL::GetUberVariant(current->uber, profile, self_blend);
    if (uber_general && key.depth != VideoCore::PixelFormat::Invalid) {
        variant = UberVariant::General;
    }
    // The W-buffer alone made it General: a lean one works out that depth too, and the lean lit
    // tiers have versions that write it.
    u32 depth_tier = 0;
    if (lean && lean_wbuffer && !uber_general && !key.shadow && variant == UberVariant::General &&
        current->uber.fb[2] != 0) {
        auto plain = current->uber;
        plain.fb[2] = 0;
        const auto lean_variant =
            Pica::Shader::Generator::GLSL::GetUberVariant(plain, profile, self_blend);
        if (lean_variant != UberVariant::General) {
            if (key.depth == VideoCore::PixelFormat::Invalid) {
                variant = lean_variant;
            } else {
                depth_tier = DepthTierUber(lean_variant, self_blend, current->uber);
            }
        }
    }
    u32 index = static_cast<u32>(variant) * 2 + (self_blend ? 1 : 0);
    if (variant == Pica::Shader::Generator::GLSL::UberVariant::General &&
        (key.depth == VideoCore::PixelFormat::Invalid || !NeedsDepthOutput(current->uber))) {
        index = NumUbershaders + (self_blend ? 1 : 0);
    }
    if (lean && !uber_general) {
        if (const u32 lean_index = LeanUber(variant, self_blend, current->uber)) {
            index = lean_index;
        }
    }
    if (depth_tier != 0) {
        index = depth_tier;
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

void PipelineCache::LogUberDraw(const PipelineKey& key, const PipelineKey& uber_key) const {
    const auto& u = current->uber;
    std::string text = fmt::format(
        "Metal uber: fs {:016x} fn {} color {} depth {} blend {} mask {:x} fb {} {} {} {} "
        "tex {} {} {} {} tex2 {} {} {} {} fb2 {} {} {:08x} {} light",
        current_hash, uber_key.fs_hash & 0xFF, static_cast<u32>(key.color),
        static_cast<u32>(key.depth), key.blend_enable, key.write_mask, u.fb[0], u.fb[1], u.fb[2],
        u.fb[3], u.tex[0], u.tex[1], u.tex[2], u.tex[3], u.tex2[0], u.tex2[1], u.tex2[2],
        u.tex2[3], u.fb2[0], u.fb2[1], static_cast<u32>(u.fb2[2]), u.fb2[3]);
    for (const auto& v : u.light) {
        text += fmt::format(" {},{},{},{}", v[0], v[1], v[2], v[3]);
    }
    text += " lut";
    for (const auto& v : u.lut) {
        text += fmt::format(" {},{},{}", v[0], v[1], v[2]);
    }
    text += " lights";
    for (u32 i = 0; i < static_cast<u32>(std::clamp(u.light[0][1], 0, 8)); ++i) {
        const auto& v = u.lights[i];
        text += fmt::format(" {},{},{},{}", v[0], v[1], v[2], v[3]);
    }
    text += " tev";
    for (const auto& v : u.tev) {
        text += fmt::format(" {:x},{:x},{:x},{:x}", v[0], v[1], v[2], v[3]);
    }
    LOG_INFO(Render, "{}", text);
}

id<MTLRenderPipelineState> PipelineCache::GetUberPipeline(const PipelineKey& key, bool wait) {
    PipelineKey uber_key;
    id<MTLFunction> function;
    // Blending in the shader makes the GPU finish overlapping pixels one after another (and it
    // was 9/10 of the ubershaders' GPU time): blending and masking in the pipeline instead, once
    // that pipeline is made. Only logic ops other than copy, clear and set need the shader.
    if (uber_fixed_blend && uber_self_blend && !uber_logic_op && !key.shadow &&
        key.color != VideoCore::PixelFormat::Invalid &&
        UberKey(key, uber_key, function, true)) {
        const u64 hash = Common::ComputeHash64(&uber_key, sizeof(uber_key));
        const auto it = pipelines.find(hash);
        if (it != pipelines.end() && it->second.state) {
            last_uber_index = static_cast<u32>(uber_key.fs_hash - UberHashBase);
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
    u64 hash = Common::ComputeHash64(&uber_key, sizeof(uber_key));
    if (uber_key.fs_hash - UberHashBase >= Libraries::TierUbershaderBase) {
        // A lean one: until its pipeline is made (in the background), the wider one it stands in
        // for, so a lean ubershader never makes a draw wait.
        const auto lean_it = pipelines.find(hash);
        if (lean_it != pipelines.end() && lean_it->second.state) {
            last_uber_index = static_cast<u32>(uber_key.fs_hash - UberHashBase);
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
        hash = Common::ComputeHash64(&uber_key, sizeof(uber_key));
    }
    last_uber_index = static_cast<u32>(uber_key.fs_hash - UberHashBase);
    if (uber_log && uber_logged.size() < 400 && uber_logged.insert(current_hash ^ hash).second) {
        LogUberDraw(key, uber_key);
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
                 std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() -
                                                           start)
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
        shader.function = Compile(
            FragmentSource(shader.config), "fs_main");
        shader.compiling = false;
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
            LOG_INFO(Render, "Metal: waited {:.1f} ms for shader {:016x}",
                     std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() -
                                                               start)
                         .count(),
                     current_hash);
        }
        return state;
    }
}

id<MTLRenderPipelineState> PipelineCache::GetPipeline(PipelineKey key) {
    SlowScope slow{"GetPipeline"};
    CollectFinished();
    using_ubershader = false;
    key.vs_hash = current_vs;
    key.layout_hash = current_layout;
    if (!current || !vertex_function) {
        return nil;
    }
    FragmentShader& shader = *current;
    // A draw with its vertex program on the GPU never waits for a pipeline: until its pipeline
    // is made, its vertices go through the CPU, with pipelines that are there already.
    const bool wait = key.vs_hash == 0 || !async_shaders;
    if (shader.function) {
        PipelineKey own = key;
        own.fs_hash = current_hash;
        const u64 hash = Common::ComputeHash64(&own, sizeof(own));
        const auto it = pipelines.find(hash);
        if (it != pipelines.end() && (it->second.state || !it->second.building)) {
            return it->second.state; // nil if it failed
        }
        if (it == pipelines.end()) {
            @autoreleasepool {
                if (game_list && listed_pipelines.insert(hash).second) {
                    ListRecord('P', &own, sizeof(own));
                }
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
    }
    // With its own vertex shader but not yet its own pipeline: the interpreter's pipelines, made
    // already, rather than ubershader pipelines for this vertex shader, made only to be replaced.
    const bool own_vertex = key.vs_hash != 0 && key.vs_hash != InterpreterHash;
    if (shader.uber_compatible && !(own_vertex && defer_vertex && InterpreterReady())) {
        if (id<MTLRenderPipelineState> state = GetUberPipeline(key, wait)) {
            using_ubershader = true;
            if (queen) {
                ++queen_draws[current_hash];
            }
            uber_config = shader.uber;
            uber_config.fb2[2] = self_blend_state;
            return state;
        }
    }
    if (!wait) {
        return nil;
    }
    return WaitForShader(key);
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

void PipelineCache::SelfTest(u32 count) {
    // Random register values, then the configurations they make: that covers the generator's
    // branches far better than games do in a few minutes. Also times the compiles: the shader
    // (front end) and its pipeline (the GPU's own code) separately.
    std::mt19937 random{12345};
    u32 failed = 0;
    double shader_ms = 0;
    double pipeline_ms = 0;
    double slowest_ms = 0;
    for (u32 i = 0; i < count; ++i) {
        Pica::RegsInternal regs{};
        for (u32 j = 0; j < Pica::RegsInternal::NUM_REGS; ++j) {
            regs.reg_array[j] = random();
        }
        const Pica::Shader::FSConfig config{regs};
        const std::string source =
            FragmentSource(config);
        const auto start = std::chrono::steady_clock::now();
        id<MTLFunction> function = Compile(source, "fs_main");
        const auto compiled = std::chrono::steady_clock::now();
        if (!function) {
            ++failed;
            if (failed <= 3) {
                LOG_ERROR(Render, "Metal self-test: failing shader:\n{}", source);
            }
            continue;
        }
        current_storage.emplace(FragmentShader{config, function, false});
        current = &*current_storage;
        current_hash = config.Hash() ^ i;
        PipelineKey key{};
        key.color = VideoCore::PixelFormat::RGBA8;
        key.depth = VideoCore::PixelFormat::D24S8;
        key.write_mask = 0xF;
        key.shadow = config.framebuffer.shadow_rendering;
        GetPipeline(key);
        const auto done = std::chrono::steady_clock::now();
        const double one = std::chrono::duration<double, std::milli>(done - start).count();
        shader_ms += std::chrono::duration<double, std::milli>(compiled - start).count();
        pipeline_ms += std::chrono::duration<double, std::milli>(done - compiled).count();
        slowest_ms = std::max(slowest_ms, one);
    }
    current = nullptr;
    pipelines.clear();

    // The ubershaders: every variant, with the configuration in a buffer and in constants.
    u32 uber_failed = 0;
    double uber_ms = 0;
    for (u32 variant = 0; variant < static_cast<u32>(Pica::Shader::Generator::GLSL::UberVariant::Count);
         ++variant) {
        for (u32 flags = 0; flags < 4; ++flags) {
            const std::string source = Pica::Shader::Generator::MSL::GenerateUberFragmentShader(
                profile, static_cast<Pica::Shader::Generator::GLSL::UberVariant>(variant),
                (flags & 1) != 0, (flags & 2) != 0, variant == 0);
            const auto start = std::chrono::steady_clock::now();
            id<MTLLibrary> library = CompileLibrary(source);
            uber_ms += std::chrono::duration<double, std::milli>(
                           std::chrono::steady_clock::now() - start)
                           .count();
            if (!library) {
                ++uber_failed;
                if (uber_failed <= 2) {
                    LOG_ERROR(Render, "Metal self-test: failing ubershader:\n{}", source);
                }
            }
        }
    }
    LOG_INFO(Render, "Metal self-test: {} ubershaders failed, {:.0f} ms each", uber_failed,
             uber_ms / 20);

    // Bloom's candidate: one library with the configuration in function constants, specialized
    // for each configuration (no source to read), against compiling each one's own source.
    {
        using Pica::Shader::Generator::GLSL::UberVariant;
        const auto start = std::chrono::steady_clock::now();
        id<MTLLibrary> library = CompileLibrary(Pica::Shader::Generator::MSL::GenerateUberFragmentShader(
            profile, UberVariant::General, false, true));
        const double library_ms = std::chrono::duration<double, std::milli>(
                                      std::chrono::steady_clock::now() - start)
                                      .count();
        std::mt19937 constant_random{54321};
        u32 tried = 0;
        double specialize_ms = 0;
        double build_ms = 0;
        for (u32 i = 0; library && i < 200 && tried < 30; ++i) {
            Pica::RegsInternal regs{};
            for (u32 j = 0; j < Pica::RegsInternal::NUM_REGS; ++j) {
                regs.reg_array[j] = constant_random();
            }
            const Pica::Shader::FSConfig config{regs};
            if (!Pica::Shader::Generator::MSL::IsUberShaderCompatible(config, {}, profile)) {
                continue;
            }
            Pica::Shader::Generator::GLSL::UberFSConfigData data{};
            Pica::Shader::Generator::GLSL::PackUberFSConfig(config, profile, data);
            std::array<u32, sizeof(data) / sizeof(u32)> words{};
            std::memcpy(words.data(), &data, sizeof(data));
            @autoreleasepool {
                MTLFunctionConstantValues* values = [MTLFunctionConstantValues new];
                for (u32 w = 0; w < words.size(); ++w) {
                    [values setConstantValue:&words[w] type:MTLDataTypeUInt atIndex:w];
                }
                const auto t0 = std::chrono::steady_clock::now();
                NSError* error = nil;
                id<MTLFunction> function = [library newFunctionWithName:@"fs_uber"
                                                         constantValues:values
                                                                  error:&error];
                const auto t1 = std::chrono::steady_clock::now();
                if (!function) {
                    LOG_ERROR(Render, "Metal self-test: specializing failed: {}",
                              error.localizedDescription.UTF8String);
                    break;
                }
                PipelineKey key{};
                key.color = VideoCore::PixelFormat::RGBA8;
                key.depth = VideoCore::PixelFormat::D24S8;
                key.write_mask = 0xF;
                BuildNow(Describe(function, key));
                const auto t2 = std::chrono::steady_clock::now();
                specialize_ms += std::chrono::duration<double, std::milli>(t1 - t0).count();
                build_ms += std::chrono::duration<double, std::milli>(t2 - t1).count();
                ++tried;
            }
        }
        LOG_INFO(Render,
                 "Metal self-test: constants library {:.0f} ms; {} configurations specialized in "
                 "{:.1f} ms + pipeline {:.1f} ms each",
                 library_ms, tried, specialize_ms / std::max(tried, 1U),
                 build_ms / std::max(tried, 1U));
    }

    const u32 compiled = std::max(count - failed, 1U);
    LOG_INFO(Render,
             "Metal self-test: {} of {} shaders compiled; per shader {:.1f} ms + pipeline "
             "{:.1f} ms, slowest {:.1f} ms",
             count - failed, count, shader_ms / compiled, pipeline_ms / compiled, slowest_ms);
}

} // namespace Metal
