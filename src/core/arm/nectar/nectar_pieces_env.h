// Copyright 2026 Honeybee Emulator Project
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#pragma once

// What the code that tools/nectar/make_pieces.py generates is written in terms of. Only for
// the generated files and nectar_pieces.cpp: it defines macros with very general names.
//
// Every handler and piece is a function that ends with a tail call to the next one. What nearly all
// of them need is in their arguments, so it stays in registers however many there are. They avoid
// calls on their fast path, which would make them save those registers: H_<name> leaves a handler's
// slow path to S_<name>, the same handler with all of its code.

#include <algorithm>
#include <bit>
#include <cmath>
#include <cstring>
#include "common/arch.h"
#include "common/atomic_ops.h"
#include "common/logging/log.h"
#include "core/arm/nectar/nectar.h"
#include "core/arm/nectar/nectar_fpu.h"
#include "core/arm/nectar/nectar_routines.h"
#include "core/core.h"
#include "core/core_timing.h"
#include "core/hle/kernel/svc.h"
#include "core/memory.h"

#if HONEYBEE_ARCH(x86_64)
#define FI_ABI __attribute__((sysv_abi)) // Windows only passes four arguments in registers.
#else
#define FI_ABI
#endif
#ifdef __clang__
#define FI_MUSTTAIL [[clang::musttail]]
#else
#define FI_MUSTTAIL [[gnu::musttail]]
#endif

#define FI_PARAMETERS                                                                              \
    [[maybe_unused]] ARM_Nectar *const self, const DecodedInst *inst, u64 executed,            \
        [[maybe_unused]] const u64 budget, [[maybe_unused]] u8 **const local_page_ptrs,            \
        Trace *trace
#define FI_ARGUMENTS self, inst, executed, budget, local_page_ptrs, trace

namespace Core::Nectar {

#ifdef __aarch64__
#include "core/arm/nectar/nectar_arm64.inc"
#endif

using TraceHandler = u64(FI_ABI*)(FI_PARAMETERS);
/// By opcode; pieces come after the last one.
extern const TraceHandler trace_handlers[];

struct TraceHandlers {
    /// Finds the trace for the current PC, after an exit that isn't linked to it.
    static u64 FI_ABI Enter(FI_PARAMETERS);
    /// Likewise if there isn't one yet
    static u64 FI_ABI EnterNew(FI_PARAMETERS);

