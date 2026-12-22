// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#pragma once

#include <string>
#include "video_core/shader/generator/pica_fs_config.h"

/**
 * Metal Shading Language for the native Metal renderer: the same math as the GLSL generator
 * (glsl_fs_shader_gen.cpp), written for Metal.
 */
namespace Pica::Shader::Generator::MSL {

/// Where the shaders find their resources.
namespace Binding {
// Vertex buffers (vertex stage): the uniforms at 0, vertex data from VertexBuffers on.
constexpr unsigned VSUniforms = 0;
constexpr unsigned VertexBuffers = 16;
// Fragment buffers
constexpr unsigned FSUniforms = 0;
constexpr unsigned LutLF = 1;
constexpr unsigned LutRG = 2;
constexpr unsigned LutRGBA = 3;
// Fragment textures; samplers 0-2 go with textures 0-2, and the cube map uses sampler 0.
constexpr unsigned TextureCube = 3;
constexpr unsigned ShadowCubeFaces = 4; ///< 4 to 9
constexpr unsigned ShadowTexture = 10;
constexpr unsigned ShadowBuffer = 11;
} // namespace Binding

/// The vertex shader for vertices the CPU has processed (RasterizerAccelerated::HardwareVertex).
std::string GenerateTrivialVertexShader();

/// Whether the fragment shader reads the color already in the framebuffer.
bool ReadsDestination(const FSConfig& config, const Profile& profile);

/// The fragment shader for a PICA configuration; its function is "fs_main".
std::string GenerateFragmentShader(const FSConfig& config, const Profile& profile);

} // namespace Pica::Shader::Generator::MSL
