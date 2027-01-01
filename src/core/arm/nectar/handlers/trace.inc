// Copyright 2026 Honeybee Emulator Project
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

// Handlers of the trace engine's own opcodes (nectar_trace_ops.h). Included in ExecuteTrace
// only, next to the handlers it shares with ExecuteBlock.

// ----------------------------------------------------------------------------
// Control
// ----------------------------------------------------------------------------

// Continues inside the trace where a basic block would end: leaves if the tick budget is used up,
// at the same instruction as if the blocks were separate.
#define SEAM_DISPATCH(target)                                                                      \
    do {                                                                                           \
        if constexpr (!Lean) {                                                                     \
            SET_PC(target);                                                                        \
        }                                                                                          \
        if (__builtin_expect(executed >= budget, 0)) {                                             \
            SET_PC(target);                                                                        \
            goto done;                                                                              \
        }                                                                                          \
        DISPATCH();                                                                                \
    } while (0)

// Ticks of handlers that don't always leave: in lean traces, if they don't, the next one that does
// has them.
#define LEAVING()                                                                                  \
    do {                                                                                           \
        if constexpr (Lean) {                                                                      \
            executed += inst->ticks;                                                               \
        }                                                                                          \
    } while (0)

handle_TEnd:
    executed += inst->ticks;
    SET_PC(inst->imm32);
    goto chain;

// Where the JIT doesn't check the cycle count between blocks.
handle_TEndFast:
    executed += inst->ticks;
    SET_PC(inst->imm32);
    goto chain_indirect;

handle_TSeam:
    executed += inst->ticks;
    SEAM_DISPATCH(inst->imm32);

handle_TSeamBl:
    state_.regs[14] = inst->branch.lr;
    executed += inst->ticks;
    SEAM_DISPATCH(inst->branch.target);

handle_TSeamBlx:
    state_.regs[14] = inst->branch.lr;
    state_.thumb_mode = inst->branch.rm != 0;
    executed += inst->ticks;
    SEAM_DISPATCH(inst->branch.target);

// BX LR where the trace went into the call: continues after it if LR is still what it was.
handle_TRet: {
    const u32 target = state_.regs[14];
    state_.thumb_mode = (target & 1) != 0;
    if constexpr (!Lean) {
        executed += inst->ticks;
        SET_PC(target & ~1u);
    }
    if (__builtin_expect(target == inst->branch.target, 1)) {
        DISPATCH();
    }
    LEAVING();
    SET_PC(target & ~1u);
    goto chain_indirect;
}

handle_TPcSync:
    executed += inst->ticks;
    SET_PC(inst->imm32);
    DISPATCH();

// Like the JIT: the ticks of the block that the SVC ends are charged after it, and execution goes
// on (with whatever thread the SVC switched to) up to the next check even if time is up.
handle_TSwi: {
    CHECK_COND();
    executed += inst->ticks;
    const u64 late_ticks = std::min<u64>(executed, inst->svc.late_ticks + marked_ticks);
    state_.regs[15] = inst->svc.next_pc;
    timer->AddTicks(executed - late_ticks);
    Fpu::SetHostMode(host_fp_mode_);
    svc_context_->CallSVC(inst->svc.number);
    Fpu::SetHostMode(Fpu::GuestMode(state_.fpscr));
    executed = late_ticks;
    local_pc = state_.regs[15];
    returned_from_svc_ = true;
    goto done;
}

// Precedes conditional instructions that are in the same JIT block as a later SVC if they run, but
// in an earlier one if they're skipped.
handle_TMark:
    marked_ticks = CheckCondition(inst->cond) ? inst->imm32 : 0;
    DISPATCH();

handle_TInvalid:
    invalid_instruction_ = true;
    goto done;

// First instruction of short traces: counts entries, and replaces the trace once it's hot.
handle_TCount: {
    u32& left = trace->Ops()->imm32; // TCount is always the first op
    if (__builtin_expect(--left != 0, 1)) {
        DISPATCH();
    }
    ENTER_TRACE(BuildHotTrace(trace->key));
}

// First instruction of replaced and invalidated traces, reached through old links.
handle_TStale:
    ENTER_TRACE(FindTrace(trace->key));

