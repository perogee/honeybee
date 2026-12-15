/* This file is part of the dynarmic project.
 * Copyright (c) 2016 MerryMage
 * SPDX-License-Identifier: 0BSD
 */

#include <atomic>
#include <chrono>
#include <deque>
#include <functional>
#include <memory>
#include <mutex>

#ifdef _MSC_VER
#    include <intrin.h>
#endif

#include <boost/icl/interval_set.hpp>
#include <fmt/format.h>
#include <mcl/assert.hpp>
#include <mcl/bit_cast.hpp>
#include <mcl/scope_exit.hpp>
#include <mcl/stdint.hpp>

#include "dynarmic/backend/x64/a32_emit_x64.h"
#include "dynarmic/backend/x64/a32_jitstate.h"
#include "dynarmic/backend/x64/block_of_code.h"
#include "dynarmic/backend/x64/callback.h"
#include "dynarmic/backend/x64/devirtualize.h"
#include "dynarmic/backend/x64/jitstate_info.h"
#include "dynarmic/common/atomic.h"
#include "dynarmic/common/variant_util.h"
#include "dynarmic/common/x64_disassemble.h"
#include "dynarmic/frontend/A32/translate/a32_translate.h"
#include "dynarmic/interface/A32/a32.h"
#include "dynarmic/interface/compile_stats.h"
#include "dynarmic/ir/basic_block.h"
#include "dynarmic/ir/location_descriptor.h"
#include "dynarmic/ir/opcodes.h"
#include "dynarmic/ir/opt/passes.h"
#include "dynarmic/ir/terminal.h"
#include <tsl/robin_map.h>
#include <tsl/robin_set.h>

namespace Dynarmic {

CompileStats& GetCompileStats() {
    static CompileStats stats;
    return stats;
}

}  // namespace Dynarmic

namespace Dynarmic::A32 {

using namespace Backend::X64;

namespace {
/// Makes this thread's instruction fetch see code written by other threads (x86 cross-modifying
/// code: execute a serializing instruction before running it).
void SerializeInstructionFetch() {
#ifdef _MSC_VER
    int regs[4];
    __cpuid(regs, 0);
#else
    unsigned eax = 0, ebx, ecx = 0, edx;
    asm volatile("cpuid" : "+a"(eax), "=b"(ebx), "+c"(ecx), "=d"(edx)::"memory");
#endif
}

std::uint64_t CompileClockNs() {
    return static_cast<std::uint64_t>(std::chrono::duration_cast<std::chrono::nanoseconds>(std::chrono::steady_clock::now().time_since_epoch()).count());
}
}  // namespace

static RunCodeCallbacks GenRunCodeCallbacks(A32::UserCallbacks* cb, CodePtr (*LookupBlock)(void* lookup_block_arg), void* arg, const A32::UserConfig& conf) {
    return RunCodeCallbacks{
        std::make_unique<ArgCallback>(LookupBlock, reinterpret_cast<u64>(arg)),
        std::make_unique<ArgCallback>(Devirtualize<&A32::UserCallbacks::AddTicks>(cb)),
        std::make_unique<ArgCallback>(Devirtualize<&A32::UserCallbacks::GetTicksRemaining>(cb)),
        conf.enable_cycle_counting,
    };
}

static std::function<void(BlockOfCode&)> GenRCP(const A32::UserConfig& conf) {
    return [conf](BlockOfCode& code) {
        if (conf.page_table) {
            code.mov(code.r14, mcl::bit_cast<u64>(conf.page_table));
        }
        if (conf.fastmem_pointer) {
            code.mov(code.r13, *conf.fastmem_pointer);
        }
    };
}

static Optimization::PolyfillOptions GenPolyfillOptions(const BlockOfCode& code) {
    return Optimization::PolyfillOptions{
        .sha256 = !code.HasHostFeature(HostFeature::SHA),
        .vector_multiply_widen = true,
    };
}

struct Jit::Impl {
    friend struct AotCompilerImpl;

private:
    // Defined in the private section below; GCC and Clang require the same access here.
    struct AotReady;

public:

