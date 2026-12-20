// Copyright 2016-2026 Citra Emulator Project / Azahar Emulator Project
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include <algorithm>
#include <chrono>
#include <csignal>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <optional>
#include <string>
#include <string_view>
#include <thread>
#include <unordered_set>
#include <dynarmic/interface/A32/a32.h>
#include <dynarmic/interface/compile_stats.h>
#include <dynarmic/interface/optimization_flags.h>
#include "common/arch.h"
#include "common/assert.h"
#include "common/microprofile.h"
#include "core/arm/dynarmic/arm_aot.h"
#include "core/arm/dynarmic/arm_dynarmic.h"
#include "core/arm/dynarmic/arm_dynarmic_cp15.h"
#include "core/arm/dynarmic/arm_exclusive_monitor.h"
#include "core/arm/dynarmic/arm_tick_counts.h"
#include "core/arm/exception_handler.h"
#include "core/core.h"
#include "core/core_timing.h"
#include "video_core/perf_counters.h"
#ifdef ENABLE_GDBSTUB
#include "core/gdbstub/gdbstub.h"
#endif
#include "core/hle/kernel/kernel.h"
#include "core/hle/kernel/process.h"
#include "core/hle/kernel/svc.h"
#include "core/memory.h"

#ifndef SIGILL
constexpr u32 SIGILL = 4;
#endif

#ifndef SIGTRAP
constexpr u32 SIGTRAP = 5;
#endif

namespace Core {

class DynarmicUserCallbacks final : public Dynarmic::A32::UserCallbacks {
public:
    explicit DynarmicUserCallbacks(ARM_Dynarmic& parent)
        : parent(parent), svc_context(parent.system), memory(parent.memory) {}
    ~DynarmicUserCallbacks() = default;

    std::optional<std::uint32_t> MemoryReadCode(VAddr vaddr) override {
        VideoCore::Bump(VideoCore::g_perf_counters.jit_translated_instructions);
        return memory.Read32OrNullopt(vaddr);
    }

    std::uint8_t MemoryRead8(VAddr vaddr) override {
        return memory.Read8(vaddr);
    }
    std::uint16_t MemoryRead16(VAddr vaddr) override {
        return memory.Read16(vaddr);
    }
    std::uint32_t MemoryRead32(VAddr vaddr) override {
        return memory.Read32(vaddr);
    }
    std::uint64_t MemoryRead64(VAddr vaddr) override {
        return memory.Read64(vaddr);
    }

    void MemoryWrite8(VAddr vaddr, std::uint8_t value) override {
        memory.Write8(vaddr, value);
    }
    void MemoryWrite16(VAddr vaddr, std::uint16_t value) override {
        memory.Write16(vaddr, value);
    }
    void MemoryWrite32(VAddr vaddr, std::uint32_t value) override {
        memory.Write32(vaddr, value);
    }
    void MemoryWrite64(VAddr vaddr, std::uint64_t value) override {
        memory.Write64(vaddr, value);
    }

    bool MemoryWriteExclusive8(u32 vaddr, u8 value, u8 expected) override {
        return memory.WriteExclusive8(vaddr, value, expected);
    }
    bool MemoryWriteExclusive16(u32 vaddr, u16 value, u16 expected) override {
        return memory.WriteExclusive16(vaddr, value, expected);
    }
    bool MemoryWriteExclusive32(u32 vaddr, u32 value, u32 expected) override {
        return memory.WriteExclusive32(vaddr, value, expected);
    }
    bool MemoryWriteExclusive64(u32 vaddr, u64 value, u64 expected) override {
        return memory.WriteExclusive64(vaddr, value, expected);
    }

    void InterpreterFallback(VAddr pc, std::size_t num_instructions) override {
        // Should never happen.
        UNREACHABLE_MSG("InterpeterFallback reached with pc = 0x{:08x}, code = 0x{:08x}, num = {}",
                        pc, MemoryReadCode(pc).value(), num_instructions);
    }

    void CallSVC(std::uint32_t swi) override {
        svc_context.CallSVC(swi);
    }

