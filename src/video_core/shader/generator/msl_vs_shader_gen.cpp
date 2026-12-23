// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include <cctype>
#include <functional>
#include <string_view>
#include <fmt/format.h>
#include "common/assert.h"
#include "video_core/pica/regs_rasterizer.h"
#include "video_core/pica/shader_setup.h"
#include "video_core/shader/generator/glsl_shader_decompiler.h"
#include "video_core/shader/generator/glsl_shader_gen.h"
#include "video_core/shader/generator/msl_shader_defs.h"
#include "video_core/shader/generator/msl_shader_gen.h"
#include "video_core/shader/generator/shader_gen.h"

namespace Pica::Shader::Generator::MSL {

using namespace Defs;
using VSOutputAttributes = Pica::RasterizerRegs::VSOutputAttributes;

namespace {

/// What the GLSL decompiler's code needs that Metal names differently or doesn't have.
constexpr std::string_view GlslCompat = R"(
typedef bool2 bvec2;
typedef bool3 bvec3;
typedef bool4 bvec4;

float inversesqrt(float x) { return rsqrt(x); }
vec4 mix(vec4 a, vec4 b, bool4 c) { return select(a, b, c); }
vec2 to_vec2(vec4 v) { return v.xy; }
ivec2 to_ivec2(vec4 v) { return ivec2(v.xy); }

#define DEFINE_COMPARE(name, op) \
    bool2 name(vec2 a, vec2 b) { return a op b; } \
    bool4 name(vec4 a, vec4 b) { return a op b; }
DEFINE_COMPARE(equal, ==)
DEFINE_COMPARE(notEqual, !=)
DEFINE_COMPARE(lessThan, <)
DEFINE_COMPARE(lessThanEqual, <=)
DEFINE_COMPARE(greaterThan, >)
DEFINE_COMPARE(greaterThanEqual, >=)

struct PicaUniforms {
    uint b;
    uint4 i[4];
    float4 f[96];
};

struct VSData {
    uint enable_clip1;
    uint flip_viewport;
    float depth_scale;
    float depth_offset;
    float4 clip_coef;
};

struct VertOut {
    float4 position [[position, invariant]];
    float4 primary_color [[user(color)]];
    float2 texcoord0 [[user(tc0)]];
    float2 texcoord1 [[user(tc1)]];
    float2 texcoord2 [[user(tc2)]];
    float texcoord0_w [[user(tc0w)]];
    float4 normquat [[user(nq)]];
    float3 view [[user(vw)]];
    float clip_distance [[clip_distance]] [3];
};
)";

/// Replaces calls of `name` (not of names that end with it) by calls of `replacement`.
std::string ReplaceCalls(const std::string& text, std::string_view name,
                         std::string_view replacement) {
    std::string out;
    out.reserve(text.size() + 1024);
    const std::string call = std::string{name} + "(";
    std::size_t pos = 0;
    while (true) {
        const std::size_t found = text.find(call, pos);
        if (found == std::string::npos) {
            out.append(text, pos, std::string::npos);
            return out;
        }
        const char before = found == 0 ? ' ' : text[found - 1];
        const bool part_of_name = std::isalnum(static_cast<unsigned char>(before)) || before == '_';
        out.append(text, pos, found - pos);
        out += part_of_name ? call : std::string{replacement} + "(";
        pos = found + call.size();
    }
}

/// The decompiled program, made to fit in a struct: GLSL's prototypes are left out, and the
/// conversions Metal only allows between vectors of the same size are spelled out.
std::string AdaptProgram(const std::string& program) {
    std::string kept;
    kept.reserve(program.size());
    std::size_t pos = 0;
    while (pos < program.size()) {
        std::size_t end = program.find('\n', pos);
        end = end == std::string::npos ? program.size() : end + 1;
        const std::string_view line{program.data() + pos, end - pos};
        const bool prototype = line.starts_with("bool sub_") && line.find("();") != line.npos &&
                               line.find('{') == line.npos;
        if (!prototype) {
            kept += line;
        }
        pos = end;
    }
    return ReplaceCalls(ReplaceCalls(kept, "ivec2", "to_ivec2"), "vec2", "to_vec2");
}

/// The interpreter's data and vertex reads (GLSL's VSInterpreterBlock and VSFetchVertices).
constexpr std::string_view InterpreterAccess = R"(
device const uint* interp_data;
device const uint* vertex_data;
constant PicaUniforms* pica_uniforms;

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
vec4 FloatUniform(uint index) { return pica_uniforms->f[index]; }
uvec4 IntUniform(uint index) { return pica_uniforms->i[index]; }
uint BoolUniforms() { return pica_uniforms->b; }

// Attributes can start at any byte.
uint ReadVertexWord(uint address) {
    uint word = vertex_data[address >> 2];
    uint shift = (address & 3u) * 8u;
    return shift == 0u ? word
                       : (word >> shift) | (vertex_data[(address >> 2) + 1u] << (32u - shift));
}

vec4 FetchAttribute(uint reg, uint vtx) {
    uint entry = AttributeEntry(reg);
    uint format = interp_data[entry + 1u];
    uint address = interp_data[entry] + (format & 0xFFFFu) * vtx;
    uint type = (format >> 16) & 3u;
    uint size = (format >> 18) & 7u;
    vec4 value = vec4(0.0, 0.0, 0.0, 1.0);
    if (type == 3u) { // FLOAT
        for (uint i = 0u; i < size; ++i) {
            value[i] = as_type<float>(ReadVertexWord(address + i * 4u));
        }
    } else if (type == 2u) { // SHORT
        for (uint i = 0u; i < size; ++i) {
            uint word = vertex_data[(address + i * 2u) >> 2];
            value[i] = float(extract_bits(int(word), ((address + i * 2u) & 2u) * 8u, 16u));
        }
    } else {
        for (uint i = 0u; i < size; ++i) {
            uint word = vertex_data[(address + i) >> 2];
            uint shift = ((address + i) & 3u) * 8u;
            value[i] = type == 0u ? float(extract_bits(int(word), shift, 8u))
                                  : float(extract_bits(word, shift, 8u));
        }
    }
    return value;
}
)";