#define COND_BRANCH(passed)                                                                        \
    do {                                                                                           \
        if constexpr (!Lean) {                                                                     \
            executed += inst->ticks;                                                               \
        }                                                                                          \
        if (passed) {                                                                              \
            LEAVING();                                                                             \
            SET_PC(inst->branch.target);                                                           \
            goto chain;                                                                            \
        }                                                                                          \
        ADVANCE_PC(inst->inst_size);                                                               \
        DISPATCH();                                                                                \
    } while (0)

// Only goes to CheckCondition if the flags aren't computed yet.
#define CONDITION_PASSES()                                                                         \
    (state_.lazy_flags.op == FlagOp::None ? CondPassed(inst->cond, state_.lazy_flags.nzcv)         \
                                          : CheckCondition(inst->cond))

handle_TCondB:
    COND_BRANCH(CONDITION_PASSES());
handle_TCondBP:
    COND_BRANCH(CondPassed(inst->cond, state_.lazy_flags.nzcv));
handle_TCondBEq:
    COND_BRANCH(state_.lazy_flags.IsZero());
handle_TCondBNe:
    COND_BRANCH(!state_.lazy_flags.IsZero());

// Lean traces: skips the next instructions unless the condition passes.
#define COND_SKIP(passed)                                                                          \
    do {                                                                                           \
        if (passed) {                                                                              \
            executed += inst->ticks;                                                               \
            DISPATCH();                                                                            \
        }                                                                                          \
        executed += inst->skip.fail_ticks;                                                         \
        if (__builtin_expect(executed >= budget, 0)) {                                             \
            SET_PC(inst->skip.next_pc);                                                            \
            goto done;                                                                             \
        }                                                                                          \
        inst += inst->skip.count;                                                                  \
        DISPATCH_ANY();                                                                            \
    } while (0)

handle_TSkip:
    COND_SKIP(CONDITION_PASSES());
handle_TSkipP:
    COND_SKIP(CondPassed(inst->cond, state_.lazy_flags.nzcv));
handle_TSkipEq:
    COND_SKIP(state_.lazy_flags.IsZero());
handle_TSkipNe:
    COND_SKIP(!state_.lazy_flags.IsZero());

// First instruction of guarded traces. If there may not be enough time for all of the trace, short
// ones run instead: they check it wherever the JIT does.
handle_TGuard:
    if (__builtin_expect(executed + inst->imm32 >= budget, 0)) {
        SLOW_PATH();
        trace = CarefulTrace(*trace);
        inst = trace->Ops() + 1; // After TCount
        goto* dispatch_table[static_cast<size_t>(inst->opcode)];
    }
    DISPATCH();

// BLX to a place known now, where the trace goes on
handle_TCallX:
    state_.regs[14] = inst->branch.lr;
    state_.thumb_mode = inst->branch.rm != 0;
    DISPATCH();

// In guarded traces, like TSkip. The ticks are those that running the instructions takes more.
#define COND_RUN(passed)                                                                           \
    do {                                                                                           \
        if (passed) {                                                                              \
            executed += inst->ticks;                                                               \
            DISPATCH();                                                                            \
        }                                                                                          \
        inst += inst->skip.count;                                                                  \
        DISPATCH_ANY();                                                                            \
    } while (0)

handle_TWhen:
    COND_RUN(CONDITION_PASSES());
handle_TWhenP:
    COND_RUN(CondPassed(inst->cond, state_.lazy_flags.nzcv));
handle_TWhenEq:
    COND_RUN(state_.lazy_flags.IsZero());
handle_TWhenNe:
    COND_RUN(!state_.lazy_flags.IsZero());

// SUBS Rd, Rd, #1; BNE self: runs all iterations the budget allows at once.
handle_TDelayLoop: {
    const u32 ticks_per_iteration = inst->fused.branch_cond;
    executed += inst->ticks;
    u32 value = state_.regs[inst->rd] - 1;
    if (value != 0 && executed < budget && ticks_per_iteration != 0) {
        const u64 iterations = std::min<u64>(
            value, (budget - executed + ticks_per_iteration - 1) / ticks_per_iteration);
        value -= static_cast<u32>(iterations);
        executed += iterations * ticks_per_iteration;
    }
    state_.regs[inst->rd] = value;
    state_.lazy_flags.op = FlagOp::Sub;
    state_.lazy_flags.result = value;
    state_.lazy_flags.operand1 = value + 1;
    state_.lazy_flags.operand2 = 1;
    if (value != 0) {
        SET_PC(inst->fused.branch_target);
        goto done;
    }
    ADVANCE_PC(inst->fused.combined_size);
    DISPATCH();
}