    Impl(Jit* jit, A32::UserConfig conf)
            : block_of_code(GenRunCodeCallbacks(conf.callbacks, &GetCurrentBlockThunk, this, conf), JitStateInfo{jit_state}, conf.code_cache_size + conf.aot_compilers * conf.aot_code_size, GenRCP(conf), conf.code_cache_size)
            , emitter(block_of_code, conf, jit)
            , polyfill_options(GenPolyfillOptions(block_of_code))
            , conf(std::move(conf))
            , jit_interface(jit) {}

    ~Impl();

    HaltReason Run() {
        ASSERT(!jit_interface->is_executing);
        PerformRequestedCacheInvalidation(static_cast<HaltReason>(Atomic::Load(&jit_state.halt_reason)));

        jit_interface->is_executing = true;
        SCOPE_EXIT {
            jit_interface->is_executing = false;
        };

        const CodePtr current_codeptr = [this] {
            // RSB optimization
            const u32 new_rsb_ptr = (jit_state.rsb_ptr - 1) & A32JitState::RSBPtrMask;
            if (jit_state.GetUniqueHash() == jit_state.rsb_location_descriptors[new_rsb_ptr]) {
                jit_state.rsb_ptr = new_rsb_ptr;
                return reinterpret_cast<CodePtr>(jit_state.rsb_codeptrs[new_rsb_ptr]);
            }

            return GetCurrentBlock();
        }();

        const HaltReason hr = block_of_code.RunCode(&jit_state, current_codeptr);

        PerformRequestedCacheInvalidation(hr);

        return hr;
    }

    HaltReason Step() {
        ASSERT(!jit_interface->is_executing);
        PerformRequestedCacheInvalidation(static_cast<HaltReason>(Atomic::Load(&jit_state.halt_reason)));

        jit_interface->is_executing = true;
        SCOPE_EXIT {
            jit_interface->is_executing = false;
        };

        const HaltReason hr = block_of_code.StepCode(&jit_state, GetCurrentSingleStep());

        PerformRequestedCacheInvalidation(hr);

        return hr;
    }

    void ClearCache() {
        std::unique_lock lock{invalidation_mutex};
        invalidate_entire_cache = true;
        HaltExecution(HaltReason::CacheInvalidation);
    }

    void InvalidateCacheRange(std::uint32_t start_address, std::size_t length) {
        std::unique_lock lock{invalidation_mutex};
        invalid_cache_ranges.add(boost::icl::discrete_interval<u32>::closed(start_address, static_cast<u32>(start_address + length - 1)));
        HaltExecution(HaltReason::CacheInvalidation);
    }

    void Reset() {
        ASSERT(!jit_interface->is_executing);
        jit_state = {};
    }

    void HaltExecution(HaltReason hr) {
        Atomic::Or(&jit_state.halt_reason, static_cast<u32>(hr));
    }

    void ClearHalt(HaltReason hr) {
        Atomic::And(&jit_state.halt_reason, ~static_cast<u32>(hr));
    }

    void ClearExclusiveState() {
        jit_state.exclusive_state = 0;
    }

    std::array<u32, 16>& Regs() {
        return jit_state.Reg;
    }

    const std::array<u32, 16>& Regs() const {
        return jit_state.Reg;
    }

    std::array<u32, 64>& ExtRegs() {
        return jit_state.ExtReg;
    }

    const std::array<u32, 64>& ExtRegs() const {
        return jit_state.ExtReg;
    }

    u32 Cpsr() const {
        return jit_state.Cpsr();
    }

    void SetCpsr(u32 value) {
        return jit_state.SetCpsr(value);
    }

    u32 Fpscr() const {
        return jit_state.Fpscr();
    }

    void SetFpscr(u32 value) {
        return jit_state.SetFpscr(value);
    }

    void DumpDisassembly() const {
        const size_t size = reinterpret_cast<const char*>(block_of_code.getCurr()) - reinterpret_cast<const char*>(block_of_code.GetCodeBegin());
        Common::DumpDisassembledX64(block_of_code.GetCodeBegin(), size);
    }

    std::vector<std::string> Disassemble() const {
        const size_t size = reinterpret_cast<const char*>(block_of_code.getCurr()) - reinterpret_cast<const char*>(block_of_code.GetCodeBegin());
        return Common::DisassembleX64(block_of_code.GetCodeBegin(), size);
    }