    void ExceptionRaised(VAddr pc, Dynarmic::A32::Exception exception) override {
        switch (exception) {
        case Dynarmic::A32::Exception::UndefinedInstruction:
        case Dynarmic::A32::Exception::UnpredictableInstruction:
        case Dynarmic::A32::Exception::DecodeError:
        case Dynarmic::A32::Exception::NoExecuteFault:
            break;
        case Dynarmic::A32::Exception::Breakpoint:
#ifdef ENABLE_GDBSTUB
            if (GDBStub::IsConnected()) {
                parent.SetPC(pc);
                parent.ServeBreak(SIGTRAP);
                return;
            }
#endif
            break;
        case Dynarmic::A32::Exception::SendEvent:
        case Dynarmic::A32::Exception::SendEventLocal:
        case Dynarmic::A32::Exception::WaitForInterrupt:
        case Dynarmic::A32::Exception::WaitForEvent:
        case Dynarmic::A32::Exception::Yield:
        case Dynarmic::A32::Exception::PreloadData:
        case Dynarmic::A32::Exception::PreloadDataWithIntentToWrite:
        case Dynarmic::A32::Exception::PreloadInstruction:
            return;
        }

        static constexpr auto ExceptionToString = [](Dynarmic::A32::Exception e) -> std::string {
            switch (e) {
            case Dynarmic::A32::Exception::UndefinedInstruction:
                return "UndefinedInstruction";
            case Dynarmic::A32::Exception::UnpredictableInstruction:
                return "UnpredictableInstruction";
            case Dynarmic::A32::Exception::DecodeError:
                return "DecodeError";
            case Dynarmic::A32::Exception::NoExecuteFault:
                return "NoExecuteFault";
            case Dynarmic::A32::Exception::Breakpoint:
                return "Breakpoint";
            default:
                return fmt::format("Unknown({})", e);
            }
        };

        parent.SetPC(pc);
#ifdef ENABLE_GDBSTUB
        if (GDBStub::IsConnected()) {
            parent.ServeBreak(SIGILL);
        } else
#endif
        {
            Core::ExceptionType exc_type;
            switch (exception) {
            case Dynarmic::A32::Exception::UndefinedInstruction:
            case Dynarmic::A32::Exception::UnpredictableInstruction:
            case Dynarmic::A32::Exception::DecodeError:
            case Dynarmic::A32::Exception::NoExecuteFault:
                exc_type = Core::ExceptionType::UndefinedInstruction;
                break;
            case Dynarmic::A32::Exception::Breakpoint:
                exc_type = Core::ExceptionType::Break;
                break;
            default:
                exc_type = Core::ExceptionType::UndefinedInstruction;
                break;
            }
            Core::LogException(parent.system, exc_type);
        }
    }

    void AddTicks(std::uint64_t ticks) override {
        parent.GetTimer().AddTicks(ticks);
    }
    std::uint64_t GetTicksRemaining() override {
        // In CPU cycles, like Nectar's budget, so both stop in the same places at any clock.
        return parent.GetTimer().GetTicksLeftInSlice();
    }
    std::uint64_t GetTicksForCode(bool is_thumb, VAddr, std::uint32_t instruction) override {
        return Core::TicksForInstruction(is_thumb, instruction);
    }