// Routines that run natively if they can (nectar_routines.h); otherwise their code follows.
handle_TDivide:
    executed += inst->ticks;
    if (RunDivision(state_, executed, budget)) {
        SET_PC(state_.regs[15]);
        goto chain_indirect;
    }
    DISPATCH();

handle_TFillRandom:
    executed += inst->ticks;
    RunRandomFill(state_, *inst, executed, budget);
    DISPATCH();

// ----------------------------------------------------------------------------
// ALU, by form of operand 2
// ----------------------------------------------------------------------------

#define OP2_Imm (inst->dp.imm)
#define OP2_Reg (state_.regs[inst->dp.rm])
#define OP2_Lsl (state_.regs[inst->dp.rm] << inst->dp.shift_imm)
#define OP2_Lsr (state_.regs[inst->dp.rm] >> inst->dp.shift_imm)
#define OP2_Asr (static_cast<u32>(static_cast<s32>(state_.regs[inst->dp.rm]) >> inst->dp.shift_imm))

#define ALU_HANDLER(op, form, expression)                                                          \
    handle_T##op##form : {                                                                         \
        CHECK_COND();                                                                              \
        const u32 op2 = OP2_##form;                                                                \
        const u32 op1 = state_.regs[inst->dp.rn];                                                  \
        state_.regs[inst->rd] = (expression);                                                      \
        ADVANCE_AND_DISPATCH();                                                                    \
    }
#define ALU_HANDLERS(op, expression)                                                               \
    ALU_HANDLER(op, Imm, expression)                                                               \
    ALU_HANDLER(op, Reg, expression)                                                               \
    ALU_HANDLER(op, Lsl, expression)                                                               \
    ALU_HANDLER(op, Lsr, expression)                                                               \
    ALU_HANDLER(op, Asr, expression)

ALU_HANDLERS(Add, op1 + op2)
ALU_HANDLERS(Sub, op1 - op2)
ALU_HANDLERS(Rsb, op2 - op1)
ALU_HANDLERS(And, op1 & op2)
ALU_HANDLERS(Orr, op1 | op2)
ALU_HANDLERS(Eor, op1 ^ op2)
ALU_HANDLERS(Bic, op1 & ~op2)

#define MOVE_HANDLER(op, form, expression)                                                         \
    handle_T##op##form : {                                                                         \
        CHECK_COND();                                                                              \
        const u32 op2 = OP2_##form;                                                                \
        state_.regs[inst->rd] = (expression);                                                      \
        ADVANCE_AND_DISPATCH();                                                                    \
    }

MOVE_HANDLER(Mov, Imm, op2)
MOVE_HANDLER(Mov, Reg, op2)
MOVE_HANDLER(Mov, Lsl, op2)
MOVE_HANDLER(Mov, Lsr, op2)
MOVE_HANDLER(Mov, Asr, op2)
MOVE_HANDLER(Mvn, Imm, ~op2)
MOVE_HANDLER(Mvn, Reg, ~op2)

#ifdef __aarch64__
#define SET_FLAGS_Add ARM64_ADDS
#define SET_FLAGS_Sub ARM64_SUBS
#define ARITHMETIC_FLAGS(kind, result, op1, op2)                                                   \
    do {                                                                                           \
        u32 nzcv;                                                                                  \
        SET_FLAGS_##kind(result, op1, op2, nzcv);                                                  \
        state_.lazy_flags.SetPacked(nzcv);                                                         \
    } while (0)
#else
#define SET_FLAGS_Add(op1, op2) ((op1) + (op2))
#define SET_FLAGS_Sub(op1, op2) ((op1) - (op2))
#define ARITHMETIC_FLAGS(kind, result, op1, op2)                                                   \
    do {                                                                                           \
        (result) = SET_FLAGS_##kind(op1, op2);                                                     \
        state_.lazy_flags.op = FlagOp::kind;                                                       \
        state_.lazy_flags.result = (result);                                                       \
        state_.lazy_flags.operand1 = (op1);                                                        \
        state_.lazy_flags.operand2 = (op2);                                                        \
    } while (0)
#endif

#define FLAG_HANDLER(name, kind, form, write)                                                      \
    handle_T##name##form : {                                                                       \
        CHECK_COND();                                                                              \
        const u32 op2 = OP2_##form;                                                                \
        const u32 op1 = state_.regs[inst->dp.rn];                                                  \
        u32 result;                                                                                \
        ARITHMETIC_FLAGS(kind, result, op1, op2);                                                  \
        if constexpr (write) {                                                                     \
            state_.regs[inst->rd] = result;                                                        \
        }                                                                                          \
        ADVANCE_AND_DISPATCH();                                                                    \
    }