    u64 LocationFor(u32 pc, bool thumb) const {
        const A32::LocationDescriptor current{GetCurrentLocation()};
        return A32::LocationDescriptor{current.SetPC(pc).SetTFlag(thumb).SetIT({}).SetSingleStepping(false)}.UniqueHash();
    }

    std::vector<DiscoveredBlock> DiscoverBlocks(const std::vector<u64>& entries, size_t max_blocks, const std::function<bool(u64)>& known) {
        tsl::robin_set<u64> seen;
        std::deque<u64> queue;
        std::vector<DiscoveredBlock> order;
        const auto push = [&](u64 location) {
            if (seen.insert(location).second && !(known && known(location))) {
                queue.push_back(location);
            }
        };
        for (const u64 entry : entries) {
            push(entry);
        }
        while (!queue.empty() && order.size() < max_blocks) {
            const u64 location = queue.front();
            queue.pop_front();
            const IR::Block block = A32::Translate(A32::LocationDescriptor{IR::LocationDescriptor{location}}, conf.callbacks, {conf.arch_version, conf.define_unpredictable_behaviour, conf.hook_hint_instructions});
            CollectSuccessors(block, push);
            order.push_back({location, A32::LocationDescriptor{block.EndLocation()}.PC()});
        }
        return order;
    }

    void SetCompileLog(std::vector<u64>* log) {
        compile_log = log;
    }

    void SetMissCallback(Jit::MissCallback callback) {
        miss_callback = std::move(callback);
    }

    size_t AdoptAotBlocks(size_t max_blocks) {
        if (aot_pending_count.load(std::memory_order_relaxed) == 0) {
            return 0;
        }
        std::vector<AotReady> ready;
        {
            std::scoped_lock lock{aot_mutex};
            while (ready.size() < max_blocks && !aot_order.empty()) {
                const u64 location = aot_order.front();
                aot_order.pop_front();
                // Blocks adopted early (on lookup) are no longer pending.
                // Erase by key: erase(iterator) looks for the next element, a scan over empty
                // buckets that grows as the map drains.
                if (const auto it = aot_pending.find(location); it != aot_pending.end()) {
                    ready.push_back(std::move(it.value()));
                    aot_pending.erase(location);
                }
            }
            aot_pending_count.store(aot_pending.size(), std::memory_order_relaxed);
        }
        bool adopted = false;
        for (AotReady& item : ready) {
            adopted |= AdoptOne(item);
        }
        if (adopted) {
            SerializeInstructionFetch();
        }
        return ready.size();
    }

    void ReserveBlocks(size_t count) {
        emitter.ReserveBlocks(count);
        std::scoped_lock lock{aot_mutex};
        aot_pending.reserve(count);
    }

private:
    /// Locations execution can continue to from a translated (not yet optimized) block: terminal
    /// links, the location a conditional block skips to when its condition fails, and the return
    /// sites of calls (pushed onto the return stack buffer).
    template<typename Push>
    static void CollectSuccessors(const IR::Block& block, Push&& push) {
        for (const auto& inst : block) {
            if (inst.GetOpcode() == IR::Opcode::PushRSB) {
                push(inst.GetArg(0).GetU64());
            }
        }
        VisitSuccessors(block.GetTerminal(), push);
        if (block.HasConditionFailedLocation()) {
            push(block.ConditionFailedLocation().Value());
        }
    }

    static void OptimizeBlock(IR::Block& ir_block, const A32::UserConfig& conf, const Optimization::PolyfillOptions& polyfill_options) {
        Optimization::PolyfillPass(ir_block, polyfill_options);
        Optimization::NamingPass(ir_block);
        if (conf.HasOptimization(OptimizationFlag::GetSetElimination) && !conf.check_halt_on_memory_access) {
            Optimization::A32GetSetElimination(ir_block, {.convert_nz_to_nzc = true});
            Optimization::DeadCodeElimination(ir_block);
        }
        if (conf.HasOptimization(OptimizationFlag::ConstProp)) {
            Optimization::A32ConstantMemoryReads(ir_block, conf.callbacks);
            Optimization::ConstantPropagation(ir_block);
            Optimization::DeadCodeElimination(ir_block);
        }
        Optimization::IdentityRemovalPass(ir_block);
    }

