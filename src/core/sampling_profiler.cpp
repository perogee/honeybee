// Copyright 2026 Honeybee Emulator Project
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include "core/sampling_profiler.h"

// Uses MSVC structured exception handling (__try/__except); MinGW builds get the stubs.
#if defined(_WIN32) && defined(_MSC_VER)

#include <algorithm>
#include <atomic>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <mutex>
#include <string>
#include <thread>
#include <unordered_map>
#include <vector>
#include <dbghelp.h>
#include <psapi.h>
#include <timeapi.h>
#include <windows.h>
#include "common/common_types.h"
#include "common/logging/log.h"
#include "video_core/perf_counters.h"

#pragma comment(lib, "dbghelp.lib")
#pragma comment(lib, "winmm.lib")

namespace Core::SamplingProfiler {

namespace {

constexpr std::size_t MaxDepth = 48;
constexpr std::size_t MaxSamples = 200'000;

struct Sample {
    u64 frame;
    u32 depth;
    DWORD64 pcs[MaxDepth];
};

/**
 * A loaded image's unwind table (.pdata), read once at start so that the sampler never calls
 * RtlLookupFunctionEntry while the target is suspended: that takes the process-wide function
 * table lock, which the target may hold (dynarmic registers tables when it creates a JIT).
 */
struct Module {
    DWORD64 base;
    DWORD64 end;
    RUNTIME_FUNCTION* functions;
    std::size_t count;
};

struct State {
    std::string path;
    std::vector<Module> modules; // Sorted by base.
    HANDLE target = nullptr;
    ULONG_PTR stack_low = 0, stack_high = 0; // Target thread's stack bounds.
    std::thread sampler;
    std::atomic<bool> stop{false};
    std::vector<Sample> samples; // Reserved up front: nothing allocates while the target is
                                 // suspended (it may hold the heap lock).
};

std::mutex state_mutex;
State* state = nullptr;

std::vector<Module> ReadModules() {
    std::vector<Module> modules;
    HMODULE handles[1024];
    DWORD needed = 0;
    if (!EnumProcessModules(GetCurrentProcess(), handles, sizeof(handles), &needed)) {
        return modules;
    }
    const std::size_t count = std::min<std::size_t>(needed / sizeof(HMODULE), std::size(handles));
    for (std::size_t i = 0; i < count; ++i) {
        auto* const base = reinterpret_cast<u8*>(handles[i]);
        const auto* dos = reinterpret_cast<const IMAGE_DOS_HEADER*>(base);
        const auto* nt = reinterpret_cast<const IMAGE_NT_HEADERS64*>(base + dos->e_lfanew);
        const auto& dir = nt->OptionalHeader.DataDirectory[IMAGE_DIRECTORY_ENTRY_EXCEPTION];
        if (dir.VirtualAddress == 0 || dir.Size == 0) {
            continue;
        }
        modules.push_back({reinterpret_cast<DWORD64>(base),
                           reinterpret_cast<DWORD64>(base) + nt->OptionalHeader.SizeOfImage,
                           reinterpret_cast<RUNTIME_FUNCTION*>(base + dir.VirtualAddress),
                           dir.Size / sizeof(RUNTIME_FUNCTION)});
    }
    std::sort(modules.begin(), modules.end(),
              [](const Module& a, const Module& b) { return a.base < b.base; });
    return modules;
}

/// Lock-free replacement for RtlLookupFunctionEntry over the modules read at start.
RUNTIME_FUNCTION* LookupFunction(const std::vector<Module>& modules, DWORD64 pc,
                                 DWORD64& image_base) {
    auto it = std::upper_bound(modules.begin(), modules.end(), pc,
                               [](DWORD64 value, const Module& m) { return value < m.base; });
    if (it == modules.begin()) {
        return nullptr;
    }
    const Module& m = *--it;
    if (pc >= m.end) {
        return nullptr;
    }
    const auto rva = static_cast<DWORD>(pc - m.base);
    RUNTIME_FUNCTION* first = m.functions;
    RUNTIME_FUNCTION* last = m.functions + m.count;
    auto* f = std::upper_bound(first, last, rva, [](DWORD value, const RUNTIME_FUNCTION& e) {
        return value < e.BeginAddress;
    });
    image_base = m.base;
    if (f == first || rva >= (--f)->EndAddress) {
        return nullptr; // Leaf function without unwind data.
    }
    return f;
}

void WalkFrames(const std::vector<Module>& modules, CONTEXT& ctx, DWORD64* pcs, u32& depth,
                ULONG_PTR stack_low, ULONG_PTR stack_high) {
    while (depth < MaxDepth && ctx.Rip != 0) {
        pcs[depth++] = ctx.Rip;
        if (ctx.Rsp < stack_low || ctx.Rsp + 8 > stack_high) {
            return;
        }
        DWORD64 image_base = 0;
        RUNTIME_FUNCTION* function = LookupFunction(modules, ctx.Rip, image_base);
        if (image_base == 0) {
            return; // JIT code or an image loaded after start: no reliable way to unwind.
        }
        if (function) {
            void* handler_data = nullptr;
            DWORD64 establisher_frame = 0;
            RtlVirtualUnwind(UNW_FLAG_NHANDLER, image_base, ctx.Rip, function, &ctx, &handler_data,
                             &establisher_frame, nullptr);
        } else {
            ctx.Rip = *reinterpret_cast<const DWORD64*>(ctx.Rsp);
            ctx.Rsp += 8;
        }
    }
}

/**
 * Walks the suspended thread's stack from its context. Frames without unwind data are leaf
 * functions whose return address is on top of the stack. JIT code has no real unwind data, so
 * frames above it can be wrong; the walk stops as soon as the stack pointer leaves the thread's
 * stack, and any fault while reading is contained.
 */
u32 Walk(const std::vector<Module>& modules, CONTEXT ctx, DWORD64* pcs, ULONG_PTR stack_low,
         ULONG_PTR stack_high) {
    u32 depth = 0;
    __try {
        WalkFrames(modules, ctx, pcs, depth, stack_low, stack_high);
    } __except (EXCEPTION_EXECUTE_HANDLER) {
    }
    return depth;
}

void SamplerLoop(State* s) {
    SetThreadPriority(GetCurrentThread(), THREAD_PRIORITY_TIME_CRITICAL);
    timeBeginPeriod(1);
    while (!s->stop.load(std::memory_order_relaxed) && s->samples.size() < MaxSamples) {
        Sleep(1);
        if (SuspendThread(s->target) == static_cast<DWORD>(-1)) {
            break;
        }
        CONTEXT ctx{};
        ctx.ContextFlags = CONTEXT_FULL;
        if (GetThreadContext(s->target, &ctx)) {
            Sample& sample = s->samples.emplace_back();
            sample.frame =
                VideoCore::g_perf_counters.frames_presented.load(std::memory_order_relaxed);
            sample.depth = Walk(s->modules, ctx, sample.pcs, s->stack_low, s->stack_high);
        }
        ResumeThread(s->target);
    }
    timeEndPeriod(1);
}

std::string Symbolize(HANDLE process, DWORD64 pc) {
    alignas(SYMBOL_INFO) char buffer[sizeof(SYMBOL_INFO) + MAX_SYM_NAME];
    auto* symbol = reinterpret_cast<SYMBOL_INFO*>(buffer);
    symbol->SizeOfStruct = sizeof(SYMBOL_INFO);
    symbol->MaxNameLen = MAX_SYM_NAME;
    DWORD64 displacement = 0;
    if (SymFromAddr(process, pc, &displacement, symbol)) {
        return std::string(symbol->Name, symbol->NameLen);
    }
    HMODULE module = nullptr;
    if (GetModuleHandleExA(GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS |
                               GET_MODULE_HANDLE_EX_FLAG_UNCHANGED_REFCOUNT,
                           reinterpret_cast<LPCSTR>(pc), &module)) {
        char name[MAX_PATH] = {};
        GetModuleFileNameA(module, name, MAX_PATH);
        const char* base = std::strrchr(name, '\\');
        return std::string(base ? base + 1 : name) + "!?";
    }
    return "[jit code]";
}

} // namespace

void StartForCurrentThread() {
    const char* path = std::getenv("HONEYBEE_SAMPLE_PROFILE");
    if (!path || !*path) {
        return;
    }
    std::scoped_lock lock{state_mutex};
    if (state) {
        return;
    }
    auto* s = new State;
    s->path = path;
    if (!DuplicateHandle(GetCurrentProcess(), GetCurrentThread(), GetCurrentProcess(), &s->target,
                         THREAD_SUSPEND_RESUME | THREAD_GET_CONTEXT | THREAD_QUERY_INFORMATION,
                         FALSE, 0)) {
        delete s;
        return;
    }
    GetCurrentThreadStackLimits(&s->stack_low, &s->stack_high);
    s->modules = ReadModules();
    s->samples.reserve(MaxSamples);
    s->sampler = std::thread(SamplerLoop, s);
    state = s;
    LOG_INFO(Core, "Sampling profiler started, writing to {}", s->path);
}

void StopAndWrite() {
    std::scoped_lock lock{state_mutex};
    if (!state) {
        return;
    }
    State* s = state;
    state = nullptr;
    s->stop = true;
    s->sampler.join();
    CloseHandle(s->target);

    const HANDLE process = GetCurrentProcess();
    SymSetOptions(SYMOPT_UNDNAME | SYMOPT_DEFERRED_LOADS);
    SymInitialize(process, nullptr, TRUE);

    std::unordered_map<DWORD64, u32> pc_ids;
    std::unordered_map<std::string, u32> name_ids;
    std::vector<std::string> names;
    const auto id_of = [&](DWORD64 pc) {
        const auto [it, inserted] = pc_ids.try_emplace(pc, 0);
        if (inserted) {
            std::string name = Symbolize(process, pc);
            const auto [nit, new_name] = name_ids.try_emplace(name, static_cast<u32>(names.size()));
            if (new_name) {
                names.push_back(std::move(name));
            }
            it->second = nit->second;
        }
        return it->second;
    };

    if (FILE* out = std::fopen((s->path + ".samples").c_str(), "w")) {
        for (const Sample& sample : s->samples) {
            std::fprintf(out, "%llu\t", static_cast<unsigned long long>(sample.frame));
            for (u32 i = 0; i < sample.depth; ++i) {
                std::fprintf(out, i ? ",%u" : "%u", id_of(sample.pcs[i]));
            }
            std::fputc('\n', out);
        }
        std::fclose(out);
    }
    if (FILE* out = std::fopen((s->path + ".syms").c_str(), "w")) {
        for (std::size_t i = 0; i < names.size(); ++i) {
            std::fprintf(out, "%zu\t%s\n", i, names[i].c_str());
        }
        std::fclose(out);
    }
    SymCleanup(process);
    LOG_INFO(Core, "Sampling profiler wrote {} samples to {}", s->samples.size(), s->path);
    delete s;
}

} // namespace Core::SamplingProfiler

#else

namespace Core::SamplingProfiler {
void StartForCurrentThread() {}
void StopAndWrite() {}
} // namespace Core::SamplingProfiler

#endif