/// Jelly: ExecShader over the program GLSL::DecodeJellyProgram decoded on the CPU (one 16-byte
/// read per instruction, no field or swizzle decoding, scopes checked only where one can end).
/// The arithmetic is ExecShader's, so the results are the same.
constexpr std::string_view JellyCode = R"(
#ifdef JELLY_SELECT
#define JELLY_READ JellyRead
#define JELLY_WRITE JellyWrite
#else
#define JELLY_READ ReadSource
#define JELLY_WRITE WriteDest
#endif
vec4 JellySource(uint s) {
    vec4 value = JELLY_READ(s & 0x7Fu, (s >> 7) & 3u);
    if ((s & 0x40000u) != 0u) {
        return value;
    }
    return Swizzle(value, (s >> 9) & 0xFFu, (s & 0x20000u) != 0u);
}

void ExecJelly() {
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

    device const uint4* code = (device const uint4*)(interp_data + CODE_BASE);
    uint pc = EntryPoint();
    uint code_length = CodeLength();
    for (uint step = 0u; step < MAX_STEPS; ++step) {
        uint old_pc = pc;
        bool is_break = false;
        if (pc >= code_length) {
            break; // Treated as END.
        }
        uint4 d = code[pc];
        uint opcode = d.x & 0x3Fu;
        if (opcode < 0x20u || opcode == 0x38u) {
            uint dest = (d.x >> 6) & 0x1Fu;
            bvec4 mask = DestMask((d.x >> 11) & 0xFu);
            vec4 src1 = JellySource(d.y);
            vec4 src2 = JellySource(d.z);
            switch (opcode) {
            case 0x38u: // MAD, MADI
                JELLY_WRITE(dest, mask, PicaMul(src1, src2) + JellySource(d.w));
                break;
            case 0x00u: // ADD
                JELLY_WRITE(dest, mask, src1 + src2);
                break;
            case 0x01u: // DP3
                JELLY_WRITE(dest, mask, vec4(accurate_mul ? dot(sanitize_mul(src1, src2).xyz, vec3(1.0))
                                                        : dot(src1.xyz, src2.xyz)));
                break;
            case 0x02u: // DP4
                JELLY_WRITE(dest, mask, vec4(accurate_mul ? dot(sanitize_mul(src1, src2), vec4(1.0))
                                                        : dot(src1, src2)));
                break;
            case 0x03u: // DPH, DPHI
                JELLY_WRITE(dest, mask,
                          vec4(accurate_mul ? dot(sanitize_mul(vec4(src1.xyz, 1.0), src2), vec4(1.0))
                                            : dot(src1, src2)));
                break;
            case 0x05u: // EX2
                JELLY_WRITE(dest, mask, vec4(exp2(src1.x)));
                break;
            case 0x06u: // LG2
                JELLY_WRITE(dest, mask, vec4(log2(src1.x)));
                break;
            case 0x08u: // MUL
                JELLY_WRITE(dest, mask, PicaMul(src1, src2));
                break;
            case 0x09u: // SGE, SGEI
                JELLY_WRITE(dest, mask, vec4(greaterThanEqual(src1, src2)));
                break;
            case 0x0Au: // SLT, SLTI
                JELLY_WRITE(dest, mask, vec4(lessThan(src1, src2)));
                break;
            case 0x0Bu: // FLR
                JELLY_WRITE(dest, mask, floor(src1));
                break;
            case 0x0Cu: // MAX
                JELLY_WRITE(dest, mask, accurate_mul ? mix(src2, src1, greaterThan(src1, src2))
                                                   : max(src1, src2));
                break;
            case 0x0Du: // MIN
                JELLY_WRITE(dest, mask, accurate_mul ? mix(src2, src1, lessThan(src1, src2))
                                                   : min(src1, src2));
                break;
            case 0x0Eu: // RCP
                if (accurate_mul || src1.x != 0.0) {
                    JELLY_WRITE(dest, mask, vec4(1.0 / src1.x));
                }
                break;
            case 0x0Fu: // RSQ
                if (accurate_mul || src1.x > 0.0) {
                    JELLY_WRITE(dest, mask, vec4(inversesqrt(src1.x)));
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
                JELLY_WRITE(dest, mask, src1);
                break;
            default:
                break;
            }
        } else if (opcode == 0x2Eu) {
            // CMP
            vec4 src1 = JellySource(d.y);
            vec4 src2 = JellySource(d.z);
            uint op_x = (d.w >> 24) & 7u;
            uint op_y = (d.w >> 21) & 7u;
            if (op_x < 6u && op_y < 6u) {
                cond_code = bvec2(Compare(op_x, src1.x, src2.x), Compare(op_y, src1.y, src2.y));
            }
        } else {
            // Flow control.
            uint instr = d.w;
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
            default: // NOP
                break;
            }
        }

        ++pc;
        if ((d.x & 0x8000u) == 0u && !is_break) {
            continue; // No scope ends here.
        }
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
)";

/// Jelly's registers as separate variables (JELLY_SELECT): a GPU can't index its registers by a
/// number known only when the shader runs, so arrays indexed that way live in memory. The
/// register number is the same for every vertex of a draw (they all run the same instruction),
/// so a switch over it costs a jump, not a trip to memory.
std::string JellySelectCode() {
    std::string out = "#define JELLY_SELECT\n";
    for (const char* bank : {"ji", "jt", "jo"}) {
        for (u32 i = 0; i < 16; ++i) {
            out += fmt::format("vec4 {}{};\n", bank, i);
        }
    }
    out += "vec4 JellyRead(uint reg, uint address_index) {\n    switch (reg) {\n";
    for (u32 i = 0; i < 16; ++i) {
        out += fmt::format("    case {}u: return ji{};\n", i, i);
    }
    for (u32 i = 0; i < 16; ++i) {
        out += fmt::format("    case {}u: return jt{};\n", i + 16, i);
    }
    out += "    default: return ReadSource(reg, address_index);\n    }\n}\n";
    out += "void JellyWrite(uint dest, bvec4 mask, vec4 value) {\n"
           "    if (dest < 0x10u) {\n        switch (OutputAttribute(dest)) {\n";
    for (u32 i = 0; i < 16; ++i) {
        out += fmt::format("        case {}u: jo{} = mix(jo{}, value, mask); break;\n", i, i, i);
    }
    out += "        default: break;\n        }\n    } else if (dest < 0x20u) {\n"
           "        switch (dest - 0x10u) {\n";
    for (u32 i = 0; i < 16; ++i) {
        out += fmt::format("        case {}u: jt{} = mix(jt{}, value, mask); break;\n", i, i, i);
    }
    out += "        default: break;\n        }\n    }\n}\n";
    out += "float JellySemantic(uint slot) {\n    uint source = SemanticSource(slot);\n"
           "    vec4 value = vec4(0.0, 0.0, 0.0, 1.0);\n    switch (source >> 2) {\n";
    for (u32 i = 0; i < 16; ++i) {
        out += fmt::format("    case {}u: value = jo{}; break;\n", i, i);
    }
    out += "    default: return 1.0;\n    }\n    return value[source & 3u];\n}\n";
    return out;
}

/// Writes out the PICA's outputs (vtx_pos and the semantics) like the trivial vertex shader.
std::string VertexOutputs(const std::function<std::string(VSOutputAttributes::Semantic)>& semantic) {
    const auto vector = [&](std::initializer_list<VSOutputAttributes::Semantic> slots) {
        std::string list;
        for (const auto slot : slots) {
            list += list.empty() ? "" : ", ";
            list += semantic(slot);
        }
        return list;
    };
    using S = VSOutputAttributes::Semantic;
    std::string out = fmt::format(
        "    float4 vtx_pos = float4({});\n",
        vector({S::POSITION_X, S::POSITION_Y, S::POSITION_Z, S::POSITION_W}));
    out += R"(
    float ndc_z = vtx_pos.z / vtx_pos.w;
    if (ndc_z > 0.f && ndc_z < 0.000001f) {
        vtx_pos.z = 0.f;
    }
    if (ndc_z < -1.f && ndc_z > -1.00001f) {
        vtx_pos.z = -vtx_pos.w;
    }
    if (vs.flip_viewport != 0u) {
        vtx_pos.y = -vtx_pos.y;
    }
    VertOut out;
    float z = spvFAdd(spvFMul(vtx_pos.z, vs.depth_scale), spvFMul(vtx_pos.w, vs.depth_offset));
    out.position = float4(vtx_pos.x, -vtx_pos.y, z, vtx_pos.w);
    out.clip_distance[0] = -vtx_pos.z;
    out.clip_distance[1] = vs.enable_clip1 != 0u ? dot(vs.clip_coef, vtx_pos) : 0.0;
    out.clip_distance[2] = vtx_pos.z + vtx_pos.w;
)";
    out += fmt::format("    out.normquat = float4({});\n",
                       vector({S::QUATERNION_X, S::QUATERNION_Y, S::QUATERNION_Z,
                               S::QUATERNION_W}));
    out += fmt::format("    out.primary_color = min(abs(float4({})), float4(1.0));\n",
                       vector({S::COLOR_R, S::COLOR_G, S::COLOR_B, S::COLOR_A}));
    out += fmt::format("    out.texcoord0 = float2({});\n",
                       vector({S::TEXCOORD0_U, S::TEXCOORD0_V}));
    out += fmt::format("    out.texcoord1 = float2({});\n",
                       vector({S::TEXCOORD1_U, S::TEXCOORD1_V}));
    out += fmt::format("    out.texcoord0_w = {};\n", semantic(S::TEXCOORD0_W));
    out += fmt::format("    out.view = float3({});\n", vector({S::VIEW_X, S::VIEW_Y, S::VIEW_Z}));
    out += fmt::format("    out.texcoord2 = float2({});\n",
                       vector({S::TEXCOORD2_U, S::TEXCOORD2_V}));
    out += "    return out;\n";
    return out;
}

