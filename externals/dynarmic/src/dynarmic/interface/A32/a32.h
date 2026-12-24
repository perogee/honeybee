/* This file is part of the dynarmic project.
 * Copyright (c) 2016 MerryMage
 * SPDX-License-Identifier: 0BSD
 */

#pragma once

#include <cstddef>
#include <cstdint>
#include <functional>
#include <memory>
#include <string>
#include <vector>

#include "dynarmic/interface/A32/config.h"
#include "dynarmic/interface/halt_reason.h"

namespace Dynarmic {
namespace A32 {

struct AotCompilerImpl;

/**
 * Compiles blocks ahead of time, on a thread other than the one running its Jit. Each compiler
 * index has its own code region, kept by the Jit (a later compiler with the same index continues
 * in it); finished blocks become usable when the Jit adopts them (Jit::AdoptAotBlocks). Blocks
 * compiled before a full cache clear, or overlapping code invalidated since the compilers
 * started (their code source is presumably a snapshot), are dropped. Create and destroy
 * compilers on the thread running the Jit, and destroy them before the Jit.
 */
class AotCompiler final {
public:
    ~AotCompiler();

    /**
     * Compiles the block at `location` (see Jit::LocationFor), reading its instructions through
     * the TranslateCallbacks given at creation, and appends the locations execution can continue
     * to from it (as in Jit::DiscoverBlocks) to `successors`.
     * Blocks the translator or emitter cannot handle (code found statically may be data) are
     * skipped. Returns false, compiling nothing, when this compiler's code region is full.
     */
    bool Compile(std::uint64_t location, std::vector<std::uint64_t>& successors);

private:
    friend class Jit;
    explicit AotCompiler(std::unique_ptr<AotCompilerImpl> impl);
    std::unique_ptr<AotCompilerImpl> impl;
};

/// A block found by Jit::DiscoverBlocks: its location and the address just past its last instruction.
struct DiscoveredBlock {
    std::uint64_t location;
    std::uint32_t end_pc;
};

class Jit final {
public:
    explicit Jit(UserConfig conf);
    ~Jit();

    /**
     * Runs the emulated CPU.
     * Cannot be recursively called.
     */
    HaltReason Run();

    /**
     * Steps the emulated CPU.
     * Cannot be recursively called.
     */
    HaltReason Step();

    /**
     * Clears the code cache of all compiled code.
     * Can be called at any time. Halts execution if called within a callback.
     */
    void ClearCache();

    /**
     * Invalidate the code cache at a range of addresses.
     * @param start_address The starting address of the range to invalidate.
     * @param length The length (in bytes) of the range to invalidate.
     */
    void InvalidateCacheRange(std::uint32_t start_address, std::size_t length);

    /**
     * Reset CPU state to state at startup. Does not clear code cache.
     * Cannot be called from a callback.
     */
    void Reset();

    /**
     * Stops execution in Jit::Run.
     */
    void HaltExecution(HaltReason hr = HaltReason::UserDefined1);

    /**
     * Clears a halt reason from flags.
     * Warning: Only use this if you're sure this won't introduce races.
     */
    void ClearHalt(HaltReason hr = HaltReason::UserDefined1);

    /// View and modify registers.
    std::array<std::uint32_t, 16>& Regs();
    const std::array<std::uint32_t, 16>& Regs() const;
    std::array<std::uint32_t, 64>& ExtRegs();
    const std::array<std::uint32_t, 64>& ExtRegs() const;

    /// View and modify CPSR.
    std::uint32_t Cpsr() const;
    void SetCpsr(std::uint32_t value);

    /// View and modify FPSCR.
    std::uint32_t Fpscr() const;
    void SetFpscr(std::uint32_t value);

    /// Clears exclusive state for this core.
    void ClearExclusiveState();

    /**
     * Returns true if Jit::Run was called but hasn't returned yet.
     * i.e.: We're in a callback.
     */
    bool IsExecuting() const {
        return is_executing;
    }

    /// Debugging: Dump a disassembly all compiled code to the console.
    void DumpDisassembly() const;

    /**
     * Ahead-of-time support: the location of code at `pc` in the current CPU state (endianness
     * and FPSCR mode as currently set), as ARM or Thumb code.
     */
    std::uint64_t LocationFor(std::uint32_t pc, bool thumb) const;

    /**
     * Ahead-of-time support: translates, without compiling, the blocks reachable from `entries`
     * through direct control flow (branch targets, fall-through, call return sites), breadth
     * first. Returns the blocks visited in order, at most `max_blocks`. Locations for which
     * `known` returns true are neither visited nor followed. Only reads guest code through the
     * callbacks, so it may run on another thread than Run if MemoryReadCode allows that.
     */
    std::vector<DiscoveredBlock> DiscoverBlocks(const std::vector<std::uint64_t>& entries, std::size_t max_blocks,
                                                const std::function<bool(std::uint64_t)>& known = {});

    /// Records the location of every block compiled on demand into `log` (nullptr to stop).
    void SetCompileLog(std::vector<std::uint64_t>* log);

    /**
     * Called after every block compiled on demand (execution reached it before an ahead-of-time
     * compiler did), with the locations execution can continue to from it. Runs inside Run.
     */
    using MissCallback = std::function<void(std::uint64_t location, const std::vector<std::uint64_t>& successors)>;
    void SetMissCallback(MissCallback callback);

    /**
     * Ahead-of-time support: creates compiler `index` (below UserConfig::aot_compilers), which
     * reads code through `code` (for example a snapshot of guest code, safe to read from the
     * compiler's thread).
     */
    std::unique_ptr<AotCompiler> CreateAotCompiler(std::size_t index, TranslateCallbacks* code);

    /**
     * Ahead-of-time support: makes up to `max_blocks` blocks finished by this Jit's compilers
     * usable (registers and links them), oldest first. A finished block is also adopted as soon
     * as execution reaches it. Returns the number of finished blocks taken (adopted, or dropped
     * because they were invalidated or compiled on demand meanwhile); 0 when none are left.
     * Cannot be called from a callback.
     */
    std::size_t AdoptAotBlocks(std::size_t max_blocks);

    /// Reserves room for `count` blocks, avoiding rehashing while many blocks are added.
    void ReserveBlocks(std::size_t count);

    /**
     * Disassemble the instructions following the current pc and return
     * the resulting instructions as a vector of their string representations.
     */
    std::vector<std::string> Disassemble() const;

private:
    friend struct AotCompilerImpl;
    bool is_executing = false;

    struct Impl;
    std::unique_ptr<Impl> impl;
};

}  // namespace A32
}  // namespace Dynarmic
