// Copyright 2026 Honeybee Emulator Project
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include <algorithm>
#include <cstdlib>
#include <cstring>
#include <unordered_map>
#include "common/arch.h"
#if HONEYBEE_HAS_JIT
#include <dynarmic/interface/A32/a32.h>
#include <dynarmic/interface/compile_stats.h>
#endif
#include "common/logging/log.h"
#include "common/thread.h"
#include "core/arm/dynarmic/arm_aot.h"
#include "core/arm/dynarmic/arm_tick_counts.h"
#include "core/hle/kernel/process.h"
#include "core/memory.h"
#include "video_core/perf_counters.h"

namespace Core::Aot {

namespace {

s32 SignExtend(u32 value, int bits) {
    const int shift = 32 - bits;
    return static_cast<s32>(value << shift) >> shift;
}

ProcessSnapshot::Segment ReadSegment(Memory::MemorySystem& memory, const Kernel::Process& process,
                                     VAddr addr, u32 size) {
    ProcessSnapshot::Segment segment{addr, std::vector<u8>(size)};
    memory.ReadBlock(process, addr, segment.bytes.data(), size);
    return segment;
}

} // namespace

std::optional<u32> ProcessSnapshot::ReadCode32(VAddr addr) const {
    if (addr < code.base || addr - code.base + 4 > code.bytes.size()) {
        return std::nullopt;
    }
    u32 value;
    std::memcpy(&value, code.bytes.data() + (addr - code.base), sizeof(value));
    return value;
}

ProcessSnapshot TakeSnapshot(Memory::MemorySystem& memory, const Kernel::Process& process) {
    const auto& codeset = *process.codeset;
    ProcessSnapshot snapshot;
    snapshot.code =
        ReadSegment(memory, process, codeset.CodeSegment().addr, codeset.CodeSegment().size);
    for (const auto* segment : {&codeset.RODataSegment(), &codeset.DataSegment()}) {
        if (segment->size != 0) {
            snapshot.data.push_back(ReadSegment(memory, process, segment->addr, segment->size));
        }
    }
    snapshot.entrypoint = codeset.entrypoint;
    return snapshot;
}

std::vector<Seed> FindSeeds(const ProcessSnapshot& snapshot) {
    std::vector<Seed> seeds;
    const VAddr code_begin = snapshot.code.base;
    const std::vector<u8>& text = snapshot.code.bytes;
    const u32 size = static_cast<u32>(text.size());
    const VAddr code_end = code_begin + size;
    const auto add = [&](VAddr pc, bool thumb, SeedKind kind) {
        if (pc >= code_begin && pc < code_end) {
            seeds.push_back({pc, thumb, kind});
        }
    };

    add(snapshot.entrypoint, false, SeedKind::Entry);

    // ARM: one instruction per aligned word.
    for (u32 offset = 0; offset + 4 <= size; offset += 4) {
        u32 insn;
        std::memcpy(&insn, text.data() + offset, sizeof(insn));
        const VAddr pc = code_begin + offset;
        const u32 cond = insn >> 28;
        const s32 imm = SignExtend(insn & 0x00FFFFFF, 24) * 4;
        if (cond != 0xF && (insn & 0x0F000000) == 0x0B000000) { // BL
            add(pc + 8 + imm, false, SeedKind::ArmCall);
            add(pc + 4, false, SeedKind::ArmCall);
        } else if ((insn & 0xFE000000) == 0xFA000000) { // BLX (immediate), switches to Thumb
            add(pc + 8 + imm + ((insn >> 23) & 2), true, SeedKind::ArmCall);
            add(pc + 4, false, SeedKind::ArmCall);
        } else if ((insn & 0xFFFF4000) == 0xE92D4000) { // stmdb sp!, {..., lr}
            add(pc, false, SeedKind::ArmPrologue);
        } else if (cond != 0xF && (insn & 0x0F000000) == 0x0A000000) { // B
            add(pc + 8 + imm, false, SeedKind::ArmBranch);
        }
    }

    // Thumb (ARMv6: 16-bit instructions plus BL/BLX prefix+suffix pairs).
    for (u32 offset = 0; offset + 2 <= size; offset += 2) {
        u16 hw;
        std::memcpy(&hw, text.data() + offset, sizeof(hw));
        const VAddr pc = code_begin + offset;
        if ((hw & 0xFF00) == 0xB500) { // push {..., lr}
            add(pc, true, SeedKind::Thumb);
        } else if ((hw & 0xF800) == 0xF000 && offset + 4 <= size) {
            u16 suffix;
            std::memcpy(&suffix, text.data() + offset + 2, sizeof(suffix));
            const s32 imm = SignExtend(((hw & 0x7FFu) << 12) | ((suffix & 0x7FFu) << 1), 23);
            if ((suffix & 0xF800) == 0xF800) { // BL
                add(pc + 4 + imm, true, SeedKind::Thumb);
                add(pc + 4, true, SeedKind::Thumb);
            } else if ((suffix & 0xF801) == 0xE800) { // BLX (immediate), switches to ARM
                add((pc + 4 + imm) & ~3u, false, SeedKind::Thumb);
                add(pc + 4, true, SeedKind::Thumb);
            }
        }
    }

    // Code pointers (function pointers, vtables, jump tables) in any loaded segment.
    const auto scan_pointers = [&](const std::vector<u8>& bytes) {
        for (std::size_t offset = 0; offset + 4 <= bytes.size(); offset += 4) {
            u32 value;
            std::memcpy(&value, bytes.data() + offset, sizeof(value));
            if ((value & 1) != 0) {
                add(value & ~1u, true, SeedKind::CodePointer);
            } else if ((value & 3) == 0) {
                add(value, false, SeedKind::CodePointer);
            }
        }
    };
    scan_pointers(text);
    for (const auto& segment : snapshot.data) {
        scan_pointers(segment.bytes);
    }
    return seeds;
}

u32 PredictFpscr(const ProcessSnapshot& snapshot, u32 initial) {
    // FPSCR bits that select the mode (the rest are condition and cumulative exception flags).
    constexpr u32 ModeMask = 0x07FF9F00;
    const std::vector<u8>& text = snapshot.code.bytes;
    const auto word = [&](std::size_t offset) {
        u32 value;
        std::memcpy(&value, text.data() + offset, sizeof(value));
        return value;
    };
    const auto rotated_imm = [](u32 insn) {
        const u32 imm = insn & 0xFF;
        const u32 rot = ((insn >> 8) & 0xF) * 2;
        return rot == 0 ? imm : (imm >> rot) | (imm << (32 - rot));
    };
    struct Vote {
        u32 count = 0;
        u32 first_offset = 0;
    };
    std::unordered_map<u32, Vote> votes;
    constexpr std::size_t LookBack = 8;
    for (std::size_t offset = 0; offset + 4 <= text.size(); offset += 4) {
        const u32 vmsr = word(offset);
        if ((vmsr & 0xFFFF0FFF) != 0xEEE10A10) { // vmsr fpscr, rt (always)
            continue;
        }
        const u32 rt = (vmsr >> 12) & 0xF;
        // Follow rt through the instructions just before; unknown until a known value is set.
        std::optional<u32> value;
        const std::size_t from = offset >= LookBack * 4 ? offset - LookBack * 4 : 0;
        for (std::size_t at = from; at < offset; at += 4) {
            const u32 insn = word(at);
            const u32 rd = (insn >> 12) & 0xF;
            const u32 rn = (insn >> 16) & 0xF;
            if (rd != rt) {
                continue; // Only instructions whose destination field is rt can matter here.
            }
            if ((insn >> 28) != 0xE) {
                value.reset();                              // A conditional write: unknown.
            } else if ((insn & 0x0F7F0000) == 0x051F0000) { // ldr rt, [pc, #+-imm]
                const s64 imm = insn & 0xFFF;
                const s64 literal = static_cast<s64>(at) + 8 + (((insn >> 23) & 1) ? imm : -imm);
                if (literal >= 0 && static_cast<std::size_t>(literal) + 4 <= text.size() &&
                    (literal & 3) == 0) {
                    value = word(static_cast<std::size_t>(literal));
                } else {
                    value.reset();
                }
            } else if ((insn & 0x0FEF0000) == 0x03A00000) { // mov rt, #imm
                value = rotated_imm(insn);
            } else if ((insn & 0x0FEF0000) == 0x03E00000) { // mvn rt, #imm
                value = ~rotated_imm(insn);
            } else if ((insn & 0x0FFF0FFF) == 0x0EF10A10) { // vmrs rt, fpscr
                value = initial;
            } else if ((insn & 0x0FE00000) == 0x03800000 && rn == rt) { // orr rt, rt, #imm
                if (value) {
                    *value |= rotated_imm(insn);
                }
            } else if ((insn & 0x0FE00000) == 0x03C00000 && rn == rt) { // bic rt, rt, #imm
                if (value) {
                    *value &= ~rotated_imm(insn);
                }
            } else if ((insn & 0x0FE00000) == 0x02000000 && rn == rt) { // and rt, rt, #imm
                if (value) {
                    *value &= rotated_imm(insn);
                }
            } else if ((insn & 0x0C000000) == 0x00000000 &&
                       (insn & 0x0F900000) != 0x01100000) { // other data processing (not tst/cmp)
                value.reset();
            } else if ((insn & 0x0C100000) == 0x04100000) { // other loads
                value.reset();
            }
        }
        // Vector mode (LEN/STRIDE set) is only ever switched on around short VFP vector
        // sequences; the mode the game normally runs in is scalar.
        constexpr u32 VectorMask = 0x00370000;
        if (value && (*value & VectorMask) == 0) {
            Vote& vote = votes[*value & ModeMask];
            if (vote.count++ == 0) {
                vote.first_offset = static_cast<u32>(offset);
            }
        }
    }
    u32 best = initial;
    const Vote* best_vote = nullptr;
    for (const auto& [mode, vote] : votes) {
        LOG_INFO(Core_ARM11, "AOT: vmsr fpscr with mode 0x{:08X}: {} sites, first at 0x{:08X}",
                 mode, vote.count, snapshot.code.base + vote.first_offset);
        if (!best_vote || vote.count > best_vote->count ||
            (vote.count == best_vote->count && vote.first_offset < best_vote->first_offset)) {
            best_vote = &vote;
            best = mode | (initial & ~ModeMask);
        }
    }
    return best;
}

#if HONEYBEE_HAS_JIT // The rest compiles ahead with the JIT; the seeds above are also Nectar's.

/// Instruction reads (and cycle counts) for translating from a snapshot, safe on any thread.
class Compiler::Code final : public Dynarmic::A32::TranslateCallbacks {
public:
    explicit Code(const ProcessSnapshot& snapshot) : snapshot(snapshot) {}