/// Replaces the one place of `from` in `text` (asserts there is one).
std::string ReplaceOnce(std::string text, std::string_view from, std::string_view to) {
    const std::size_t pos = text.find(from);
    ASSERT_MSG(pos != std::string::npos && text.find(from, pos + 1) == std::string::npos,
               "Metal interpreter: '{}' not found once", from);
    text.replace(pos, from.size(), to);
    return text;
}

} // Anonymous namespace

std::string GenerateVertexInterpreterShader(bool jelly, bool jelly_inputs, bool jelly_select) {
    jelly_inputs = jelly_inputs && jelly;
    jelly_select = jelly_select && jelly;
    // GLSL's interpreter core, made to fit in a struct and Metal's rules.
    std::string core{GLSL::VertexInterpreterCode()};
    core = ReplaceOnce(core, "const uint MAX_STEPS = 65536u;\n", "");
    core = ReplaceOnce(core, "dot(vec3(sanitize_mul(src1, src2)), vec3(1.0))",
                       "dot(sanitize_mul(src1, src2).xyz, vec3(1.0))");

    std::string out{Prelude};
    out += GlslCompat;
    out += "constant uint SWIZZLE_BASE = 16u;\nconstant uint CODE_BASE = 144u;\n";
    out += "constant uint MAX_STEPS = 65536u;\n\n";
    out += "struct Interpreter {\n";
    out += InterpreterAccess;
    out += core;
    if (jelly_select) {
        out += JellySelectCode();
    }
    if (jelly) {
        out += JellyCode;
    }
    out += "};\n\n";
    out += fmt::format(
        "vertex VertOut vs_main(uint vertex_index [[vertex_id]], "
        "constant VSData& vs [[buffer({})]], constant PicaUniforms& pica [[buffer({})]], "
        "device const uint* interp [[buffer({})]], device const uint* vertices [[buffer({})]]) {{\n",
        Binding::VSUniforms, Binding::VSPicaUniforms, Binding::VSInterpData, Binding::VertexData);
    out += R"(    Interpreter p;
    p.interp_data = interp;
    p.vertex_data = vertices;
    p.pica_uniforms = &pica;
    p.accurate_mul = (interp[1] & 1u) != 0u;
    uint zero_w = interp[2];
)";
    // Jelly's input mask: inputs the program never reads aren't fetched.
    out += fmt::format("    uint used_inputs = {};\n",
                       jelly_inputs ? fmt::format("interp[{}]", GLSL::JellyInputMaskWord)
                                    : std::string{"0xFFFFu"});
    if (jelly_select) {
        for (u32 i = 0; i < 16; ++i) {
            out += fmt::format(
                "    p.ji{0} = ((used_inputs >> {0}u) & 1u) != 0u ? p.FetchAttribute({0}u, "
                "vertex_index) : vec4(0.0, 0.0, 0.0, 1.0);\n"
                "    if (((zero_w >> {0}u) & 1u) != 0u) {{ p.ji{0}.w = 0.0; }}\n"
                "    p.jt{0} = vec4(0.0, 0.0, 0.0, 1.0);\n    p.jo{0} = vec4(0.0, 0.0, 0.0, 1.0);\n",
                i);
        }
    } else {
        out += R"(    for (uint i = 0u; i < 16u; ++i) {
        p.reg_in[i] = ((used_inputs >> i) & 1u) != 0u ? p.FetchAttribute(i, vertex_index)
                                                       : vec4(0.0, 0.0, 0.0, 1.0);
        if (((zero_w >> i) & 1u) != 0u) {
            p.reg_in[i].w = 0.0;
        }
        p.reg_tmp[i] = vec4(0.0, 0.0, 0.0, 1.0);
        p.out_attr[i] = vec4(0.0, 0.0, 0.0, 1.0);
    }
)";
    }
    out += "    p.cond_code = bool2(false);\n    p.address_registers = int3(0);\n";
    out += jelly ? "    p.ExecJelly();\n" : "    p.ExecShader();\n";
    out += VertexOutputs([jelly_select](VSOutputAttributes::Semantic slot) {
        return fmt::format("p.{}({}u)", jelly_select ? "JellySemantic" : "Semantic",
                           static_cast<u32>(slot));
    });
    out += "}\n";
    return out;
}

