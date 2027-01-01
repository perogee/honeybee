// Copyright 2026 Honeybee Emulator Project
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

// The trace engine's dispatch loop, and how ARM_Nectar drives it.

#include <algorithm>
#include <bit>
#include <chrono>
#include <cmath>
#include <cstring>
#include <utility>
#include "common/atomic_ops.h"
#include "common/logging/log.h"
#include "core/arm/dynarmic/arm_aot.h"
#include "core/arm/nectar/nectar.h"
#include "core/arm/nectar/nectar_fpu.h"
#include "core/arm/nectar/nectar_routines.h"
#include "core/core.h"
#include "core/core_timing.h"
#include "core/hle/kernel/kernel.h"
#include "core/hle/kernel/process.h"
#include "core/hle/kernel/svc.h"
#include "core/memory.h"
#include "core/perf_stats.h"
#include "video_core/perf_counters.h"

namespace Core::Nectar {

// Included inside the namespace: the macros reference LazyFlags and CondPassed.
#ifdef __aarch64__
#include "core/arm/nectar/nectar_arm64.inc"
#endif

TraceStore& ARM_Nectar::StoreFor(const std::shared_ptr<Memory::PageTable>& table) {
    for (const auto& store : stores_) {
        if (store->IsFor(table)) {
            return *store;
        }
    }
    std::erase_if(stores_, [](const auto& store) { return store->IsExpired(); });
    stores_.push_back(std::make_unique<TraceStore>(trace_options_, table));
    return *stores_.back();
}

namespace {

/// Counts a trace built while the game runs, which it waits for.
class BuildTimer {
public:
    ~BuildTimer() {
        const auto ns = static_cast<u64>((std::chrono::steady_clock::now() - start).count());
        VideoCore::Bump(VideoCore::g_perf_counters.nectar_builds);
        VideoCore::Bump(VideoCore::g_perf_counters.nectar_build_ns, ns);
    }

private:
    const std::chrono::steady_clock::time_point start = std::chrono::steady_clock::now();
};

} // Anonymous namespace

Trace* ARM_Nectar::FindTrace(u32 key) {
    if (Trace* const trace = store_->Find(key)) {
        return trace;
    }
    const BuildTimer timer;
    // Code that was loaded since the start can be known to get busy, too.
    if (busy_code_ && busy_table_ == page_table_ && busy_code_->IsRemembered(key)) {
        return BuildHot(key);
    }
    return store_->Build(CodeReader{state_.page_pointers, &memory_}, key, false);
}

Trace* ARM_Nectar::CarefulTrace(Trace& trace) {
    return &store_->Careful(CodeReader{state_.page_pointers, &memory_}, trace);
}

Trace* ARM_Nectar::BuildHotTrace(u32 key) {
    // A new scene makes hundreds of traces hot at once. Building one takes as long as running it
    // hundreds of times, so only those that go on being busy are built while the game waits.
    if (Trace* const trace = store_->Find(key);
        trace_options_.put_off && trace && !trace->hot && !trace->put_off) {
        store_->FindDirection(*trace);
        trace->put_off = true;
        trace->Ops()->imm32 = PutOffEntryCount;
        put_off_.push_back(key);
        VideoCore::Bump(VideoCore::g_perf_counters.nectar_put_off);
        return trace;
    }
    const BuildTimer timer;
    return BuildHot(key);
}

Trace* ARM_Nectar::BuildHot(u32 key) {
    Trace* const trace = store_->Build(CodeReader{state_.page_pointers, &memory_}, key, true);
    if (!trace) {
        return nullptr;
    }
    if (busy_code_ && busy_table_ == page_table_) {
        busy_code_->Add(key);
    }
    constexpr std::size_t MostNextUp = 4096;
    if (trace_options_.look_ahead && next_up_.size() < MostNextUp) {
        const auto& exits = store_->LastExits();
        next_up_.insert(next_up_.end(), exits.begin(), exits.end());
    }
    return trace;
}

void ARM_Nectar::WorkAhead(std::chrono::microseconds budget) {
    if (!store_ || (put_off_.empty() && next_up_.empty())) {
        return;
    }
    const auto end = std::chrono::steady_clock::now() + budget;
    const auto has_time = [&end] { return std::chrono::steady_clock::now() < end; };
    // The latest first: that's what runs now.
    while (!put_off_.empty() && has_time()) {
        const u32 key = put_off_.back();
        put_off_.pop_back();
        // Another address space's, or built since
        if (const Trace* const trace = store_->Find(key); trace && trace->put_off) {
            BuildHot(key);
            VideoCore::Bump(VideoCore::g_perf_counters.nectar_idle_builds);
        }
    }
    // Then those that are halfway there. The others are looked at again when something else leads
    // to them.
    while (!next_up_.empty() && has_time()) {
        const u32 key = next_up_.back();
        next_up_.pop_back();
        if (Trace* const trace = store_->Find(key);
            trace && !trace->hot && trace->Ops()->imm32 <= HotEntryCount / 2) {
            BuildHot(key);
            VideoCore::Bump(VideoCore::g_perf_counters.nectar_idle_builds);
        }
    }
    if (busy_code_) {
        busy_code_->SaveSometimes();
    }
}

void ARM_Nectar::RunTraces() {
    // Like the block loop in Run(), but the tick budget is known inside the traces, so they run
    // until it is used up instead of returning here every few blocks.
    //
    // To keep the guest's timing identical to the JIT's (so that movies play back the same), ticks
    // are charged and checked at the same places: see where the JIT's blocks end and
    // ARM_Dynarmic's callbacks. It always runs at least to the first check.
    do {
        returned_from_svc_ = false;
        if (!store_) {
            store_ = &StoreFor(page_table_);
        }
        store_->ApplyClear();

        const u32 pc = state_.PC();
        Trace* const trace = FindTrace(pc | static_cast<u32>(state_.thumb_mode));
        if (!trace) {
            // PC in unmapped memory: consume the slice so other threads still run
            static u32 unmapped_pc_count = 0;
            if (unmapped_pc_count++ < 5) {
                LOG_ERROR(Core_ARM11, "PC {:08X} in unmapped memory (thumb={}, lr={:08X})", pc,
                          state_.thumb_mode, state_.regs[14]);
            }
            timer->AddTicks(timer->GetTicksLeftInSlice());
            break;
        }

        const u64 budget = timer->GetTicksLeftInSlice();
        const u64 executed = trace_options_.pieces ? ExecutePieces(trace, budget)
                             : trace_options_.lean ? ExecuteTrace<true>(trace, budget)
                                                   : ExecuteTrace<false>(trace, budget);
        VideoCore::Bump(VideoCore::g_perf_counters.nectar_lookups, std::exchange(lookups_, 0));
        if (executed > 0) {
            timer->AddTicks(executed);
        }
        if (invalid_instruction_) {
            invalid_instruction_ = false;
            LogUnhandledInstruction(state_.PC());
            // Skip it to avoid an infinite loop
            const bool is_16_bit = state_.thumb_mode && (memory_.Read16(state_.PC()) >> 11) < 0x1D;
            state_.SetPC(state_.PC() + (is_16_bit ? 2 : 4));
            timer->AddTicks(1);
        }
    } while (!halted_ && (timer->GetDowncount() > 0 || returned_from_svc_));
}

// ============================================================================
// Dispatch loop
// ============================================================================
// Runs the same handlers as ExecuteBlock (see the notes there), with bookkeeping macros that do
// less: in lean traces conditions, ticks and the PC are only dealt with where a segment ends.

template <bool Lean>
u64 ARM_Nectar::ExecuteTrace(Trace* trace, u64 budget) {
#include "core/arm/nectar/nectar_trace_loop.inc"
}

// ============================================================================
// Decoding the game's code during the loading screen
// ============================================================================

bool ARM_Nectar::StartBootCompile() {
    if (!trace_options_.enabled || !trace_options_.predecode || GetID() != 0) {
        return false;
    }
    const auto process = system_.Kernel().GetCurrentProcess();
    if (!process || !process->codeset || process->codeset->CodeSegment().size == 0) {
        return false;
    }
    const auto start = std::chrono::steady_clock::now();
    const auto& table = process->vm_manager.page_table;
    const auto& code = process->codeset->CodeSegment();
    boot_build_ = std::make_unique<TraceBootBuild>(
        TraceBootBuild{StoreFor(table), table, code.addr, code.addr + code.size, {}, 0, {}});
    for (const Aot::Seed& seed : Aot::FindSeeds(Aot::TakeSnapshot(memory_, *process))) {
        boot_build_->queue.push_back(seed.pc | (seed.thumb ? 1 : 0));
    }
    if (trace_options_.remember) {
        for (const auto& store : stores_) {
            store->RememberTaken(nullptr); // That goes with the old one.
        }
        busy_code_ = std::make_unique<BusyCode>(process->codeset->program_id, code.size);
        boot_build_->store.RememberTaken(&busy_code_->Taken());
        busy_table_ = table;
        boot_build_->busy_count = busy_code_->Remembered().size();
    }
    boot_build_->spent = std::chrono::steady_clock::now() - start;
    return true;
}

ARM_Interface::AheadOfTimeProgress ARM_Nectar::StepBootCompile(
    std::chrono::microseconds budget) {
    if (!boot_build_) {
        return {};
    }
    TraceBootBuild& build = *boot_build_;
    const auto start = std::chrono::steady_clock::now();
    const CodeReader code{build.page_table->GetPointerArray().data(), &memory_};
    u32 steps = 0;
    while (build.next < build.queue.size()) {
        if (++steps % 64 == 0 && std::chrono::steady_clock::now() - start >= budget) {
            break;
        }
        const u32 key = build.queue[build.next++];
        if (key < build.code_begin || key >= build.code_end || build.store.Find(key) ||
            !build.store.Build(code, key, false)) {
            continue;
        }
        const auto& exits = build.store.LastExits();
        build.queue.insert(build.queue.end(), exits.begin(), exits.end());
    }
    while (build.next == build.queue.size() && build.next_busy < build.busy_count) {
        if (++steps % 16 == 0 && std::chrono::steady_clock::now() - start >= budget) {
            break;
        }
        // What's loaded later isn't there yet: see FindTrace.
        const u32 key = busy_code_->Remembered()[build.next_busy++];
        const Trace* const trace = build.store.Find(key);
        if (trace && !trace->hot) {
            build.store.Build(code, key, true);
        }
    }
    build.spent += std::chrono::steady_clock::now() - start;
    const std::size_t done = build.next + build.next_busy;
    const std::size_t all = build.queue.size() + build.busy_count;
    return {done, all, done == all};
}

void ARM_Nectar::EndBootCompile() {
    if (!boot_build_) {
        return;
    }
    LOG_INFO(Core_ARM11, "Nectar: decoded {} blocks in {} ms, {} of them known as busy, {} MB",
             boot_build_->store.TraceCount(),
             std::chrono::duration_cast<std::chrono::milliseconds>(boot_build_->spent).count(),
             boot_build_->next_busy,
             boot_build_->store.MemoryUsed() >> 20);
    boot_build_.reset();
}

} // namespace Core::Nectar
