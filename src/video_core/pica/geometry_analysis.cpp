// Copyright 2026 Honeybee Emulator Project
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include <algorithm>
#include <utility>
#include "video_core/pica/geometry_analysis.h"

namespace Pica {

namespace {

constexpr u32 MaxSteps = 20000;
constexpr u32 MaxDepth = 16;

/**
 * Everything here is "written by this run on every path so far". Components are masks with x in
 * bit 3, like the destination masks of the swizzle patterns.
 */
struct State {
    std::array<u8, 16> temporaries{};
    /**
     * [0] is the bank being written now, [1] the one that takes over after the next EMIT. Which
     * of the two banks that really is doesn't matter for the analysis.
     */
    std::array<std::array<u8, 16>, 2> outputs{};
    std::array<bool, 3> vertices{}; ///< Primitive buffer entries filled by this run
    u8 address_registers{};         ///< Bits 0-1: a0.x, a0.y; bit 2: aL
    bool condition_code{};
    bool emit_configured{};
    u8 vertex_id{};
    bool primitive_emit{};
    bool ended{}; ///< END was reached
    u32 triangles{};

    void Merge(const State& other) {
        if (other.ended) {
            triangles = std::max(triangles, other.triangles);
            return;
        }
        if (ended) {
            const u32 count = std::max(triangles, other.triangles);
            *this = other;
            triangles = count;
            return;
        }
        // After branches with different settings, the next EMIT needs a SETEMIT first.
        emit_configured = emit_configured && other.emit_configured &&
                          vertex_id == other.vertex_id && primitive_emit == other.primitive_emit;
        for (u32 i = 0; i < 16; ++i) {
            temporaries[i] &= other.temporaries[i];
            outputs[0][i] &= other.outputs[0][i];
            outputs[1][i] &= other.outputs[1][i];
        }
        for (u32 i = 0; i < 3; ++i) {
            vertices[i] = vertices[i] && other.vertices[i];
        }
        address_registers &= other.address_registers;
        condition_code = condition_code && other.condition_code;
        triangles = std::max(triangles, other.triangles);
    }
};

class Analyzer {
public:
    explicit Analyzer(const GeometryAnalysisInput& input) : in{input} {}

    GeometryAnalysis Run() {
        State state{};
        Walk(state, in.entry_point, static_cast<u32>(in.program.size()), 0);
        if (!problem && !state.ended) {
            problem = "no end";
        }
        return {problem, state.triangles};
    }

private:
    void Fail(const char* why) {
        if (!problem) {
            problem = why;
        }
    }

    /**
     * Checks one source operand. `needed` is the set of destination components it feeds, before
     * swizzling.
     */
    void Read(const State& state, u32 reg, u32 address_index, u32 selector, u8 needed) {
        if (reg >= 0x20) { // Uniforms
            if (address_index != 0 && !((state.address_registers >> (address_index - 1)) & 1)) {
                Fail("reads an address register from an earlier run");
            }
            return;
        }
        u8 components = 0;
        for (u32 i = 0; i < 4; ++i) {
            if (needed & (8 >> i)) {
                components |= 8 >> ((selector >> (6 - i * 2)) & 3);
            }
        }
        if (reg >= 0x10 && (components & ~state.temporaries[reg - 0x10])) {
            Fail("reads a temporary register from an earlier run");
        }
    }

    void Write(State& state, u32 dest, u8 mask) {
        if (dest < 0x10) {
            state.outputs[0][dest] |= mask;
        } else {
            state.temporaries[dest - 0x10] |= mask;
        }
    }

    void Arithmetic(State& state, u32 instr) {
        const u32 opcode = instr >> 26;
        if (opcode >= 0x30) { // MAD, MADI
            const bool inverted = opcode < 0x38;
            const u32 swizzle = in.swizzle[instr & 0x1F];
            const u32 address_index = (instr >> 22) & 3;
            const u8 mask = swizzle & 0xF;
            Read(state, (instr >> 17) & 0x1F, 0, (swizzle >> 5) & 0xFF, mask);
            Read(state, inverted ? (instr >> 12) & 0x1F : (instr >> 10) & 0x7F,
                 inverted ? 0 : address_index, (swizzle >> 14) & 0xFF, mask);
            Read(state, inverted ? (instr >> 5) & 0x7F : (instr >> 5) & 0x1F,
                 inverted ? address_index : 0, (swizzle >> 23) & 0xFF, mask);
            Write(state, (instr >> 24) & 0x1F, mask);
            return;
        }

        const u32 swizzle = in.swizzle[instr & 0x7F];
        const bool inverted = opcode >= 0x18 && opcode < 0x20;
        const u32 address_index = (instr >> 19) & 3;
        const u32 src1 = inverted ? (instr >> 14) & 0x1F : (instr >> 12) & 0x7F;
        const u32 src2 = inverted ? (instr >> 7) & 0x7F : (instr >> 7) & 0x1F;
        const u8 mask = swizzle & 0xF;
        u8 needed1 = mask;
        u8 needed2 = mask;
        switch (opcode) {
        case 0x00: // ADD
        case 0x08: // MUL
        case 0x09: // SGE
        case 0x0A: // SLT
        case 0x0C: // MAX
        case 0x0D: // MIN
        case 0x1A: // SGEI
        case 0x1B: // SLTI
            break;
        case 0x01: // DP3
            needed1 = needed2 = 0xE;
            break;
        case 0x02: // DP4
            needed1 = needed2 = 0xF;
            break;
        case 0x03: // DPH
        case 0x18: // DPHI
            needed1 = 0xE;
            needed2 = 0xF;
            break;
        case 0x05: // EX2
        case 0x06: // LG2
        case 0x0E: // RCP
        case 0x0F: // RSQ
            needed1 = 8;
            needed2 = 0;
            break;
        case 0x0B: // FLR
        case 0x13: // MOV
            needed2 = 0;
            break;
        case 0x12: // MOVA
            Read(state, src1, address_index, (swizzle >> 5) & 0xFF, mask & 0xC);
            state.address_registers |= ((mask >> 3) & 1) | ((mask >> 1) & 2);
            return;
        case 0x2E: // CMP
        case 0x2F:
            Read(state, src1, address_index, (swizzle >> 5) & 0xFF, 0xC);
            Read(state, src2, 0, (swizzle >> 14) & 0xFF, 0xC);
            state.condition_code = true;
            return;
        default:
            Fail("instruction the GPU interpreter doesn't have");
            return;
        }
        if (needed1) {
            Read(state, src1, inverted ? 0 : address_index, (swizzle >> 5) & 0xFF, needed1);
        }
        if (needed2) {
            Read(state, src2, inverted ? address_index : 0, (swizzle >> 14) & 0xFF, needed2);
        }
        Write(state, (instr >> 21) & 0x1F, mask);
    }