std::string GenerateVertexShader(const Pica::ShaderSetup& setup, const PicaVSConfig& config,
                                 const ExtraVSConfig& extra) {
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
    const std::string program =
        GLSL::DecompileProgram(setup.GetProgramCode(), setup.GetSwizzleData(),
                               config.state.main_offset, get_input_reg, get_output_reg,
                               extra.sanitize_mul);
    if (program.empty()) {
        return "";
    }

    std::string out{Prelude};
    out += GlslCompat;

    // The vertex data, in the types the vertex formats give.
    out += "struct VertIn {\n";
    for (u32 i = 0; i < used_regs.size(); ++i) {
        if (!used_regs[i]) {
            continue;
        }
        const auto flags = extra.load_flags[i];
        const std::string_view type = True(flags & AttribLoadFlags::Sint)   ? "int4"
                                      : True(flags & AttribLoadFlags::Uint) ? "uint4"
                                                                            : "float4";
        out += fmt::format("    {} reg{} [[attribute({})]];\n", type, i, i);
    }
    out += "};\n\n";

    // The decompiler's globals become the members of a struct, its functions member functions.
    out += "struct Program {\n";
    out += "constant PicaUniforms* pica_uniforms;\n";
    out += "#define uniforms (*pica_uniforms)\n";
    for (u32 i = 0; i < used_regs.size(); ++i) {
        if (used_regs[i]) {
            out += fmt::format("vec4 vs_in_reg{};\n", i);
        }
    }
    for (u32 i = 0; i < config.state.num_outputs; ++i) {
        out += fmt::format("vec4 vs_out_attr{} = vec4(0.0, 0.0, 0.0, 1.0);\n", i);
    }
    out += AdaptProgram(program);
    out += "#undef uniforms\n};\n\n";

    const auto semantic_maps = config.state.gs_state.GetSemanticMaps();
    const auto semantic = [&](VSOutputAttributes::Semantic slot_semantic) -> std::string {
        const u32 slot = static_cast<u32>(slot_semantic);
        const u32 attrib = semantic_maps[slot].attribute_index;
        const u32 comp = semantic_maps[slot].component_index;
        if (attrib < config.state.gs_state.gs_output_attributes_count) {
            return fmt::format("p.vs_out_attr{}.{}", attrib, "xyzw"[comp]);
        }
        return "1.0";
    };
    out += fmt::format(
        "vertex VertOut vs_main(VertIn v [[stage_in]], constant VSData& vs [[buffer({})]], "
        "constant PicaUniforms& pica [[buffer({})]]) {{\n",
        Binding::VSUniforms, Binding::VSPicaUniforms);
    out += "    Program p;\n    p.pica_uniforms = &pica;\n";
    for (u32 i = 0; i < used_regs.size(); ++i) {
        if (!used_regs[i]) {
            continue;
        }
        out += fmt::format("    p.vs_in_reg{0} = vec4(v.reg{0});\n", i);
        if (True(extra.load_flags[i] & AttribLoadFlags::ZeroW)) {
            out += fmt::format("    p.vs_in_reg{}.w = 0.0;\n", i);
        }
    }
    out += "    p.exec_shader();\n";
    out += VertexOutputs(semantic);
    out += "}\n";
    return out;
}

} // namespace Pica::Shader::Generator::MSL