    template<typename Push>
    static void VisitSuccessors(const IR::Terminal& terminal, Push& push) {
        Common::VisitVariant<void>(terminal, [&](const auto& t) {
            using T = std::decay_t<decltype(t)>;
            if constexpr (std::is_same_v<T, IR::Term::LinkBlock> || std::is_same_v<T, IR::Term::LinkBlockFast>) {
                push(t.next.Value());
            } else if constexpr (std::is_same_v<T, IR::Term::If> || std::is_same_v<T, IR::Term::CheckBit>) {
                VisitSuccessors(t.then_, push);
                VisitSuccessors(t.else_, push);
            } else if constexpr (std::is_same_v<T, IR::Term::CheckHalt>) {
                VisitSuccessors(t.else_, push);
            }
        });
    }

    static CodePtr GetCurrentBlockThunk(void* this_voidptr) {
        Jit::Impl& this_ = *static_cast<Jit::Impl*>(this_voidptr);
        return this_.GetCurrentBlock();
    }

    IR::LocationDescriptor GetCurrentLocation() const {
        return IR::LocationDescriptor{jit_state.GetUniqueHash()};
    }

    CodePtr GetCurrentBlock() {
        return GetBasicBlock(GetCurrentLocation()).entrypoint;
    }

    CodePtr GetCurrentSingleStep() {
        return GetBasicBlock(A32::LocationDescriptor{GetCurrentLocation()}.SetSingleStepping(true)).entrypoint;
    }

    /// Adopts a finished ahead-of-time block now if it is compiled already but still pending.
    std::optional<A32EmitX64::BlockDescriptor> AdoptPendingAot(IR::LocationDescriptor descriptor) {
        if (aot_pending_count.load(std::memory_order_relaxed) == 0) {
            return std::nullopt;
        }
        std::optional<AotReady> item;
        {
            std::scoped_lock lock{aot_mutex};
            if (const auto it = aot_pending.find(descriptor.Value()); it != aot_pending.end()) {
                item = std::move(it.value());
                aot_pending.erase(descriptor.Value());
                aot_pending_count.store(aot_pending.size(), std::memory_order_relaxed);
            }
        }
        if (!item || !AdoptOne(*item)) {
            return std::nullopt;
        }
        SerializeInstructionFetch();
        return emitter.GetBasicBlock(descriptor);
    }

    bool AdoptOne(AotReady& item) {
        CompileStats& stats = GetCompileStats();
        // Compiled before a full clear, from code that has changed since, or compiled on demand
        // in the meantime.
        const u32 pc = A32::LocationDescriptor{item.block.descriptor}.PC();
        if (item.generation != full_clear_generation.load()
            || (!aot_stale_ranges.empty() && boost::icl::intersects(aot_stale_ranges, boost::icl::discrete_interval<u32>::closed(pc, item.end_pc - 1)))
            || emitter.GetBasicBlock(item.block.descriptor)) {
            stats.aot_dropped.fetch_add(1, std::memory_order_relaxed);
            return false;
        }
        emitter.AdoptBlock(item.block, item.end_pc);
        stats.aot_adopted.fetch_add(1, std::memory_order_relaxed);
        return true;
    }

