// Copyright 2026 Citra Emulator Project / Azahar Emulator Project
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#pragma once

#include <memory>
#include <vector>
#include "core/arm/arm_interface.h"
#include "core/arm/nectar/nectar_busy.h"
#include "core/arm/nectar/nectar_cache.h"
#include "core/arm/nectar/nectar_decode.h"
#include "core/arm/nectar/nectar_trace.h"
#include "core/arm/nectar/nectar_types.h"

namespace Memory {
class MemorySystem;
}

namespace Core {
class System;
} // namespace Core

namespace Kernel {
class SVCContext;
}

namespace Core::Nectar {

class ARM_Nectar final : public ARM_Interface {
public:
    ARM_Nectar(Core::System& system, Memory::MemorySystem& memory, u32 id,
                   std::shared_ptr<Core::Timing::Timer> timer);
    ~ARM_Nectar() override;

    void Run() override;
    void Step() override;
    void ClearInstructionCache() override;
    void InvalidateCacheRange(u32 start_address, std::size_t length) override;
    void ClearExclusiveState() override;
    void SetPageTable(const std::shared_ptr<Memory::PageTable>& page_table) override;

    void SetPC(u32 addr) override;
    u32 GetPC() const override;
    u32 GetReg(int index) const override;
    void SetReg(int index, u32 value) override;
    u32 GetVFPReg(int index) const override;
    void SetVFPReg(int index, u32 value) override;
    u32 GetVFPSystemReg(VFPSystemRegister reg) const override;
    void SetVFPSystemReg(VFPSystemRegister reg, u32 value) override;
    u32 GetCPSR() const override;
    void SetCPSR(u32 cpsr) override;
    u32 GetCP15Register(CP15Register reg) const override;
    void SetCP15Register(CP15Register reg, u32 value) override;

    void SaveContext(ThreadContext& ctx) override;
    void LoadContext(const ThreadContext& ctx) override;
    void PrepareReschedule() override;

    bool StartBootCompile() override;
    AheadOfTimeProgress StepBootCompile(std::chrono::microseconds budget) override;
    void EndBootCompile() override;
    void WorkAhead(std::chrono::microseconds budget) override;

    /// Block execution with chaining does not stop at single-instruction
    /// boundaries, and the PC is not kept current between memory accesses within
    /// a block, so watchpoints and memory-exception PCs are not exact.
    bool HasSingleInstructionBreakAccuracy() override {
        return false;
    }

protected:
    std::shared_ptr<Memory::PageTable> GetPageTable() const override;

private:
    friend struct TraceHandlers; // nectar_pieces_env.h

    /// Execute a single basic block, returns number of instructions executed
    u64 ExecuteBlock(BasicBlock* block);

    /// Run() with the trace engine (nectar_trace.h).
    void RunTraces();
    void ExecuteVectorVfp(const DecodedInst& inst);

    /**
     * Runs traces from `trace` on until `budget` ticks have passed (checked wherever a basic
     * block ends), an SVC, or code that can't be decoded. Returns the ticks to charge.
     */
    template <bool Lean>
    u64 ExecuteTrace(Trace* trace, u64 budget);
    /// Likewise for lean traces, with one function per handler and piece (nectar_pieces.h).
    u64 ExecutePieces(Trace* trace, u64 budget);

    /// The trace at a key (guest address | Thumb bit), built if needed; null if it's unmapped.
    Trace* FindTrace(u32 key);

    /// See TraceStore::Careful.
    Trace* CarefulTrace(Trace& trace);

    /// Replaces the trace at `key` by an optimized one.
    Trace* BuildHotTrace(u32 key);
    /// Builds an optimized trace and notes where it leads.
    Trace* BuildHot(u32 key);

    /// The store for a page table's code, created on first use.
    TraceStore& StoreFor(const std::shared_ptr<Memory::PageTable>& table);

    /// A decoder for the current address space and instruction set.
    BlockDecoder Decoder();

    /// Check if a condition passes
    bool CheckCondition(u8 cond);

    /// Log the instruction at pc as unhandled (once per unique encoding)
    void LogUnhandledInstruction(u32 pc);

    /// Barrel shifter operations
    u32 ShiftImm(u32 value, ShiftType type, u8 amount, bool& carry_out);
    u32 ShiftReg(u32 value, ShiftType type, u8 amount, bool& carry_out);
    u32 ShiftNoCarry(u32 value, ShiftType type, u8 amount); // Fast path, no carry

    /// Reoptimize a hot block (apply additional optimizations after detection)
    void ReoptimizeHotBlock(BasicBlock* block);

    Memory::MemorySystem& memory_;
    InterpreterState state_;
    std::unique_ptr<BlockCache> block_cache_; ///< Basic blocks; created on first use.
    BlockCache& Cache();

    // Trace engine
    const TraceOptions& trace_options_;
    std::vector<std::unique_ptr<TraceStore>> stores_; ///< One per address space that ran code.
    TraceStore* store_{nullptr};                      ///< The current address space's.
    bool invalid_instruction_{false}; ///< ExecuteTrace stopped at an undecodable instruction.
    bool returned_from_svc_{false};   ///< ExecuteTrace stopped because of an SVC.
    u32 marked_ticks_ = 0;            ///< ExecutePieces: see TMark.
    Trace::Link* last_link_{nullptr}; ///< ExecutePieces: the link execution came through.
    u64 lookups_ = 0;                 ///< ExecutePieces: exits that weren't linked to their trace
    u64 host_fp_mode_ = 0;            ///< The host's floating-point mode outside guest code.
    std::unique_ptr<TraceBootBuild> boot_build_;
    std::unique_ptr<BusyCode> busy_code_;    ///< The game's; only the first core has it.
    std::shared_ptr<Memory::PageTable> busy_table_; ///< The address space it's for
    std::vector<u32> put_off_;               ///< Traces to rebuild in idle time,
    std::vector<u32> next_up_;               ///< and where hot ones lead: likely hot soon
    Core::System& system_;

    std::shared_ptr<Memory::PageTable> page_table_;

    // Per-core LDREX/STREX reservation. Nectar handles exclusives itself
    // (there is no shared monitor without the JIT), so the common mapped-RAM
    // path inlines a page-table read plus an AtomicCompareAndSwap with no
    // out-of-line call. STREX succeeds only if the reserved word is unchanged,
    // so a concurrent write (other core, or the DSP host thread) still fails it.
    struct ExclusiveReservation {
        u32 addr = 0;
        u64 value = 0;
        u8 size = 0;
        bool valid = false;
    };
    ExclusiveReservation exclusive_{};

    // Reused across SVC calls: constructing one per call heap-allocates
    std::unique_ptr<Kernel::SVCContext> svc_context_;

    bool halted_{false};

    FusionStats fusion_stats_;

    // Flag to disable hot block reoptimization (for benchmarking)
    bool disable_reoptimization_{false};

public:
    /// Get fusion statistics for profiling
    const FusionStats& GetFusionStats() const {
        return fusion_stats_;
    }

    /// Reset fusion statistics
    void ResetFusionStats() {
        fusion_stats_.Reset();
    }

    /// Enable/disable hot block reoptimization (for benchmarking)
    void SetReoptimizationEnabled(bool enabled) {
        disable_reoptimization_ = !enabled;
    }
    bool IsReoptimizationEnabled() const {
        return !disable_reoptimization_;
    }
};

} // namespace Core::Nectar