FLAG_HANDLER(AddS, Add, Imm, true)
FLAG_HANDLER(AddS, Add, Reg, true)
FLAG_HANDLER(SubS, Sub, Imm, true)
FLAG_HANDLER(SubS, Sub, Reg, true)
FLAG_HANDLER(Cmp, Sub, Imm, false)
FLAG_HANDLER(Cmp, Sub, Reg, false)

// ----------------------------------------------------------------------------
// Compare/subtract + branch
// ----------------------------------------------------------------------------

#define PASSES_Eq(a, b) ((a) == (b))
#define PASSES_Ne(a, b) ((a) != (b))
#define PASSES_Cs(a, b) ((a) >= (b))
#define PASSES_Cc(a, b) ((a) < (b))
#define PASSES_Mi(a, b) (static_cast<s32>((a) - (b)) < 0)
#define PASSES_Pl(a, b) (static_cast<s32>((a) - (b)) >= 0)
#define PASSES_Hi(a, b) ((a) > (b))
#define PASSES_Ls(a, b) ((a) <= (b))
#define PASSES_Ge(a, b) (static_cast<s32>(a) >= static_cast<s32>(b))
#define PASSES_Lt(a, b) (static_cast<s32>(a) < static_cast<s32>(b))
#define PASSES_Gt(a, b) (static_cast<s32>(a) > static_cast<s32>(b))
#define PASSES_Le(a, b) (static_cast<s32>(a) <= static_cast<s32>(b))