    A32EmitX64::BlockDescriptor GetBasicBlock(IR::LocationDescriptor descriptor) {
        auto block = emitter.GetBasicBlock(descriptor);
        if (block)
            return *block;
        if (const auto adopted = AdoptPendingAot(descriptor)) {
            return *adopted;
        }

        constexpr size_t MINIMUM_REMAINING_CODESIZE = 1 * 1024 * 1024;
        if (block_of_code.SpaceRemaining() < MINIMUM_REMAINING_CODESIZE) {
            invalidate_entire_cache = true;
            PerformRequestedCacheInvalidation(HaltReason::CacheInvalidation);
        }
        block_of_code.EnsureMemoryCommitted(MINIMUM_REMAINING_CODESIZE);

        if (compile_log) {
            compile_log->push_back(descriptor.Value());
        }
        CompileStats& stats = GetCompileStats();
        const std::uint64_t t0 = CompileClockNs();
        IR::Block ir_block = A32::Translate(A32::LocationDescriptor{descriptor}, conf.callbacks, {conf.arch_version, conf.define_unpredictable_behaviour, conf.hook_hint_instructions});
        if (miss_callback) {
            miss_successors.clear();
            CollectSuccessors(ir_block, [this](u64 next) { miss_successors.push_back(next); });
            miss_callback(descriptor.Value(), miss_successors);
        }
        const std::uint64_t t1 = CompileClockNs();
        OptimizeBlock(ir_block, conf, polyfill_options);
        const std::uint64_t t2 = CompileClockNs();
#ifndef NDEBUG
        Optimization::VerificationPass(ir_block);
#endif
        const std::uint64_t t3 = CompileClockNs();
        const std::size_t ir_size = ir_block.size();
        const auto* code_before = block_of_code.getCurr();
        auto result = emitter.Emit(ir_block);
        const std::uint64_t t4 = CompileClockNs();
        stats.blocks.fetch_add(1, std::memory_order_relaxed);
        stats.ir_instructions.fetch_add(ir_size, std::memory_order_relaxed);
        stats.translate_ns.fetch_add(t1 - t0, std::memory_order_relaxed);
        stats.optimize_ns.fetch_add(t2 - t1, std::memory_order_relaxed);
        stats.verify_ns.fetch_add(t3 - t2, std::memory_order_relaxed);
        stats.emit_ns.fetch_add(t4 - t3, std::memory_order_relaxed);
        stats.code_bytes.fetch_add(static_cast<std::uint64_t>(block_of_code.getCurr() - code_before), std::memory_order_relaxed);
        return result;
    }

    void PerformRequestedCacheInvalidation(HaltReason hr) {
        if (Has(hr, HaltReason::CacheInvalidation)) {
            std::unique_lock lock{invalidation_mutex};

            ClearHalt(HaltReason::CacheInvalidation);

            if (!invalidate_entire_cache && invalid_cache_ranges.empty()) {
                return;
            }

            jit_state.ResetRSB();
            if (invalidate_entire_cache) {
                // Ahead-of-time regions start over, and blocks compiled before are dropped.
                full_clear_generation.fetch_add(1);
            }
            if (conf.aot_compilers != 0) {
                // Ahead-of-time compilers read code from a snapshot, which no longer matches here.
                aot_stale_ranges += invalid_cache_ranges;
            }
            if (invalidate_entire_cache) {
                GetCompileStats().full_cache_clears.fetch_add(1, std::memory_order_relaxed);
                block_of_code.ClearCache();
                emitter.ClearCache();
            } else {
                emitter.InvalidateCacheRanges(invalid_cache_ranges);
            }
            invalid_cache_ranges.clear();
            invalidate_entire_cache = false;
        }
    }

    A32JitState jit_state;
    BlockOfCode block_of_code;
    A32EmitX64 emitter;
    Optimization::PolyfillOptions polyfill_options;

    const A32::UserConfig conf;

    Jit* jit_interface;

    // Requests made during execution to invalidate the cache are queued up here.
    bool invalidate_entire_cache = false;
    std::vector<u64>* compile_log = nullptr;
    Jit::MissCallback miss_callback;
    std::vector<u64> miss_successors;

