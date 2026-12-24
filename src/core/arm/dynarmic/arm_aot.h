// Copyright 2026 Honeybee Emulator Project
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#pragma once

#include <array>
#include <atomic>
#include <chrono>
#include <condition_variable>
#include <deque>
#include <memory>
#include <mutex>
#include <optional>
#include <thread>
#include <unordered_set>
#include <vector>
#include <queue>
#include "common/common_types.h"

namespace Dynarmic::A32 {
class AotCompiler;
class Jit;
} // namespace Dynarmic::A32

namespace Memory {
class MemorySystem;
}

namespace Kernel {
class Process;
}

namespace Core::Aot {

/// How a potential block entry point was found by static scanning, in compile priority order.
enum class SeedKind : u8 {
    Entry,       ///< The process entry point.
    ArmCall,     ///< Target or return site of an ARM BL/BLX (immediate).
    ArmPrologue, ///< ARM `stmdb sp!, {..., lr}` (function start).
    ArmBranch,   ///< Target of an ARM B (immediate).
    CodePointer, ///< A word in code/rodata/data whose value points into the code segment.
    Thumb,       ///< Thumb BL/BLX targets, return sites and `push {..., lr}` prologues.
    Count,
};

struct Seed {
    u32 pc;
    bool thumb;
    SeedKind kind;
};

/// A copy of a process's loaded segments, readable from any thread.
struct ProcessSnapshot {
    struct Segment {
        VAddr base = 0;
        std::vector<u8> bytes;
    };
    Segment code;
    std::vector<Segment> data; ///< Read-only and data segments (for code pointers).
    VAddr entrypoint = 0;

    std::optional<u32> ReadCode32(VAddr addr) const;
};

ProcessSnapshot TakeSnapshot(Memory::MemorySystem& memory, const Kernel::Process& process);

/**
 * Scans a snapshot for addresses where blocks are likely to start. False positives are expected
 * (data decoded as code, constants that look like pointers); they only cost compile time.
 */
std::vector<Seed> FindSeeds(const ProcessSnapshot& snapshot);

/**
 * Guesses the FPSCR the game's code runs with. Compiled blocks are keyed by the FPSCR mode (as
 * well as the address), and most games switch from the mode the kernel starts them in (round
 * towards zero) to their own early in their startup code, so compiling before the game runs needs
 * the mode it will switch to. Looks for `vmsr fpscr, rN` with a value that can be followed
 * statically (a literal or immediate, or `vmrs` plus `orr`/`bic`/`and` of immediates) and takes
 * the most common scalar mode (vector mode is only set around short sequences); `initial` (the
 * kernel's) when there is none.
 */
u32 PredictFpscr(const ProcessSnapshot& snapshot, u32 initial);

/**
 * A JIT that only translates code from a snapshot, never touching live guest memory, so it can
 * discover blocks on a worker thread while emulation continues.
 */
class SnapshotTranslator {
public:
    /// cpsr/fpscr give the CPU mode (endianness, FPSCR mode bits) that locations are built for.
    SnapshotTranslator(std::shared_ptr<const ProcessSnapshot> snapshot, u32 cpsr, u32 fpscr);
    ~SnapshotTranslator();

    Dynarmic::A32::Jit& Jit() {
        return *jit;
    }

private:
    class Callbacks;
    std::shared_ptr<const ProcessSnapshot> snapshot;
    std::unique_ptr<Callbacks> callbacks;
    std::unique_ptr<Dynarmic::A32::Jit> jit;
};

/**
 * Compiles a process's code ahead of time for one JIT, on worker threads, so that code runs
 * without stopping to compile the first time it is reached.
 *
 * Starting from statically found entry points (FindSeeds), workers compile every block and the
 * blocks it can continue to. Each worker owns a contiguous slice of the guest code and compiles
 * it in address order into its own code region, so compiled code is laid out like the guest code
 * (compiling in discovery order scatters each function's blocks and slows the code down). Code
 * near blocks the JIT had to compile itself goes first (Prioritize). The JIT picks finished
 * blocks up when execution reaches them, in Adopt and in AdoptFor.
 */
class Compiler {
public:
    /**
     * @param jit JIT created with UserConfig::aot_compilers >= threads; must outlive this.
     * @param snapshot the process's segments, taken on the emulation thread.
     */
    Compiler(Dynarmic::A32::Jit& jit, std::shared_ptr<const ProcessSnapshot> snapshot,
             std::size_t threads);
    ~Compiler();