// After a subtraction that nothing has overwritten the flags of: the operands are still there, even
// if the flags have been computed since.
#define SUBTRACTION_CONDITION(cond, unused)                                                        \
    handle_TCondBS##cond:                                                                          \
    COND_BRANCH(PASSES_##cond(state_.lazy_flags.operand1, state_.lazy_flags.operand2));            \
    handle_TSkipS##cond:                                                                           \
    COND_SKIP(PASSES_##cond(state_.lazy_flags.operand1, state_.lazy_flags.operand2));              \
    handle_TWhenS##cond:                                                                           \
    COND_RUN(PASSES_##cond(state_.lazy_flags.operand1, state_.lazy_flags.operand2));
FI_CONDS(SUBTRACTION_CONDITION, )

#define FUSED_BRANCH(passed)                                                                       \
    do {                                                                                           \
        if constexpr (!Lean) {                                                                     \
            executed += inst->ticks;                                                               \
        }                                                                                          \
        if (passed) {                                                                              \
            LEAVING();                                                                             \
            SET_PC(inst->fused.branch_target);                                                     \
            goto chain;                                                                            \
        }                                                                                          \
        ADVANCE_PC(inst->fused.combined_size);                                                     \
        DISPATCH();                                                                                \
    } while (0)

#define COMPARE_BRANCH(label, cond, operand, write, keep_flags)                                    \
    label : {                                                                                      \
        const u32 op1 = state_.regs[inst->fused.rn];                                               \
        const u32 op2 = operand;                                                                   \
        if constexpr (write) {                                                                     \
            state_.regs[inst->rd] = op1 - op2;                                                     \
        }                                                                                          \
        if constexpr (keep_flags) {                                                                \
            state_.lazy_flags.op = FlagOp::Sub;                                                    \
            state_.lazy_flags.result = op1 - op2;                                                  \
            state_.lazy_flags.operand1 = op1;                                                      \
            state_.lazy_flags.operand2 = op2;                                                      \
        }                                                                                          \
        FUSED_BRANCH(PASSES_##cond(op1, op2));                                                     \
    }

#define COMPARE_BRANCHES(cond, kind, operand, write)                                               \
    COMPARE_BRANCH(handle_T##kind##B##cond, cond, operand, write, false)                           \
    COMPARE_BRANCH(handle_T##kind##B##cond##F, cond, operand, write, true)

FI_CONDS(COMPARE_BRANCHES, CmpImm, inst->fused.imm, false)
FI_CONDS(COMPARE_BRANCHES, CmpReg, state_.regs[inst->fused.rm], false)
FI_CONDS(COMPARE_BRANCHES, SubsImm, inst->fused.imm, true)
FI_CONDS(COMPARE_BRANCHES, SubsReg, state_.regs[inst->fused.rm], true)

// TST + BEQ/BNE where nothing reads the flags afterwards.
handle_TTstImmBEq:
    FUSED_BRANCH((state_.regs[inst->fused.rn] & inst->fused.imm) == 0);
handle_TTstImmBNe:
    FUSED_BRANCH((state_.regs[inst->fused.rn] & inst->fused.imm) != 0);
handle_TTstRegBEq:
    FUSED_BRANCH((state_.regs[inst->fused.rn] & state_.regs[inst->fused.rm]) == 0);
handle_TTstRegBNe:
    FUSED_BRANCH((state_.regs[inst->fused.rn] & state_.regs[inst->fused.rm]) != 0);

// ----------------------------------------------------------------------------
// Single transfers, by addressing form
// ----------------------------------------------------------------------------

// The base is written before the transfer, like in the generic handlers.
#define ADDRESS_Lsl                                                                                \
    const u32 addr = state_.regs[inst->ls.rn] + (state_.regs[inst->ls.rm] << inst->ls.shift_imm)
#define ADDRESS_Post                                                                               \
    const u32 addr = state_.regs[inst->ls.rn];                                                     \
    state_.regs[inst->ls.rn] = addr + inst->ls.offset
#define ADDRESS_Pre                                                                                \
    const u32 addr = state_.regs[inst->ls.rn] + inst->ls.offset;                                   \
    state_.regs[inst->ls.rn] = addr
#define ADDRESS_Imm const u32 addr = state_.regs[inst->ls.rn] + inst->ls.offset

#define TRANSFER_HANDLER(op, form, transfer)                                                       \
    handle_T##op##form : {                                                                         \
        CHECK_COND();                                                                              \
        ADDRESS_##form;                                                                            \
        transfer;                                                                                  \
        ADVANCE_AND_DISPATCH();                                                                    \
    }
#define TRANSFER_HANDLERS(op, transfer)                                                            \
    TRANSFER_HANDLER(op, Lsl, transfer)                                                            \
    TRANSFER_HANDLER(op, Post, transfer)                                                           \
    TRANSFER_HANDLER(op, Pre, transfer)

#define LOAD_SB state_.regs[inst->rd] = static_cast<u32>(s32{static_cast<s8>(MemRead8(addr))})
#define LOAD_SH state_.regs[inst->rd] = static_cast<u32>(s32{static_cast<s16>(MemRead16(addr))})

TRANSFER_HANDLERS(Ldr, state_.regs[inst->rd] = MemRead32(addr))
TRANSFER_HANDLERS(LdrB, state_.regs[inst->rd] = MemRead8(addr))
TRANSFER_HANDLERS(LdrH, state_.regs[inst->rd] = MemRead16(addr))
TRANSFER_HANDLERS(LdrSB, LOAD_SB)
TRANSFER_HANDLERS(LdrSH, LOAD_SH)
TRANSFER_HANDLERS(Str, MemWrite32(addr, state_.regs[inst->rd]))
TRANSFER_HANDLERS(StrB, MemWrite8(addr, static_cast<u8>(state_.regs[inst->rd])))
TRANSFER_HANDLERS(StrH, MemWrite16(addr, static_cast<u16>(state_.regs[inst->rd])))
TRANSFER_HANDLER(LdrSB, Imm, LOAD_SB)
TRANSFER_HANDLER(LdrSH, Imm, LOAD_SH)

// ----------------------------------------------------------------------------
// Block transfers
// ----------------------------------------------------------------------------

// Loads the registers in the list, lowest first, then writes back the base.
#define LOAD_MULTIPLE()                                                                            \
    do {                                                                                           \
        const u32 base = state_.regs[inst->lsm.rn];                                                \
        u32 current = base + inst->lsm.base_off;                                                   \
        u32 list = inst->lsm.reg_list;                                                             \
        const u8* const page = local_page_ptrs[current >> NECTAR_PAGE_BITS];                   \
        const u32 offset = current & NECTAR_PAGE_MASK;                                         \
        if (__builtin_expect(page != nullptr && offset + inst->lsm.count * 4u <=                   \
                                                    NECTAR_PAGE_MASK + 1,                      \
                             1)) {                                                                 \
            const u8* from = page + offset;                                                        \
            do {                                                                                   \
                std::memcpy(&state_.regs[__builtin_ctz(list)], from, 4);                           \
                from += 4;                                                                         \
                list &= list - 1;                                                                  \
            } while (list != 0);                                                                   \
        } else {                                                                                   \
            SLOW_PATH();                                                                           \
            do {                                                                                   \
                state_.regs[__builtin_ctz(list)] = MemRead32(current);                             \
                current += 4;                                                                      \
                list &= list - 1;                                                                  \
            } while (list != 0);                                                                   \
        }                                                                                          \
        if (inst->lsm.flags & 1) {                                                                 \
            state_.regs[inst->lsm.rn] = base + inst->lsm.wb_delta;                                 \
        }                                                                                          \
    } while (0)

handle_TLdm: {
    CHECK_COND();
    LOAD_MULTIPLE();
    ADVANCE_AND_DISPATCH();
}

#define RETURN_TO(address)                                                                         \
    do {                                                                                           \
        const u32 target = (address);                                                              \
        state_.thumb_mode = (target & 1) != 0;                                                     \
        if constexpr (!Lean) {                                                                     \
            executed += inst->ticks;                                                               \
            SET_PC(target & ~1u);                                                                  \
        }                                                                                          \
        if (target == inst->lsm.ret && target != 0) {                                              \
            DISPATCH(); /* Returns from a call the trace went into. */                             \
        }                                                                                          \
        LEAVING();                                                                                 \
        SET_PC(target & ~1u);                                                                      \
        goto chain_indirect;                                                                       \
    } while (0)

handle_TLdmPc: {
    CHECK_COND();
    LOAD_MULTIPLE();
    RETURN_TO(state_.regs[15]);
}

handle_TStm: {
    CHECK_COND();
    const u32 base = state_.regs[inst->lsm.rn];
    u32 current = base + inst->lsm.base_off;
    u32 list = inst->lsm.reg_list;
    u8* const page = local_page_ptrs[current >> NECTAR_PAGE_BITS];
    const u32 offset = current & NECTAR_PAGE_MASK;
    if (__builtin_expect(
            page != nullptr && offset + inst->lsm.count * 4u <= NECTAR_PAGE_MASK + 1, 1)) {
        u8* to = page + offset;
        do {
            std::memcpy(to, &state_.regs[__builtin_ctz(list)], 4);
            to += 4;
            list &= list - 1;
        } while (list != 0);
    } else {
        SLOW_PATH();
        do {
            MemWrite32(current, state_.regs[__builtin_ctz(list)]);
            current += 4;
            list &= list - 1;
        } while (list != 0);
    }
    if (inst->lsm.flags & 1) {
        state_.regs[inst->lsm.rn] = base + inst->lsm.wb_delta;
    }
    ADVANCE_AND_DISPATCH();
}

// Lists of registers that follow each other from inst->rd on. `address` is where the first goes.
#define LOAD_ROW(length, address, more, load_more, load_more_slowly)                               \
    const u32 addr = (address);                                                                    \
    const u8* const page = local_page_ptrs[addr >> NECTAR_PAGE_BITS];                          \
    const u32 offset = addr & NECTAR_PAGE_MASK;                                                \
    if (__builtin_expect(page != nullptr && offset <= NECTAR_PAGE_MASK + 1 -                   \
                                                          ((length) + (more)) * 4,                 \
                         1)) {                                                                     \
        const u8* const from = page + offset;                                                      \
        std::memcpy(&state_.regs[inst->rd], from, (length) * 4);                                   \
        load_more;                                                                                 \
    } else {                                                                                       \
        SLOW_PATH();                                                                               \
        for (u32 i = 0; i < (length); ++i) {                                                       \
            state_.regs[inst->rd + i] = MemRead32(addr + i * 4);                                   \
        }                                                                                          \
        load_more_slowly;                                                                          \
    }
#define STORE_ROW(length, address, more, store_more, store_more_slowly)                            \
    const u32 addr = (address);                                                                    \
    u8* const page = local_page_ptrs[addr >> NECTAR_PAGE_BITS];                                \
    const u32 offset = addr & NECTAR_PAGE_MASK;                                                \
    if (__builtin_expect(page != nullptr && offset <= NECTAR_PAGE_MASK + 1 -                   \
                                                          ((length) + (more)) * 4,                 \
                         1)) {                                                                     \
        u8* const to = page + offset;                                                              \
        std::memcpy(to, &state_.regs[inst->rd], (length) * 4);                                     \
        store_more;                                                                                \
    } else {                                                                                       \
        SLOW_PATH();                                                                               \
        for (u32 i = 0; i < (length); ++i) {                                                       \
            MemWrite32(addr + i * 4, state_.regs[inst->rd + i]);                                   \
        }                                                                                          \
        store_more_slowly;                                                                         \
    }

#define STACK_HANDLERS(length, unused)                                                             \
    handle_TPush##length : {                                                                       \
        CHECK_COND();                                                                              \
        STORE_ROW(length, state_.regs[13] - ((length) + 1) * 4, 1,                                 \
                  std::memcpy(to + (length) * 4, &state_.regs[14], 4),                             \
                  MemWrite32(addr + (length) * 4, state_.regs[14]));                               \
        state_.regs[13] = addr;                                                                    \
        ADVANCE_AND_DISPATCH();                                                                    \
    }                                                                                              \
    handle_TPopLr##length : {                                                                      \
        CHECK_COND();                                                                              \
        LOAD_ROW(length, state_.regs[13], 1,                                                       \
                 std::memcpy(&state_.regs[14], from + (length) * 4, 4),                            \
                 state_.regs[14] = MemRead32(addr + (length) * 4));                                \
        state_.regs[13] = addr + ((length) + 1) * 4;                                               \
        ADVANCE_AND_DISPATCH();                                                                    \
    }                                                                                              \
    handle_TPopPc##length : {                                                                      \
        CHECK_COND();                                                                              \
        u32 to_pc;                                                                                 \
        LOAD_ROW(length, state_.regs[13], 1, std::memcpy(&to_pc, from + (length) * 4, 4),          \
                 to_pc = MemRead32(addr + (length) * 4));                                          \
        state_.regs[13] = addr + ((length) + 1) * 4;                                               \
        RETURN_TO(to_pc);                                                                          \
    }
FI_LIST_LENGTHS(STACK_HANDLERS, )

#define ROW_HANDLERS(length)                                                                       \
    handle_TLdmRow##length : {                                                                     \
        CHECK_COND();                                                                              \
        LOAD_ROW(length, state_.regs[inst->lsm.rn], 0, , );                                        \
        if (inst->lsm.flags & 1) {                                                                 \
            state_.regs[inst->lsm.rn] = addr + (length) * 4;                                       \
        }                                                                                          \
        ADVANCE_AND_DISPATCH();                                                                    \
    }                                                                                              \
    handle_TStmRow##length : {                                                                     \
        CHECK_COND();                                                                              \
        STORE_ROW(length, state_.regs[inst->lsm.rn], 0, , );                                       \
        if (inst->lsm.flags & 1) {                                                                 \
            state_.regs[inst->lsm.rn] = addr + (length) * 4;                                       \
        }                                                                                          \
        ADVANCE_AND_DISPATCH();                                                                    \
    }
