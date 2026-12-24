// Copyright 2023-2026 Citra Emulator Project / Azahar Emulator Project
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include <algorithm>
#include <cstring>
#include <string_view>
#include <fmt/format.h>

#include "video_core/pica/regs_rasterizer.h"
#include "video_core/pica/shader_setup.h"
#include "video_core/shader/generator/glsl_shader_decompiler.h"
#include "video_core/shader/generator/glsl_shader_gen.h"
#include "video_core/shader/generator/shader_gen.h"

using VSOutputAttributes = Pica::RasterizerRegs::VSOutputAttributes;

namespace Pica::Shader::Generator::GLSL {

constexpr std::string_view VSPicaUniformBlockDef = R"(
#ifdef VULKAN
layout (set = 0, binding = 0, std140) uniform vs_pica_data {
#else
layout (binding = 0, std140) uniform vs_pica_data {
#endif
    uint b;
    uvec4 i[4];
    vec4 f[96];
} uniforms;
)";

constexpr std::string_view VSUniformBlockDef = R"(
#ifdef VULKAN
layout (set = 0, binding = 1, std140) uniform vs_data {
#else
layout (binding = 1, std140) uniform vs_data {
#endif
    bool enable_clip1;
    bool flip_viewport;
    float depth_scale;
    float depth_offset;
    vec4 clip_coef;
};

const vec2 EPSILON_Z = vec2(0.000001f, -1.00001f);

vec4 SanitizeVertex(vec4 vtx_pos) {
    float ndc_z = vtx_pos.z / vtx_pos.w;
    if (ndc_z > 0.f && ndc_z < EPSILON_Z[0]) {
        vtx_pos.z = 0.f;
    }
    if (ndc_z < -1.f && ndc_z > EPSILON_Z[1]) {
        vtx_pos.z = -vtx_pos.w;
    }
    return vtx_pos;
}

// PICA depth is z / w * scale + offset.
vec4 DevicePosition(vec4 vtx_pos) {
    precise float z = vtx_pos.z * depth_scale + vtx_pos.w * depth_offset;
    return vec4(vtx_pos.xy, z, vtx_pos.w);
}
)";

static std::string GetVertexInterfaceDeclaration(bool is_output, bool use_clip_planes,
                                                 bool separable_shader) {
    std::string out;

    const auto append_variable = [&](std::string_view var, int location) {
        if (separable_shader) {
            out += fmt::format("layout (location={}) ", location);
        }
        out += fmt::format("{}{};\n", is_output ? "out " : "in ", var);
    };

    append_variable("vec4 primary_color", ATTRIBUTE_COLOR);
    append_variable("vec2 texcoord0", ATTRIBUTE_TEXCOORD0);
    append_variable("vec2 texcoord1", ATTRIBUTE_TEXCOORD1);
    append_variable("vec2 texcoord2", ATTRIBUTE_TEXCOORD2);
    append_variable("float texcoord0_w", ATTRIBUTE_TEXCOORD0_W);
    append_variable("vec4 normquat", ATTRIBUTE_NORMQUAT);
    append_variable("vec3 view", ATTRIBUTE_VIEW);

    if (is_output && separable_shader) {
        // gl_PerVertex redeclaration is required for separate shader object
        out += "out gl_PerVertex {\n";
        // Apple Silicon GPU drivers optimize more aggressively, which can create
        // too much variance and cause visual artifacting in games like Pokemon.
#ifdef __APPLE__
        out += "    invariant vec4 gl_Position;\n";
#else
        out += "    vec4 gl_Position;\n";
#endif
        if (use_clip_planes) {
            out += "    float gl_ClipDistance[3];\n";
        }
        out += "};\n";
    }

    return out;
}

std::string GenerateTrivialVertexShader(bool use_clip_planes, bool separable_shader) {
    std::string out;
    if (separable_shader) {
        out += "#extension GL_ARB_separate_shader_objects : enable\n";
    }

    out +=
        fmt::format("layout(location = {}) in vec4 vert_position;\n"
                    "layout(location = {}) in vec4 vert_color;\n"
                    "layout(location = {}) in vec2 vert_texcoord0;\n"
                    "layout(location = {}) in vec2 vert_texcoord1;\n"
                    "layout(location = {}) in vec2 vert_texcoord2;\n"
                    "layout(location = {}) in float vert_texcoord0_w;\n"
                    "layout(location = {}) in vec4 vert_normquat;\n"
                    "layout(location = {}) in vec3 vert_view;\n",
                    ATTRIBUTE_POSITION, ATTRIBUTE_COLOR, ATTRIBUTE_TEXCOORD0, ATTRIBUTE_TEXCOORD1,
                    ATTRIBUTE_TEXCOORD2, ATTRIBUTE_TEXCOORD0_W, ATTRIBUTE_NORMQUAT, ATTRIBUTE_VIEW);

    out += GetVertexInterfaceDeclaration(true, use_clip_planes, separable_shader);
    out += VSUniformBlockDef;

    out += R"(
void main() {
    primary_color = vert_color;
    texcoord0 = vert_texcoord0;
    texcoord1 = vert_texcoord1;
    texcoord2 = vert_texcoord2;
    texcoord0_w = vert_texcoord0_w;
    normquat = vert_normquat;
    view = vert_view;
    vec4 vtx_pos = SanitizeVertex(vert_position);
    if (flip_viewport) {
        vtx_pos.y = -vtx_pos.y;
    }
    gl_Position = DevicePosition(vtx_pos);
)";
    if (use_clip_planes) {
        out += R"(
        // Fixed PICA clipping planes: -w <= z <= 0
        gl_ClipDistance[0] = -vtx_pos.z;
        gl_ClipDistance[2] = vtx_pos.z + vtx_pos.w;
        if (enable_clip1) {
            gl_ClipDistance[1] = dot(clip_coef, vtx_pos);
        } else {
            gl_ClipDistance[1] = 0.0;
        }
        )";
    }

    out += "}\n";

    return out;
}

std::string_view MakeLoadPrefix(AttribLoadFlags flag) {
    if (True(flag & AttribLoadFlags::Float)) {
        return "";
    } else if (True(flag & AttribLoadFlags::Sint)) {
        return "i";
    } else if (True(flag & AttribLoadFlags::Uint)) {
        return "u";
    }
    return "";
}