    // Like the lambdas in nectar_env.inc.
    [[gnu::always_inline]] static u32 Operand2(ARM_Nectar* self, const DecodedInst* inst,
                                               bool& carry) {
        if (inst->dp.rm == 0xFF) {
            if (inst->dp.flags & 1) {
                carry = ((inst->dp.imm >> 31) ^ (inst->dp.flags >> 1)) & 1;
            }
            return inst->dp.imm;
        }
        const u32 value = self->state_.regs[inst->dp.rm];
        if (inst->dp.rs != 0xFF) {
            return self->ShiftReg(value, inst->dp.shift_type,
                                  static_cast<u8>(self->state_.regs[inst->dp.rs]), carry);
        }
        return self->ShiftImm(value, inst->dp.shift_type, inst->dp.shift_imm, carry);
    }
    [[gnu::always_inline]] static u32 Operand2Fast(ARM_Nectar* self, const DecodedInst* inst) {
        if (inst->dp.rm == 0xFF) {
            return inst->dp.imm;
        }
        const u32 value = self->state_.regs[inst->dp.rm];
        const u8 amount = inst->dp.rs != 0xFF ? static_cast<u8>(self->state_.regs[inst->dp.rs])
                                              : inst->dp.shift_imm;
        // An immediate amount of 0 means something else, except for LSL.
        if (amount == 0 && (inst->dp.rs != 0xFF || inst->dp.shift_type == ShiftType::LSL)) {
            return value;
        }
        return self->ShiftNoCarry(value, inst->dp.shift_type, amount);
    }

#include "core/arm/nectar/pieces/handlers.inc"
};

#define FI_TAIL(function) FI_MUSTTAIL return function(FI_ARGUMENTS)
#define FI_DISPATCH() FI_TAIL(trace_handlers[static_cast<std::size_t>(inst->opcode)])
#define FI_NEXT()                                                                                  \
    do {                                                                                           \
        ++inst;                                                                                    \
        FI_DISPATCH();                                                                             \
    } while (0)
#define FI_DONE()                                                                                  \
    do {                                                                                           \
        state_.regs[15] = local_pc;                                                                \
        return executed;                                                                           \
    } while (0)
#define FI_CHAIN_INDIRECT()                                                                        \
    do {                                                                                           \
        Trace::Link& exit = trace->links[inst->link];                                              \
        if (__builtin_expect(exit.key == (local_pc | static_cast<u32>(state_.thumb_mode)), 1)) {   \
            self->last_link_ = &exit;                                                              \
            trace = exit.target;                                                                   \
            inst = trace->Ops();                                                                   \
            FI_DISPATCH();                                                                         \
        }                                                                                          \
        state_.regs[15] = local_pc;                                                                \
        self->last_link_ = &exit;                                                                  \
        FI_TAIL(TraceHandlers::Enter);                                                             \
    } while (0)
#define FI_CHAIN()                                                                                 \
    do {                                                                                           \
        if (__builtin_expect(executed >= budget, 0)) {                                             \
            FI_DONE();                                                                             \
        }                                                                                          \
        FI_CHAIN_INDIRECT();                                                                       \
    } while (0)

// Memory accesses in expressions: _FAST leaves the handler for its slow version, Call doesn't.
#define FI_READ_FAST(type, slow, addr) FI_READ(type, addr, slow)
#define FI_WRITE_FAST(type, slow, addr, value) FI_WRITE(type, addr, value, slow)
#define FI_READ(type, addr, slow)                                                                  \
    ({                                                                                             \
        const u32 read_addr = (addr);                                                              \
        const u8* const read_page = local_page_ptrs[read_addr >> NECTAR_PAGE_BITS];            \
        type read_value;                                                                           \
        if (__builtin_expect(read_page != nullptr, 1)) {                                           \
            std::memcpy(&read_value, &read_page[read_addr & NECTAR_PAGE_MASK], sizeof(type));  \
        } else {                                                                                   \
            slow;                                                                                  \
        }                                                                                          \
        read_value;                                                                                \
    })
#define FI_WRITE(type, addr, value, slow)                                                          \
    ({                                                                                             \
        const u32 write_addr = (addr);                                                             \
        const type write_value = (value);                                                          \
        u8* const write_page = local_page_ptrs[write_addr >> NECTAR_PAGE_BITS];                \
        if (__builtin_expect(write_page != nullptr, 1)) {                                          \
            std::memcpy(&write_page[write_addr & NECTAR_PAGE_MASK], &write_value,              \
                        sizeof(type));                                                             \
        } else {                                                                                   \
            slow;                                                                                  \
        }                                                                                          \
    })
#define CallRead8(addr) FI_READ(u8, addr, read_value = memory_.Read8(read_addr))
#define CallRead16(addr) FI_READ(u16, addr, read_value = memory_.Read16(read_addr))
#define CallRead32(addr) FI_READ(u32, addr, read_value = memory_.Read32(read_addr))
#define CallWrite8(addr, value) FI_WRITE(u8, addr, value, memory_.Write8(write_addr, write_value))
#define CallWrite16(addr, value)                                                                   \
    FI_WRITE(u16, addr, value, memory_.Write16(write_addr, write_value))
#define CallWrite32(addr, value)                                                                   \
    FI_WRITE(u32, addr, value, memory_.Write32(write_addr, write_value))

#define GetOp2(carry) TraceHandlers::Operand2(self, inst, carry)
#define GetOp2Fast() TraceHandlers::Operand2Fast(self, inst)

// The members that handlers use.
#define state_ self->state_
#define memory_ self->memory_
#define timer self->timer
#define svc_context_ self->svc_context_
#define exclusive_ self->exclusive_
#define host_fp_mode_ self->host_fp_mode_
#define invalid_instruction_ self->invalid_instruction_
#define returned_from_svc_ self->returned_from_svc_
#define marked_ticks self->marked_ticks_
#define last_link self->last_link_
#define CheckCondition self->CheckCondition
#define ShiftNoCarry self->ShiftNoCarry
#define ExecuteVectorVfp self->ExecuteVectorVfp
#define FindTrace self->FindTrace
#define BuildHotTrace self->BuildHotTrace
#define CarefulTrace self->CarefulTrace

} // namespace Core::Nectar