ROW_HANDLERS(2)
ROW_HANDLERS(3)
ROW_HANDLERS(4)

// VLDM/VSTM: vfp.sd = first register and vfp.sn = count, both in words.
#define VFP_MULTIPLE(fast_copy, slow_copy)                                                         \
    do {                                                                                           \
        const u32 count = inst->vfp.sn;                                                            \
        const u32 base = state_.regs[inst->vfp.rn];                                                \
        const bool decrement = (inst->vfp.flags & 2) != 0;                                         \
        const u32 addr = decrement ? base - count * 4 : base;                                      \
        u32* const reg = &state_.vfp_regs[inst->vfp.sd];                                           \
        u8* const page = local_page_ptrs[addr >> NECTAR_PAGE_BITS];                            \
        const u32 offset = addr & NECTAR_PAGE_MASK;                                            \
        if (__builtin_expect(page != nullptr && offset + count * 4 <= NECTAR_PAGE_MASK + 1,    \
                             1)) {                                                                 \
            u8* const memory = page + offset;                                                      \
            u32 i = 0;                                                                             \
            for (; i + 2 <= count; i += 2) {                                                       \
                fast_copy(8);                                                                      \
            }                                                                                      \
            if (i < count) {                                                                       \
                fast_copy(4);                                                                      \
            }                                                                                      \
        } else {                                                                                   \
            SLOW_PATH();                                                                           \
            for (u32 i = 0; i < count; ++i) {                                                      \
                slow_copy;                                                                         \
            }                                                                                      \
        }                                                                                          \
        if (inst->vfp.flags & 1) {                                                                 \
            state_.regs[inst->vfp.rn] = decrement ? base - count * 4 : base + count * 4;           \
        }                                                                                          \
    } while (0)