std::string GenerateVertexShader(const ShaderSetup& setup, const PicaVSConfig& config,
                                 const ExtraVSConfig& extra) {
    const bool separable_shader = extra.separable_shader;

    std::string out;
    if (separable_shader) {
        out += "#extension GL_ARB_separate_shader_objects : enable\n";
    }

    out += VSPicaUniformBlockDef;
    out += VSUniformBlockDef;

    std::array<bool, 16> used_regs{};
    const auto get_input_reg = [&used_regs](u32 reg) {
        ASSERT(reg < 16);
        used_regs[reg] = true;
        return fmt::format("vs_in_reg{}", reg);
    };

    const auto get_output_reg = [&](u32 reg) -> std::string {
        ASSERT(reg < 16);
        if (config.state.output_map[reg] < config.state.num_outputs) {
            return fmt::format("vs_out_attr{}", config.state.output_map[reg]);
        }
        return "";
    };

    auto program_source =
        DecompileProgram(setup.GetProgramCode(), setup.GetSwizzleData(), config.state.main_offset,
                         get_input_reg, get_output_reg, extra.sanitize_mul);

    if (program_source.empty()) {
        return "";
    }

    // input attributes declaration
    for (std::size_t i = 0; i < used_regs.size(); ++i) {
        if (used_regs[i]) {
            const auto flags = extra.load_flags[i];
            const std::string_view prefix = MakeLoadPrefix(flags);
            out +=
                fmt::format("layout(location = {0}) in {1}vec4 vs_in_typed_reg{0};\n", i, prefix);
            out += fmt::format("vec4 vs_in_reg{0};\n", i);
        }
    }
    out += '\n';

    if (extra.use_geometry_shader) {
        // output attributes declaration
        for (u32 i = 0; i < config.state.num_outputs; ++i) {
            if (separable_shader) {
                out += fmt::format("layout(location = {}) ", i);
            }
            out += fmt::format("out vec4 vs_out_attr{};\n", i);
        }
        out += "void EmitVtx() {}\n";
    } else {
        out += GetVertexInterfaceDeclaration(true, extra.use_clip_planes, separable_shader);

        // output attributes declaration
        for (u32 i = 0; i < config.state.num_outputs; ++i) {
            out += fmt::format("vec4 vs_out_attr{};\n", i);
        }

        const auto semantic_maps = config.state.gs_state.GetSemanticMaps();

        const auto semantic = [&state = config.state, &semantic_maps](
                                  VSOutputAttributes::Semantic slot_semantic) -> std::string {
            const u32 slot = static_cast<u32>(slot_semantic);
            const u32 attrib = semantic_maps[slot].attribute_index;
            const u32 comp = semantic_maps[slot].component_index;
            if (attrib < state.gs_state.gs_output_attributes_count) {
                return fmt::format("vs_out_attr{}.{}", attrib, "xyzw"[comp]);
            }
            return "1.0";
        };

        out += "vec4 GetVertexQuaternion() {\n";
        out += "    return vec4(" + semantic(VSOutputAttributes::QUATERNION_X) + ", " +
               semantic(VSOutputAttributes::QUATERNION_Y) + ", " +
               semantic(VSOutputAttributes::QUATERNION_Z) + ", " +
               semantic(VSOutputAttributes::QUATERNION_W) + ");\n";
        out += "}\n\n";

        out += "void EmitVtx() {\n";
        out += "    vec4 vtx_pos = vec4(" + semantic(VSOutputAttributes::POSITION_X) + ", " +
               semantic(VSOutputAttributes::POSITION_Y) + ", " +
               semantic(VSOutputAttributes::POSITION_Z) + ", " +
               semantic(VSOutputAttributes::POSITION_W) + ");\n";
        out += "    vtx_pos = SanitizeVertex(vtx_pos);\n";
        out += "    if (flip_viewport) {\n";
        out += "        vtx_pos.y = -vtx_pos.y;\n";
        out += "    }\n";
        out += "    gl_Position = DevicePosition(vtx_pos);\n";
        if (extra.use_clip_planes) {
            // Fixed PICA clipping planes: -w <= z <= 0
            out += "    gl_ClipDistance[0] = -vtx_pos.z;\n";
            out += "    gl_ClipDistance[2] = vtx_pos.z + vtx_pos.w;\n";
            out += "    if (enable_clip1) {\n";
            out += "        gl_ClipDistance[1] = dot(clip_coef, vtx_pos);\n";
            out += "    } else {\n";
            out += "        gl_ClipDistance[1] = 0.0;\n";
            out += "    }\n\n";
        }

        out += "    normquat = GetVertexQuaternion();\n";
        out += "    vec4 vtx_color = vec4(" + semantic(VSOutputAttributes::COLOR_R) + ", " +
               semantic(VSOutputAttributes::COLOR_G) + ", " +
               semantic(VSOutputAttributes::COLOR_B) + ", " +
               semantic(VSOutputAttributes::COLOR_A) + ");\n";
        out += "    primary_color = min(abs(vtx_color), vec4(1.0));\n\n";

        out += "    texcoord0 = vec2(" + semantic(VSOutputAttributes::TEXCOORD0_U) + ", " +
               semantic(VSOutputAttributes::TEXCOORD0_V) + ");\n";
        out += "    texcoord1 = vec2(" + semantic(VSOutputAttributes::TEXCOORD1_U) + ", " +
               semantic(VSOutputAttributes::TEXCOORD1_V) + ");\n\n";

        out += "    texcoord0_w = " + semantic(VSOutputAttributes::TEXCOORD0_W) + ";\n";
        out += "    view = vec3(" + semantic(VSOutputAttributes::VIEW_X) + ", " +
               semantic(VSOutputAttributes::VIEW_Y) + ", " + semantic(VSOutputAttributes::VIEW_Z) +
               ");\n\n";

        out += "    texcoord2 = vec2(" + semantic(VSOutputAttributes::TEXCOORD2_U) + ", " +
               semantic(VSOutputAttributes::TEXCOORD2_V) + ");\n\n";
        out += "}\n";
    }

    out += "bool exec_shader();\n\n";

    out += "\nvoid main() {\n";
    for (std::size_t i = 0; i < used_regs.size(); ++i) {
        if (used_regs[i]) {
            out += fmt::format("vs_in_reg{0} = vec4(vs_in_typed_reg{0});\n", i);
            if (True(extra.load_flags[i] & AttribLoadFlags::ZeroW)) {
                out += fmt::format("vs_in_reg{0}.w = 0;\n", i);
            }
        }
    }
    for (u32 i = 0; i < config.state.num_outputs; ++i) {
        out += fmt::format("    vs_out_attr{} = vec4(0.0, 0.0, 0.0, 1.0);\n", i);
    }
    out += "\n    exec_shader();\n    EmitVtx();\n}\n\n";

    out += program_source;

    return out;
}

constexpr std::string_view VSInterpreterBlock = R"(
layout (set = 0, binding = 7, std430) readonly buffer vs_interp_block {
    uint interp_data[];
};

// Layout of interp_data (see PackVertexInterpreterData):
//  [0] main offset  [1] flags (bit 0: accurate multiplication)  [2] inputs whose w reads as 0
//  [3] program length  [4..7] output register -> output attribute (one byte each, 0xFF: none)
//  [8..13] semantic -> output attribute * 4 + component (one byte each, 0xFF: 1.0)
//  [14] start of the attribute descriptions (two words for each input register: byte offset;
//  stride in bits 0-15, type in 16-17, size in 18-20), only for shaders that fetch vertices
//  [16..143] swizzle patterns  [144..] program code
const uint SWIZZLE_BASE = 16u;
const uint CODE_BASE = 144u;

uint DataByte(uint word_base, uint index) {
    return (interp_data[word_base + (index >> 2)] >> ((index & 3u) * 8u)) & 0xFFu;
}

uint EntryPoint() { return interp_data[0]; }
uint CodeLength() { return interp_data[3]; }
uint ReadSwizzle(uint index) { return interp_data[SWIZZLE_BASE + index]; }
uint ReadCode(uint index) { return interp_data[CODE_BASE + index]; }
uint OutputAttribute(uint reg) { return DataByte(4u, reg); }
uint SemanticSource(uint slot) { return DataByte(8u, slot); }
uint AttributeEntry(uint reg) { return interp_data[14] + reg * 2u; }
vec4 FloatUniform(uint index) { return uniforms.f[index]; }
uvec4 IntUniform(uint index) { return uniforms.i[index]; }
uint BoolUniforms() { return uniforms.b; }
)";

