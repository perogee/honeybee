// Copyright 2023-2026 Citra Emulator Project / Azahar Emulator Project
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#pragma once

#include <span>
#include <string>
#include <string_view>
#include <vector>
#include "common/common_types.h"

// High precision may or may not be supported in GLES3. If it isn't, use medium precision instead.
static constexpr char fragment_shader_precision_OES[] = R"(
#if GL_ES
#ifdef GL_FRAGMENT_PRECISION_HIGH
precision highp int;
precision highp float;
precision highp samplerBuffer;
precision highp uimage2D;
#else
precision mediump int;
precision mediump float;
precision mediump samplerBuffer;
precision mediump uimage2D;
#endif // GL_FRAGMENT_PRECISION_HIGH
#endif
)";

namespace Pica {
struct ShaderSetup;
}

namespace Pica::Shader::Generator {
struct PicaVSConfig;
struct ExtraVSConfig;
struct PicaFixedGSConfig;
struct ExtraFixedGSConfig;
} // namespace Pica::Shader::Generator

namespace Pica::Shader::Generator::GLSL {

/**
 * Generates the GLSL vertex shader program source code that accepts vertices from software shader
 * and directly passes them to the fragment shader.
 * @returns String of the shader source code
 */
std::string GenerateTrivialVertexShader(bool use_clip_planes, bool separable_shader);

/**
 * Generates the GLSL vertex shader program source code for the given VS program
 * @returns String of the shader source code; empty on failure
 */
std::string GenerateVertexShader(const Pica::ShaderSetup& setup, const PicaVSConfig& config,
                                 const ExtraVSConfig& extra);

/// Layout of the data the vertex interpreter reads (a storage buffer, in 32-bit words).
struct VSInterpreterData {
    static constexpr u32 SwizzleBase = 16;
    static constexpr u32 SwizzleWords = 128; ///< Operand descriptors are at most 7 bits.
    static constexpr u32 CodeBase = SwizzleBase + SwizzleWords;
    static constexpr u32 AttributeWords = 2 * 16; ///< Two per input register, after the code
    static constexpr u32 MaxWords = CodeBase + 4096 + AttributeWords;
    /// Jelly (the Metal interpreter's decoded programs): four words per instruction.
    static constexpr u32 JellyWords = 4;
    static constexpr u32 JellyMaxWords = CodeBase + 4096 * JellyWords + AttributeWords;
};

/// Where the vertex interpreter finds an input register's data in the vertex buffer.
struct VSInterpreterAttribute {
    u32 offset; ///< In bytes, of vertex 0
    u32 stride; ///< In bytes, 0 for a fixed attribute
    u32 type;   ///< PipelineRegs::VertexAttributeFormat
    u32 size;   ///< Components (1-4), the others read as (0, 0, 0, 1)
};

/**
 * Generates the vertex shader interpreter: one shader that runs any PICA vertex program, read
 * from a storage buffer (set 0, binding 7) filled by PackVertexInterpreterData. It stands in
 * for a draw's vertex shader while that one compiles. Outputs go straight to the fragment stage
 * (no geometry shader); all 16 inputs are floating point.
 * @param fetch_vertices Read the inputs from the vertex buffer (set 0, binding 8) instead of
 *                       vertex attributes, so that one pipeline fits every vertex layout.
 */
std::string GenerateVertexInterpreterShader(bool use_clip_planes, bool fetch_vertices = false);

/// The interpreter's core (ExecShader and Semantic over reg_in, reg_tmp and out_attr), which the
/// Metal interpreter shares.
std::string_view VertexInterpreterCode();

/**
 * Writes what the vertex interpreter needs for one draw into `out` (at least
 * VSInterpreterData::MaxWords): entry point, output and semantic maps, swizzle data and program
 * code. `zero_w_mask` marks input registers whose w reads as 0 (emulated 3-component formats).
 * `attributes` (empty or 16) describes the inputs for a shader that fetches its vertices.
 * @returns the number of words written
 */
u32 PackVertexInterpreterData(const Pica::ShaderSetup& setup, const PicaVSConfig& config,
                              u32 zero_w_mask, bool accurate_mul, std::span<u32> out,
                              std::span<const VSInterpreterAttribute> attributes = {},
                              std::span<const u32> jelly = {});

/// How many instructions of the program the vertex interpreter is given.
u32 InterpreterCodeLength(const Pica::ShaderSetup& setup, const PicaVSConfig& config);

/**
 * Jelly: the program decoded once on the CPU, VSInterpreterData::JellyWords words per instruction,
 * for the Metal interpreter's ExecJelly (passed to PackVertexInterpreterData in place of the
 * code). Word 0: opcode (inverted forms folded into their plain ones, MAD and MADI 0x38, CMP
 * 0x2E) | destination << 6 | write mask << 11 | 1 << 15 if a scope can end after it. Words 1-3:
 * sources (register | address index << 7 | selector << 9 | negate << 17 | 1 << 18 if that's
 * neither swizzled nor negated); word 3 is the raw instruction for CMP and flow control.
 */
std::vector<u32> DecodeJellyProgram(const Pica::ShaderSetup& setup, u32 code_length);

/// The input registers a decoded program can read (bit per register): the others needn't be
/// fetched. Relative addressing only reaches uniforms, so this is exact.
u32 JellyInputMask(std::span<const u32> decoded);

/// Word of VSInterpreterData where Jelly's input mask goes (the header's last free word).
constexpr u32 JellyInputMaskWord = 15;

/**
 * Generates the geometry interpreter: a vertex shader that runs a draw's PICA vertex program and
 * then its PICA geometry program, and outputs one corner of one of the triangles that one emits.
 * Drawn as a plain triangle list without vertex attributes, with
 * (geometry shader runs) * (most triangles a run can emit) * 3 vertices; triangles that a run
 * doesn't emit collapse. Runs must not depend on each other (see AnalyzeGeometryShader).
 * Reads the draw's data (set 0, binding 7), the vertex and index buffer (binding 8) and the
 * programs (binding 9).
 */
std::string GenerateGeometryInterpreterShader(bool use_clip_planes);

/// The draw's data for the geometry interpreter. All offsets and sizes are in bytes unless noted.
struct GeometryInterpreterDraw {
    u32 vs_program; ///< Word offset of PackInterpreterProgram's output in the program buffer
    u32 gs_program; ///< Same, for the geometry program
    u32 vs_entry;
    u32 gs_entry;
    u32 vs_code_length; ///< In instructions
    u32 gs_code_length;
    u32 vertices_per_run;
    u32 vs_output_count;
    u32 max_triangles;
    u32 input_registers; ///< Bits 0-15: vertex program inputs to load
    u32 index_size;      ///< 0: not indexed
    u32 index_offset;
    u32 first_vertex;     ///< Subtracted from the indices
    u32 gs_bool_uniforms; ///< As seen by the first run; b15 is set for the others
    std::array<u32, 4> gs_int_uniforms;
    u32 vs_output_mask;
    u32 gs_output_mask;
    std::array<u32, 2> gs_input_map; ///< Input attribute -> register (4 bits each)
    std::array<u32, 6> semantics;    ///< Like in VSInterpreterData, for the geometry outputs
    std::array<u32, 4> padding;
    std::array<u32, 32> attributes; ///< See VSInterpreterData::AttributeWords
    std::array<std::array<f32, 4>, 96> gs_float_uniforms;
    /**
     * Values of the input registers the draw doesn't fill, left from earlier draws. Only known for
     * draws that ran on the CPU, but programs only touch these in branches they don't take.
     */
    std::array<std::array<f32, 4>, 16> gs_inputs;

    void SetAttribute(u32 reg, const VSInterpreterAttribute& attribute) {
        attributes[reg * 2] = attribute.offset;
        attributes[reg * 2 + 1] =
            (attribute.stride & 0xFFFF) | (attribute.type << 16) | (attribute.size << 18);
    }
};
static_assert(sizeof(GeometryInterpreterDraw) == (32 + 32 + 96 * 4 + 16 * 4) * sizeof(u32));

/**
 * Writes a program (swizzle data, then code) for the geometry interpreter and returns its size
 * in words, at most VSInterpreterData::SwizzleWords + MAX_PROGRAM_CODE_LENGTH.
 */
u32 PackInterpreterProgram(const Pica::ShaderSetup& setup, std::span<u32> out);

/**
 * Generates the GLSL fixed geometry shader program source code for non-GS PICA pipeline
 * @returns String of the shader source code
 */
std::string GenerateFixedGeometryShader(const PicaFixedGSConfig& config,
                                        const ExtraFixedGSConfig& extra_config);

} // namespace Pica::Shader::Generator::GLSL