#define VFP_LOAD_WORDS(size) std::memcpy(reg + i, memory + i * 4, size)
#define VFP_STORE_WORDS(size) std::memcpy(memory + i * 4, reg + i, size)

handle_TVldm: {
    CHECK_COND();
    VFP_MULTIPLE(VFP_LOAD_WORDS, reg[i] = MemRead32(addr + i * 4));
    ADVANCE_AND_DISPATCH();
}

handle_TVstm: {
    CHECK_COND();
    VFP_MULTIPLE(VFP_STORE_WORDS, MemWrite32(addr + i * 4, reg[i]));
    ADVANCE_AND_DISPATCH();
}

// ----------------------------------------------------------------------------
// Runs of transfers with the same base
// ----------------------------------------------------------------------------

// inst[0..n-1] are the transfers, with rising or falling offsets: if the first and the last access
// the same page, all do.
#define TRANSFER_RUN(label, n, base_reg, offset_field, fast, slow)                                 \
    label : {                                                                                      \
        const u32 base = state_.regs[base_reg];                                                    \
        const u32 first = base + inst[0].offset_field;                                             \
        const u32 last = base + inst[(n) - 1].offset_field;                                        \
        u8* const page = local_page_ptrs[first >> NECTAR_PAGE_BITS];                           \
        if (__builtin_expect(page != nullptr && ((first ^ last) >> NECTAR_PAGE_BITS) == 0,     \
                             1)) {                                                                 \
            fast(0);                                                                               \
            fast(1);                                                                               \
            if constexpr ((n) > 2) {                                                               \
                fast(2);                                                                           \
            }                                                                                      \
            if constexpr ((n) > 3) {                                                               \
                fast(3);                                                                           \
            }                                                                                      \
        } else {                                                                                   \
            SLOW_PATH();                                                                           \
            for (int i = 0; i < (n); ++i) {                                                        \
                slow;                                                                              \
            }                                                                                      \
        }                                                                                          \
        if constexpr (!Lean) {                                                                     \
            for (int i = 0; i < (n) - 1; ++i) {                                                    \
                executed += inst[i].ticks;                                                         \
                ADVANCE_PC(inst[i].inst_size);                                                     \
            }                                                                                      \
        }                                                                                          \
        inst += (n) - 1;                                                                           \
        ADVANCE_AND_DISPATCH();                                                                    \
    }