    // Ahead-of-time compilation: blocks finished by AotCompilers, waiting for AdoptAotBlocks.
    struct AotReady {
        EmitX64::AotBlock block;
        u32 end_pc;
        u64 generation;  ///< full_clear_generation when compilation started
    };
    struct AotRegion;
    std::vector<std::unique_ptr<AotRegion>> aot_regions;  ///< Per compiler index, kept across compilers.
    boost::icl::interval_set<u32> aot_stale_ranges;         ///< Guest code changed since AOT started.
    std::mutex aot_mutex;
    tsl::robin_map<u64, AotReady> aot_pending;  ///< By location.
    std::deque<u64> aot_order;                  ///< Completion order, for bulk adoption.
    std::atomic<size_t> aot_pending_count{0};
    std::atomic<u64> full_clear_generation{0};  ///< Bumped when every block is dropped.
    boost::icl::interval_set<u32> invalid_cache_ranges;
    std::mutex invalidation_mutex;
};

Jit::Jit(UserConfig conf)
        : impl(std::make_unique<Impl>(this, std::move(conf))) {}

Jit::~Jit() = default;

HaltReason Jit::Run() {
    return impl->Run();
}

HaltReason Jit::Step() {
    return impl->Step();
}

void Jit::ClearCache() {
    impl->ClearCache();
}

void Jit::InvalidateCacheRange(std::uint32_t start_address, std::size_t length) {
    impl->InvalidateCacheRange(start_address, length);
}

void Jit::Reset() {
    impl->Reset();
}

void Jit::HaltExecution(HaltReason hr) {
    impl->HaltExecution(hr);
}

void Jit::ClearHalt(HaltReason hr) {
    impl->ClearHalt(hr);
}

std::array<std::uint32_t, 16>& Jit::Regs() {
    return impl->Regs();
}

const std::array<std::uint32_t, 16>& Jit::Regs() const {
    return impl->Regs();
}

std::array<std::uint32_t, 64>& Jit::ExtRegs() {
    return impl->ExtRegs();
}

const std::array<std::uint32_t, 64>& Jit::ExtRegs() const {
    return impl->ExtRegs();
}

std::uint32_t Jit::Cpsr() const {
    return impl->Cpsr();
}

void Jit::SetCpsr(std::uint32_t value) {
    impl->SetCpsr(value);
}

std::uint32_t Jit::Fpscr() const {
    return impl->Fpscr();
}

void Jit::SetFpscr(std::uint32_t value) {
    impl->SetFpscr(value);
}

void Jit::ClearExclusiveState() {
    impl->ClearExclusiveState();
}

void Jit::DumpDisassembly() const {
    impl->DumpDisassembly();
}

std::uint64_t Jit::LocationFor(std::uint32_t pc, bool thumb) const {
    return impl->LocationFor(pc, thumb);
}

std::vector<DiscoveredBlock> Jit::DiscoverBlocks(const std::vector<std::uint64_t>& entries, std::size_t max_blocks, const std::function<bool(std::uint64_t)>& known) {
    return impl->DiscoverBlocks(entries, max_blocks, known);
}

void Jit::SetCompileLog(std::vector<std::uint64_t>* log) {
    impl->SetCompileLog(log);
}

void Jit::SetMissCallback(MissCallback callback) {
    impl->SetMissCallback(std::move(callback));
}

std::size_t Jit::AdoptAotBlocks(std::size_t max_blocks) {
    return impl->AdoptAotBlocks(max_blocks);
}

void Jit::ReserveBlocks(std::size_t count) {
    impl->ReserveBlocks(count);
}

/// One ahead-of-time code region with its emitter. It belongs to the Jit and outlives the
/// compilers using it: blocks adopted from it stay live until the Jit drops every block.
struct Jit::Impl::AotRegion {
    AotRegion(Jit::Impl& main, Jit* jit_interface, std::size_t index)
            : block_of_code(GenRunCodeCallbacks(main.conf.callbacks, &Jit::Impl::GetCurrentBlockThunk, &main, main.conf), JitStateInfo{main.jit_state}, main.block_of_code.RegionAt(main.conf.code_cache_size + index * main.conf.aot_code_size), main.conf.aot_code_size, GenRCP(main.conf))
            , emitter(block_of_code, main.conf, jit_interface, &main.emitter)
            , polyfill_options(GenPolyfillOptions(block_of_code))
            , full_clear_generation(main.full_clear_generation.load()) {}