constexpr std::string_view GeometryInterpreterData = R"(
#define GEOMETRY

layout (set = 0, binding = 7, std430) readonly buffer vs_interp_block {
    uint interp_data[]; // GeometryInterpreterDraw
};
layout (set = 0, binding = 9, std430) readonly buffer program_block {
    uint program_data[]; // See PackInterpreterProgram
};

bool gs_phase; // false: running the vertex program, true: the geometry program
bool first_run;
uint program_base;

uint DataByte(uint word_base, uint index) {
    return (interp_data[word_base + (index >> 2)] >> ((index & 3u) * 8u)) & 0xFFu;
}

uint EntryPoint() { return interp_data[gs_phase ? 3 : 2]; }
uint CodeLength() { return interp_data[gs_phase ? 5 : 4]; }
uint ReadSwizzle(uint index) { return program_data[program_base + index]; }
uint ReadCode(uint index) { return program_data[program_base + 128u + index]; }
// Outputs are numbered in the order of the registers in the mask.
uint MaskedIndex(uint mask, uint reg) {
    return ((mask >> reg) & 1u) == 0u ? 0xFFu : uint(bitCount(mask & ((1u << reg) - 1u)));
}
uint OutputAttribute(uint reg) { return MaskedIndex(interp_data[18], reg); }
uint SemanticSource(uint slot) { return DataByte(22u, slot); }
uint AttributeEntry(uint reg) { return 32u + reg * 2u; }
vec4 FloatUniform(uint index) {
    if (!gs_phase) {
        return uniforms.f[index];
    }
    uint base = 64u + index * 4u;
    return uintBitsToFloat(uvec4(interp_data[base], interp_data[base + 1u],
                                 interp_data[base + 2u], interp_data[base + 3u]));
}
uvec4 IntUniform(uint index) {
    if (!gs_phase) {
        return uniforms.i[index];
    }
    uint value = interp_data[14u + index];
    return uvec4(value & 0xFFu, (value >> 8) & 0xFFu, (value >> 16) & 0xFFu, value >> 24);
}
uint BoolUniforms() {
    if (!gs_phase) {
        return uniforms.b;
    }
    return interp_data[13] | (first_run ? 0u : 0x8000u);
}

// The geometry program's output registers are two banks that take turns with every EMIT.
vec4 gs_out[32];
uint gs_out_bank;
vec4 primitive[48]; // Three vertices with 16 attributes
uint emit_vertex;
bool emit_primitive;
bool emit_winding;
uint triangles_left; // Until the one this vertex belongs to
bool triangle_found;

void Emit() {
    uint mask = interp_data[19];
    for (uint reg = 0u; reg < 16u; ++reg) {
        uint attr = MaskedIndex(mask, reg);
        if (attr < 16u) {
            primitive[(emit_vertex % 3u) * 16u + attr] = gs_out[gs_out_bank * 16u + reg];
        }
    }
    gs_out_bank ^= 1u;
    if (emit_primitive) {
        if (triangles_left == 0u) {
            triangle_found = true;
        } else {
            --triangles_left;
        }
    }
}
)";

constexpr std::string_view VSInterpreterCode = R"(
// Ends a malformed program (an endless loop) instead of hanging the GPU.
const uint MAX_STEPS = 65536u;

vec4 reg_in[16];
vec4 reg_tmp[16];
vec4 out_attr[16];
bvec2 cond_code;
ivec3 address_registers; // a0.x, a0.y, aL
bool accurate_mul;

vec4 sanitize_mul(vec4 lhs, vec4 rhs) {
    vec4 product = lhs * rhs;
    return mix(product, mix(mix(vec4(0.0), product, isnan(rhs)), product, isnan(lhs)),
               isnan(product));
}

vec4 PicaMul(vec4 lhs, vec4 rhs) {
    return accurate_mul ? sanitize_mul(lhs, rhs) : lhs * rhs;
}

vec4 ReadSource(uint reg, uint address_index) {
    if (reg < 0x10u) {
        return reg_in[reg];
    }
    if (reg < 0x20u) {
        return reg_tmp[reg - 0x10u];
    }
    uint index = reg - 0x20u;
    if (address_index == 0u) {
        return FloatUniform(index);
    }
    int offset = address_index == 1u ? address_registers.x
               : (address_index == 2u ? address_registers.y : address_registers.z);
    int fixed_offset = (offset >= -128 && offset <= 127) ? offset : 0;
    uint relative = uint((int(index) + fixed_offset) & 0x7F);
    return relative < 96u ? FloatUniform(relative) : vec4(1.0);
}

vec4 Swizzle(vec4 value, uint selector, bool negate) {
    vec4 result = vec4(value[(selector >> 6) & 3u], value[(selector >> 4) & 3u],
                       value[(selector >> 2) & 3u], value[selector & 3u]);
    return negate ? -result : result;
}

bvec4 DestMask(uint swizzle) {
    return bvec4((swizzle & 8u) != 0u, (swizzle & 4u) != 0u, (swizzle & 2u) != 0u,
                 (swizzle & 1u) != 0u);
}

void WriteDest(uint dest, bvec4 mask, vec4 value) {
    if (dest < 0x10u) {
#ifdef GEOMETRY
        if (gs_phase) {
            uint index = gs_out_bank * 16u + dest;
            gs_out[index] = mix(gs_out[index], value, mask);
            return;
        }
#endif
        uint attr = OutputAttribute(dest);
        if (attr < 16u) {
            out_attr[attr] = mix(out_attr[attr], value, mask);
        }
    } else if (dest < 0x20u) {
        uint index = dest - 0x10u;
        reg_tmp[index] = mix(reg_tmp[index], value, mask);
    }
}

bool EvaluateCondition(uint instr) {
    bool result_x = (((instr >> 25) & 1u) != 0u) == cond_code.x;
    bool result_y = (((instr >> 24) & 1u) != 0u) == cond_code.y;
    uint op = (instr >> 22) & 3u;
    if (op == 0u) {
        return result_x || result_y;
    }
    if (op == 1u) {
        return result_x && result_y;
    }
    return op == 2u ? result_x : result_y;
}

bool BoolUniform(uint instr) {
    return (BoolUniforms() & (1u << ((instr >> 22) & 0xFu))) != 0u;
}

bool Compare(uint op, float a, float b) {
    switch (op) {
    case 0u: return a == b;
    case 1u: return a != b;
    case 2u: return a < b;
    case 3u: return a <= b;
    case 4u: return a > b;
    default: return a >= b;
    }
}

