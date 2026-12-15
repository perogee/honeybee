// Copyright 2026 Honeybee Emulator Project
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#pragma once

#include <cstring>
#include "common/common_types.h"
#include "core/arm/fastinterp/fastinterp_types.h"
#include "core/memory.h"

namespace Core::FastInterp {

/**
 * Reads guest code: directly through the page table, or through the memory system for pages the
 * table doesn't map.
 */
struct CodeReader {
    u8* const* pages;
    Memory::MemorySystem* memory;

    u16 Read16(u32 addr) const {
        return Read<u16>(addr);
    }
    u32 Read32(u32 addr) const {
        return Read<u32>(addr);
    }
    bool IsMapped(u32 addr) const {
        return pages[addr >> FASTINTERP_PAGE_BITS] != nullptr;
    }

private:
    template <typename T>
    T Read(u32 addr) const {
        const u8* page = pages[addr >> FASTINTERP_PAGE_BITS];
        if (page && (addr & FASTINTERP_PAGE_MASK) <= (1u << FASTINTERP_PAGE_BITS) - sizeof(T)) {
            T value;
            std::memcpy(&value, page + (addr & FASTINTERP_PAGE_MASK), sizeof(T));
            return value;
        }
        return sizeof(T) == 2 ? static_cast<T>(memory->Read16(addr))
                              : static_cast<T>(memory->Read32(addr));
    }
};

/// Decodes guest code into basic blocks. Independent of any CPU state but the instruction set.
class BlockDecoder {
public:
    BlockDecoder(CodeReader code_, bool thumb_mode_, FusionStats& stats_)
        : code{code_}, thumb_mode{thumb_mode_}, stats{stats_} {}

    /// Decode a basic block into a pre-allocated block
    void DecodeBlockInto(BasicBlock* block, u32 pc);

    /// Decode a single ARM instruction
    void DecodeARM(u32 inst, u32 pc, DecodedInst& out);

    /// Decode a single Thumb instruction (16-bit)
    void DecodeThumb16(u16 inst, u32 pc, DecodedInst& out);

    /// Decode a single Thumb-2 instruction (32-bit)
    void DecodeThumb32(u32 inst, u32 pc, DecodedInst& out);

    /**
     * True when the decoded instruction's handler reads regs[15] as a
     * source operand (writes and read-back-after-write don't count)
     */
    static bool ReadsPcAsSource(const DecodedInst& inst);

    /**
     * Fold PC-source operands into decode-time constants where possible
     * (pipeline_pc = pc+8 ARM, pc+4 Thumb). May rewrite the opcode entirely
     * (e.g. ADD Rd, PC, #imm -> Mov #computed; LDR literal -> LdrLit).
     */
    static void FoldPcSources(DecodedInst& inst, u32 pipeline_pc);

private:
    /**
     * Fuse the just-decoded compare/test at pc with a following conditional
     * branch (ARM also fuses ADD+CMP+Bcc). On success, rewrites inst into a
     * fused opcode consuming both instructions and ending the block.
     */
    bool TryFuseArm(DecodedInst& inst, u32 pc);
    bool TryFuseThumb(DecodedInst& inst, u32 pc);

    CodeReader code;
    bool thumb_mode;
    FusionStats& stats;
};

// Condition flag liveness (NZCV as a bit mask).
constexpr u8 FLAG_N = 1;
constexpr u8 FLAG_Z = 2;
constexpr u8 FLAG_C = 4;
constexpr u8 FLAG_V = 8;
constexpr u8 FLAG_NZ = FLAG_N | FLAG_Z;
constexpr u8 FLAG_NZC = FLAG_N | FLAG_Z | FLAG_C;
constexpr u8 FLAG_NZCV = FLAG_N | FLAG_Z | FLAG_C | FLAG_V;

struct FlagEffects {
    u8 writes;    // Flags this instruction sets
    u8 reads;     // Flags this instruction consumes (beyond its condition code)
    bool barrier; // Unknown flag behavior: treat all flags as live
};

u8 CondReadMask(u8 cond);
FlagEffects ClassifyFlagEffects(const DecodedInst& inst);
/**
 * Whether the instruction writes any CPSR flag (including Q and GE), where the JIT ends a block
 * that started with a conditional instruction.
 */
bool WritesCpsr(const DecodedInst& inst);
/// Rewrites a flag-setting instruction to its non-flag-setting equivalent.
bool TryDowngrade(DecodedInst& inst);

} // namespace Core::FastInterp