    BlockOfCode block_of_code;
    A32EmitX64 emitter;
    Optimization::PolyfillOptions polyfill_options;
    u64 full_clear_generation;
    bool in_use = false;
};

Jit::Impl::~Impl() = default;

struct AotCompilerImpl {
    AotCompilerImpl(Jit::Impl& main, Jit* jit_interface, std::size_t index, TranslateCallbacks* code)
            : main(main)
            , code(code)
            , region([&]() -> Jit::Impl::AotRegion& {
                ASSERT(index < main.conf.aot_compilers);
                main.aot_regions.resize(main.conf.aot_compilers);
                auto& slot = main.aot_regions[index];
                if (!slot) {
                    slot = std::make_unique<Jit::Impl::AotRegion>(main, jit_interface, index);
                }
                ASSERT_MSG(!slot->in_use, "Only one AotCompiler per index at a time");
                slot->in_use = true;
                return *slot;
            }())
            , block_of_code(region.block_of_code)
            , emitter(region.emitter)
            , polyfill_options(region.polyfill_options) {}

    ~AotCompilerImpl() {
        region.in_use = false;
    }

    bool Compile(u64 location, std::vector<u64>& successors) {
        const u64 generation = main.full_clear_generation.load();
        if (generation != region.full_clear_generation) {
            // The Jit dropped every block, including those adopted from this region. Blocks from
            // before the clear that are still pending carry the old generation and are dropped.
            block_of_code.ClearCache();
            emitter.ClearCache();
            region.full_clear_generation = generation;
        }

        constexpr size_t MINIMUM_REMAINING_CODESIZE = 1 * 1024 * 1024;
        if (block_of_code.SpaceRemaining() < MINIMUM_REMAINING_CODESIZE) {
            return false;
        }
        block_of_code.EnsureMemoryCommitted(MINIMUM_REMAINING_CODESIZE);

        const std::uint64_t start = CompileClockNs();
        const A32::UserConfig& conf = main.conf;
        CompileStats& stats = GetCompileStats();
        const CodePtr code_start = block_of_code.getCurr();
        u32 end_pc;
        EmitX64::BlockDescriptor block;
        try {
            // Code found statically may never run (data decoded as code) and can reach checks the
            // translator and emitter assert on; such blocks are skipped instead of terminating.
            mcl::AssertionsThrow assertions_throw;
            IR::Block ir_block = A32::Translate(A32::LocationDescriptor{IR::LocationDescriptor{location}}, code, {conf.arch_version, conf.define_unpredictable_behaviour, conf.hook_hint_instructions});
            Jit::Impl::CollectSuccessors(ir_block, [&successors](u64 next) { successors.push_back(next); });
            Jit::Impl::OptimizeBlock(ir_block, conf, polyfill_options);
            end_pc = A32::LocationDescriptor{ir_block.EndLocation()}.PC();
            block = emitter.Emit(ir_block);
        } catch (const std::exception&) {
            block_of_code.SetCodePtr(code_start);
            emitter.TakePatchInformation();
            stats.aot_skipped.fetch_add(1, std::memory_order_relaxed);
            return true;
        }
        EmitX64::AotBlock aot_block{IR::LocationDescriptor{location}, block, emitter.TakePatchInformation()};

        stats.aot_blocks.fetch_add(1, std::memory_order_relaxed);
        stats.aot_ns.fetch_add(CompileClockNs() - start, std::memory_order_relaxed);

        std::scoped_lock lock{main.aot_mutex};
        main.aot_pending.insert_or_assign(location, Jit::Impl::AotReady{std::move(aot_block), end_pc, generation});
        main.aot_order.push_back(location);
        main.aot_pending_count.store(main.aot_pending.size(), std::memory_order_relaxed);
        return true;
    }

    Jit::Impl& main;
    TranslateCallbacks* code;
    Jit::Impl::AotRegion& region;
    BlockOfCode& block_of_code;
    A32EmitX64& emitter;
    const Optimization::PolyfillOptions& polyfill_options;
};

AotCompiler::AotCompiler(std::unique_ptr<AotCompilerImpl> impl)
        : impl(std::move(impl)) {}

AotCompiler::~AotCompiler() = default;

bool AotCompiler::Compile(std::uint64_t location, std::vector<std::uint64_t>& successors) {
    return impl->Compile(location, successors);
}

std::unique_ptr<AotCompiler> Jit::CreateAotCompiler(std::size_t index, TranslateCallbacks* code) {
    return std::unique_ptr<AotCompiler>(new AotCompiler(std::make_unique<AotCompilerImpl>(*impl, this, index, code)));
}

}  // namespace Dynarmic::A32