// Runs the program like the CPU interpreter (shader_interpreter.cpp): IF, CALL and LOOP scopes
// on small ring stacks, closed when execution reaches their end. Arithmetic matches the hardware
// shader generator (glsl_shader_decompiler.cpp), so a draw looks the same once its compiled
// shader takes over.
void ExecShader() {
    uint if_else[8];
    uint if_end[8];
    uint if_top = 0u, if_count = 0u;
    uint call_end[4];
    uint call_return[4];
    uint call_top = 0u, call_count = 0u;
    uint loop_entry[4];
    uint loop_end[4];
    uint loop_left[4];
    uint loop_increment[4];
    uint loop_top = 0u, loop_count = 0u;

    uint pc = EntryPoint();
    uint code_length = CodeLength();
    for (uint step = 0u; step < MAX_STEPS; ++step) {
        uint old_pc = pc;
        bool is_break = false;
        if (pc >= code_length) {
            break; // Treated as END.
        }
        uint instr = ReadCode(pc);
        uint opcode = instr >> 26;
        if (opcode < 0x20u) {
            // Arithmetic. The SrcInversed forms (0x18-0x1B) swap the wide and narrow source fields.
            bool inverted = opcode >= 0x18u;
            uint swizzle = ReadSwizzle(instr & 0x7Fu);
            uint address_index = (instr >> 19) & 3u;
            uint src1_reg = inverted ? ((instr >> 14) & 0x1Fu) : ((instr >> 12) & 0x7Fu);
            uint src2_reg = inverted ? ((instr >> 7) & 0x7Fu) : ((instr >> 7) & 0x1Fu);
            vec4 src1 = Swizzle(ReadSource(src1_reg, inverted ? 0u : address_index),
                                (swizzle >> 5) & 0xFFu, (swizzle & 0x10u) != 0u);
            vec4 src2 = Swizzle(ReadSource(src2_reg, inverted ? address_index : 0u),
                                (swizzle >> 14) & 0xFFu, (swizzle & 0x2000u) != 0u);
            uint dest = (instr >> 21) & 0x1Fu;
            bvec4 mask = DestMask(swizzle);
            switch (opcode) {
            case 0x00u: // ADD
                WriteDest(dest, mask, src1 + src2);
                break;
            case 0x01u: // DP3
                WriteDest(dest, mask, vec4(accurate_mul ? dot(vec3(sanitize_mul(src1, src2)), vec3(1.0))
                                                        : dot(src1.xyz, src2.xyz)));
                break;
            case 0x02u: // DP4
                WriteDest(dest, mask, vec4(accurate_mul ? dot(sanitize_mul(src1, src2), vec4(1.0))
                                                        : dot(src1, src2)));
                break;
            case 0x03u: // DPH
            case 0x18u: // DPHI
                // Without accurate multiplication the shader generator uses a plain DP4 here.
                WriteDest(dest, mask,
                          vec4(accurate_mul ? dot(sanitize_mul(vec4(src1.xyz, 1.0), src2), vec4(1.0))
                                            : dot(src1, src2)));
                break;
            case 0x05u: // EX2
                WriteDest(dest, mask, vec4(exp2(src1.x)));
                break;
            case 0x06u: // LG2
                WriteDest(dest, mask, vec4(log2(src1.x)));
                break;
            case 0x08u: // MUL
                WriteDest(dest, mask, PicaMul(src1, src2));
                break;
            case 0x09u: // SGE
            case 0x1Au: // SGEI
                WriteDest(dest, mask, vec4(greaterThanEqual(src1, src2)));
                break;
            case 0x0Au: // SLT
            case 0x1Bu: // SLTI
                WriteDest(dest, mask, vec4(lessThan(src1, src2)));
                break;
            case 0x0Bu: // FLR
                WriteDest(dest, mask, floor(src1));
                break;
            case 0x0Cu: // MAX
                WriteDest(dest, mask, accurate_mul ? mix(src2, src1, greaterThan(src1, src2))
                                                   : max(src1, src2));
                break;
            case 0x0Du: // MIN
                WriteDest(dest, mask, accurate_mul ? mix(src2, src1, lessThan(src1, src2))
                                                   : min(src1, src2));
                break;
            case 0x0Eu: // RCP (without accurate multiplication, 1/0 leaves the destination as is)
                if (accurate_mul || src1.x != 0.0) {
                    WriteDest(dest, mask, vec4(1.0 / src1.x));
                }
                break;
            case 0x0Fu: // RSQ
                if (accurate_mul || src1.x > 0.0) {
                    WriteDest(dest, mask, vec4(inversesqrt(src1.x)));
                }
                break;
            case 0x12u: // MOVA
                if (mask.x) {
                    address_registers.x = int(src1.x);
                }
                if (mask.y) {
                    address_registers.y = int(src1.y);
                }
                break;
            case 0x13u: // MOV
                WriteDest(dest, mask, src1);
                break;
            default: // DST, LIT and unknown opcodes: not supported by the shader generator either.
                break;
            }
        } else if (opcode >= 0x30u) {
            // MAD (0x38-0x3F) and MADI (0x30-0x37).
            bool inverted = opcode < 0x38u;
            uint swizzle = ReadSwizzle(instr & 0x1Fu);
            uint address_index = (instr >> 22) & 3u;
            uint src2_reg = inverted ? ((instr >> 12) & 0x1Fu) : ((instr >> 10) & 0x7Fu);
            uint src3_reg = inverted ? ((instr >> 5) & 0x7Fu) : ((instr >> 5) & 0x1Fu);
            vec4 src1 = Swizzle(ReadSource((instr >> 17) & 0x1Fu, 0u), (swizzle >> 5) & 0xFFu,
                                (swizzle & 0x10u) != 0u);
            vec4 src2 = Swizzle(ReadSource(src2_reg, inverted ? 0u : address_index),
                                (swizzle >> 14) & 0xFFu, (swizzle & 0x2000u) != 0u);
            vec4 src3 = Swizzle(ReadSource(src3_reg, inverted ? address_index : 0u),
                                (swizzle >> 23) & 0xFFu, (swizzle & 0x400000u) != 0u);
            WriteDest((instr >> 24) & 0x1Fu, DestMask(swizzle), PicaMul(src1, src2) + src3);
        } else if (opcode == 0x2Eu || opcode == 0x2Fu) {
            // CMP
            uint swizzle = ReadSwizzle(instr & 0x7Fu);
            uint address_index = (instr >> 19) & 3u;
            vec4 src1 = Swizzle(ReadSource((instr >> 12) & 0x7Fu, address_index),
                                (swizzle >> 5) & 0xFFu, (swizzle & 0x10u) != 0u);
            vec4 src2 = Swizzle(ReadSource((instr >> 7) & 0x1Fu, 0u), (swizzle >> 14) & 0xFFu,
                                (swizzle & 0x2000u) != 0u);
            uint op_x = (instr >> 24) & 7u;
            uint op_y = (instr >> 21) & 7u;
            if (op_x < 6u && op_y < 6u) {
                cond_code = bvec2(Compare(op_x, src1.x, src2.x), Compare(op_y, src1.y, src2.y));
            }
        } else {
            // Flow control.
            uint num_instructions = instr & 0xFFu;
            uint dest_offset = (instr >> 10) & 0xFFFu;
            bool taken = false;
            switch (opcode) {
            case 0x22u: // END
                return;
            case 0x2Cu: // JMPC
                if (EvaluateCondition(instr)) {
                    pc = dest_offset - 1u;
                }
                break;
            case 0x2Du: // JMPU
                if (BoolUniform(instr) == ((num_instructions & 1u) == 0u)) {
                    pc = dest_offset - 1u;
                }
                break;
            case 0x24u: // CALL
            case 0x25u: // CALLC
            case 0x26u: // CALLU
                taken = opcode == 0x24u || (opcode == 0x25u ? EvaluateCondition(instr)
                                                             : BoolUniform(instr));
                if (taken) {
                    call_top = (call_top + 1u) & 3u;
                    call_count = min(call_count + 1u, 4u);
                    call_end[call_top] = dest_offset + num_instructions;
                    call_return[call_top] = pc + 1u;
                    pc = dest_offset - 1u;
                }
                break;
            case 0x27u: // IFU
            case 0x28u: // IFC
                taken = opcode == 0x27u ? BoolUniform(instr) : EvaluateCondition(instr);
                if (taken) {
                    if_top = (if_top + 1u) & 7u;
                    if_count = min(if_count + 1u, 8u);
                    if_else[if_top] = dest_offset;
                    if_end[if_top] = dest_offset + num_instructions;
                } else {
                    pc = dest_offset - 1u;
                }
                break;
            case 0x29u: { // LOOP
                uvec4 param = IntUniform((instr >> 22) & 3u);
                address_registers.z = int(param.y);
                loop_top = (loop_top + 1u) & 3u;
                loop_count = min(loop_count + 1u, 4u);
                loop_entry[loop_top] = pc + 1u;
                loop_end[loop_top] = dest_offset + 1u;
                loop_left[loop_top] = param.x;
                loop_increment[loop_top] = param.z;
                break;
            }
            case 0x20u: // BREAK
                is_break = true;
                break;
            case 0x23u: // BREAKC
                is_break = EvaluateCondition(instr);
                break;
#ifdef GEOMETRY
            case 0x2Au: // EMIT
                if (gs_phase) {
                    Emit();
                    if (triangle_found) {
                        return;
                    }
                }
                break;
            case 0x2Bu: // SETEMIT
                emit_vertex = (instr >> 24) & 3u;
                emit_primitive = ((instr >> 23) & 1u) != 0u;
                emit_winding = ((instr >> 22) & 1u) != 0u;
                break;
#endif
            default: // NOP; EMIT and SETEMIT are geometry shader operations.
                break;
            }
        }

        ++pc;
        // Scopes close in the order CALL -> IF -> LOOP, like in the CPU interpreter.
        uint next_pc = old_pc + 1u;
        for (uint i = 0u; i < 4u; ++i) {
            if (call_count == 0u || call_end[call_top] != next_pc) {
                break;
            }
            if (i < 3u) {
                pc = call_return[call_top];
                next_pc = pc;
            }
            call_top = (call_top - 1u) & 3u;
            --call_count;
        }
        if (if_count != 0u && if_else[if_top] == old_pc + 1u) {
            pc = if_end[if_top];
            if_top = (if_top - 1u) & 7u;
            --if_count;
        }
        if (loop_count != 0u && (loop_end[loop_top] == old_pc + 1u || is_break)) {
            address_registers.z += int(loop_increment[loop_top]);
            if (!is_break && loop_left[loop_top] != 0u) {
                --loop_left[loop_top];
                pc = loop_entry[loop_top];
            } else {
                pc = loop_end[loop_top];
                loop_top = (loop_top - 1u) & 3u;
                --loop_count;
            }
        }
    }
}

