// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#pragma once

#include <optional>
#include <unordered_map>
#include "video_core/pica/regs_framebuffer.h"
#include "video_core/pica/regs_rasterizer.h"
#include "video_core/renderer_metal/mtl_common.h"
#include "video_core/shader/generator/pica_fs_config.h"
#include "video_core/shader/generator/profile.h"

namespace Metal {

/// What a render pipeline is made of besides its shaders.
struct PipelineKey { // No padding: hashed as bytes
    u64 fs_hash = 0;
    VideoCore::PixelFormat color = VideoCore::PixelFormat::Invalid;
    VideoCore::PixelFormat depth = VideoCore::PixelFormat::Invalid;
    u8 blend_enable = 0;
    u8 write_mask = 0; ///< PICA order: red 1, green 2, blue 4, alpha 8
    u8 shadow = 0;
    u8 pad = 0;
    Pica::FramebufferRegs::BlendEquation color_eq{};
    Pica::FramebufferRegs::BlendEquation alpha_eq{};
    Pica::FramebufferRegs::BlendFactor src_color{};
    Pica::FramebufferRegs::BlendFactor dst_color{};
    Pica::FramebufferRegs::BlendFactor src_alpha{};
    Pica::FramebufferRegs::BlendFactor dst_alpha{};
    u32 pad2 = 0;

    bool operator==(const PipelineKey&) const = default;
};

/// The depth and stencil tests, which Metal keeps in an object of their own.
struct DepthStencilKey { // No padding: hashed as bytes
    u8 depth_test = 0; ///< Off means always passing and never writing.
    u8 depth_write = 0;
    u8 stencil_test = 0;
    u8 read_mask = 0;
    u8 write_mask = 0;
    u8 pad[3]{};
    Pica::FramebufferRegs::CompareFunc depth_func{};
    Pica::FramebufferRegs::CompareFunc stencil_func{};
    Pica::FramebufferRegs::StencilAction stencil_fail{};
    Pica::FramebufferRegs::StencilAction depth_fail{};
    Pica::FramebufferRegs::StencilAction depth_pass{};

    bool operator==(const DepthStencilKey&) const = default;
};

/**
 * Compiles the MSL shaders for the PICA's configurations and makes the pipelines that draw with
 * them. For now it compiles while the game waits, so every draw is exact.
 */
class PipelineCache {
public:
    PipelineCache(Device& device);
    ~PipelineCache();

    const Pica::Shader::Profile& GetProfile() const {
        return profile;
    }

    /// Selects the fragment shader for the configuration (compiling it if it's new).
    void UseFragmentShader(const Pica::Shader::FSConfig& config);

    /// Whether the selected shader reads the color already in the framebuffer.
    bool ReadsDestination() const {
        return current_reads_destination;
    }

    /// The pipeline for the selected fragment shader and the rest of the state; nil if it failed.
    id<MTLRenderPipelineState> GetPipeline(PipelineKey key);

    id<MTLDepthStencilState> GetDepthStencil(const DepthStencilKey& key);

    /// Compiles shaders for many configurations and logs the ones that fail (a test).
    void SelfTest(u32 count);

private:
    id<MTLFunction> Compile(const std::string& source, const char* name);
    id<MTLLibrary> CompileLibrary(const std::string& source);
    static MTLCompileOptions* CompileOptions();

    struct FragmentShader {
        Pica::Shader::FSConfig config;
        id<MTLFunction> function;
        bool reads_destination;
    };

    Device& device;
    Pica::Shader::Profile profile{};
    MTLVertexDescriptor* vertex_descriptor;
    id<MTLFunction> vertex_function;
    std::unordered_map<u64, FragmentShader> fragment_shaders;
    std::unordered_map<u64, id<MTLRenderPipelineState>> pipelines;
    std::unordered_map<u64, id<MTLDepthStencilState>> depth_stencil_states;
    const FragmentShader* current = nullptr;
    std::optional<FragmentShader> current_storage; ///< For SelfTest
    u64 current_hash = 0;
    bool current_reads_destination = false;
};

} // namespace Metal