    ARM_Dynarmic& parent;
    Kernel::SVCContext svc_context;
    Memory::MemorySystem& memory;
};

ARM_Dynarmic::ARM_Dynarmic(Core::System& system_, Memory::MemorySystem& memory_, u32 core_id_,
                           std::shared_ptr<Core::Timing::Timer> timer_,
                           Core::ExclusiveMonitor& exclusive_monitor_)
    : ARM_Interface(core_id_, timer_), system(system_), memory(memory_),
      cb(std::make_unique<DynarmicUserCallbacks>(*this)),
      exclusive_monitor{dynamic_cast<Core::DynarmicExclusiveMonitor&>(exclusive_monitor_)} {
    SetPageTable(memory.GetCurrentPageTable());
}

ARM_Dynarmic::~ARM_Dynarmic() {
    if (aot_page_table) {
        system.frame_limiter.SetIdleTask({});
    }
}

MICROPROFILE_DEFINE(ARM_Jit, "ARM JIT", "ARM JIT", MP_RGB(255, 64, 64));

namespace {

/// HONEYBEE_AOT_STUDY=<path>: measures how well static discovery covers the code a game runs.
/// Discovery runs once on the title screen; every block compiled on demand is logged; both are
/// written as <path>.discovered and <path>.runtime.
struct AotStudy {
    std::string path;
    bool done = false;
    std::vector<u64> compile_log;
    std::thread discovery;
};

/// Compiles the game's code ahead of time on worker threads (HONEYBEE_AOT_THREADS, default: all but
/// four hardware threads); HONEYBEE_AOT=0 turns it off. Returns the number of compile threads.
std::size_t AotThreads() {
#if !HONEYBEE_ARCH(x86_64)
    return 0; // Dynarmic can only do this on x64.
#endif
    static const std::size_t threads = [] {
        const char* enabled = std::getenv("HONEYBEE_AOT");
        if (enabled && std::string_view{enabled} == "0") {
            return std::size_t{0};
        }
        if (const char* count = std::getenv("HONEYBEE_AOT_THREADS"); count && *count) {
            return static_cast<std::size_t>(std::max(1, std::atoi(count)));
        }
        const std::size_t hardware = std::thread::hardware_concurrency();
        return hardware > 5 ? hardware - 4 : std::size_t{1};
    }();
    return threads;
}

/// Compile threads while the game waits for the AOT at boot, when nothing else needs the CPU:
/// all but one hardware thread (HONEYBEE_AOT_BOOT_THREADS overrides; at most 16, each has its own
/// 64 MiB code region and the JIT's code must stay within about 2 GiB). 0 when the AOT is off or
/// HONEYBEE_AOT_BOOT=0 (then it starts in the background after the first frame instead).
std::size_t BootAotThreads() {
    static const std::size_t threads = [] {
        if (AotThreads() == 0) {
            return std::size_t{0};
        }
        if (const char* boot = std::getenv("HONEYBEE_AOT_BOOT");
            boot && std::string_view{boot} == "0") {
            return std::size_t{0};
        }
        if (const char* count = std::getenv("HONEYBEE_AOT_BOOT_THREADS"); count && *count) {
            return static_cast<std::size_t>(std::clamp(std::atoi(count), 1, 16));
        }
        const std::size_t hardware = std::max(std::thread::hardware_concurrency(), 2U);
        return std::min<std::size_t>(hardware - 1, 16);
    }();
    return threads;
}

/// Code regions the JIT reserves for AOT workers: enough for both pools.
std::size_t AotRegions() {
    return std::max(AotThreads(), BootAotThreads());
}

AotStudy* GetAotStudy() {
    static AotStudy* study = [] {
        const char* path = std::getenv("HONEYBEE_AOT_STUDY");
        return path && *path ? new AotStudy{path} : nullptr;
    }();
    return study;
}

/// Copies dynarmic's cumulative compile statistics into the frame perf counters (as deltas).
void PublishCompileStats() {
    struct Snapshot {
        u64 blocks, ir, translate_us, optimize_us, verify_us, emit_us, code_bytes, clears;
        u64 aot_blocks, aot_us, aot_adopted, aot_dropped;
    };
    static Snapshot last{};
    const auto& s = Dynarmic::GetCompileStats();
    const auto load = [](const std::atomic<std::uint64_t>& v) {
        return v.load(std::memory_order_relaxed);
    };
    const Snapshot now{load(s.blocks),
                       load(s.ir_instructions),
                       load(s.translate_ns) / 1000,
                       load(s.optimize_ns) / 1000,
                       load(s.verify_ns) / 1000,
                       load(s.emit_ns) / 1000,
                       load(s.code_bytes),
                       load(s.full_cache_clears),
                       load(s.aot_blocks),
                       load(s.aot_ns) / 1000,
                       load(s.aot_adopted),
                       load(s.aot_dropped)};
    if (now.blocks == last.blocks && now.clears == last.clears &&
        now.aot_blocks == last.aot_blocks && now.aot_adopted == last.aot_adopted &&
        now.aot_dropped == last.aot_dropped) {
        return;
    }
    auto& c = VideoCore::g_perf_counters;
    VideoCore::Bump(c.jit_blocks, now.blocks - last.blocks);
    VideoCore::Bump(c.jit_ir_instructions, now.ir - last.ir);
    VideoCore::Bump(c.jit_translate_us, now.translate_us - last.translate_us);
    VideoCore::Bump(c.jit_optimize_us, now.optimize_us - last.optimize_us);
    VideoCore::Bump(c.jit_verify_us, now.verify_us - last.verify_us);
    VideoCore::Bump(c.jit_emit_us, now.emit_us - last.emit_us);
    VideoCore::Bump(c.jit_code_bytes, now.code_bytes - last.code_bytes);
    VideoCore::Bump(c.jit_full_clears, now.clears - last.clears);
    VideoCore::Bump(c.aot_blocks, now.aot_blocks - last.aot_blocks);
    VideoCore::Bump(c.aot_us, now.aot_us - last.aot_us);
    VideoCore::Bump(c.aot_adopted, now.aot_adopted - last.aot_adopted);
    VideoCore::Bump(c.aot_dropped, now.aot_dropped - last.aot_dropped);
    last = now;
}
} // namespace

void ARM_Dynarmic::Run() {
    ASSERT(memory.GetCurrentPageTable() == current_page_table);
    MICROPROFILE_SCOPE(ARM_Jit);
    if (break_flag) [[unlikely]] {
        return;
    }

    if (aot) {
        if (current_page_table == aot_page_table) {
            if (aot_mode_predicted &&
                VideoCore::g_perf_counters.frames_presented.load(std::memory_order_relaxed) >= 1) {
                aot_mode_predicted = false;
                // Blocks compiled for another FPSCR mode never match: start over in the right one.
                if (jit->LocationFor(0, false) != aot->ArmLocationBase()) {
                    LOG_WARNING(Core_ARM11,
                                "AOT: the game runs with fpscr 0x{:08X}, not the predicted mode; "
                                "compiling again for it in the background",
                                jit->Fpscr());
                    aot.reset();
                    StartAot(AotThreads());
                }
            }
            if (aot) {
                VideoCore::ScopedPerfTimer perf_timer{VideoCore::g_perf_counters.aot_adopt_us};
                aot->Adopt();
            }
        }
    } else if (AotThreads() > 0 && GetID() == 0 &&
               VideoCore::g_perf_counters.frames_presented.load(std::memory_order_relaxed) >= 1) {
        StartAot(AotThreads());
    }

    {
        VideoCore::ScopedPerfTimer perf_timer{VideoCore::g_perf_counters.jit_run_us};
        std::optional<VideoCore::ScopedPerfTimer> core_timer;
        if (GetID() == 1) {
            core_timer.emplace(VideoCore::g_perf_counters.jit_run_core1_us);
        } else if (GetID() == 2) {
            core_timer.emplace(VideoCore::g_perf_counters.jit_run_core2_us);
        }
        jit->Run();
    }
    PublishCompileStats();

    if (AotStudy* study = GetAotStudy();
        study && !study->done && GetID() == 0 &&
        VideoCore::g_perf_counters.frames_presented.load(std::memory_order_relaxed) >= 120) {
        study->done = true;
        RunAotStudy();
    }
}

void ARM_Dynarmic::StartAot(std::size_t threads, std::optional<u32> fpscr) {
    const auto process = system.Kernel().GetCurrentProcess();
    if (!process || !process->codeset || process->codeset->CodeSegment().size == 0) {
        return;
    }
    auto snapshot =
        std::make_shared<const Aot::ProcessSnapshot>(Aot::TakeSnapshot(memory, *process));
    // The compiler takes the CPU mode its blocks are for from the JIT's current state.
    const u32 saved_cpsr = jit->Cpsr();
    const u32 saved_fpscr = jit->Fpscr();
    if (fpscr) {
        jit->SetCpsr(0x10); // User mode, ARM state: how the kernel starts the game's threads.
        jit->SetFpscr(*fpscr);
    }
    LOG_INFO(Core_ARM11, "AOT: compiling {} ({} KiB of code) for core {}, fpscr 0x{:08X}{}",
             process->codeset->name, snapshot->code.bytes.size() / 1024, GetID(), jit->Fpscr(),
             fpscr ? " (predicted)" : "");
    aot = std::make_unique<Aot::Compiler>(*jit, std::move(snapshot), threads);
    if (fpscr) {
        jit->SetCpsr(saved_cpsr);
        jit->SetFpscr(saved_fpscr);
    }
    aot_mode_predicted = fpscr.has_value();
    aot_page_table = current_page_table;
    jit->SetMissCallback([this](u64 location, const std::vector<u64>& successors) {
        if (aot) {
            aot->Prioritize(location, successors);
        }
    });
    system.frame_limiter.SetIdleTask([this](std::chrono::microseconds budget) {
        if (aot) {
            VideoCore::ScopedPerfTimer perf_timer{VideoCore::g_perf_counters.aot_idle_adopt_us};
            aot->AdoptFor(budget);
        }
    });
}

bool ARM_Dynarmic::StartBootCompile() {
    if (BootAotThreads() == 0 || GetID() != 0 || aot) {
        return false;
    }
    const auto process = system.Kernel().GetCurrentProcess();
    if (!process || !process->codeset || process->codeset->CodeSegment().size == 0) {
        return false;
    }
    // The game hasn't run yet, so its FPSCR mode has to be predicted from its code. The kernel
    // starts the main thread with default NaN, flush to zero and round towards zero (thread.cpp).
    constexpr u32 KernelFpscr = 0x03C00010;
    const auto snapshot = Aot::TakeSnapshot(memory, *process);
    const u32 fpscr = Aot::PredictFpscr(snapshot, KernelFpscr);
    StartAot(BootAotThreads(), fpscr);
    return aot != nullptr;
}

ARM_Interface::AheadOfTimeProgress ARM_Dynarmic::StepBootCompile(std::chrono::microseconds budget) {
    if (!aot) {
        return {};
    }
    aot->AdoptFor(budget);
    const auto progress = aot->GetProgress();
    return {progress.compiled, progress.found, progress.done};
}

void ARM_Dynarmic::EndBootCompile() {
    if (aot) {
        aot->LimitWorkers(AotThreads());
    }
}

void ARM_Dynarmic::RunAotStudy() {
    AotStudy& study = *GetAotStudy();
    const auto process = system.Kernel().GetCurrentProcess();
    if (!process || !process->codeset) {
        return;
    }
    auto snapshot =
        std::make_shared<const Aot::ProcessSnapshot>(Aot::TakeSnapshot(memory, *process));
    const auto* code = &snapshot->code;
    std::vector<Aot::Seed> seeds = Aot::FindSeeds(*snapshot);

    std::array<std::size_t, static_cast<std::size_t>(Aot::SeedKind::Count)> per_kind{};
    for (const auto& seed : seeds) {
        per_kind[static_cast<std::size_t>(seed.kind)]++;
    }
    LOG_INFO(Core_ARM11,
             "AOT study: code 0x{:08X}+0x{:X}, cpsr 0x{:08X} fpscr 0x{:08X}, seeds entry {} "
             "arm-call {} arm-prologue {} arm-branch {} code-pointer {} thumb {}",
             code->base, code->bytes.size(), jit->Cpsr(), jit->Fpscr(), per_kind[0], per_kind[1],
             per_kind[2], per_kind[3], per_kind[4], per_kind[5]);

    // Discovery runs on its own thread from the snapshot, so emulation keeps going. Layers add
    // one kind of seed each; blocks reached by earlier layers are not translated again.
    study.discovery = std::thread([path = study.path, snapshot, code, seeds = std::move(seeds),
                                   cpsr = jit->Cpsr(), fpscr = jit->Fpscr()] {
        if (FILE* dump = std::fopen((path + ".code").c_str(), "wb")) {
            std::fwrite(code->bytes.data(), 1, code->bytes.size(), dump);
            std::fclose(dump);
        }
        Aot::SnapshotTranslator translator(snapshot, cpsr, fpscr);
        auto& discovery_jit = translator.Jit();
        FILE* out = std::fopen((path + ".discovered").c_str(), "w");
        if (!out) {
            return;
        }
        std::fprintf(out, "# code %u %zu\n", code->base, code->bytes.size());
        std::unordered_set<u64> reached;
        const auto known = [&reached](u64 location) { return reached.count(location) != 0; };
        for (std::size_t layer = 0; layer < static_cast<std::size_t>(Aot::SeedKind::Count);
             layer++) {
            std::vector<u64> entries;
            for (const auto& seed : seeds) {
                if (static_cast<std::size_t>(seed.kind) == layer) {
                    entries.push_back(discovery_jit.LocationFor(seed.pc, seed.thumb));
                }
            }
            const auto start = std::chrono::steady_clock::now();
            const auto blocks = discovery_jit.DiscoverBlocks(entries, 4'000'000, known);
            const auto ms = std::chrono::duration_cast<std::chrono::milliseconds>(
                                std::chrono::steady_clock::now() - start)
                                .count();
            u64 instruction_bytes = 0;
            for (const auto& block : blocks) {
                reached.insert(block.location);
                const u32 pc = static_cast<u32>(block.location);
                instruction_bytes += block.end_pc - pc;
                std::fprintf(out, "%zu %u %u %u\n", layer, pc,
                             static_cast<u32>((block.location >> 32) & 1), block.end_pc);
            }
            LOG_INFO(Core_ARM11,
                     "AOT study: layer {} added {} blocks ({} bytes of instructions), {} total, "
                     "{} ms",
                     layer, blocks.size(), instruction_bytes, reached.size(), ms);
        }
        std::fclose(out);
    });
}

void ARM_Dynarmic::Step() {
    if (break_flag) [[unlikely]] {
        return;
    }

    jit->Step();
}

void ARM_Dynarmic::SetPC(u32 pc) {
    jit->Regs()[15] = pc;
}

u32 ARM_Dynarmic::GetPC() const {
    return jit->Regs()[15];
}

u32 ARM_Dynarmic::GetReg(int index) const {
    return jit->Regs()[index];
}

void ARM_Dynarmic::SetReg(int index, u32 value) {
    jit->Regs()[index] = value;
}

u32 ARM_Dynarmic::GetVFPReg(int index) const {
    return jit->ExtRegs()[index];
}

void ARM_Dynarmic::SetVFPReg(int index, u32 value) {
    jit->ExtRegs()[index] = value;
}

u32 ARM_Dynarmic::GetVFPSystemReg(VFPSystemRegister reg) const {
    switch (reg) {
    case VFP_FPSCR:
        return jit->Fpscr();
    case VFP_FPEXC:
        return fpexc;
    default:
        UNREACHABLE_MSG("Unknown VFP system register: {}", reg);
    }

    return UINT_MAX;
}

void ARM_Dynarmic::SetVFPSystemReg(VFPSystemRegister reg, u32 value) {
    switch (reg) {
    case VFP_FPSCR:
        jit->SetFpscr(value);
        return;
    case VFP_FPEXC:
        fpexc = value;
        return;
    default:
        UNREACHABLE_MSG("Unknown VFP system register: {}", reg);
    }
}

u32 ARM_Dynarmic::GetCPSR() const {
    return jit->Cpsr();
}

void ARM_Dynarmic::SetCPSR(u32 cpsr) {
    jit->SetCpsr(cpsr);
}

u32 ARM_Dynarmic::GetCP15Register(CP15Register reg) const {
    switch (reg) {
    case CP15_THREAD_UPRW:
        return cp15_state.cp15_thread_uprw;
    case CP15_THREAD_URO:
        return cp15_state.cp15_thread_uro;
    default:
        UNREACHABLE_MSG("Unknown CP15 register: {}", reg);
    }

    return 0;
}

void ARM_Dynarmic::SetCP15Register(CP15Register reg, u32 value) {
    switch (reg) {
    case CP15_THREAD_UPRW:
        cp15_state.cp15_thread_uprw = value;
        return;
    case CP15_THREAD_URO:
        cp15_state.cp15_thread_uro = value;
        return;
    default:
        UNREACHABLE_MSG("Unknown CP15 register: {}", reg);
    }
}

void ARM_Dynarmic::SaveContext(ThreadContext& ctx) {
    ctx.cpu_registers = jit->Regs();
    ctx.cpsr = jit->Cpsr();
    ctx.fpu_registers = jit->ExtRegs();
    ctx.fpscr = jit->Fpscr();
    ctx.fpexc = fpexc;
}

void ARM_Dynarmic::LoadContext(const ThreadContext& ctx) {
    jit->Regs() = ctx.cpu_registers;
    jit->SetCpsr(ctx.cpsr);
    jit->ExtRegs() = ctx.fpu_registers;
    jit->SetFpscr(ctx.fpscr);
    fpexc = ctx.fpexc;
}

void ARM_Dynarmic::PrepareReschedule() {
    if (jit->IsExecuting()) {
        jit->HaltExecution();
    }
}

void ARM_Dynarmic::ClearInstructionCache() {
    VideoCore::Bump(VideoCore::g_perf_counters.jit_cache_clears);
    aot.reset();
    for (const auto& j : jits) {
        j.second->ClearCache();
    }
}

void ARM_Dynarmic::InvalidateCacheRange(u32 start_address, std::size_t length) {
    VideoCore::Bump(VideoCore::g_perf_counters.jit_invalidations);
    // Ahead-of-time blocks overlapping the range are dropped by the JIT (their snapshot of the
    // code is stale there); that code is compiled on demand from now on.
    VideoCore::Bump(VideoCore::g_perf_counters.jit_invalidated_bytes, length);
    jit->InvalidateCacheRange(start_address, length);
}

void ARM_Dynarmic::ClearExclusiveState() {
    jit->ClearExclusiveState();
}

std::shared_ptr<Memory::PageTable> ARM_Dynarmic::GetPageTable() const {
    return current_page_table;
}

void ARM_Dynarmic::SetPageTable(const std::shared_ptr<Memory::PageTable>& page_table) {
    current_page_table = page_table;
    ThreadContext ctx{};
    if (jit) {
        SaveContext(ctx);
    }

    auto iter = jits.find(current_page_table);
    if (iter != jits.end()) {
        jit = iter->second.get();
        LoadContext(ctx);
        return;
    }

    auto new_jit = MakeJit();
    jit = new_jit.get();
    LoadContext(ctx);
    jits.emplace(current_page_table, std::move(new_jit));
}

void ARM_Dynarmic::ServeBreak([[maybe_unused]] int signal) {
#ifdef ENABLE_GDBSTUB
    GDBStub::Break(signal);
#endif
}

std::unique_ptr<Dynarmic::A32::Jit> ARM_Dynarmic::MakeJit() {
    Dynarmic::A32::UserConfig config;
    config.callbacks = cb.get();
    if (current_page_table) {
        config.page_table = &current_page_table->GetPointerArray();
    }
    config.coprocessors[15] = std::make_shared<DynarmicCP15>(cp15_state);
    config.define_unpredictable_behaviour = true;

    // Multi-process state
    config.processor_id = GetID();
    config.global_monitor = &exclusive_monitor.monitor;
    if (GetID() == 0) {
        config.aot_compilers = AotRegions();
    }

    auto new_jit = std::make_unique<Dynarmic::A32::Jit>(config);
    if (AotStudy* study = GetAotStudy()) {
        new_jit->SetCompileLog(&study->compile_log);
    }
    return new_jit;
}

void WriteAotStudy() {
    AotStudy* study = GetAotStudy();
    if (!study) {
        return;
    }
    if (study->discovery.joinable()) {
        study->discovery.join();
    }
    FILE* out = std::fopen((study->path + ".runtime").c_str(), "w");
    if (!out) {
        return;
    }
    std::unordered_set<u64> unique(study->compile_log.begin(), study->compile_log.end());
    for (const u64 location : unique) {
        std::fprintf(out, "%u %u %u\n", static_cast<u32>(location),
                     static_cast<u32>((location >> 32) & 1),
                     static_cast<u32>(location >> 32) & 0x07F70000);
    }
    std::fclose(out);
}

} // namespace Core
