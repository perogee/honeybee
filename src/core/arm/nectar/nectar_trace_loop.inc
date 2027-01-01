// Copyright 2026 Honeybee Emulator Project
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

// The body of ExecuteTrace: `Lean`, `trace` and `budget` are in scope.

// Must match Opcode order (the static_assert below checks the count)
#define HANDLER(name) &&handle_##name
#define TRACE_HANDLER(name) HANDLER(name),
    static const void* const dispatch_table[] = {
#include "core/arm/nectar/nectar_dispatch.inc"
        NECTAR_TRACE_OPCODES(TRACE_HANDLER)
    };
#undef TRACE_HANDLER
#undef HANDLER
    static_assert(sizeof(dispatch_table) / sizeof(dispatch_table[0]) ==
                      static_cast<size_t>(Opcode::OpcodeCount),
                  "Dispatch table size mismatch");

    const DecodedInst* inst = trace->Ops();
    u64 executed = 0;
    u32 marked_ticks = 0; // TMark
    // The link execution came through, to repair it if it leads to a replaced trace.
    Trace::Link* last_link = nullptr;
    // Lean traces only set this where execution can leave them (and before TPcSync users).
    u32 local_pc = state_.regs[15];

#define GET_PC() local_pc
#define SET_PC(val) (local_pc = (val))
#define SYNC_PC() (state_.regs[15] = local_pc)
#define CURRENT_KEY() (local_pc | static_cast<u32>(state_.thumb_mode))

// No bounds check: every trace ends with an instruction that leaves it.
#define DISPATCH_ANY()                                                                             \
    do {                                                                                           \
        ++inst;                                                                                    \
        goto* dispatch_table[static_cast<size_t>(inst->opcode)];                                   \
    } while (0)
// DISPATCH is for the instruction after this one only: in a piece, that's known. SLOW_PATH marks
// where a handler that hasn't changed anything yet gives up on its fast path. make_pieces.py puts
// its own code in place of the markers.
#ifdef NECTAR_EXPAND_HANDLERS
#define DISPATCH() NECTAR_NEXT
#define SLOW_PATH() NECTAR_SLOW
#else
#define DISPATCH() DISPATCH_ANY()
#define SLOW_PATH()
#endif

#define ADVANCE_PC(size)                                                                           \
    do {                                                                                           \
        if constexpr (!Lean) {                                                                     \
            local_pc += (size);                                                                    \
        }                                                                                          \
    } while (0)

#define CHECK_COND()                                                                               \
    do {                                                                                           \
        if constexpr (!Lean) {                                                                     \
            if (inst->cond != 0xE && !CheckCondition(inst->cond & 0xF)) {                          \
                executed += 1;                                                                     \
                ADVANCE_PC(inst->inst_size);                                                       \
                if ((inst->cond & LAST_SKIPPED) && executed >= budget) {                           \
                    goto done;                                                                     \
                }                                                                                  \
                DISPATCH();                                                                        \
            }                                                                                      \
        }                                                                                          \
    } while (0)

#define ADVANCE_AND_DISPATCH()                                                                     \
    do {                                                                                           \
        if constexpr (!Lean) {                                                                     \
            executed += inst->ticks;                                                               \
            ADVANCE_PC(inst->inst_size);                                                           \
        }                                                                                          \
        DISPATCH();                                                                                \
    } while (0)

#define ADVANCE2_AND_DISPATCH()                                                                    \
    do {                                                                                           \
        if constexpr (!Lean) {                                                                     \
            executed += inst->ticks;                                                               \
            ADVANCE_PC(2);                                                                         \
        }                                                                                          \
        DISPATCH();                                                                                \
    } while (0)

// Continues at the start of another trace for the current PC.
#define ENTER_TRACE(next_trace)                                                                    \
    do {                                                                                           \
        trace = (next_trace);                                                                      \
        if (__builtin_expect(trace == nullptr, 0)) {                                               \
            goto done;                                                                             \
        }                                                                                          \
        if (last_link) {                                                                           \
            last_link->Set(*trace);                                                                \
        }                                                                                          \
        inst = trace->Ops();                                                                       \
        goto* dispatch_table[static_cast<size_t>(inst->opcode)];                                   \
    } while (0)

#include "core/arm/nectar/nectar_env.inc"

    goto* dispatch_table[static_cast<size_t>(inst->opcode)];

    // clang-format off: arm_alu.inc defines ALU_DISPATCH for arm_alu_s.inc,
    // so these are not sortable
#include "handlers/special.inc"
#include "handlers/arm_alu.inc"
#include "handlers/arm_alu_s.inc"
#include "handlers/arm_multiply.inc"
#include "handlers/arm_loadstore.inc"
#include "handlers/arm_branch.inc"
#include "handlers/arm_misc.inc"
#include "handlers/arm_vfp.inc"
#include "handlers/thumb16.inc"
#include "handlers/thumb32.inc"
#include "handlers/fused.inc"
#include "handlers/trace.inc"
    // clang-format on

chain:
    // The instruction at `inst` left the trace for local_pc.
    if (__builtin_expect(executed >= budget, 0)) {
        goto done;
    }

chain_indirect:
    // Likewise, where the JIT doesn't check the cycle count.
    {
        Trace::Link& link = trace->links[inst->link];
        const u32 key = CURRENT_KEY();
        if (__builtin_expect(link.key == key, 1)) {
            last_link = &link;
            trace = link.target;
            inst = trace->Ops();
            goto* dispatch_table[static_cast<size_t>(inst->opcode)];
        }
        last_link = link.passes >= Trace::Link::EnoughPasses ? &link : nullptr;
        link.passes += last_link == nullptr;
        ENTER_TRACE(FindTrace(key));
    }

done:
    SYNC_PC();

#undef GET_PC
#undef SET_PC
#undef SYNC_PC
#undef CURRENT_KEY
#undef DISPATCH
#undef DISPATCH_ANY
#undef SLOW_PATH
#undef ADVANCE_PC
#undef CHECK_COND
#undef ADVANCE_AND_DISPATCH
#undef ADVANCE2_AND_DISPATCH
#undef ENTER_TRACE
#undef MEM_READ8
#undef MEM_READ16
#undef MEM_READ32
#undef MEM_WRITE8
#undef MEM_WRITE16
#undef MEM_WRITE32

    return executed;