float Semantic(uint slot) {
    uint source = SemanticSource(slot);
    return source == 0xFFu ? 1.0 : out_attr[source >> 2][source & 3u];
}
)";

constexpr std::string_view VSFetchVertices = R"(
layout (set = 0, binding = 8, std430) readonly buffer vs_vertex_block {
    uint vertex_data[];
};

// Attributes can start at any byte.
uint ReadVertexWord(uint address) {
    uint word = vertex_data[address >> 2];
    uint shift = (address & 3u) * 8u;
    return shift == 0u ? word : (word >> shift) | (vertex_data[(address >> 2) + 1u] << (32u - shift));
}

vec4 FetchAttribute(uint reg, uint vertex) {
    uint entry = AttributeEntry(reg);
    uint format = interp_data[entry + 1u];
    uint address = interp_data[entry] + (format & 0xFFFFu) * vertex;
    uint type = (format >> 16) & 3u;
    uint size = (format >> 18) & 7u;
    vec4 value = vec4(0.0, 0.0, 0.0, 1.0);
    if (type == 3u) { // FLOAT
        for (uint i = 0u; i < size; ++i) {
            value[i] = uintBitsToFloat(ReadVertexWord(address + i * 4u));
        }
    } else if (type == 2u) { // SHORT
        for (uint i = 0u; i < size; ++i) {
            uint word = vertex_data[(address + i * 2u) >> 2];
            value[i] = float(bitfieldExtract(int(word), int(((address + i * 2u) & 2u) * 8u), 16));
        }
    } else {
        for (uint i = 0u; i < size; ++i) {
            uint word = vertex_data[(address + i) >> 2];
            int shift = int(((address + i) & 3u) * 8u);
            value[i] = type == 0u ? float(bitfieldExtract(int(word), shift, 8))
                                  : float(bitfieldExtract(word, shift, 8));
        }
    }
    return value;
}
)";

/// The code that turns out_attr into the outputs for the fragment stage.
static std::string GetInterpreterOutputSource(bool use_clip_planes) {
    const auto semantic = [](VSOutputAttributes::Semantic slot) {
        return fmt::format("Semantic({}u)", static_cast<u32>(slot));
    };
    std::string out;
    out += "    vec4 vtx_pos = vec4(" + semantic(VSOutputAttributes::POSITION_X) + ", " +
           semantic(VSOutputAttributes::POSITION_Y) + ", " +
           semantic(VSOutputAttributes::POSITION_Z) + ", " +
           semantic(VSOutputAttributes::POSITION_W) + ");\n";
    out += "    vtx_pos = SanitizeVertex(vtx_pos);\n";
    out += "    if (flip_viewport) {\n";
    out += "        vtx_pos.y = -vtx_pos.y;\n";
    out += "    }\n";
    out += "    gl_Position = DevicePosition(vtx_pos);\n";
    if (use_clip_planes) {
        // Fixed PICA clipping planes: -w <= z <= 0
        out += "    gl_ClipDistance[0] = -vtx_pos.z;\n";
        out += "    gl_ClipDistance[2] = vtx_pos.z + vtx_pos.w;\n";
        out += "    if (enable_clip1) {\n";
        out += "        gl_ClipDistance[1] = dot(clip_coef, vtx_pos);\n";
        out += "    } else {\n";
        out += "        gl_ClipDistance[1] = 0.0;\n";
        out += "    }\n";
    }
    out += "    normquat = vec4(" + semantic(VSOutputAttributes::QUATERNION_X) + ", " +
           semantic(VSOutputAttributes::QUATERNION_Y) + ", " +
           semantic(VSOutputAttributes::QUATERNION_Z) + ", " +
           semantic(VSOutputAttributes::QUATERNION_W) + ");\n";
    out += "    vec4 vtx_color = vec4(" + semantic(VSOutputAttributes::COLOR_R) + ", " +
           semantic(VSOutputAttributes::COLOR_G) + ", " + semantic(VSOutputAttributes::COLOR_B) +
           ", " + semantic(VSOutputAttributes::COLOR_A) + ");\n";
    out += "    primary_color = min(abs(vtx_color), vec4(1.0));\n";
    out += "    texcoord0 = vec2(" + semantic(VSOutputAttributes::TEXCOORD0_U) + ", " +
           semantic(VSOutputAttributes::TEXCOORD0_V) + ");\n";
    out += "    texcoord1 = vec2(" + semantic(VSOutputAttributes::TEXCOORD1_U) + ", " +
           semantic(VSOutputAttributes::TEXCOORD1_V) + ");\n";
    out += "    texcoord0_w = " + semantic(VSOutputAttributes::TEXCOORD0_W) + ";\n";
    out += "    view = vec3(" + semantic(VSOutputAttributes::VIEW_X) + ", " +
           semantic(VSOutputAttributes::VIEW_Y) + ", " + semantic(VSOutputAttributes::VIEW_Z) +
           ");\n";
    out += "    texcoord2 = vec2(" + semantic(VSOutputAttributes::TEXCOORD2_U) + ", " +
           semantic(VSOutputAttributes::TEXCOORD2_V) + ");\n";
    return out;
}

