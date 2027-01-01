// Copyright 2026 Citra Emulator Project / Azahar Emulator Project
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include <bit>
#include <chrono>
#include <cmath>
#include <cstring>
#include <optional>

#include "common/atomic_ops.h"
#include "common/logging/log.h"
#include "common/scope_exit.h"
#include "core/arm/dynarmic/arm_tick_counts.h"
#include "core/arm/nectar/nectar.h"
#include "core/arm/nectar/nectar_fpu.h"
#include "core/arm/nectar/nectar_pieces.h"
#include "core/core.h"
#include "core/core_timing.h"
#include "core/hle/kernel/svc.h"
#include "core/memory.h"
#include "core/perf_stats.h"
#include "video_core/perf_counters.h"

namespace Core::Nectar {

// Never-null page table. When no page table is set, page_pointers points at
// this zero-initialized array (8MB of BSS nullptrs, zero-fill-on-demand, touched
// only if the guest runs without a page table), so the MEM_* fast paths and the
// unmapped-PC check never need a null test on the array itself.
static u8* empty_page_table[1 << (32 - NECTAR_PAGE_BITS)];

// Included inside the namespace: the macros reference LazyFlags and CondPassed.
#ifdef __aarch64__
#include "core/arm/nectar/nectar_arm64.inc"
#endif

ARM_Nectar::ARM_Nectar(Core::System& system, Memory::MemorySystem& memory, u32 id,
                               std::shared_ptr<Core::Timing::Timer> timer)
    : ARM_Interface(id, timer), memory_(memory), trace_options_(TraceOptions::Get()),
      system_(system), svc_context_(std::make_unique<Kernel::SVCContext>(system)) {
    LOG_INFO(Core_ARM11, "Nectar ARM interpreter created for core {}", id);
    state_.cpsr_other = 0x10; // User mode
    state_.fpscr = 0;
    state_.fpexc = 0;
    state_.thumb_mode = false;
    state_.page_pointers = empty_page_table; // Never null
    if (trace_options_.put_off && id == 0) {
        system_.frame_limiter.SetIdleTask([this](std::chrono::microseconds budget) {
            const auto end = std::chrono::steady_clock::now() + budget;
            for (u32 core = 0; core < system_.GetNumCores(); ++core) {
                const auto left = std::chrono::duration_cast<std::chrono::microseconds>(
                    end - std::chrono::steady_clock::now());
                system_.GetCore(core).WorkAhead(left);
            }
        });
    }
}

ARM_Nectar::~ARM_Nectar() {
    if (busy_code_ || (trace_options_.put_off && GetID() == 0)) {
        system_.frame_limiter.SetIdleTask({});
    }
}

// Log each unique unhandled encoding once: a bad decode in a loop would
// otherwise flood the log on every block entry.
void ARM_Nectar::LogUnhandledInstruction(u32 pc) {
    static std::array<u32, 64> seen{};
    static u32 seen_count = 0;
    const u32 raw = state_.thumb_mode ? memory_.Read16(pc) : memory_.Read32(pc);
    const u32 key = (raw & 0x0FF000F0) | (state_.thumb_mode ? 0x80000000u : 0);
    for (u32 i = 0; i < seen_count; i++) {
        if (seen[i] == key) {
            return;
        }
    }
    if (seen_count >= seen.size()) {
        return;
    }
    seen[seen_count++] = key;
    LOG_ERROR(Core_ARM11, "Unhandled instruction at PC {:08X}: raw={:08X}, thumb={}, cpsr={:08X}",
              pc, raw, state_.thumb_mode, GetCPSR());
}

namespace {

template <typename T>
T VectorElement(Opcode op, u32 fpscr, T d, T n, T m) {
    switch (op) {
    case Opcode::VaddS:
    case Opcode::VaddD:
        return Fpu::Add(fpscr, n, m);
    case Opcode::VsubS:
    case Opcode::VsubD:
        return Fpu::Sub(fpscr, n, m);
    case Opcode::VmulS:
    case Opcode::VmulD:
        return Fpu::Mul(fpscr, n, m);
    case Opcode::VdivS:
    case Opcode::VdivD:
        return Fpu::Div(fpscr, n, m);
    case Opcode::VmlaS:
    case Opcode::VmlaD:
        return Fpu::Add(fpscr, d, Fpu::Mul(fpscr, n, m));
    case Opcode::VmlsS:
    case Opcode::VmlsD:
        return Fpu::Add(fpscr, d, Fpu::Neg(Fpu::Mul(fpscr, n, m)));
    case Opcode::VnmlaS:
    case Opcode::VnmlaD:
        return Fpu::Add(fpscr, Fpu::Neg(d), Fpu::Neg(Fpu::Mul(fpscr, n, m)));
    case Opcode::VnmlsS:
    case Opcode::VnmlsD:
        return Fpu::Add(fpscr, Fpu::Neg(d), Fpu::Mul(fpscr, n, m));
    case Opcode::VnmulS:
    case Opcode::VnmulD:
        return Fpu::Neg(Fpu::Mul(fpscr, n, m));
    case Opcode::VabsS:
    case Opcode::VabsD:
        return std::fabs(m);
    case Opcode::VnegS:
    case Opcode::VnegD:
        return Fpu::Neg(m);
    case Opcode::VsqrtS:
    case Opcode::VsqrtD:
        return Fpu::Sqrt(fpscr, m);
    default: // VMOV
        return m;
    }
}

template <typename T>
void VectorOperation(const DecodedInst& inst, u32 fpscr, u32* regs) {
    constexpr u32 words = sizeof(T) / sizeof(u32);
    constexpr u32 bank_size = 8 / words;
    const auto address = [&](u32 reg) { return regs + reg * words; };
    const auto read = [&](u32 reg) {
        T value;
        std::memcpy(&value, address(reg), sizeof(value));
        return value;
    };
    const auto is_scalar = [](u32 reg) { return reg % 16 < bank_size && (words == 2 || reg < 16); };
    const u32 stride = ((fpscr >> 20) & 3) == 3 ? 2 : 1;
    // Registers advance within their bank, going round at its end.
    const auto next = [stride](u32 reg) {
        return (reg & ~(bank_size - 1)) | ((reg + stride) & (bank_size - 1));
    };

    const Opcode opcode = OwnOpcode(inst.opcode); // It can start a piece.
    u32 d = inst.vfp.sd;
    u32 n = inst.vfp.sn;
    u32 m = inst.vfp.sm;
    const bool m_is_scalar = is_scalar(m);
    const u32 length = is_scalar(d) ? 1 : ((fpscr >> 16) & 7) + 1;
    for (u32 i = 0; i < length; ++i) {
        const T result = VectorElement<T>(opcode, fpscr, read(d), read(n), read(m));
        std::memcpy(address(d), &result, sizeof(result));
        d = next(d);
        n = next(n);
        if (!m_is_scalar) {
            m = next(m);
        }
    }
}

} // Anonymous namespace

void ARM_Nectar::ExecuteVectorVfp(const DecodedInst& inst) {
    switch (OwnOpcode(inst.opcode)) {
    case Opcode::VaddD:
    case Opcode::VsubD:
    case Opcode::VmulD:
    case Opcode::VdivD:
    case Opcode::VmlaD:
    case Opcode::VmlsD:
    case Opcode::VnmlaD:
    case Opcode::VnmlsD:
    case Opcode::VnmulD:
    case Opcode::VabsD:
    case Opcode::VnegD:
    case Opcode::VsqrtD:
    case Opcode::VmovD:
        VectorOperation<double>(inst, state_.fpscr, &state_.vfp_regs[0]);
        break;
    default:
        VectorOperation<float>(inst, state_.fpscr, &state_.vfp_regs[0]);
        break;
    }
}

void ARM_Nectar::Run() {
    VideoCore::ScopedPerfTimer perf_timer{VideoCore::g_perf_counters.jit_run_us};
    std::optional<VideoCore::ScopedPerfTimer> core_timer;
    if (GetID() == 1) {
        core_timer.emplace(VideoCore::g_perf_counters.jit_run_core1_us);
    } else if (GetID() == 2) {
        core_timer.emplace(VideoCore::g_perf_counters.jit_run_core2_us);
    }
    halted_ = false;
    host_fp_mode_ = Fpu::HostMode();
    Fpu::SetHostMode(Fpu::GuestMode(state_.fpscr));
    SCOPE_EXIT({ Fpu::SetHostMode(host_fp_mode_); });
    if (trace_options_.enabled) {
        RunTraces();
        return;
    }

    // Run until the timer slice is exhausted, flushing ticks to the timer per block so the
    // downcount stays live. This mirrors Dynarmic (which flushes incrementally via its
    // AddTicks callback and stops on the live GetTicksRemaining) rather than DynCom's batched
    // "capture the budget once, flush at the end" model. The live downcount lets events that
    // are force-scheduled mid-slice (ForceExceptionCheck) stop execution promptly instead of
    // being overshot, keeping multi-threaded scheduling aligned with Dynarmic.
    while (!halted_ && timer->GetDowncount() > 0) {
        u32 pc = state_.PC();

        // PC in unmapped memory: consume the slice so other threads still run
        if (!state_.page_pointers[pc >> 12]) {
            static u32 unmapped_pc_count = 0;
            if (unmapped_pc_count++ < 5) {
                LOG_ERROR(Core_ARM11, "PC {:08X} in unmapped memory (thumb={}, lr={:08X})", pc,
                          state_.thumb_mode, state_.regs[14]);
            }
            timer->AddTicks(timer->GetTicksLeftInSlice());
            break;
        }

        bool cache_hit;
        BasicBlock* block = Cache().LookupOrAllocate(pc, cache_hit);
        if (cache_hit && block->IsThumb() != state_.thumb_mode) {
            cache_hit = false; // Cached block is for wrong mode, re-decode
        }
        if (!cache_hit) {
            Decoder().DecodeBlockInto(block, pc);
        }

        u64 executed = ExecuteBlock(block);

        if (executed == 0 && !halted_ && state_.PC() == pc &&
            block->instructions[0].opcode == Opcode::Invalid) {
            // The block truly failed to execute: it decoded to an invalid
            // instruction, which exits without adding ticks.
            // Every other executed==0 return is the SVC handlers' deliberate
            // tick flush - and an SVC may context-switch to a thread whose PC
            // equals this block's start (threads sharing an IPC wrapper), so
            // the PC check alone is not sufficient: without the opcode guard
            // the recovery below would skip the new thread's first instruction.
            LogUnhandledInstruction(pc);
            // Advance PC past the invalid instruction to avoid infinite loop
            state_.SetPC(state_.PC() + block->instructions[0].inst_size);
            executed = 1;
        }

        // Flush this block's ticks to the timer immediately (Dynarmic-style incremental
        // accounting), keeping the downcount live for the loop condition above. SVC blocks
        // flush inside their handler and return executed==0, so they are not double-counted.
        if (executed > 0) {
            timer->AddTicks(executed);
        }
    }
}

void ARM_Nectar::Step() {
    u32 pc = state_.PC();

    // Decode single instruction block
    BasicBlock* block = Cache().Lookup(pc);
    if (!block || block->inst_count > 1) {
        // Create a single-instruction block for stepping
        bool was_hit;
        block = Cache().LookupOrAllocate(pc, was_hit);
        block->inst_count = 0;

        u32 inst = memory_.Read32(pc);
        Decoder().DecodeARM(inst, pc, block->instructions[0]);
        u16 slot = 0;
        // Resolve PC-source reads (fold to constants or PcSetup prefix),
        // matching DecodeBlockInto. Step() always decodes ARM, so pc+8.
        if (BlockDecoder::ReadsPcAsSource(block->instructions[0])) {
            BlockDecoder::FoldPcSources(block->instructions[0], pc + 8);
            if (BlockDecoder::ReadsPcAsSource(block->instructions[0])) {
                block->instructions[1] = block->instructions[0];
                DecodedInst& pfx = block->instructions[0];
                std::memset(&pfx, 0, sizeof(pfx));
                pfx.opcode = Opcode::PcSetup;
                pfx.cond = 0xE;
                pfx.imm32 = pc + 8;
                slot = 1;
            }
        }
        block->instructions[slot].ticks = static_cast<u16>(Core::TicksForInstruction(false, inst));
        // Append the EndBlock terminator: DISPATCH has no bounds check, so a
        // non-block-ending instruction must run into the terminator.
        DecodedInst& term = block->instructions[slot + 1];
        std::memset(&term, 0, sizeof(term));
        term.opcode = Opcode::EndBlock;
        term.cond = 0xE;
        block->inst_count = slot + 1;
        block->end_pc = pc + 4;
    }

    u64 executed = ExecuteBlock(block);
    timer->AddTicks(executed > 0 ? executed : 1);
}

// ============================================================================
// Computed-Goto Dispatch Loop
// ============================================================================
// Direct threading via GCC/Clang computed goto: each indirect jump gets its
// own branch predictor entry, unlike a switch's single dispatch point.
//
// Everything below (macros, lambdas, and the #included handlers) must live in
// this one function: computed-goto labels have function scope. Its codegen is
// fragile - an out-of-line call in a hot handler forces a frame that costs
// more than the call itself (measured more than once) - so keep slow paths in
// noinline helpers and benchmark any structural change here.

u64 ARM_Nectar::ExecuteBlock(BasicBlock* block) {
// Must match Opcode order (the static_assert below checks the count)
#define HANDLER(name) &&handle_##name
    static const void* dispatch_table[] = {
#include "core/arm/nectar/nectar_dispatch.inc"
#define NECTAR_UNUSED(name) HANDLER(Invalid),
        // Trace-only opcodes never appear in basic blocks
        NECTAR_TRACE_OPCODES(NECTAR_UNUSED)
#undef NECTAR_UNUSED
    };
#undef HANDLER

    static_assert(sizeof(dispatch_table) / sizeof(dispatch_table[0]) ==
                      static_cast<size_t>(Opcode::OpcodeCount),
                  "Dispatch table size mismatch");

    const DecodedInst* inst = block->instructions.data();
    const DecodedInst* end = inst + block->inst_count;
    u64 executed = 0;

    // Block chaining: limit chains to ensure timers/interrupts are checked
    constexpr u32 MAX_CHAINS = 16;
    u32 chain_count = 0;

    // PC lives in this local (register-allocated); state_.regs[15] is not kept
    // current inside a block. That's safe because decode guarantees no handler
    // reads regs[15] as a source operand (such reads are folded to constants at
    // decode time, or preceded by a PcSetup that writes regs[15] first).
    // local_pc syncs back to regs[15] at chain/done (SYNC_PC) and before SVC.
    u32 local_pc = state_.regs[15];

// Macros for PC access through local variable (synced at chain/done)
#define GET_PC() local_pc
#define SET_PC(val) (local_pc = (val))
#define SYNC_PC() (state_.regs[15] = local_pc)

// No bounds check: every block ends with an EndBlock terminator.
#define DISPATCH()                                                                                 \
    do {                                                                                           \
        ++inst;                                                                                    \
        goto* dispatch_table[static_cast<size_t>(inst->opcode)];                                   \
    } while (0)

#define CHECK_COND()                                                                               \
    do {                                                                                           \
        if (inst->cond != 0xE && !CheckCondition(inst->cond)) {                                    \
            executed += inst->ticks;                                                               \
            SET_PC(GET_PC() + inst->inst_size);                                                    \
            DISPATCH();                                                                            \
        }                                                                                          \
    } while (0)

#define ADVANCE_PC(size) SET_PC(GET_PC() + (size))

#define ADVANCE2_AND_DISPATCH()                                                                    \
    do {                                                                                           \
        executed += inst->ticks;                                                                   \
        ADVANCE_PC(2);                                                                             \
        DISPATCH();                                                                                \
    } while (0)

#define ADVANCE_AND_DISPATCH()                                                                     \
    do {                                                                                           \
        executed += inst->ticks;                                                                   \
        SET_PC(GET_PC() + inst->inst_size);                                                        \
        DISPATCH();                                                                                \
    } while (0)

#include "core/arm/nectar/nectar_env.inc"

    // Entry guard: poisoned blocks (inst_count = 0 from InvalidateRange/Clear)
    // must not execute their stale instructions.
    if (inst >= end)
        goto done;
    goto* dispatch_table[static_cast<size_t>(inst->opcode)];

    // ========================================================================
    // Instruction Handlers
    // ========================================================================
    // Each handlers/*.inc is #included here and becomes part of ExecuteBlock().
    // The handler environment: `inst`, `executed`, GET_PC()/SET_PC(), the MEM_*
    // macros and MemRead*/MemWrite* lambdas, GetOp2/GetOp2Fast, and the `chain`/
    // `done` exit labels. Every handler adds its ticks to `executed` and leaves
    // via a DISPATCH macro or `goto chain`/`goto done`; no handler may read
    // regs[15] as a source (see PC-source elimination, nectar_decode.cpp).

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
    // clang-format on

chain_indirect:
chain:
    SYNC_PC();

    // Try to chain to the next block instead of returning to Run()
    if (chain_count < MAX_CHAINS) {
        u32 next_pc = local_pc;

        // Self-loop fast path: branch back to the same block (tight loops)
        if (next_pc == block->start_pc) {
            chain_count++;
            block->exec_count++;
            inst = block->instructions.data();
            end = inst + block->inst_count;
            if (inst < end) {
                goto* dispatch_table[static_cast<size_t>(inst->opcode)];
            }
        }

        // Fast path: use cached chain target if it matches
        BasicBlock* next = block->chain_target;
        if (next && next->start_pc == next_pc && next->IsThumb() == state_.thumb_mode) {
            chain_count++;
            block->exec_count++;
            block = next;
            inst = block->instructions.data();
            end = inst + block->inst_count;
            if (inst < end) {
                goto* dispatch_table[static_cast<size_t>(inst->opcode)];
            }
        }

        // Slow path: look up next block
        // Only cache if we don't already have a chain_target (don't thrash on alternating branches)
        next = block_cache_->Lookup(next_pc);
        if (next && next->IsThumb() == state_.thumb_mode) {
            if (!block->chain_target) {
                block->chain_target = next; // Cache for next time
            }
            chain_count++;
            block->exec_count++;
            block = next;
            inst = block->instructions.data();
            end = inst + block->inst_count;
            if (inst < end) {
                goto* dispatch_table[static_cast<size_t>(inst->opcode)];
            }
        }
    }

done:
    SYNC_PC();
    block->exec_count++;
    // Track and reoptimize hot block when threshold is first reached. The chain
    // paths increment exec_count without this check, so a self-chaining block
    // strides past the exact threshold - compare with >= (IsHot() prevents
    // repeat triggers).
    if (block->exec_count >= HOT_BLOCK_THRESHOLD && !block->IsHot()) {
        block->SetHot();
        fusion_stats_.hot_blocks_detected++;
        if (!disable_reoptimization_) {
            ReoptimizeHotBlock(block);
        }
    }

#undef GET_PC
#undef SET_PC
#undef SYNC_PC
#undef DISPATCH
#undef CHECK_COND
#undef ADVANCE_AND_DISPATCH
#undef ADVANCE2_AND_DISPATCH
#undef ADVANCE_PC
#undef MEM_READ8
#undef MEM_READ16
#undef MEM_READ32
#undef MEM_WRITE8
#undef MEM_WRITE16
#undef MEM_WRITE32

    return executed;
}

// ============================================================================
// Condition Check
// ============================================================================

bool ARM_Nectar::CheckCondition(u8 cond) {
    state_.lazy_flags.Materialize();
    return CondPassed(cond, state_.lazy_flags.nzcv);
}

// ============================================================================
// Barrel Shifter
// ============================================================================

// For immediate shifts, amount==0 has special meanings:
// LSL #0 = no shift (carry unchanged), LSR/ASR #0 = #32, ROR #0 = RRX
u32 ARM_Nectar::ShiftImm(u32 value, ShiftType type, u8 amount, bool& carry_out) {
    switch (type) {
    case ShiftType::LSL:
        if (amount == 0) {
            carry_out = state_.lazy_flags.GetC();
            return value;
        }
        if (amount >= 32) {
            carry_out = (amount == 32) ? (value & 1) : false;
            return 0;
        }
        carry_out = (value >> (32 - amount)) & 1;
        return value << amount;

    case ShiftType::LSR:
        // LSR #0 encodes LSR #32
        if (amount == 0) {
            amount = 32;
        }
        if (amount >= 32) {
            carry_out = (amount == 32) ? ((value >> 31) & 1) : false;
            return 0;
        }
        carry_out = (value >> (amount - 1)) & 1;
        return value >> amount;

    case ShiftType::ASR:
        // ASR #0 encodes ASR #32
        if (amount == 0) {
            amount = 32;
        }
        if (amount >= 32) {
            carry_out = (value >> 31) & 1;
            return static_cast<u32>(static_cast<s32>(value) >> 31);
        }
        carry_out = (value >> (amount - 1)) & 1;
        return static_cast<u32>(static_cast<s32>(value) >> amount);

    case ShiftType::ROR:
        if (amount == 0) {
            // RRX: rotate right extended (through carry)
            carry_out = value & 1;
            return (state_.lazy_flags.GetC() ? 0x80000000 : 0) | (value >> 1);
        }
        amount &= 31;
        if (amount == 0) {
            carry_out = (value >> 31) & 1;
            return value;
        }
        carry_out = (value >> (amount - 1)) & 1;
        return (value >> amount) | (value << (32 - amount));

    default:
        carry_out = false;
        return value;
    }
}

u32 ARM_Nectar::ShiftReg(u32 value, ShiftType type, u8 amount, bool& carry_out) {
    // Register-specified shift amount (bottom byte only; amount is already u8)
    if (amount == 0) {
        carry_out = state_.lazy_flags.GetC();
        return value;
    }
    return ShiftImm(value, type, amount, carry_out);
}

// Fast shift without carry computation (for non-flag-setting operations)
u32 ARM_Nectar::ShiftNoCarry(u32 value, ShiftType type, u8 amount) {
    switch (type) {
    case ShiftType::LSL:
        if (amount == 0)
            return value;
        if (amount >= 32)
            return 0;
        return value << amount;

    case ShiftType::LSR:
        if (amount == 0)
            amount = 32; // LSR #0 encodes LSR #32
        if (amount >= 32)
            return 0;
        return value >> amount;

    case ShiftType::ASR:
        if (amount == 0)
            amount = 32; // ASR #0 encodes ASR #32
        if (amount >= 32)
            return static_cast<u32>(static_cast<s32>(value) >> 31);
        return static_cast<u32>(static_cast<s32>(value) >> amount);

    case ShiftType::ROR:
        if (amount == 0) {
            // RRX - need carry for this, fall back to slow path
            bool carry;
            return ShiftImm(value, type, amount, carry);
        }
        amount &= 31;
        if (amount == 0)
            return value;
        return (value >> amount) | (value << (32 - amount));

    default:
        return value;
    }
}

// ============================================================================
// Cache, Page Table & Register Accessors
// ============================================================================

BlockCache& ARM_Nectar::Cache() {
    if (!block_cache_) {
        block_cache_ = std::make_unique<BlockCache>();
    }
    return *block_cache_;
}

BlockDecoder ARM_Nectar::Decoder() {
    return {CodeReader{state_.page_pointers, &memory_}, state_.thumb_mode, fusion_stats_};
}

void ARM_Nectar::ClearInstructionCache() {
    if (block_cache_) {
        block_cache_->Clear();
    }
    for (const auto& store : stores_) {
        store->RequestClear();
    }
}

void ARM_Nectar::InvalidateCacheRange(u32 start_address, std::size_t length) {
    if (block_cache_) {
        block_cache_->InvalidateRange(start_address, static_cast<u32>(length));
    }
    // The address space isn't known here, so every store gets it.
    for (const auto& store : stores_) {
        store->Invalidate(start_address, static_cast<u32>(length));
    }
}

void ARM_Nectar::ClearExclusiveState() {
    exclusive_.valid = false;
}

void ARM_Nectar::SetPageTable(const std::shared_ptr<Memory::PageTable>& page_table) {
    // The kernel calls this on every context switch, almost always with the
    // same page table. Only reset when the address space actually changes;
    // flushing the block cache every switch would re-decode all hot code.
    if (page_table_ == page_table) {
        return;
    }
    page_table_ = page_table;
    if (page_table) {
        state_.page_pointers = page_table->GetPointerArray().data();
    } else {
        state_.page_pointers = empty_page_table; // Never null
    }
    if (block_cache_) {
        block_cache_->Clear();
    }
    // Traces are kept per address space.
    store_ = nullptr;
}

std::shared_ptr<Memory::PageTable> ARM_Nectar::GetPageTable() const {
    return page_table_;
}

void ARM_Nectar::SetPC(u32 addr) {
    state_.thumb_mode = (addr & 1) != 0;
    state_.SetPC(addr & ~1u);
}

u32 ARM_Nectar::GetPC() const {
    return state_.PC();
}

u32 ARM_Nectar::GetReg(int index) const {
    return state_.regs[index];
}

void ARM_Nectar::SetReg(int index, u32 value) {
    state_.regs[index] = value;
}

u32 ARM_Nectar::GetVFPReg(int index) const {
    return state_.vfp_regs[index];
}

void ARM_Nectar::SetVFPReg(int index, u32 value) {
    state_.vfp_regs[index] = value;
}

u32 ARM_Nectar::GetVFPSystemReg(VFPSystemRegister reg) const {
    switch (reg) {
    case VFP_FPSCR:
        return state_.fpscr;
    case VFP_FPEXC:
        return state_.fpexc;
    default:
        return 0;
    }
}

void ARM_Nectar::SetVFPSystemReg(VFPSystemRegister reg, u32 value) {
    switch (reg) {
    case VFP_FPSCR:
        state_.fpscr = value;
        break;
    case VFP_FPEXC:
        state_.fpexc = value;
        break;
    default:
        break;
    }
}

u32 ARM_Nectar::GetCPSR() const {
    // Need to materialize lazy flags for const access
    LazyFlags& flags = const_cast<LazyFlags&>(state_.lazy_flags);
    u32 cpsr = flags.GetPacked() | (state_.cpsr_other & 0x0FFFFFFF);
    // Merge T from thumb_mode, as in InterpreterState::GetCPSR
    cpsr = (cpsr & ~(1u << 5)) | (static_cast<u32>(state_.thumb_mode) << 5);
    return cpsr;
}

void ARM_Nectar::SetCPSR(u32 cpsr) {
    state_.SetCPSR(cpsr);
    state_.thumb_mode = (cpsr >> 5) & 1;
}

u32 ARM_Nectar::GetCP15Register(CP15Register reg) const {
    switch (reg) {
    case CP15_THREAD_UPRW:
        return state_.cp15_thread_uprw;
    case CP15_THREAD_URO:
        return state_.cp15_thread_uro;
    default:
        return 0;
    }
}

void ARM_Nectar::SetCP15Register(CP15Register reg, u32 value) {
    switch (reg) {
    case CP15_THREAD_UPRW:
        state_.cp15_thread_uprw = value;
        break;
    case CP15_THREAD_URO:
        state_.cp15_thread_uro = value;
        break;
    default:
        break;
    }
}

void ARM_Nectar::SaveContext(ThreadContext& ctx) {
    for (int i = 0; i < 16; i++) {
        ctx.cpu_registers[i] = state_.regs[i];
    }
    ctx.cpsr = GetCPSR();
    for (int i = 0; i < 64; i++) {
        ctx.fpu_registers[i] = state_.vfp_regs[i];
    }
    ctx.fpscr = state_.fpscr;
    ctx.fpexc = state_.fpexc;
}

void ARM_Nectar::LoadContext(const ThreadContext& ctx) {
    for (int i = 0; i < 16; i++) {
        state_.regs[i] = ctx.cpu_registers[i];
    }
    SetCPSR(ctx.cpsr);
    for (int i = 0; i < 64; i++) {
        state_.vfp_regs[i] = ctx.fpu_registers[i];
    }
    state_.fpscr = ctx.fpscr;
    state_.fpexc = ctx.fpexc;
}

void ARM_Nectar::PrepareReschedule() {
    halted_ = true;
}

} // namespace Core::Nectar
