// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include <algorithm>
#include <chrono>
#include <random>
#include "common/hash.h"
#include "common/logging/log.h"
#include "video_core/renderer_metal/mtl_pipeline_cache.h"
#include "video_core/shader/generator/msl_shader_gen.h"

namespace Metal {

namespace {

using Pica::FramebufferRegs;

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

PipelineCache::PipelineCache(Device& device_) : device{device_} {
    // What MoltenVK told the Vulkan backend about these GPUs, so both draw the same.
    profile = Pica::Shader::Profile{
        .has_separable_shaders = true,
        .has_clip_planes = true,
        .has_geometry_shader = false,
        .has_custom_border_color = false,
        .has_fragment_shader_interlock = true,
        .has_fragment_shader_barycentric = true,
        .has_only_barycentric_coordinates = true,
        .has_blend_minmax_factor = false,
        .has_minus_one_to_one_range = false,
        .has_logic_op = false,
        .has_vertex_depth_range = true,
        .has_hardware_scissor = true,
        .is_vulkan = true,
    };

    @autoreleasepool {
        vertex_function =
            Compile(Pica::Shader::Generator::MSL::GenerateTrivialVertexShader(), "vs_main");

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

MTLCompileOptions* PipelineCache::CompileOptions() {
    MTLCompileOptions* options = [MTLCompileOptions new];
    options.languageVersion = MTLLanguageVersion3_2;
    // Safe math, so that the GPU computes what the PICA would.
    options.mathMode = MTLMathModeSafe;
    options.preserveInvariance = YES;
    return options;
}

id<MTLFunction> PipelineCache::Compile(const std::string& source, const char* name) {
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
        return [library newFunctionWithName:@(name)];
    }
}

void PipelineCache::UseFragmentShader(const Pica::Shader::FSConfig& config) {
    const u64 hash = config.Hash();
    if (current && hash == current_hash && current->config == config) {
        return;
    }
    auto it = fragment_shaders.find(hash);
    if (it == fragment_shaders.end() || !(it->second.config == config)) {
        const auto start = std::chrono::steady_clock::now();
        const std::string source =
            Pica::Shader::Generator::MSL::GenerateFragmentShader(config, profile);
        FragmentShader shader{
            .config = config,
            .function = Compile(source, "fs_main"),
            .reads_destination = Pica::Shader::Generator::MSL::ReadsDestination(config, profile),
        };
        const auto took = std::chrono::steady_clock::now() - start;
        LOG_DEBUG(Render, "Metal: fragment shader {:016x} in {} us", hash,
                  std::chrono::duration_cast<std::chrono::microseconds>(took).count());
        it = fragment_shaders.insert_or_assign(hash, std::move(shader)).first;
    }
    current = &it->second;
    current_hash = hash;
    current_reads_destination = current->reads_destination;
}

id<MTLRenderPipelineState> PipelineCache::GetPipeline(PipelineKey key) {
    if (!current || !current->function || !vertex_function) {
        return nil;
    }
    key.fs_hash = current_hash;
    const u64 hash = Common::ComputeHash64(&key, sizeof(key));
    if (auto it = pipelines.find(hash); it != pipelines.end()) {
        return it->second;
    }
    @autoreleasepool {
        MTLRenderPipelineDescriptor* desc = [MTLRenderPipelineDescriptor new];
        desc.vertexFunction = vertex_function;
        desc.fragmentFunction = current->function;
        desc.vertexDescriptor = vertex_descriptor;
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
        NSError* error = nil;
        id<MTLRenderPipelineState> state =
            [device.Get() newRenderPipelineStateWithDescriptor:desc error:&error];
        if (!state) {
            LOG_ERROR(Render, "Metal: pipeline failed: {}", error.localizedDescription.UTF8String);
        }
        pipelines.emplace(hash, state);
        return state;
    }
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
            Pica::Shader::Generator::MSL::GenerateFragmentShader(config, profile);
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
                (flags & 1) != 0, (flags & 2) != 0);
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

    const u32 compiled = std::max(count - failed, 1U);
    LOG_INFO(Render,
             "Metal self-test: {} of {} shaders compiled; per shader {:.1f} ms + pipeline "
             "{:.1f} ms, slowest {:.1f} ms",
             count - failed, count, shader_ms / compiled, pipeline_ms / compiled, slowest_ms);
}

} // namespace Metal
