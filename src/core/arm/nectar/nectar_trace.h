// Copyright 2026 Honeybee Emulator Project
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#pragma once

#include <array>
#include <chrono>
#include <memory>
#include <unordered_map>
#include <unordered_set>
#include <vector>
#include "common/common_types.h"
#include "core/arm/nectar/nectar_decode.h"
#include "core/arm/nectar/nectar_types.h"

namespace Memory {
struct PageTable;
}

// Nectar's trace engine: ahead-of-time decoding and optimization for the interpreter.
//
// A trace is a list of decoded instructions with one entry point. The game's code is decoded into
// short traces (one basic block each) during the loading screen; code that turns out hot is
// rebuilt into long traces that continue through branches, calls and returns, with the compares,
// operand forms and transfers replaced by specialized handlers.
//
// Guest timing is the same whatever is enabled: wherever a basic block ends, traces either leave
// or check the tick budget in a "seam", so execution always stops at the same instruction.
//
// Terms: a key is a guest address with the Thumb bit in bit 0.

namespace Core::Nectar {

/// What the trace engine does. Without `enabled`, basic blocks run instead.
struct TraceOptions {
    bool enabled = true;
    bool predecode = true; ///< Decode the game's code during the loading screen.
    bool traces = true;    ///< Hot code continues through branches, calls and returns.
    bool special = true;   ///< Handlers specialized by operand form and branch condition.
    bool memory = true;    ///< Transfers that share a page lookup, faster block transfers.
    bool lean = true;      ///< Ticks, PC and conditions handled per segment, not per instruction.
    bool flags = true;     ///< Flag liveness across blocks.
    bool conds = true;     ///< Conditions and kept flags by what is known about the flags.
    bool pieces = true;    ///< Common sequences run as one (needs lean).
    bool put_off = true;    ///< Hot traces are built in idle time if they can wait,
    bool look_ahead = true; ///< like those that they lead to.
    bool remember = true;   ///< And as the game loads, if they were hot the last time.

    static const TraceOptions& Get();
};

/**
 * Set in DecodedInst::cond of the last of several conditional instructions that are skipped
 * together (traces that aren't lean; lean ones have a TSkip instead).
 */
constexpr u8 LAST_SKIPPED = 0x10;

struct Trace {
    /// The trace an exit led to last time. Static exits always lead to the same one.
    struct Link {
        /// A branch is only linked after this many passes: more than half of HotEntryCount.
        static constexpr u32 EnoughPasses = 33;

        u32 key = ~0u;
        u32 passes = EnoughPasses;
        Trace* target = nullptr;

        void Set(Trace& trace) {
            key = trace.key;
            target = &trace;
        }
    };
    /// Where the branch at the end of the first block goes most of the time.
    enum class Direction : u8 {
        Unknown,
        On,     ///< It isn't taken.
        Target, ///< It's taken.
    };
    /// Guest code the trace was made from (or relies on): [begin, end).
    struct Range {
        u32 begin;
        u32 end;
    };

    u32 key;
    u16 op_count;
    u16 link_count;
    u16 range_count;
    bool hot;
    bool dead;    ///< Replaced or invalidated: ops[0] is TStale.
    bool put_off; ///< To be rebuilt in idle time, unless it's so busy that it can't wait
    Direction direction;
    Trace* careful; ///< The short trace to run instead of a guarded one (TGuard), once there is one
    Link* links;
    Range* ranges;

    DecodedInst* Ops() {
        return reinterpret_cast<DecodedInst*>(this + 1);
    }
};
static_assert(sizeof(Trace) % 8 == 0);

class TraceStore;

/// Turns guest code into the instructions of one trace. Reusable; keeps its buffers.
class TraceBuilder {
public:
    TraceBuilder(const TraceOptions& options_, TraceStore& store_)
        : options{options_}, store{store_} {}

    /// Builds the trace at `key` into the buffers below.
    void Build(const CodeReader& code, u32 key, bool hot);

    /// Forgets what is known about the flags that code reads (call when code changes).
    void ForgetLiveness() {
        live_in.clear();
    }

    std::vector<DecodedInst> ops;
    std::vector<Trace::Range> ranges;
    std::vector<u32> exits; ///< Keys execution can continue at, where known.
    std::size_t link_count = 0;

private:
    struct Item {
        DecodedInst op;
        u32 pc;
        bool thumb;
        bool flags_live;          ///< Compare+branch: something may read the flags afterwards.
        bool writes_cpsr = false; ///< As decoded, whether or not the flags turn out to be dead.
        bool turned = false; ///< Branch: it's taken if its condition fails.
    };
    struct LiveIn {
        u8 mask;
        std::vector<Trace::Range> ranges; ///< Code this relies on.
    };