std::string_view VertexInterpreterCode() {
    return VSInterpreterCode;
}

std::string GenerateVertexInterpreterShader(bool use_clip_planes, bool fetch_vertices) {
    std::string out = "#extension GL_ARB_separate_shader_objects : enable\n";
    out += VSPicaUniformBlockDef;
    out += VSUniformBlockDef;
    // Every input register is declared: the vertex input state supplies all 16 locations for this
    // shader (unused ones alias a real attribute). Integer formats are not supported here.
    for (u32 i = 0; i < 16 && !fetch_vertices; ++i) {
        out += fmt::format("layout(location = {0}) in vec4 vs_in_typed_reg{0};\n", i);
    }
    out += GetVertexInterfaceDeclaration(true, use_clip_planes, true);
    out += VSInterpreterBlock;
    out += VSInterpreterCode;
    if (fetch_vertices) {
        out += VSFetchVertices;
    }

    out += "\nvoid main() {\n";
    out += "    accurate_mul = (interp_data[1] & 1u) != 0u;\n";
    for (u32 i = 0; i < 16; ++i) {
        out +=
            fetch_vertices
                ? fmt::format("    reg_in[{0}] = FetchAttribute({0}u, uint(gl_VertexIndex));\n", i)
                : fmt::format("    reg_in[{0}] = vs_in_typed_reg{0};\n", i);
    }
    out += R"(    uint zero_w = interp_data[2];
    for (uint i = 0u; i < 16u; ++i) {
        if (((zero_w >> i) & 1u) != 0u) {
            reg_in[i].w = 0.0;
        }
        reg_tmp[i] = vec4(0.0, 0.0, 0.0, 1.0);
        out_attr[i] = vec4(0.0, 0.0, 0.0, 1.0);
    }
    cond_code = bvec2(false);
    address_registers = ivec3(0);
    ExecShader();
)";
    out += GetInterpreterOutputSource(use_clip_planes);
    out += "}\n";
    return out;
}

std::string GenerateGeometryInterpreterShader(bool use_clip_planes) {
    std::string out = "#extension GL_ARB_separate_shader_objects : enable\n";
    out += VSPicaUniformBlockDef;
    out += VSUniformBlockDef;
    out += GetVertexInterfaceDeclaration(true, use_clip_planes, true);
    out += GeometryInterpreterData;
    out += VSInterpreterCode;
    out += VSFetchVertices;
    out += R"(
void ResetRegisters() {
    for (uint i = 0u; i < 16u; ++i) {
        reg_tmp[i] = vec4(0.0);
        out_attr[i] = vec4(0.0, 0.0, 0.0, 1.0);
    }
    cond_code = bvec2(false);
    address_registers = ivec3(0);
}

uint FetchIndex(uint index) {
    uint size = interp_data[10];
    if (size == 0u) {
        return index;
    }
    uint address = interp_data[11] + index * size;
    uint word = vertex_data[address >> 2] >> ((address & 3u) * 8u);
    return (word & (size == 1u ? 0xFFu : 0xFFFFu)) - interp_data[12];
}

vec4 PrimitiveQuaternion(uint vertex) {
    vec4 quaternion = vec4(1.0);
    for (uint i = 0u; i < 4u; ++i) {
        uint source = SemanticSource(@QUAT@u + i);
        if (source != 0xFFu) {
            quaternion[i] = primitive[vertex * 16u + (source >> 2)][source & 3u];
        }
    }
    return quaternion;
}

void main() {
    accurate_mul = true; // Like the CPU's shader units.
    uint vertices_per_run = interp_data[6];
    uint vs_output_count = interp_data[7];
    uint corner = uint(gl_VertexIndex) % 3u;
    uint triangle = uint(gl_VertexIndex) / 3u;
    uint run = triangle / interp_data[8];
    triangles_left = triangle % interp_data[8];

    // The vertex program, for every vertex this run of the geometry program gets.
    gs_phase = false;
    program_base = interp_data[0];
    vec4 gs_input[16];
    for (uint i = 0u; i < vertices_per_run; ++i) {
        uint vertex = FetchIndex(run * vertices_per_run + i);
        for (uint reg = 0u; reg < 16u; ++reg) {
            reg_in[reg] = ((interp_data[9] >> reg) & 1u) != 0u ? FetchAttribute(reg, vertex)
                                                               : vec4(0.0, 0.0, 0.0, 1.0);
        }
        ResetRegisters();
        ExecShader();
        for (uint attr = 0u; attr < vs_output_count; ++attr) {
            gs_input[(i * vs_output_count + attr) & 15u] = out_attr[attr];
        }
    }

    gs_phase = true;
    first_run = run == 0u;
    program_base = interp_data[1];
    for (uint reg = 0u; reg < 16u; ++reg) {
        uint base = 448u + reg * 4u;
        reg_in[reg] = uintBitsToFloat(uvec4(interp_data[base], interp_data[base + 1u],
                                            interp_data[base + 2u], interp_data[base + 3u]));
    }
    uint input_count = vertices_per_run * vs_output_count;
    for (uint attr = 0u; attr < input_count && attr < 16u; ++attr) {
        reg_in[(interp_data[20u + (attr >> 3)] >> ((attr & 7u) * 4u)) & 0xFu] = gs_input[attr];
    }
    ResetRegisters();
    for (uint i = 0u; i < 32u; ++i) {
        gs_out[i] = vec4(0.0);
    }
    gs_out_bank = 0u;
    emit_vertex = 0u;
    emit_primitive = false;
    emit_winding = false;
    triangle_found = false;
    ExecShader();

    // The winding flag swaps the first two vertices.
    uint first = emit_winding ? 1u : 0u;
    uint source_vertex = corner == 2u ? 2u : (corner == 0u ? first : 1u - first);
    for (uint attr = 0u; attr < 16u; ++attr) {
        out_attr[attr] = primitive[source_vertex * 16u + attr];
    }
)";
    const std::string quaternion_slot =
        std::to_string(static_cast<u32>(VSOutputAttributes::QUATERNION_X));
    out.replace(out.find("@QUAT@"), 6, quaternion_slot);
    out += GetInterpreterOutputSource(use_clip_planes);
    out += R"(    if (corner != 0u && dot(PrimitiveQuaternion(first), normquat) < 0.0) {
        normquat = -normquat; // Interpolate along the shorter way, like the hardware.
    }
    if (!triangle_found) {
        gl_Position = vec4(0.0, 0.0, -1.0, 1.0); // The same for all three corners: draws nothing.
)";
    if (use_clip_planes) {
        out += "        gl_ClipDistance[0] = gl_ClipDistance[1] = gl_ClipDistance[2] = -1.0;\n";
    }
    out += "    }\n}\n";
    return out;
}

u32 PackInterpreterProgram(const ShaderSetup& setup, std::span<u32> out) {
    const u32 code_length = std::min(setup.GetBiggestProgramSize(), MAX_PROGRAM_CODE_LENGTH);
    const u32 total = VSInterpreterData::SwizzleWords + code_length;
    ASSERT(out.size() >= total);
    std::memcpy(out.data(), setup.GetSwizzleData().data(),
                VSInterpreterData::SwizzleWords * sizeof(u32));
    std::memcpy(&out[VSInterpreterData::SwizzleWords], setup.GetProgramCode().data(),
                code_length * sizeof(u32));
    return total;
}