    std::optional<u32> MemoryReadCode(VAddr vaddr) override {
        return snapshot.ReadCode32(vaddr);
    }
    bool PreCodeReadHook(bool, VAddr, Dynarmic::A32::IREmitter&) override {
        return true;
    }
    void PreCodeTranslationHook(bool, VAddr, Dynarmic::A32::IREmitter&) override {}
    u64 GetTicksForCode(bool is_thumb, VAddr, u32 instruction) override {
        return Core::TicksForInstruction(is_thumb, instruction);
    }

private:
    const ProcessSnapshot& snapshot;
};

/**
 * Serves instruction reads from the snapshot. Translation calls nothing else that touches the
 * emulated system; the remaining callbacks are only reachable by running code, which this JIT
 * never does.
 */
class SnapshotTranslator::Callbacks final : public Dynarmic::A32::UserCallbacks {
public:
    explicit Callbacks(const ProcessSnapshot& snapshot) : snapshot(snapshot) {}

    std::optional<u32> MemoryReadCode(VAddr vaddr) override {
        return snapshot.ReadCode32(vaddr);
    }
    u64 GetTicksForCode(bool is_thumb, VAddr, u32 instruction) override {
        return Core::TicksForInstruction(is_thumb, instruction);
    }

    u8 MemoryRead8(VAddr) override {
        return 0;
    }
    u16 MemoryRead16(VAddr) override {
        return 0;
    }
    u32 MemoryRead32(VAddr) override {
        return 0;
    }
    u64 MemoryRead64(VAddr) override {
        return 0;
    }
    void MemoryWrite8(VAddr, u8) override {}
    void MemoryWrite16(VAddr, u16) override {}
    void MemoryWrite32(VAddr, u32) override {}
    void MemoryWrite64(VAddr, u64) override {}
    void InterpreterFallback(VAddr, std::size_t) override {}
    void CallSVC(u32) override {}
    void ExceptionRaised(VAddr, Dynarmic::A32::Exception) override {}
    void AddTicks(u64) override {}
    u64 GetTicksRemaining() override {
        return 0;
    }

private:
    const ProcessSnapshot& snapshot;
};

SnapshotTranslator::SnapshotTranslator(std::shared_ptr<const ProcessSnapshot> snapshot_, u32 cpsr,
                                       u32 fpscr)
    : snapshot(std::move(snapshot_)), callbacks(std::make_unique<Callbacks>(*snapshot)) {
    Dynarmic::A32::UserConfig config;
    config.callbacks = callbacks.get();
    config.define_unpredictable_behaviour = true;
    jit = std::make_unique<Dynarmic::A32::Jit>(config);
    jit->SetCpsr(cpsr);
    jit->SetFpscr(fpscr);
}

SnapshotTranslator::~SnapshotTranslator() = default;

Compiler::Compiler(Dynarmic::A32::Jit& jit_, std::shared_ptr<const ProcessSnapshot> snapshot_,
                   std::size_t threads)
    : jit(jit_), snapshot(std::move(snapshot_)), code(std::make_unique<Code>(*snapshot)),
      thread_count(threads), adopt_per_frame([] {
          const char* count = std::getenv("HONEYBEE_AOT_ADOPT");
          return count && *count ? static_cast<std::size_t>(std::atoll(count)) : std::size_t{128};
      }()) {
    // Locations carry the CPU mode (endianness, FPSCR mode) in their upper half; the program
    // counter is the lower half.
    arm_location_base = jit.LocationFor(0, false);
    thumb_location_base = jit.LocationFor(0, true);
    lanes.resize(threads);
    active_workers = threads;
    seen.reserve(2'000'000);
    done.reserve(2'000'000);
    jit.ReserveBlocks(1'000'000);
    for (std::size_t i = 0; i < threads; ++i) {
        compilers.push_back(jit.CreateAotCompiler(i, code.get()));
    }
    for (std::size_t i = 0; i < threads; ++i) {
        workers.emplace_back([this, i] { Work(i); });
    }
}

Compiler::~Compiler() {
    {
        std::scoped_lock lock{mutex};
        stopping = true;
    }
    wake.notify_all();
    for (auto& worker : workers) {
        worker.join();
    }
}

void Compiler::Adopt() {
    const u64 frame = VideoCore::g_perf_counters.frames_presented.load(std::memory_order_relaxed);
    if (frame != budget_frame) {
        budget_frame = frame;
        budget_left = adopt_per_frame;
    }
    if (budget_left != 0) {
        const std::size_t taken = jit.AdoptAotBlocks(budget_left);
        budget_left = taken == 0 ? 0 : budget_left - taken;
    }
}

void Compiler::AdoptFor(std::chrono::microseconds budget) {
    if (jit.IsExecuting()) {
        return;
    }
    const auto deadline = std::chrono::steady_clock::now() + budget;
    while (std::chrono::steady_clock::now() < deadline && jit.AdoptAotBlocks(64) != 0) {
    }
}

Compiler::Progress Compiler::GetProgress() {
    std::scoped_lock lock{mutex};
    bool idle = seeded && busy == 0;
    for (const Lane& lane : lanes) {
        idle = idle && lane.urgent.empty() && lane.pending.empty();
    }
    return {done.size(), seen.size(), idle};
}

void Compiler::LimitWorkers(std::size_t count) {
    {
        std::scoped_lock lock{mutex};
        active_workers = std::clamp<std::size_t>(count, 1, thread_count);
    }
    wake.notify_all();
}

bool Compiler::InCode(u64 location) const {
    const auto pc = static_cast<VAddr>(location);
    return pc >= snapshot->code.base &&
           pc - snapshot->code.base < static_cast<u32>(snapshot->code.bytes.size());
}

Compiler::Lane& Compiler::LaneOf(u64 location) {
    const u64 offset = static_cast<VAddr>(location) - snapshot->code.base;
    return lanes[static_cast<std::size_t>(offset * lanes.size() / snapshot->code.bytes.size())];
}

void Compiler::Prioritize(u64 location, const std::vector<u64>& successors) {
    {
        std::scoped_lock lock{mutex};
        done.insert(location);
        // Most recent miss first: that is where execution is now.
        for (const u64 next : successors) {
            if (InCode(next) && !done.contains(next)) {
                LaneOf(next).urgent.push_front({next, UrgentDepth});
            }
        }
    }
    wake.notify_all();
}

bool Compiler::TakeFrom(Lane& lane, Item& item) {
    // Entries can be stale (compiled meanwhile through another route): skip those.
    while (!lane.urgent.empty()) {
        item = lane.urgent.front();
        lane.urgent.pop_front();
        if (done.insert(item.location).second) {
            return true;
        }
    }
    while (!lane.pending.empty()) {
        const u64 location = lane.pending.top();
        lane.pending.pop();
        if (done.insert(location).second) {
            item = {location, 0};
            return true;
        }
    }
    return false;
}

bool Compiler::Pop(std::size_t index, Item& item) {
    std::unique_lock lock{mutex};
    for (;;) {
        if (stopping) {
            return false;
        }
        if (index >= active_workers) {
            wake.wait(lock);
            continue;
        }
        // Own lane first; then help others (their order suffers, but nothing waits).
        if (TakeFrom(lanes[index], item)) {
            busy++;
            return true;
        }
        for (Lane& lane : lanes) {
            if (TakeFrom(lane, item)) {
                busy++;
                return true;
            }
        }
        if (seeded && busy == 0 && !announced_idle) {
            announced_idle = true;
            const auto& stats = Dynarmic::GetCompileStats();
            LOG_INFO(Core_ARM11, "AOT: done, {} locations seen, {} compiled, {} skipped",
                     seen.size(), stats.aot_blocks.load(), stats.aot_skipped.load());
        }
        // Stay available for work around later JIT misses.
        wake.wait(lock);
    }
}

void Compiler::Work(std::size_t index) {
    Common::SetCurrentThreadPriority(Common::ThreadPriority::Low);

    if (index == 0) {
        // Seed on a worker: scanning the whole snapshot takes tens of milliseconds.
        const std::vector<Seed> seeds = FindSeeds(*snapshot);
        std::scoped_lock lock{mutex};
        for (const Seed& seed : seeds) {
            const u64 location = (seed.thumb ? thumb_location_base : arm_location_base) | seed.pc;
            if (seen.insert(location).second) {
                LaneOf(location).pending.push(location);
            }
        }
        seeded = true;
        LOG_INFO(Core_ARM11, "AOT: {} seeds, {} unique entry points, {} compile threads",
                 seeds.size(), seen.size(), thread_count);
    }
    wake.notify_all();

    std::vector<u64> successors;
    Item item;
    while (Pop(index, item)) {
        successors.clear();
        bool compiled = false;
        bool failed = false;
        try {
            compiled = compilers[index]->Compile(item.location, successors);
        } catch (const std::exception& e) {
            LOG_ERROR(Core_ARM11, "AOT: compiling 0x{:016X} failed: {}", item.location, e.what());
            failed = true;
        }
        {
            std::scoped_lock lock{mutex};
            busy--;
            if (compiled) {
                for (const u64 next : successors) {
                    if (!InCode(next)) {
                        continue;
                    }
                    Lane& lane = LaneOf(next);
                    if (item.depth > 0 && !done.contains(next)) {
                        lane.urgent.push_back({next, static_cast<u8>(item.depth - 1)});
                    }
                    if (seen.insert(next).second) {
                        lane.pending.push(next);
                    }
                }
            }
        }
        wake.notify_all();
        if (!compiled) {
            if (!failed) {
                LOG_WARNING(Core_ARM11, "AOT: compile thread {} ran out of code space", index);
            }
            break;
        }
    }
}

#endif // HONEYBEE_HAS_JIT

} // namespace Core::Aot