    void Decode(const CodeReader& code, u32 key, bool hot);
    /// Puts the instruction for a known routine ahead of its code, if that's what is at `pc`.
    void PushRoutine(const CodeReader& code, u32 pc);
    void PropagateFlags(const CodeReader& code);
    u8 FlagsReadAt(const CodeReader& code, u32 pc, bool thumb);
    const LiveIn& FindLiveIn(const CodeReader& code, u32 key, int depth);
    void Specialize();
    void CombineTransfers();
    void Emit(bool hot);

    const TraceOptions& options;
    TraceStore& store;
    std::vector<Item> items;
    std::unordered_map<u32, LiveIn> live_in;
    FusionStats stats;
    BasicBlock block;
};

/// All traces of one address space. Traces stay until their code changes.
class TraceStore {
public:
    TraceStore(const TraceOptions& options, std::weak_ptr<Memory::PageTable> page_table);
    ~TraceStore();

    Trace* Find(u32 key) const {
        const Page* page = pages[key >> NECTAR_PAGE_BITS];
        if (!page) {
            return nullptr;
        }
        Trace* trace = (*page)[(key & NECTAR_PAGE_MASK) >> 1];
        return trace && trace->key == key ? trace : nullptr;
    }

    /// Builds the trace at `key`, replacing the one there. Null if its page isn't mapped.
    Trace* Build(const CodeReader& code, u32 key, bool hot);

    /// The short trace that runs instead of a guarded one when time is nearly up
    Trace& Careful(const CodeReader& code, Trace& trace);

    /// Find, or build a short trace.
    Trace* Get(const CodeReader& code, u32 key) {
        Trace* trace = Find(key);
        return trace ? trace : Build(code, key, false);
    }

    /**
     * Guest code in [start, start + length) changed. Safe while a trace runs: memory is only
     * freed in ApplyClear.
     */
    void Invalidate(u32 start, u32 length);

    void RequestClear() {
        clear_requested = true;
    }
    /// Frees everything if a clear was requested. Only while no trace runs.
    void ApplyClear();

    bool IsFor(const std::shared_ptr<Memory::PageTable>& table) const {
        return page_table.lock() == table;
    }
    bool IsExpired() const {
        return page_table.expired();
    }

    /// Whether the block at `key` ends with a branch that is taken most of the time.
    bool IsMostlyTaken(u32 key);
    /// Decides that from how often a short trace was left through its branch.
    void FindDirection(Trace& trace);
    /// Blocks known to end with such a branch, from earlier runs too; found ones are added.
    void RememberTaken(std::unordered_set<u32>* keys) {
        taken = keys;
    }

    /// Where the last trace built can continue.
    const std::vector<u32>& LastExits() const {
        return builder.exits;
    }
    std::size_t TraceCount() const {
        return trace_count;
    }
    std::size_t MemoryUsed() const {
        return memory_used;
    }

private:
    using Page = std::array<Trace*, (1 << NECTAR_PAGE_BITS) / 2>;
    struct FreeDeleter {
        void operator()(void* p) const;
    };

    void* Allocate(std::size_t size);
    /// A trace from what the builder made
    Trace* Create(u32 key, bool hot);
    void Kill(Trace& trace);

    std::weak_ptr<Memory::PageTable> page_table;
    TraceBuilder builder;
    std::unordered_set<u32>* taken = nullptr;

    std::unique_ptr<Page*[], FreeDeleter> pages; ///< By page number; zero-filled by the OS.
    std::vector<std::unique_ptr<Page>> page_storage;
    std::unordered_map<u32, std::vector<Trace*>> traces_by_page; ///< For Invalidate.
    std::vector<std::unique_ptr<u8[]>> chunks;
    std::size_t chunk_left = 0;
    u8* chunk_next = nullptr;
    std::size_t trace_count = 0;
    std::size_t memory_used = 0;
    bool clear_requested = false;
};

/// Entries of a short trace until it's rebuilt as a hot one,
constexpr u32 HotEntryCount = 64;
/// and how many more if it was put off
constexpr u32 PutOffEntryCount = 512;

/// Decoding the game's code before it runs.
struct TraceBootBuild {
    TraceStore& store;
    std::shared_ptr<Memory::PageTable> page_table;
    u32 code_begin;
    u32 code_end;
    std::vector<u32> queue; ///< Keys to build, found by scanning the code and following exits.
    std::size_t next = 0;
    std::size_t next_busy = 0; ///< Of what's remembered as busy, after everything else
    std::size_t busy_count = 0;
    std::chrono::steady_clock::duration spent{};
};

} // namespace Core::Nectar