u32 InterpreterCodeLength(const ShaderSetup& setup, const PicaVSConfig& config) {
    return std::min(std::max(setup.GetBiggestProgramSize(), config.state.main_offset + 1),
                    MAX_PROGRAM_CODE_LENGTH);
}

std::vector<u32> DecodeJellyProgram(const ShaderSetup& setup, u32 code_length) {
    const auto& code = setup.GetProgramCode();
    const auto& swizzles = setup.GetSwizzleData();
    std::vector<u32> out(code_length * VSInterpreterData::JellyWords, 0u);
    // Where a scope can end: right before these instructions (as ExecShader compares old_pc + 1).
    std::vector<bool> scope_end(code_length + 1, false);
    const auto mark = [&](u32 pc) {
        if (pc <= code_length) {
            scope_end[pc] = true;
        }
    };
    const auto source = [](u32 reg, u32 address_index, u32 selector, bool negate) {
        const bool plain = selector == 0x1B && !negate;
        return (reg & 0x7F) | (address_index & 3) << 7 | (selector & 0xFF) << 9 |
               (negate ? 1u : 0u) << 17 | (plain ? 1u : 0u) << 18;
    };
    for (u32 pc = 0; pc < code_length; ++pc) {
        const u32 instr = code[pc];
        const u32 opcode = instr >> 26;
        u32* word = &out[pc * VSInterpreterData::JellyWords];
        if (opcode < 0x20) {
            const bool inverted = opcode >= 0x18;
            const u32 swizzle = swizzles[instr & 0x7F];
            const u32 address_index = (instr >> 19) & 3;
            const u32 src1_reg = inverted ? ((instr >> 14) & 0x1F) : ((instr >> 12) & 0x7F);
            const u32 src2_reg = inverted ? ((instr >> 7) & 0x7F) : ((instr >> 7) & 0x1F);
            u32 op = opcode;
            if (opcode == 0x18) {
                op = 0x03; // DPHI -> DPH
            } else if (opcode == 0x1A) {
                op = 0x09; // SGEI -> SGE
            } else if (opcode == 0x1B) {
                op = 0x0A; // SLTI -> SLT
            }
            word[0] = op | ((instr >> 21) & 0x1F) << 6 | (swizzle & 0xF) << 11;
            word[1] = source(src1_reg, inverted ? 0 : address_index, (swizzle >> 5) & 0xFF,
                             (swizzle & 0x10) != 0);
            word[2] = source(src2_reg, inverted ? address_index : 0, (swizzle >> 14) & 0xFF,
                             (swizzle & 0x2000) != 0);
        } else if (opcode >= 0x30) {
            const bool inverted = opcode < 0x38;
            const u32 swizzle = swizzles[instr & 0x1F];
            const u32 address_index = (instr >> 22) & 3;
            const u32 src2_reg = inverted ? ((instr >> 12) & 0x1F) : ((instr >> 10) & 0x7F);
            const u32 src3_reg = inverted ? ((instr >> 5) & 0x7F) : ((instr >> 5) & 0x1F);
            word[0] = 0x38 | ((instr >> 24) & 0x1F) << 6 | (swizzle & 0xF) << 11;
            word[1] = source((instr >> 17) & 0x1F, 0, (swizzle >> 5) & 0xFF, (swizzle & 0x10) != 0);
            word[2] = source(src2_reg, inverted ? 0 : address_index, (swizzle >> 14) & 0xFF,
                             (swizzle & 0x2000) != 0);
            word[3] = source(src3_reg, inverted ? address_index : 0, (swizzle >> 23) & 0xFF,
                             (swizzle & 0x400000) != 0);
        } else if (opcode == 0x2E || opcode == 0x2F) {
            const u32 swizzle = swizzles[instr & 0x7F];
            word[0] = 0x2E;
            word[1] = source((instr >> 12) & 0x7F, (instr >> 19) & 3, (swizzle >> 5) & 0xFF,
                             (swizzle & 0x10) != 0);
            word[2] =
                source((instr >> 7) & 0x1F, 0, (swizzle >> 14) & 0xFF, (swizzle & 0x2000) != 0);
            word[3] = instr;
        } else {
            word[0] = opcode;
            word[3] = instr;
            const u32 num_instructions = instr & 0xFF;
            const u32 dest_offset = (instr >> 10) & 0xFFF;
            if (opcode == 0x24 || opcode == 0x25 || opcode == 0x26) {
                mark(dest_offset + num_instructions); // CALL end
            } else if (opcode == 0x27 || opcode == 0x28) {
                mark(dest_offset); // IF's else
            } else if (opcode == 0x29) {
                mark(dest_offset + 1); // LOOP end
            }
        }
    }
    for (u32 pc = 0; pc < code_length; ++pc) {
        if (scope_end[pc + 1]) {
            out[pc * VSInterpreterData::JellyWords] |= 1u << 15;
        }
    }
    return out;
}

u32 JellyInputMask(std::span<const u32> decoded) {
    u32 mask = 0;
    const auto add = [&mask](u32 source) {
        const u32 reg = source & 0x7F;
        if (reg < 0x10) {
            mask |= 1u << reg;
        }
    };
    for (std::size_t i = 0; i + 3 < decoded.size(); i += VSInterpreterData::JellyWords) {
        const u32 op = decoded[i] & 0x3F;
        if (op < 0x20 || op == 0x2E) {
            add(decoded[i + 1]);
            add(decoded[i + 2]);
        } else if (op == 0x38) {
            add(decoded[i + 1]);
            add(decoded[i + 2]);
            add(decoded[i + 3]);
        }
    }
    return mask;
}

u32 PackVertexInterpreterData(const ShaderSetup& setup, const PicaVSConfig& config, u32 zero_w_mask,
                              bool accurate_mul, std::span<u32> out,
                              std::span<const VSInterpreterAttribute> attributes,
                              std::span<const u32> jelly) {
    const auto& state = config.state;
    const u32 code_length = InterpreterCodeLength(setup, config);
    ASSERT(jelly.empty() || jelly.size() == code_length * VSInterpreterData::JellyWords);
    const u32 code_end = VSInterpreterData::CodeBase +
                         (jelly.empty() ? code_length : static_cast<u32>(jelly.size()));
    const u32 total = code_end + static_cast<u32>(attributes.size()) * 2;
    ASSERT(out.size() >= total);
    std::fill_n(out.begin(), VSInterpreterData::SwizzleBase, 0u);
    out[0] = state.main_offset;
    out[1] = accurate_mul ? 1u : 0u;
    out[2] = zero_w_mask;
    out[3] = code_length;
    out[14] = code_end;
    for (std::size_t i = 0; i < attributes.size(); ++i) {
        const auto& attribute = attributes[i];
        out[code_end + i * 2] = attribute.offset;
        out[code_end + i * 2 + 1] =
            (attribute.stride & 0xFFFF) | (attribute.type << 16) | (attribute.size << 18);
    }
    const auto set_byte = [&out](u32 word_base, u32 index, u32 value) {
        out[word_base + index / 4] |= (value & 0xFF) << ((index % 4) * 8);
    };
    for (u32 reg = 0; reg < 16; ++reg) {
        const u32 attr = state.output_map[reg];
        set_byte(4, reg, attr < state.num_outputs && attr < 16 ? attr : 0xFF);
    }
    const auto semantic_maps = state.gs_state.GetSemanticMaps();
    for (u32 slot = 0; slot < semantic_maps.size(); ++slot) {
        const u32 attr = semantic_maps[slot].attribute_index;
        const u32 comp = semantic_maps[slot].component_index;
        const bool valid = attr < state.gs_state.gs_output_attributes_count && attr < 16;
        set_byte(8, slot, valid ? attr * 4 + comp : 0xFF);
    }
    std::memcpy(&out[VSInterpreterData::SwizzleBase], setup.GetSwizzleData().data(),
                VSInterpreterData::SwizzleWords * sizeof(u32));
    if (jelly.empty()) {
        std::memcpy(&out[VSInterpreterData::CodeBase], setup.GetProgramCode().data(),
                    code_length * sizeof(u32));
    } else {
        std::memcpy(&out[VSInterpreterData::CodeBase], jelly.data(), jelly.size() * sizeof(u32));
    }
    return total;
}