    /**
     * Emulation thread, while the JIT is not running: makes a few finished blocks usable (up to a
     * small per-frame budget, oldest first). The JIT also adopts a finished block on its own when
     * execution reaches it; bulk adoption normally happens in AdoptFor.
     */
    void Adopt();

    /**
     * Emulation thread, while the JIT is not running: adopts finished blocks for up to `budget`
     * (used in the frame limiter's idle time).
     */
    void AdoptFor(std::chrono::microseconds budget);

    /**
     * The JIT had to compile `location` itself (execution got there first): compile the code
     * around it next, ahead of everything else, so execution finds it compiled. Emulation thread.
     */
    void Prioritize(u64 location, const std::vector<u64>& successors);

    struct Progress {
        std::size_t compiled; ///< Locations compiled (or being compiled, or compiled by the JIT).
        std::size_t found;    ///< Locations found so far; grows while workers follow branches.
        bool done;            ///< Nothing left to compile (until the next JIT miss).
    };
    Progress GetProgress();

    /**
     * Lets only the first `count` workers take work (the others wait): all threads while
     * nothing else runs (at boot), fewer once the game runs.
     */
    void LimitWorkers(std::size_t count);

    /**
     * The location of ARM code at address 0 in the CPU mode this compiles for (the mode is the
     * upper half: endianness, FPSCR mode).
     */
    u64 ArmLocationBase() const {
        return arm_location_base;
    }

private:
    class Code;
    /**
     * Work item; `depth` > 0 marks work near a JIT miss, whose successors stay urgent for that
     * many more steps.
     */
    struct Item {
        u64 location;
        u8 depth;
    };
    /// Orders a min-heap by guest address.
    struct LaterAddress {
        bool operator()(u64 a, u64 b) const {
            return static_cast<u32>(a) > static_cast<u32>(b);
        }
    };
    /// A worker's share of the code.
    struct Lane {
        std::deque<Item> urgent;
        std::priority_queue<u64, std::vector<u64>, LaterAddress> pending;
    };
    /// How far from a JIT miss the code around it is compiled ahead of everything else.
    static constexpr u8 UrgentDepth = 32;

    void Work(std::size_t index);
    bool Pop(std::size_t index, Item& item);
    bool TakeFrom(Lane& lane, Item& item);
    bool InCode(u64 location) const;
    Lane& LaneOf(u64 location);

    Dynarmic::A32::Jit& jit;
    std::shared_ptr<const ProcessSnapshot> snapshot;
    std::unique_ptr<Code> code;
    const std::size_t thread_count;
    const std::size_t adopt_per_frame;
    u64 budget_frame = ~u64{0};
    std::size_t budget_left = 0;
    u64 arm_location_base = 0;
    u64 thumb_location_base = 0;

    std::mutex mutex;
    std::condition_variable wake;
    std::vector<Lane> lanes;        ///< One per worker.
    std::unordered_set<u64> seen;   ///< Queued at least once.
    std::unordered_set<u64> done;   ///< Compiled, being compiled, or compiled by the JIT itself.
    std::size_t busy = 0;           ///< Workers compiling (they may still add work).
    std::size_t active_workers = 0; ///< Workers allowed to take work (LimitWorkers).
    bool seeded = false;
    bool stopping = false;

    std::vector<std::unique_ptr<Dynarmic::A32::AotCompiler>> compilers;
    std::vector<std::thread> workers;
    bool announced_idle = false;
};

} // namespace Core::Aot