    bool BoolUniform(u32 instr) const {
        return ((in.bool_uniforms >> ((instr >> 22) & 0xF)) & 1) != 0;
    }

    void NeedCondition(const State& state) {
        if (!state.condition_code) {
            Fail("uses a comparison from an earlier run");
        }
    }

    /// Runs [pc, end) and leaves the state after it.
    void Walk(State& state, u32 pc, u32 end, u32 depth) {
        if (depth > MaxDepth) {
            Fail("nested too deeply");
        }
        while (pc < end && !state.ended && !problem) {
            if (++steps > MaxSteps || pc >= in.program.size()) {
                Fail("too long to follow");
                return;
            }
            const u32 instr = in.program[pc];
            const u32 opcode = instr >> 26;
            const u32 count = instr & 0xFF;
            const u32 target = (instr >> 10) & 0xFFF;
            switch (opcode) {
            case 0x21: // NOP
                break;
            case 0x22: // END
                state.ended = true;
                return;
            case 0x24: // CALL
                Walk(state, target, target + count, depth + 1);
                break;
            case 0x26: // CALLU
                if (BoolUniform(instr)) {
                    Walk(state, target, target + count, depth + 1);
                }
                break;
            case 0x25: { // CALLC
                NeedCondition(state);
                State called = state;
                Walk(called, target, target + count, depth + 1);
                state.Merge(called);
                break;
            }
            case 0x27: // IFU
                if (BoolUniform(instr)) {
                    Walk(state, pc + 1, target, depth + 1);
                } else {
                    Walk(state, target, target + count, depth + 1);
                }
                pc = target + count;
                continue;
            case 0x28: { // IFC
                NeedCondition(state);
                State otherwise = state;
                Walk(state, pc + 1, target, depth + 1);
                Walk(otherwise, target, target + count, depth + 1);
                state.Merge(otherwise);
                pc = target + count;
                continue;
            }
            case 0x29: { // LOOP
                const u32 iterations = in.loop_counts[(instr >> 22) & 3] + 1;
                state.address_registers |= 4;
                for (u32 i = 0; i < iterations && !state.ended && !problem; ++i) {
                    Walk(state, pc + 1, target + 1, depth + 1);
                }
                pc = target + 1;
                continue;
            }
            case 0x2D: // JMPU
                if (BoolUniform(instr) == ((count & 1) == 0)) {
                    if (target <= pc || target > end) {
                        Fail("jumps out of its block");
                        return;
                    }
                    pc = target;
                    continue;
                }
                break;
            case 0x2C: { // JMPC
                NeedCondition(state);
                if (target <= pc || target > end) {
                    Fail("jumps out of its block");
                    return;
                }
                State skipped = state;
                Walk(state, pc + 1, target, depth + 1);
                state.Merge(skipped);
                pc = target;
                continue;
            }
            case 0x20: // BREAK
            case 0x23: // BREAKC
                Fail("leaves a loop early");
                return;
            case 0x2A: // EMIT
                Emit(state);
                break;
            case 0x2B: // SETEMIT
                state.emit_configured = true;
                state.primitive_emit = ((instr >> 23) & 1) != 0;
                state.vertex_id = (instr >> 24) & 3;
                break;
            default:
                Arithmetic(state, instr);
                break;
            }
            ++pc;
        }
    }

    void Emit(State& state) {
        if (!state.emit_configured || state.vertex_id > 2) {
            Fail("emits without saying which vertex");
            return;
        }
        for (u32 reg = 0; reg < 16; ++reg) {
            if (in.used_outputs[reg] & ~state.outputs[0][reg]) {
                Fail("emits an output register from an earlier run");
                return;
            }
        }
        state.vertices[state.vertex_id] = true;
        if (state.primitive_emit) {
            if (!state.vertices[0] || !state.vertices[1] || !state.vertices[2]) {
                Fail("emits a vertex from an earlier run");
                return;
            }
            ++state.triangles;
        }
        std::swap(state.outputs[0], state.outputs[1]);
    }

    const GeometryAnalysisInput& in;
    const char* problem{};
    u32 steps{};
};

} // Anonymous namespace

GeometryAnalysis AnalyzeGeometryShader(const GeometryAnalysisInput& input) {
    return Analyzer{input}.Run();
}

} // namespace Pica