static std::string GetGSCommonSource(const PicaGSConfigState& state,
                                     const ExtraFixedGSConfig& extra) {
    std::string out =
        GetVertexInterfaceDeclaration(true, extra.use_clip_planes, extra.separable_shader);
    out += VSUniformBlockDef;

    out += '\n';
    for (u32 i = 0; i < state.vs_output_attributes_count; ++i) {
        if (extra.separable_shader) {
            out += fmt::format("layout(location = {}) ", i);
        }
        out += fmt::format("in vec4 vs_out_attr{}[];\n", i);
    }

    out += R"(
struct Vertex {
)";
    out += fmt::format("    vec4 attributes[{}];\n", state.gs_output_attributes_count);
    out += "};\n\n";

    const auto semantic_maps = state.GetSemanticMaps();

    const auto semantic =
        [&state, &semantic_maps](VSOutputAttributes::Semantic slot_semantic) -> std::string {
        const u32 slot = static_cast<u32>(slot_semantic);
        const u32 attrib = semantic_maps[slot].attribute_index;
        const u32 comp = semantic_maps[slot].component_index;
        if (attrib < state.gs_output_attributes_count) {
            return fmt::format("vtx.attributes[{}].{}", attrib, "xyzw"[comp]);
        }
        return "1.0";
    };

    out += "vec4 GetVertexQuaternion(Vertex vtx) {\n";
    out += "    return vec4(" + semantic(VSOutputAttributes::QUATERNION_X) + ", " +
           semantic(VSOutputAttributes::QUATERNION_Y) + ", " +
           semantic(VSOutputAttributes::QUATERNION_Z) + ", " +
           semantic(VSOutputAttributes::QUATERNION_W) + ");\n";
    out += "}\n\n";

    out += "void EmitVtx(Vertex vtx, bool quats_opposite) {\n";
    out += "    vec4 vtx_pos = vec4(" + semantic(VSOutputAttributes::POSITION_X) + ", " +
           semantic(VSOutputAttributes::POSITION_Y) + ", " +
           semantic(VSOutputAttributes::POSITION_Z) + ", " +
           semantic(VSOutputAttributes::POSITION_W) + ");\n";
    out += "    vtx_pos = SanitizeVertex(vtx_pos);\n";
    out += "    if (flip_viewport) {\n";
    out += "        vtx_pos.y = -vtx_pos.y;\n";
    out += "    }\n";
    out += "    gl_Position = DevicePosition(vtx_pos);\n";
    if (extra.use_clip_planes) {
        // Fixed PICA clipping planes: -w <= z <= 0
        out += "    gl_ClipDistance[0] = -vtx_pos.z;\n";
        out += "    gl_ClipDistance[2] = vtx_pos.z + vtx_pos.w;\n";
        out += "    if (enable_clip1) {\n";
        out += "        gl_ClipDistance[1] = dot(clip_coef, vtx_pos);\n";
        out += "    } else {\n";
        out += "        gl_ClipDistance[1] = 0.0;\n";
        out += "    }\n\n";
    }

    out += "    vec4 vtx_quat = GetVertexQuaternion(vtx);\n";
    out += "    normquat = mix(vtx_quat, -vtx_quat, bvec4(quats_opposite));\n\n";

    out += "    vec4 vtx_color = vec4(" + semantic(VSOutputAttributes::COLOR_R) + ", " +
           semantic(VSOutputAttributes::COLOR_G) + ", " + semantic(VSOutputAttributes::COLOR_B) +
           ", " + semantic(VSOutputAttributes::COLOR_A) + ");\n";
    out += "    primary_color = min(abs(vtx_color), vec4(1.0));\n\n";

    out += "    texcoord0 = vec2(" + semantic(VSOutputAttributes::TEXCOORD0_U) + ", " +
           semantic(VSOutputAttributes::TEXCOORD0_V) + ");\n";
    out += "    texcoord1 = vec2(" + semantic(VSOutputAttributes::TEXCOORD1_U) + ", " +
           semantic(VSOutputAttributes::TEXCOORD1_V) + ");\n\n";

    out += "    texcoord0_w = " + semantic(VSOutputAttributes::TEXCOORD0_W) + ";\n";
    out += "    view = vec3(" + semantic(VSOutputAttributes::VIEW_X) + ", " +
           semantic(VSOutputAttributes::VIEW_Y) + ", " + semantic(VSOutputAttributes::VIEW_Z) +
           ");\n\n";

    out += "    texcoord2 = vec2(" + semantic(VSOutputAttributes::TEXCOORD2_U) + ", " +
           semantic(VSOutputAttributes::TEXCOORD2_V) + ");\n\n";

    out += "    EmitVertex();\n";
    out += "}\n";

    out += R"(
bool AreQuaternionsOpposite(vec4 qa, vec4 qb) {
    return (dot(qa, qb) < 0.0);
}

void EmitPrim(Vertex vtx0, Vertex vtx1, Vertex vtx2) {
    EmitVtx(vtx0, false);
    EmitVtx(vtx1, AreQuaternionsOpposite(GetVertexQuaternion(vtx0), GetVertexQuaternion(vtx1)));
    EmitVtx(vtx2, AreQuaternionsOpposite(GetVertexQuaternion(vtx0), GetVertexQuaternion(vtx2)));
    EndPrimitive();
}
)";

    return out;
};

std::string GenerateFixedGeometryShader(const PicaFixedGSConfig& config,
                                        const ExtraFixedGSConfig& extra) {
    const bool separable_shader = extra.separable_shader;

    std::string out;
    if (separable_shader) {
        out += "#extension GL_ARB_separate_shader_objects : enable\n";
    }

    out += R"(
layout(triangles) in;
layout(triangle_strip, max_vertices = 3) out;

)";

    out += GetGSCommonSource(config.state, extra);

    out += R"(
void main() {
    Vertex prim_buffer[3];
)";
    for (u32 vtx = 0; vtx < 3; ++vtx) {
        out += fmt::format("    prim_buffer[{}].attributes = vec4[{}](", vtx,
                           config.state.gs_output_attributes_count);
        for (u32 i = 0; i < config.state.vs_output_attributes_count; ++i) {
            out += fmt::format("{}vs_out_attr{}[{}]", i == 0 ? "" : ", ", i, vtx);
        }
        out += ");\n";
    }
    out += "    EmitPrim(prim_buffer[0], prim_buffer[1], prim_buffer[2]);\n";
    out += "}\n";

    return out;
}
} // namespace Pica::Shader::Generator::GLSL
