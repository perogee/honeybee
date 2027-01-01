// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include <algorithm>
#include <array>
#include <bit>
#include <cstring>
#include "core/arm/dynarmic/arm_tick_counts.h"
#include "core/arm/nectar/nectar_routines.h"

namespace Core::Nectar {

namespace {

constexpr u32 FlagN = 1u << 31;
constexpr u32 FlagZ = 1u << 30;
constexpr u32 FlagC = 1u << 29;
constexpr u32 FlagV = 1u << 28;

u32 CompareFlags(u32 a, u32 b) {
    const u32 result = a - b;
    return (result & FlagN) | (result == 0 ? FlagZ : 0) | (a >= b ? FlagC : 0) |
           ((((a ^ b) & (a ^ result)) >> 31) != 0 ? FlagV : 0);
}

u32 High(u64 value) {
    return static_cast<u32>(value >> 32);
}

u32 HighProduct(u32 a, u32 b) {
    return High(u64{a} * b);
}

/// The high 64 bits of a 32x64-bit product.
u64 HighProduct(u32 a, u32 low, u32 high) {
    return HighProduct(a, low) + u64{a} * high;
}

/// The division's first guess at 1/x, by the 4 bits after the highest one.
constexpr std::array<u32, 16> Reciprocals{
    0xF0F0F0F0, 0xE38E38E3, 0xD79435E5, 0xCCCCCCCC, 0xC30C30C3, 0xBA2E8BA2, 0xB21642C8, 0xAAAAAAAA,
    0xA3D70A3D, 0x9D89D89D, 0x97B425ED, 0x92492492, 0x8D3DCB08, 0x88888888, 0x84210842, 0x80000000,
};

/// More than the division can take.
constexpr u64 MostDivisionTicks = 160;

} // namespace

bool IsDivision(const CodeReader& code, u32 pc) {
    constexpr u32 FirstWord = 0xE92D4070;  // STMDB SP!, {R4-R6, LR}
    constexpr u32 SecondWord = 0xE1A04003; // MOV R4, R3
    constexpr u32 CallOffset = 0x25C;      // To what handles a division by zero
    constexpr u64 Hash = 0xC437DE7062CEED36;
    if ((pc & 3) != 0 || !code.IsMapped(pc) || !code.IsMapped(pc + DivisionSize) ||
        code.Read32(pc) != FirstWord || code.Read32(pc + 4) != SecondWord) {
        return false;
    }
    u64 hash = 0xCBF29CE484222325;
    for (u32 offset = 0; offset < DivisionSize; offset += 4) {
        const u32 word = code.Read32(pc + offset);
        hash = (hash ^ (offset == CallOffset ? word >> 24 : word)) * 0x100000001B3;
    }
    return hash == Hash;
}

bool RunDivision(InterpreterState& state, u64& executed, u64 budget) {
    // The quotient goes to R1:R0 and the remainder to R3:R2. It's an estimate from a reciprocal
    // that is corrected up to twice. The remainders in between and the ticks depend on how far off
    // it was, so the steps have to be the same.
    u32 n_low = state.regs[0];
    u32 n_high = state.regs[1];
    const u32 d_low = state.regs[2];
    const u32 d_high = state.regs[3];
    const u32 stack = state.regs[13] - 16;
    u8* const page = state.page_pointers[stack >> NECTAR_PAGE_BITS];
    if (executed + MostDivisionTicks >= budget || (d_low | d_high) == 0 || !page ||
        (stack & NECTAR_PAGE_MASK) > NECTAR_PAGE_MASK - 15) {
        return false;
    }
    const u32 return_address = state.regs[14];
    const std::array<u32, 4> saved{state.regs[4], state.regs[5], state.regs[6], return_address};
    std::memcpy(page + (stack & NECTAR_PAGE_MASK), saved.data(), sizeof(saved));

    const auto finish = [&](u64 quotient, u32 r12, u32 lr, u32 flags, u32 ticks) {
        state.regs[0] = static_cast<u32>(quotient);
        state.regs[1] = High(quotient);
        state.regs[2] = n_low;
        state.regs[3] = n_high;
        state.regs[12] = r12;
        state.regs[14] = lr;
        state.regs[15] = return_address & ~1u;
        state.thumb_mode = (return_address & 1) != 0;
        state.lazy_flags.op = FlagOp::None;
        state.lazy_flags.nzcv = flags;
        executed += ticks;
        return true;
    };

    const u64 divisor = u64{d_high} << 32 | d_low;
    const u32 top = 63 - std::countl_zero(divisor);
    const u32 top_word = d_high != 0 ? d_high : d_low;
    // The bits after the highest one
    u32 estimate = static_cast<u32>(u64{top_word} << (std::countl_zero(top_word) + 1));
    const u64 dividend = u64{n_high} << 32 | n_low;
    const u32 n_top = static_cast<u32>(63 - std::countl_zero(dividend)); // -1 for 0
    const s32 difference = static_cast<s32>(n_top - top);
    if (difference < 0) {
        return finish(0, estimate, top, CompareFlags(n_top, top), 29);
    }

    if (difference <= 4) { // Bit by bit
        u64 rest = dividend;
        u64 shifted = divisor << difference;
        u64 quotient = 0;
        u64 trial = 0;
        for (s32 bit = difference; bit >= 0; --bit) {
            trial = rest - shifted;
            const bool fits = rest >= shifted;
            quotient = quotient << 1 | (fits ? 1 : 0);
            rest = fits ? trial : rest;
            shifted >>= 1;
        }
        n_low = static_cast<u32>(rest);
        n_high = High(rest);
        return finish(quotient, High(trial), static_cast<u32>(trial), FlagN, 44 + 10 * difference);
    }

    u32 ticks = top <= 36 ? 38 : 37;
    if (top >= 32 && top <= 36) {
        estimate |= d_low >> (top - 32);
    }
    estimate = Reciprocals[estimate >> 28];
    const u32 shift = top & 31;
    const auto refine = [&] {
        const u64 product =
            d_high == 0 ? u64{estimate} * d_low : HighProduct(estimate, d_low, d_high);
        estimate += HighProduct(estimate, High(0 - (product << (32 - shift))));
    };
    refine();
    refine();

    if (d_high == 0) {
        ticks += 32;
        if (n_high != 0) {
            refine();
            ticks += 15;
        }
        u64 quotient = HighProduct(estimate, n_low, n_high) >> shift;
        u64 rest = dividend - quotient * d_low;
        n_low = static_cast<u32>(rest);
        n_high = High(rest);
        ticks += 22;
        if (rest < d_low) {
            return finish(quotient, estimate, shift, CompareFlags(n_low, d_low), ticks + 3);
        }
        const u64 more = HighProduct(estimate, n_low, n_high) >> shift;
        const u64 taken = u64{static_cast<u32>(more)} * d_low;
        quotient += more;
        n_low -= static_cast<u32>(taken);
        n_high = 0;
        ticks += 1 + 22;
        if (n_low < d_low) {
            return finish(quotient, High(taken), static_cast<u32>(taken),
                          CompareFlags(n_low, d_low), ticks + 3);
        }
        quotient += 1;
        n_low -= d_low;
        bool fits = n_low >= d_low;
        quotient += fits ? 1 : 0;
        n_low = fits ? n_low - d_low : n_low;
        const u32 last = n_low - d_low;
        fits = n_low >= d_low;
        n_low = fits ? last : n_low;
        const u32 before = static_cast<u32>(quotient);
        quotient += fits ? 1 : 0;
        const u32 after = static_cast<u32>(quotient);
        const u32 flags = (after & FlagN) | (after == 0 ? FlagZ : 0) |
                          (after < before ? FlagC : 0) |
                          (((~before & after) >> 31) != 0 ? FlagV : 0);
        return finish(quotient, last, static_cast<u32>(taken), flags, ticks + 1 + 14);
    }

    ticks += 39;
    estimate -= 1;
    u32 quotient = High(HighProduct(estimate, n_low, n_high)) >> shift;
    u64 rest = dividend - quotient * divisor;
    const auto compare = [&] {
        n_low = static_cast<u32>(rest);
        n_high = High(rest);
        return n_high != d_high ? CompareFlags(n_high, d_high) : CompareFlags(n_low, d_low);
    };
    ticks += 19;
    if (const u32 flags = compare(); rest < divisor) {
        return finish(quotient, estimate, shift, flags, ticks + 3);
    }
    const u32 more = High(HighProduct(estimate, n_low, n_high)) >> shift;
    const u64 low_product = u64{more} * d_low;
    const u32 lr = more * d_high + High(low_product);
    quotient += more;
    rest -= more * divisor;
    ticks += 1 + 20;
    if (const u32 flags = compare(); rest < divisor) {
        return finish(quotient, High(low_product), lr, flags, ticks + 3);
    }
    const u32 flags = CompareFlags(n_low, d_low);
    rest -= divisor;
    compare();
    return finish(quotient + 1, High(low_product), lr, flags, ticks + 1 + 6);
}

std::optional<DecodedInst> MatchRandomFill(const CodeReader& code, u32 pc) {
    // x = (x ^ x >> 30) * multiplier + value++; base[index++] = x; until count is 0. Compilers
    // order it in several ways.
    constexpr u32 Length = 9;
    constexpr u32 Multiplier = 0x6C078965;
    if ((pc & 3) != 0 || !code.IsMapped(pc) || !code.IsMapped(pc + Length * 4)) {
        return std::nullopt;
    }
    const u32 branch = code.Read32(pc + (Length - 1) * 4);
    if (branch != (0x1A000000 | (static_cast<u32>(-s32{Length + 1}) & 0xFFFFFF))) { // BNE pc
        return std::nullopt;
    }
    constexpr u32 None = 16;
    u32 multiplier = None, mixed = None, address = None, state = None; // Registers
    u32 base = None, index = None, count = None, value = None, source = None;
    u32 offset = 0;
    u32 ticks = 1;
    std::array<u32, 2> increased{None, None};
    bool stored = false;
    for (u32 i = 0; i + 1 < Length; ++i) {
        const u32 at = pc + i * 4;
        const u32 word = code.Read32(at);
        const u32 rn = word >> 16 & 15;
        const u32 rd = word >> 12 & 15;
        const u32 rs = word >> 8 & 15;
        const u32 rm = word & 15;
        ticks += static_cast<u32>(Core::TicksForInstruction(false, word));
        if ((word & 0xFFFF0000) == 0xE59F0000) { // LDR multiplier, [PC, #...]
            const u32 literal = at + 8 + (word & 0xFFF);
            if (multiplier != None || !code.IsMapped(literal) ||
                code.Read32(literal) != Multiplier) {
                return std::nullopt;
            }
            multiplier = rd;
        } else if ((word & 0xFFF00FF0) == 0xE0200F20) { // EOR mixed, x, x, LSR #30
            if (mixed != None || state != None || rn != rm) {
                return std::nullopt;
            }
            mixed = rd;
            source = rn;
        } else if ((word & 0xFFF00FF0) == 0xE0800100) { // ADD address, base, index, LSL #2
            if (address != None || increased[0] == rm || increased[1] == rm) {
                return std::nullopt;
            }
            address = rd;
            base = rn;
            index = rm;
        } else if ((word & 0xFFF00FFF) == 0xE2500001) { // SUBS count, count, #1
            if (count != None || rn != rd) {
                return std::nullopt;
            }
            count = rd;
        } else if ((word & 0xFFF000F0) == 0xE0200090) { // MLA x, mixed, multiplier, value
            if (state != None || mixed == None || multiplier == None || rn != source ||
                !((rm == mixed && rs == multiplier) || (rs == mixed && rm == multiplier)) ||
                increased[0] == rd || increased[1] == rd) {
                return std::nullopt;
            }
            state = rn;
            value = rd;
        } else if ((word & 0xFFF00FFF) == 0xE2800001) { // ADD index/value, index/value, #1
            if (rn != rd || increased[1] != None) {
                return std::nullopt;
            }
            increased[increased[0] == None ? 0 : 1] = rd;
        } else if ((word & 0xFFF00000) == 0xE5800000) { // STR x, [address, #...]
            if (stored || state == None || address == None || rn != address || rd != state) {
                return std::nullopt;
            }
            stored = true;
            offset = word & 0xFFF;
        } else {
            return std::nullopt;
        }
    }
    // Eight instructions of eight kinds (two of one), so that each was there. Each register has
    // one purpose, but x may be mixed in place.
    u32 used = 0;
    for (const u32 reg : {multiplier, address, state, base, index, count, value, 15u}) {
        if (reg == None || (used & 1u << reg) != 0) {
            return std::nullopt;
        }
        used |= 1u << reg;
    }
    if (!stored || (mixed != state && (used & 1u << mixed) != 0) ||
        !((increased[0] == index && increased[1] == value) ||
          (increased[0] == value && increased[1] == index))) {
        return std::nullopt;
    }

    DecodedInst out;
    std::memset(&out, 0, sizeof(out));
    out.opcode = Opcode::TFillRandom;
    out.cond = 0xE;
    out.rd = static_cast<u8>(state);
    out.fill = {static_cast<u8>(base),
                static_cast<u8>(index),
                static_cast<u8>(count),
                static_cast<u8>(value),
                static_cast<u16>(offset),
                static_cast<u16>(ticks),
                Multiplier};
    return out;
}

void RunRandomFill(InterpreterState& state, const DecodedInst& inst, u64& executed, u64 budget) {
    const auto& fill = inst.fill;
    if (executed >= budget) {
        return;
    }
    const u32 address = state.regs[fill.base] + state.regs[fill.index] * 4 + fill.offset;
    u8* const page = state.page_pointers[address >> NECTAR_PAGE_BITS];
    if (!page || (address & 3) != 0) {
        return;
    }
    const u32 in_page = address & NECTAR_PAGE_MASK;
    // The last iteration is left to the game's code, which also sets what is only used inside one.
    const u64 iterations =
        std::min<u64>({state.regs[fill.count] - 1u, (budget - executed - 1) / fill.ticks,
                       (NECTAR_PAGE_MASK + 1 - in_page) / 4});
    u32 x = state.regs[inst.rd];
    u32 value = state.regs[fill.value];
    for (u64 i = 0; i < iterations; ++i) {
        x = (x ^ x >> 30) * fill.multiplier + value++;
        std::memcpy(page + in_page + i * 4, &x, sizeof(x));
    }
    state.regs[inst.rd] = x;
    state.regs[fill.value] = value;
    state.regs[fill.index] += static_cast<u32>(iterations);
    state.regs[fill.count] -= static_cast<u32>(iterations);
    executed += iterations * fill.ticks;
}

} // namespace Core::Nectar
