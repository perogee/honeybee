// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#pragma once

#include <array>
#include <optional>
#include <string>
#include <vector>
#include "common/common_types.h"
#include "video_core/pica/regs_framebuffer.h"
#include "video_core/rasterizer_cache/pixel_format.h"
#include "video_core/shader/generator/pica_fs_config.h"
#include "video_core/shader/generator/shader_gen.h"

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
    u64 vs_hash = 0;     ///< 0: the trivial vertex shader (vertices from the CPU)
    u64 layout_hash = 0; ///< 0: RasterizerAccelerated::HardwareVertex

    bool operator==(const PipelineKey&) const = default;
};

/// How a draw's vertex data reaches the PICA program's input registers (on the GPU path).
struct VertexLayout { // No padding: hashed as bytes
    struct Attribute {
        u8 binding = 0;
        u8 type = 0; ///< Pica::PipelineRegs::VertexAttributeFormat
        u8 size = 0; ///< 1 to 4 components
        u8 pad = 0;
        u32 offset = 0;
    };
    std::array<Attribute, 16> attributes{}; ///< By input register
    std::array<u32, 16> strides{};          ///< By binding; 0: the same data for every vertex
    u32 binding_count = 0;
};

/**
 * What a game draws with, so that its shaders can be made before it does. This only ever stays on
 * the device it was written on. It has what the shaders are made from, not the shaders: another
 * version of Honeybee makes its own from it.
 */
struct ShaderList {
    /// A vertex program, with what decides its shader
    struct Program {
        Pica::Shader::Generator::PicaVSConfig config;
        std::vector<u32> code;
        std::vector<u32> swizzles;
    };
    struct Shader {
        Pica::Shader::FSConfig config;
        std::vector<PipelineKey> keys; ///< The pipelines it was drawn with
    };
    std::vector<Program> programs;
    std::vector<VertexLayout> layouts;
    std::vector<Shader> shaders;

    bool Write(const std::string& path) const;
    /// Nothing if there's none, or if it's damaged or from a version with other settings.
    static std::optional<ShaderList> Read(const std::string& path);
};

} // namespace Metal