#define TRANSFER_RUNS(op, base_reg, offset_field, fast, slow)                                      \
    TRANSFER_RUN(handle_T##op##Run2, 2, base_reg, offset_field, fast, slow)                        \
    TRANSFER_RUN(handle_T##op##Run3, 3, base_reg, offset_field, fast, slow)                        \
    TRANSFER_RUN(handle_T##op##Run4, 4, base_reg, offset_field, fast, slow)

#define RUN_LS(i) (page + ((base + inst[i].ls.offset) & NECTAR_PAGE_MASK))
#define RUN_VFP(i) (page + ((base + inst[i].vfp.offset) & NECTAR_PAGE_MASK))
#define RUN_LDR(i) std::memcpy(&state_.regs[inst[i].rd], RUN_LS(i), 4)
#define RUN_STR(i) std::memcpy(RUN_LS(i), &state_.regs[inst[i].rd], 4)
#define RUN_VLDR(i) std::memcpy(&state_.vfp_regs[inst[i].vfp.sd], RUN_VFP(i), 4)
#define RUN_VSTR(i) std::memcpy(RUN_VFP(i), &state_.vfp_regs[inst[i].vfp.sd], 4)

TRANSFER_RUNS(Ldr, inst->ls.rn, ls.offset, RUN_LDR,
              state_.regs[inst[i].rd] = MemRead32(base + inst[i].ls.offset))
TRANSFER_RUNS(Str, inst->ls.rn, ls.offset, RUN_STR,
              MemWrite32(base + inst[i].ls.offset, state_.regs[inst[i].rd]))
TRANSFER_RUNS(Vldr, inst->vfp.rn, vfp.offset, RUN_VLDR,
              state_.vfp_regs[inst[i].vfp.sd] = MemRead32(base + inst[i].vfp.offset))
TRANSFER_RUNS(Vstr, inst->vfp.rn, vfp.offset, RUN_VSTR,
              MemWrite32(base + inst[i].vfp.offset, state_.vfp_regs[inst[i].vfp.sd]))
