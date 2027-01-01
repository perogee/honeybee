// Copyright 2026 Honeybee Emulator Project
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include <algorithm>
#include <initializer_list>
#include <iterator>
#include <vector>
#include "core/arm/nectar/nectar_pieces.h"
#include "core/arm/nectar/nectar_pieces_env.h"
#include "video_core/perf_counters.h"

namespace Core::Nectar {

// Must match Opcode order (the static_assert below checks the count)
const TraceHandler trace_handlers[] = {
#define HANDLER(name) &TraceHandlers::H_##name
#include "core/arm/nectar/nectar_dispatch.inc"
#undef HANDLER
#define TRACE_HANDLER(name) &TraceHandlers::H_##name,
    NECTAR_TRACE_OPCODES(TRACE_HANDLER)
#undef TRACE_HANDLER
#define PIECE(index, ...) &TraceHandlers::P_##index,
#include "core/arm/nectar/pieces/list.inc"
#undef PIECE
};

u64 ARM_Nectar::ExecutePieces(Trace* trace, u64 budget) {
    ARM_Nectar* const self = this;
    marked_ticks = 0;
    last_link = nullptr;
    const DecodedInst* const inst = trace->Ops();
    return trace_handlers[static_cast<std::size_t>(inst->opcode)](self, inst, 0, budget,
                                                                  state_.page_pointers, trace);
}

u64 FI_ABI TraceHandlers::Enter(FI_PARAMETERS) {
    ++self->lookups_;
    trace = self->store_->Find(state_.PC() | static_cast<u32>(state_.thumb_mode));
    if (__builtin_expect(!trace, 0)) {
        FI_TAIL(TraceHandlers::EnterNew);
    }
    if (__builtin_expect(last_link->passes < Trace::Link::EnoughPasses, 0)) {
        ++last_link->passes;
        last_link = nullptr;
    } else {
        last_link->Set(*trace);
    }
    inst = trace->Ops();
    FI_DISPATCH();
}

u64 FI_ABI TraceHandlers::EnterNew(FI_PARAMETERS) {
    trace = FindTrace(state_.PC() | static_cast<u32>(state_.thumb_mode));
    if (!trace) {
        return executed;
    }
    last_link = nullptr;
    inst = trace->Ops();
    FI_DISPATCH();
}

namespace {

constexpr u32 FirstPiece = static_cast<u32>(Opcode::OpcodeCount);

constexpr u32 PieceCount = 0
#define PIECE(index, ...) +1
#include "core/arm/nectar/pieces/list.inc"
#undef PIECE
    ;
static_assert(std::size(trace_handlers) == FirstPiece + PieceCount, "Handler table size mismatch");

/// The sequences of all pieces as a tree.
class Matcher {
public:
    Matcher() {
        const auto add = [&](u32 index, std::initializer_list<Opcode> sequence) {
            u32 node = 0;
            for (const Opcode opcode : sequence) {
                node = Child(node, opcode, true);
            }
            piece_at[node] = static_cast<u16>(FirstPiece + index);
        };
#define O(name) Opcode::name
#define PIECE(index, ...) add(index, {__VA_ARGS__});
#include "core/arm/nectar/pieces/list.inc"
#undef PIECE
#undef O
        LOG_INFO(Core_ARM11, "Nectar: {} pieces", PieceCount);
    }

    /// The node after `node` and an instruction, or 0.
    u32 Child(u32 node, Opcode opcode, bool create = false) {
        const u32 key = node << 12 | static_cast<u32>(opcode);
        u32 slot = (key * 0x9E3779B1u) >> (32 - Bits);
        while (slots[slot].node != 0) {
            if (slots[slot].key == key) {
                return slots[slot].node;
            }
            slot = (slot + 1) & (slots.size() - 1);
        }
        if (!create) {
            return 0;
        }
        slots[slot] = {key, static_cast<u32>(piece_at.size())};
        piece_at.push_back(0);
        return slots[slot].node;
    }

    u16 PieceAt(u32 node) const {
        return piece_at[node];
    }

private:
    static constexpr int Bits = 16;
    struct Slot {
        u32 key;
        u32 node;
    };
    std::vector<Slot> slots{std::size_t{1} << Bits};
    std::vector<u16> piece_at{0}; ///< By node: the piece that ends there.
};

/// Array elements an instruction takes up: runs of transfers have one per transfer.
u32 SlotsOf(Opcode opcode) {
    if (opcode < Opcode::TLdrRun2 || opcode > Opcode::TVstrRun4) {
        return 1;
    }
    return 2 + (static_cast<u32>(opcode) - static_cast<u32>(Opcode::TLdrRun2)) % 3;
}

} // Anonymous namespace

Opcode OwnOpcode(Opcode op) {
    static constexpr Opcode first_of_piece[] = {
#define O(name) Opcode::name
#define PIECE(index, first, ...) first,
#include "core/arm/nectar/pieces/list.inc"
#undef PIECE
#undef O
    };
    const u32 index = static_cast<u32>(op) - FirstPiece;
    return index < std::size(first_of_piece) ? first_of_piece[index] : op;
}

void UsePieces(std::vector<DecodedInst>& ops) {
    static Matcher matcher;
    thread_local std::vector<u16> steps; // From each instruction to the end.
    thread_local std::vector<Opcode> opcodes;
    const std::size_t size = ops.size();
    steps.assign(size + 1, 0);
    opcodes.resize(size);
    for (std::size_t i = 0; i < size; ++i) {
        opcodes[i] = ops[i].opcode;
    }
    for (std::size_t i = size; i-- > 0;) {
        u32 node = 0;
        std::size_t next = i;
        steps[i] = 0xFFFF;
        while (next < size) {
            const Opcode opcode = opcodes[next];
            next = std::min<std::size_t>(next + SlotsOf(opcode), size);
            if (node == 0 && steps[i] == 0xFFFF) {
                steps[i] = steps[next] + 1;
            }
            node = matcher.Child(node, opcode);
            if (node == 0) {
                break;
            }
            if (const u16 piece = matcher.PieceAt(node); piece != 0 && steps[next] + 1 < steps[i]) {
                steps[i] = steps[next] + 1;
                ops[i].opcode = static_cast<Opcode>(piece);
            }
        }
    }
}

} // namespace Core::Nectar
