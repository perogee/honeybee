// Copyright 2026 Honeybee Emulator Project
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

// The trace engine's dispatch loop, and how ARM_Nectar drives it.

#include <algorithm>
#include <bit>
#include <chrono>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include "common/atomic_ops.h"
#include "common/logging/log.h"
#include "core/arm/dynarmic/arm_aot.h"
#include "core/arm/nectar/nectar.h"
#include "core/arm/nectar/nectar_fpu.h"
#include "core/core.h"
#include "core/core_timing.h"
#include "core/hle/kernel/kernel.h"
#include "core/hle/kernel/process.h"
#include "core/hle/kernel/svc.h"
#include "core/memory.h"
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

/// For tests: HONEYBEE_NECTAR_BUILD_LOG=<file> writes each trace built while the game runs.
std::FILE* BuildLog() {
    static std::FILE* const file = [] {
        const char* const path = std::getenv("HONEYBEE_NECTAR_BUILD_LOG");
        return path && *path ? std::fopen(path, "w") : nullptr;
    }();
    return file;
}

/// Counts a trace built while the game runs, which it waits for.
class BuildTimer {
public:
    explicit BuildTimer(u32 key_, bool hot_, u64 ticks_)
        : key{key_}, hot{hot_}, ticks{ticks_}, start{std::chrono::steady_clock::now()} {}
    ~BuildTimer() {
        const auto ns = static_cast<u64>((std::chrono::steady_clock::now() - start).count());
        VideoCore::Bump(VideoCore::g_perf_counters.nectar_builds);
        VideoCore::Bump(VideoCore::g_perf_counters.nectar_build_ns, ns);
        if (std::FILE* const log = BuildLog()) {
            std::fprintf(log, "%llu %08X %d %llu\n", static_cast<unsigned long long>(ticks), key,
                         hot ? 1 : 0, static_cast<unsigned long long>(ns));
        }
    }

private:
    u32 key;
    bool hot;
    u64 ticks;
    std::chrono::steady_clock::time_point start;
};

} // Anonymous namespace

Trace* ARM_Nectar::FindTrace(u32 key) {
    if (Trace* const trace = store_->Find(key)) {
        return trace;
    }
    const BuildTimer timer{key, false, GetTimer().GetTicks()};
    return store_->Build(CodeReader{state_.page_pointers, &memory_}, key, false);
}

Trace* ARM_Nectar::BuildHotTrace(u32 key) {
    const BuildTimer timer{key, true, GetTimer().GetTicks()};
    return store_->Build(CodeReader{state_.page_pointers, &memory_}, key, true);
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
    build.spent += std::chrono::steady_clock::now() - start;
    return {build.next, build.queue.size(), build.next == build.queue.size()};
}

void ARM_Nectar::EndBootCompile() {
    if (!boot_build_) {
        return;
    }
    LOG_INFO(Core_ARM11, "Nectar: decoded {} blocks in {} ms, {} MB",
             boot_build_->store.TraceCount(),
             std::chrono::duration_cast<std::chrono::milliseconds>(boot_build_->spent).count(),
             boot_build_->store.MemoryUsed() >> 20);
    boot_build_.reset();
}

} // namespace Core::Nectar
