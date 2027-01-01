// Copyright 2026 Honeybee Emulator Project
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include <algorithm>
#include <cstdlib>
#include <cstring>
#include <new>
#include <string_view>
#include "common/assert.h"
#include "common/logging/log.h"
#include "core/arm/nectar/nectar_pieces.h"
#include "core/arm/nectar/nectar_routines.h"
#include "core/arm/nectar/nectar_trace.h"
#include "core/memory.h"

namespace Core::Nectar {

namespace {

constexpr u8 Always = 0xE;

/// Limits of hot traces.
constexpr std::size_t MaxSegments = 24;
constexpr std::size_t MaxItems = 256;
/// Limit of straight-line code in any trace.
constexpr std::size_t MaxStraightItems = 2000;

bool IsFusedCompare(Opcode op) {
    return op == Opcode::FusedCmpBcc || op == Opcode::FusedCmpRegBcc ||
           op == Opcode::ThumbFusedCmpBcc || op == Opcode::ThumbFusedCmpRegBcc;
}

bool IsFusedSubtract(Opcode op) {
    return op == Opcode::FusedSubsBcc || op == Opcode::FusedSubsRegBcc ||
           op == Opcode::ThumbFusedSubsBcc;
}

bool IsFusedTest(Opcode op) {
    return op == Opcode::FusedTstBcc || op == Opcode::FusedTstRegBcc || op == Opcode::FusedTeqBcc ||
           op == Opcode::FusedTeqRegBcc || op == Opcode::ThumbFusedTstBcc;
}

/// Compare/test + conditional branch, as decoded (not yet specialized).
bool IsFusedBranch(Opcode op) {
    return IsFusedCompare(op) || IsFusedSubtract(op) || IsFusedTest(op) ||
           op == Opcode::FusedAddCmpBcc;
}

bool IsSpecializedCompareBranch(Opcode op) {
    return op >= Opcode::TCmpImmBEq && op <= Opcode::TTstRegBNe;
}

/// Conditional branch by what set the flags.
bool IsKnownConditionBranch(Opcode op) {
    return op == Opcode::TCondBP || (op >= Opcode::TCondBSEq && op <= Opcode::TCondBSLe);
}

/// Loads the PC from a list on the stack.
bool IsPopPc(Opcode op) {
    return op == Opcode::TLdmPc || (op >= Opcode::TPopPc1 && op <= Opcode::TPopPc9);
}

bool IsSeam(Opcode op) {
    return op == Opcode::TSeam || op == Opcode::TSeamBl || op == Opcode::TSeamBlx;
}

bool IsAlu(Opcode op) {
    switch (op) {
    case Opcode::And:
    case Opcode::Eor:
    case Opcode::Sub:
    case Opcode::Rsb:
    case Opcode::Add:
    case Opcode::Adc:
    case Opcode::Sbc:
    case Opcode::Rsc:
    case Opcode::Orr:
    case Opcode::Mov:
    case Opcode::Bic:
    case Opcode::Mvn:
    case Opcode::AndS:
    case Opcode::EorS:
    case Opcode::SubS:
    case Opcode::RsbS:
    case Opcode::AddS:
    case Opcode::AdcS:
    case Opcode::SbcS:
    case Opcode::RscS:
    case Opcode::OrrS:
    case Opcode::MovS:
    case Opcode::BicS:
    case Opcode::MvnS:
        return true;
    default:
        return false;
    }
}

/// Whether the handler can leave the trace through `goto chain`.
bool CanExit(const DecodedInst& op) {
    if (IsAlu(op.opcode)) {
        return op.rd == 15;
    }
    if (IsFusedBranch(op.opcode) || IsSpecializedCompareBranch(op.opcode) ||
        IsKnownConditionBranch(op.opcode) || IsPopPc(op.opcode)) {
        return true;
    }
    switch (op.opcode) {
    case Opcode::TEnd:
    case Opcode::TEndFast:
    case Opcode::TRet:
    case Opcode::TCondB:
    case Opcode::TCondBEq:
    case Opcode::TCondBNe:
    case Opcode::TDivide:
    case Opcode::B:
    case Opcode::Bl:
    case Opcode::Bx:
    case Opcode::Blx:
    case Opcode::BlxImm:
    case Opcode::ThumbBCond:
    case Opcode::ThumbB:
    case Opcode::ThumbBx:
    case Opcode::ThumbBlxReg:
    case Opcode::ThumbBl:
    case Opcode::ThumbBlxImm:
        return true;
    case Opcode::Ldr:
    case Opcode::LdrLit:
    case Opcode::ThumbAddHi:
    case Opcode::ThumbMovHi:
        return op.rd == 15;
    case Opcode::Ldrd:
        return op.ls.rt2 == 15;
    case Opcode::Ldm:
    case Opcode::ThumbPop:
        return (op.lsm.reg_list & 0x8000) != 0;
    default:
        return false;
    }
}

/**
 * Whether the handler adds op.ticks itself in lean traces. Everything that can leave the trace
 * does; the ticks of other instructions are added to the next one that does.
 */
bool ChargesTicks(const DecodedInst& op) {
    if (CanExit(op) || IsSeam(op.opcode)) {
        return true;
    }
    switch (op.opcode) {
    case Opcode::TSwi:
    case Opcode::TDelayLoop:
    case Opcode::TFillRandom:
    // These handlers add their ticks before checking whether they loaded the PC.
    case Opcode::Ldr:
    case Opcode::LdrLit:
    case Opcode::Ldrd:
    case Opcode::Ldm:
        return true;
    default:
        return false;
    }
}

/// Of those, the ones that only add them if they leave. If not, the next one that does has them.
bool ChargesLeavingOnly(const DecodedInst& op) {
    return IsSpecializedCompareBranch(op.opcode) || IsKnownConditionBranch(op.opcode) ||
           op.opcode == Opcode::TCondB || op.opcode == Opcode::TCondBEq ||
           op.opcode == Opcode::TCondBNe || op.opcode == Opcode::TRet || IsPopPc(op.opcode);
}

/// Execution never reaches the instruction after this one.
bool NeverFallsThrough(const DecodedInst& op) {
    switch (op.opcode) {
    case Opcode::Invalid: // Unless its condition fails: then the code goes on after it.
        return op.cond >= Always;
    case Opcode::ThumbB:
    case Opcode::ThumbBx:
    case Opcode::ThumbBlxReg:
    case Opcode::ThumbBl:
    case Opcode::ThumbBlxImm:
    case Opcode::ThumbSwi:
        return true;
    case Opcode::ThumbBCond:
        return false;
    case Opcode::Swi:
        return op.cond >= Always;
    default:
        return op.cond >= Always && CanExit(op) && !IsFusedBranch(op.opcode);
    }
}

bool IsSkip(Opcode op) {
    return op == Opcode::TSkip || op == Opcode::TSkipEq || op == Opcode::TSkipNe ||
           op == Opcode::TSkipP || (op >= Opcode::TSkipSEq && op <= Opcode::TSkipSLe) ||
           (op >= Opcode::TWhen && op <= Opcode::TWhenSLe);
}

/// Whether r14 is certain to be the same after the instruction.
bool KeepsLinkRegister(const DecodedInst& op) {
    const Opcode code = op.opcode;
    if (IsSpecializedCompareBranch(code) || IsKnownConditionBranch(code) || code == Opcode::TSeam ||
        code == Opcode::Nop || code == Opcode::TCondB || code == Opcode::TCondBEq ||
        code == Opcode::TCondBNe || code == Opcode::TCmpImm || code == Opcode::TCmpReg ||
        (code >= Opcode::TPush1 && code <= Opcode::TPush9)) {
        return true;
    }
    if (code >= Opcode::TLdmRow2 && code <= Opcode::TStmRow4) {
        return op.lsm.rn != 14; // The lists never have it.
    }
    if (code >= Opcode::TAddImm && code <= Opcode::TSubSReg) {
        return op.rd != 14;
    }
    if ((code >= Opcode::TLdrLsl && code <= Opcode::TLdrSHImm) || code == Opcode::LdrImm ||
        code == Opcode::LdrBImm || code == Opcode::LdrHImm || code == Opcode::StrImm ||
        code == Opcode::StrBImm || code == Opcode::StrHImm ||
        (code >= Opcode::TLdrRun2 && code <= Opcode::TStrRun4)) {
        return op.rd != 14 && op.ls.rn != 14;
    }
    return code == Opcode::LdrLit && op.rd != 14;
}

/// The handler decides on op.cond itself instead of being skipped.
bool HandlesOwnCondition(Opcode op) {
    return op == Opcode::TCondB || op == Opcode::TCondBEq || op == Opcode::TCondBNe ||
           op == Opcode::ThumbBCond;
}

FlagEffects FlagEffectsOf(const DecodedInst& op) {
    if (op.opcode >= Opcode::VmovArmToS && op.opcode <= Opcode::VstmD) {
        if (op.opcode == Opcode::Vmrs && op.vfp.rt == 15) {
            return {FLAG_NZCV, 0, false};
        }
        return {0, 0, false};
    }
    switch (op.opcode) {
    case Opcode::Sxtab:
    case Opcode::Sxtah:
    case Opcode::Uxtab:
    case Opcode::Uxtah:
    case Opcode::Sxtab16:
    case Opcode::Uxtab16:
    case Opcode::Pkhbt:
    case Opcode::Pkhtb:
    case Opcode::Smulxy:
    case Opcode::Smulwy:
        return {0, 0, false};
    default:
        return ClassifyFlagEffects(op);
    }
}

/// What the handlers leave in LazyFlags.
enum class FlagState {
    Unknown,
    Subtraction, ///< operand1 and operand2 are those of a subtraction or compare.
    Computed,    ///< nzcv is up to date.
};

FlagState FlagStateAfter(const DecodedInst& op) {
    if (op.opcode == Opcode::Vmrs) {
        return FlagState::Computed;
    }
#ifdef __aarch64__
    return FlagState::Unknown; // Flag handlers compute them at once; not worth a special case.
#else
    switch (op.opcode) {
    case Opcode::TCmpImm:
    case Opcode::TCmpReg:
    case Opcode::TSubSImm:
    case Opcode::TSubSReg:
    case Opcode::Cmp:
    case Opcode::SubS:
    case Opcode::ThumbCmpImm8:
    case Opcode::ThumbCmpReg:
    case Opcode::ThumbSubImm3:
    case Opcode::ThumbSubReg3:
    case Opcode::ThumbSubImm8:
        return FlagState::Subtraction;
    default:
        // Compare/subtract + branch: the forms that keep the flags are the odd ones.
        return op.opcode >= Opcode::TCmpImmBEq && op.opcode <= Opcode::TSubsRegBLeF &&
                       (static_cast<int>(op.opcode) - static_cast<int>(Opcode::TCmpImmBEq)) % 2 == 1
                   ? FlagState::Subtraction
                   : FlagState::Unknown;
    }
#endif
}

/// Logical operations that leave V, and sometimes C, as it was.
bool KeepsSomeFlags(Opcode op) {
    switch (op) {
    case Opcode::AndS:
    case Opcode::EorS:
    case Opcode::OrrS:
    case Opcode::BicS:
    case Opcode::MovS:
    case Opcode::MvnS:
    case Opcode::Tst:
    case Opcode::Teq:
    case Opcode::ThumbLslImm:
    case Opcode::ThumbLsrImm:
    case Opcode::ThumbAsrImm:
    case Opcode::ThumbMovImm8:
    case Opcode::ThumbAnd:
    case Opcode::ThumbEor:
    case Opcode::ThumbLslReg:
    case Opcode::ThumbLsrReg:
    case Opcode::ThumbAsrReg:
    case Opcode::ThumbRor:
    case Opcode::ThumbTst:
    case Opcode::ThumbOrr:
    case Opcode::ThumbBic:
    case Opcode::ThumbMvn:
        return true;
    default:
        return false;
    }
}

/// Rotates right by one through C, so C matters for more than the new C.
bool ShiftsCarryIn(const DecodedInst& op) {
    return op.dp.rm != 0xFF && op.dp.rs == 0xFF && op.dp.shift_imm == 0 &&
           op.dp.shift_type == ShiftType::ROR;
}

/// Flags a compare/test+branch leaves as they were, so that they're live before it if after.
u8 FlagsKeptByFused(const DecodedInst& op) {
    if (!IsFusedTest(op.opcode)) {
        return 0;
    }
    const bool arm_immediate = op.opcode == Opcode::FusedTstBcc || op.opcode == Opcode::FusedTeqBcc;
    return arm_immediate && op.fused.rm == 0xFE ? FLAG_V : u8{FLAG_V | FLAG_C};
}

/// A branch with a condition that the trace can continue on either side of
bool IsTwoWayBranch(const DecodedInst& op) {
    return IsFusedBranch(op.opcode) || op.opcode == Opcode::ThumbBCond ||
           (op.opcode == Opcode::B && op.cond < Always);
}

u32 BranchTarget(const DecodedInst& op) {
    return IsFusedBranch(op.opcode) ? op.fused.branch_target : op.branch.target;
}

DecodedInst MakeOp(Opcode opcode, u32 imm32 = 0) {
    DecodedInst op;
    std::memset(&op, 0, sizeof(op));
    op.opcode = opcode;
    op.cond = Always;
    op.imm32 = imm32;
    return op;
}

/// Position of a condition in FI_CONDS, or -1.
int ConditionIndex(u8 cond) {
    constexpr std::array<s8, 16> index{0, 1, 2, 3, 4, 5, -1, -1, 6, 7, 8, 9, 10, 11, -1, -1};
    return index[cond & 0xF];
}

Opcode Plus(Opcode base, int offset) {
    return static_cast<Opcode>(static_cast<int>(base) + offset);
}

} // namespace

const TraceOptions& TraceOptions::Get() {
    static const TraceOptions options = [] {
        TraceOptions out{};
        // For tests, HONEYBEE_TRACES_AHEAD: letters of what's on (p, l, r), or 0 for nothing,
        // and n if the game's code isn't decoded before it starts
        if (const char* set = std::getenv("HONEYBEE_TRACES_AHEAD")) {
            const std::string_view on{set};
            out.put_off = on.find('p') != on.npos;
            out.look_ahead = on.find('l') != on.npos;
            out.remember = on.find('r') != on.npos;
            out.predecode = on.find('n') == on.npos;
        }
        return out;
    }();
    return options;
}

// ------------------------------------------------------------------------------------------------
// TraceBuilder
// ------------------------------------------------------------------------------------------------

void TraceBuilder::Build(const CodeReader& code, u32 key, bool hot) {
    Decode(code, key, hot);
    if (options.flags && hot) {
        PropagateFlags(code);
    }
    if (options.special) {
        Specialize();
    }
    if (options.memory) {
        CombineTransfers();
    }
    Emit(hot);
}

void TraceBuilder::Decode(const CodeReader& code, u32 key, bool hot) {
    items.clear();
    ranges.clear();
    exits.clear();
    const std::size_t max_segments = hot && options.traces ? MaxSegments : 1;
    std::size_t segment_count = 0;
    // Where the segments start, except those of calls that have returned: these can come again.
    std::array<u32, MaxSegments> open;
    std::size_t open_count = 0;
    struct Call {
        u32 return_key;
        std::size_t open_count; ///< As it was before the call
    };
    std::array<Call, MaxSegments> calls; // Those the trace went into
    std::size_t call_count = 0;

    const auto can_continue = [&](u32 target) {
        const auto end = open.begin() + open_count;
        return segment_count < max_segments && items.size() + MAX_BLOCK_SIZE + 1 <= MaxItems &&
               std::find(open.begin(), end, target) == end && code.IsMapped(target);
    };
    const auto can_return = [&] {
        return call_count != 0 && can_continue(calls[call_count - 1].return_key);
    };
    const auto take_return = [&] {
        const Call& call = calls[--call_count];
        open_count = call.open_count;
        return call.return_key;
    };

    bool continues_block = false;
    u32 block_key = key;
    while (true) {
        const u32 thumb = key & 1;
        const u32 start = key & ~1u;
        if (!continues_block) {
            ++segment_count;
            open[open_count++] = key;
            block_key = key;
            if (options.special && thumb == 0) {
                PushRoutine(code, start);
            }
        }
        continues_block = false;
        BlockDecoder{code, thumb != 0, stats}.DecodeBlockInto(&block, start);
        u32 pc = start;
        for (u32 i = 0; i < block.inst_count; ++i) {
            items.push_back(
                {block.instructions[i], pc, thumb != 0, true, block.instructions[i].link != 0});
            pc += block.instructions[i].inst_size;
            if (NeverFallsThrough(block.instructions[i])) {
                break; // The decoder goes on after LDM/POP with the PC.
            }
        }
        const u32 end = pc;
        const u32 next = end | thumb;
        ranges.push_back({start, end});

        // Continue where the block leads, if it's a place known now.
        DecodedInst& last = items.back().op;
        const bool always = last.cond >= Always;
        switch (last.opcode) {
        case Opcode::B:
        case Opcode::ThumbB: {
            const u32 target = last.branch.target | thumb;
            exits.push_back(target);
            if (!always) {
                break;
            }
            if (!can_continue(target)) {
                return;
            }
            last.opcode = Opcode::TSeam;
            last.imm32 = target & ~1u;
            key = target;
            continue;
        }
        case Opcode::Bl:
        case Opcode::ThumbBl:
        case Opcode::BlxImm:
        case Opcode::ThumbBlxImm: {
            const bool switches =
                last.opcode == Opcode::BlxImm || last.opcode == Opcode::ThumbBlxImm;
            u32 target_thumb = thumb;
            if (last.opcode == Opcode::BlxImm) {
                target_thumb = last.branch.rm != 0 ? 1 : 0;
            } else if (last.opcode == Opcode::ThumbBlxImm) {
                target_thumb = 0;
            }
            const u32 target = last.branch.target | target_thumb;
            exits.push_back(target);
            exits.push_back(next);
            if (!always) {
                break;
            }
            if (!can_continue(target)) {
                return;
            }
            last.opcode = switches ? Opcode::TSeamBlx : Opcode::TSeamBl;
            last.branch.rm = static_cast<u8>(target_thumb);
            calls[call_count++] = {last.branch.lr, open_count};
            key = target;
            continue;
        }
        case Opcode::Bx:
        case Opcode::ThumbBx: {
            const u8 rm = last.opcode == Opcode::Bx ? last.branch.rm : last.dp.rm;
            if (!always) {
                break;
            }
            if (rm != 14 || !can_return()) {
                return;
            }
            key = take_return();
            last.opcode = Opcode::TRet;
            last.branch.target = key;
            continue;
        }
        case Opcode::Ldm:
        case Opcode::ThumbPop:
            if (!options.memory || !always || (last.lsm.reg_list & 0x8000) == 0) {
                break;
            }
            last.lsm.ret = 0;
            if (!can_return()) {
                return;
            }
            key = take_return();
            last.lsm.ret = key;
            continue;
        case Opcode::Swi:
        case Opcode::ThumbSwi:
        case Opcode::Blx:
        case Opcode::ThumbBlxReg:
            exits.push_back(next); // Where the SVC or call returns to.
            break;
        case Opcode::ThumbBCond:
            exits.push_back(last.branch.target | 1);
            break;
        default:
            if (IsFusedBranch(last.opcode)) {
                exits.push_back(last.fused.branch_target | thumb);
            }
            break;
        }
        if (NeverFallsThrough(last)) {
            return;
        }
        if (!CanExit(last) && last.opcode != Opcode::Swi && items.size() < MaxStraightItems &&
            code.IsMapped(end)) {
            // The block only ended because it was full. The JIT's blocks have no such limit, and
            // where they start matters for the guest's timing (TSwi).
            continues_block = true;
            key = next;
            continue;
        }
        if (const u32 target = BranchTarget(last) | thumb;
            hot && options.lean && IsTwoWayBranch(last) && target != (items.back().pc | thumb) &&
            store.IsMostlyTaken(block_key) && can_continue(target)) {
            // It leaves where it went on so far, and the trace goes on where it led.
            if (IsFusedBranch(last.opcode)) {
                last.fused.branch_cond ^= 1;
                last.fused.branch_target = end;
            } else {
                last.branch.target = end;
                items.back().turned = true;
            }
            exits.push_back(next);
            items.push_back({MakeOp(Opcode::TSeam, target & ~1u), target & ~1u, thumb != 0, true});
            key = target;
            continue;
        }
        // The JIT checks the cycle count after branches it doesn't take.
        const bool checked = IsFusedBranch(last.opcode) || last.opcode == Opcode::ThumbBCond ||
                             last.opcode == Opcode::B || last.opcode == Opcode::Bl ||
                             last.opcode == Opcode::BlxImm;
        if (can_continue(next)) {
            if (checked) {
                items.push_back({MakeOp(Opcode::TSeam, end), end, thumb != 0, true});
            }
            key = next;
            continue;
        }
        exits.push_back(next);
        items.push_back(
            {MakeOp(checked ? Opcode::TEnd : Opcode::TEndFast, end), end, thumb != 0, true});
        return;
    }
}

void TraceBuilder::PushRoutine(const CodeReader& code, u32 pc) {
    if (IsDivision(code, pc)) {
        items.push_back({MakeOp(Opcode::TDivide), pc, false, true});
        ranges.push_back({pc, pc + DivisionSize});
    } else if (const auto fill = MatchRandomFill(code, pc)) {
        items.push_back({*fill, pc, false, true});
    }
}

u8 TraceBuilder::FlagsReadAt(const CodeReader& code, u32 pc, bool thumb) {
    if (!code.IsMapped(pc)) {
        return FLAG_NZCV;
    }
    const LiveIn& live = FindLiveIn(code, pc | (thumb ? 1 : 0), options.conds ? 3 : 0);
    if (live.mask != FLAG_NZCV) {
        // The trace now relies on this code.
        ranges.insert(ranges.end(), live.ranges.begin(), live.ranges.end());
    }
    return live.mask;
}

const TraceBuilder::LiveIn& TraceBuilder::FindLiveIn(const CodeReader& code, u32 key, int depth) {
    if (const auto it = live_in.find(key); it != live_in.end()) {
        return it->second;
    }
    static const LiveIn all{FLAG_NZCV, {}};
    if (!code.IsMapped(key)) {
        return all;
    }
    const u32 thumb = key & 1;
    BlockDecoder{code, thumb != 0, stats}.DecodeBlockInto(&block, key & ~1u);
    u8 unknown = FLAG_NZCV; // Flags neither read nor overwritten so far.
    u8 read = 0;
    std::array<u32, 2> next{}; // Where the flags that are still unknown go.
    std::size_t next_count = 0;
    for (u32 i = 0; i < block.inst_count && unknown != 0; ++i) {
        const DecodedInst& op = block.instructions[i];
        if (IsFusedBranch(op.opcode)) {
            // The branch only reads what the compare writes. What it keeps may be read later.
            unknown &= FlagsKeptByFused(op);
            next = {op.fused.branch_target | thumb, block.end_pc | thumb};
            next_count = 2;
            break;
        }
        const FlagEffects effects = FlagEffectsOf(op);
        if (effects.barrier) {
            break;
        }
        read |= unknown & static_cast<u8>(effects.reads | CondReadMask(op.cond));
        if (CanExit(op)) {
            const bool always = op.cond >= Always;
            if (op.opcode == Opcode::B || op.opcode == Opcode::ThumbB ||
                op.opcode == Opcode::ThumbBCond || op.opcode == Opcode::Bl ||
                op.opcode == Opcode::ThumbBl) {
                next = {op.branch.target | thumb, block.end_pc | thumb};
                next_count = always ? 1 : 2;
            }
            break;
        }
        if (op.cond >= Always) {
            unknown &= static_cast<u8>(~effects.writes);
        }
    }

    LiveIn live{0, {{key & ~1u, block.end_pc}}};
    unknown &= static_cast<u8>(~read);
    if (unknown != 0 && next_count != 0 && depth > 0) {
        live_in.emplace(key, all); // In case the code leads back here.
        u8 read_later = 0;
        for (std::size_t i = 0; i < next_count; ++i) {
            const LiveIn& after = FindLiveIn(code, next[i], depth - 1);
            read_later |= after.mask;
            live.ranges.insert(live.ranges.end(), after.ranges.begin(), after.ranges.end());
        }
        unknown &= read_later;
    }
    live.mask = static_cast<u8>(read | unknown);
    if (live.mask == FLAG_NZCV || live.ranges.size() > 12) {
        live = all; // Nothing learned, or it would depend on too much.
    }
    return live_in.insert_or_assign(key, std::move(live)).first->second;
}

void TraceBuilder::PropagateFlags(const CodeReader& code) {
    u8 live = FLAG_NZCV;
    for (std::size_t i = items.size(); i-- > 0;) {
        Item& item = items[i];
        DecodedInst& op = item.op;
        const bool always = op.cond >= Always;
        if (IsSeam(op.opcode)) {
            continue;
        }
        if (IsFusedBranch(op.opcode)) {
            live |= FlagsReadAt(code, op.fused.branch_target, item.thumb);
            item.flags_live = live != 0;
            live &= FlagsKeptByFused(op);
            continue;
        }
        switch (op.opcode) {
        case Opcode::TEnd:
        case Opcode::TEndFast:
            live = FlagsReadAt(code, op.imm32, item.thumb);
            continue;
        case Opcode::B:
        case Opcode::ThumbB:
        case Opcode::Bl:
        case Opcode::ThumbBl: {
            const u8 at_target = FlagsReadAt(code, op.branch.target, item.thumb);
            live = always ? at_target : static_cast<u8>(live | at_target | CondReadMask(op.cond));
            continue;
        }
        case Opcode::ThumbBCond:
            live |= FlagsReadAt(code, op.branch.target, true) | CondReadMask(op.cond);
            continue;
        default:
            break;
        }
        if (CanExit(op) || op.opcode == Opcode::Invalid) {
            live = FLAG_NZCV; // Leads somewhere unknown.
        }
        FlagEffects effects = FlagEffectsOf(op);
        if (!effects.barrier && effects.writes != 0 && (live & effects.writes) == 0 &&
            TryDowngrade(op)) {
            effects = FlagEffectsOf(op);
        }
        if (options.conds && KeepsSomeFlags(op.opcode) && !ShiftsCarryIn(op)) {
            if ((live & FLAG_C) == 0) {
                effects.reads &= static_cast<u8>(~FLAG_C); // It only passes C on.
            }
            if ((live & (FLAG_V | (effects.reads & FLAG_C))) == 0) {
                op.dp.flags |= DP_KEPT_FLAGS_DEAD;
            }
        }
        if (effects.barrier) {
            live = FLAG_NZCV;
        } else {
            live = static_cast<u8>((live & ~(always ? effects.writes : 0)) | effects.reads);
        }
        live |= CondReadMask(op.cond);
    }
}

void TraceBuilder::Specialize() {
    // The forms of an operation follow each other: immediate, register, LSL, LSR, ASR.
    const auto alu_form = [](DecodedInst& op, Opcode imm_form, bool shifted_forms) {
        if (op.dp.rm == 0xFF) {
            op.opcode = imm_form;
        } else if (op.dp.rs != 0xFF) {
            return;
        } else if (op.dp.shift_imm == 0 && op.dp.shift_type == ShiftType::LSL) {
            op.opcode = Plus(imm_form, 1);
        } else if (shifted_forms && op.dp.shift_imm != 0 && op.dp.shift_type != ShiftType::ROR) {
            op.opcode = Plus(imm_form, 2 + static_cast<int>(op.dp.shift_type));
        }
    };
    // Likewise: register offset, post-indexed, pre-indexed.
    const auto mem_form = [](DecodedInst& op, Opcode lsl_form) {
        if (op.rd == 15 || op.ls.rn == 15) {
            return;
        }
        if (op.ls.rm == 0xFF) {
            if (op.ls.mode == AddrMode::PostIndex) {
                op.opcode = Plus(lsl_form, 1);
            } else if (op.ls.mode == AddrMode::PreIndex) {
                op.opcode = Plus(lsl_form, 2);
            }
        } else if (op.ls.mode == AddrMode::Offset && (op.ls.flags & 1) &&
                   op.ls.shift_type == ShiftType::LSL && op.ls.rm != 15) {
            op.opcode = lsl_form;
        }
    };
    // Thumb transfers with an immediate offset use the ARM handlers.
    const auto thumb_mem = [](DecodedInst& op, Opcode arm, u8 rn) {
        const u32 offset = op.dp.imm;
        op.opcode = arm;
        op.ls.rn = rn;
        op.ls.rm = 0xFF;
        op.ls.mode = AddrMode::Offset;
        op.ls.offset = static_cast<s32>(offset);
    };

    for (Item& item : items) {
        DecodedInst& op = item.op;
        switch (op.opcode) {
        case Opcode::ThumbLdrImm5:
            thumb_mem(op, Opcode::LdrImm, op.dp.rn);
            continue;
        case Opcode::ThumbStrImm5:
            thumb_mem(op, Opcode::StrImm, op.dp.rn);
            continue;
        case Opcode::ThumbLdrbImm5:
            thumb_mem(op, Opcode::LdrBImm, op.dp.rn);
            continue;
        case Opcode::ThumbStrbImm5:
            thumb_mem(op, Opcode::StrBImm, op.dp.rn);
            continue;
        case Opcode::ThumbLdrhImm5:
            thumb_mem(op, Opcode::LdrHImm, op.dp.rn);
            continue;
        case Opcode::ThumbStrhImm5:
            thumb_mem(op, Opcode::StrHImm, op.dp.rn);
            continue;
        case Opcode::ThumbLdrSp:
            thumb_mem(op, Opcode::LdrImm, 13);
            continue;
        case Opcode::ThumbStrSp:
            thumb_mem(op, Opcode::StrImm, 13);
            continue;

        case Opcode::B:
            if (op.cond >= Always) {
                continue;
            }
            [[fallthrough]];
        case Opcode::ThumbBCond:
            op.opcode = op.cond == 0   ? Opcode::TCondBEq
                        : op.cond == 1 ? Opcode::TCondBNe
                                       : Opcode::TCondB;
            continue;

        case Opcode::Ldr:
            mem_form(op, Opcode::TLdrLsl);
            continue;
        case Opcode::LdrB:
            mem_form(op, Opcode::TLdrBLsl);
            continue;
        case Opcode::Str:
            mem_form(op, Opcode::TStrLsl);
            continue;
        case Opcode::StrB:
            mem_form(op, Opcode::TStrBLsl);
            continue;
        case Opcode::LdrH:
        case Opcode::LdrSB:
        case Opcode::LdrSH:
        case Opcode::StrH:
            if (op.ls.rm != 0xFF) {
                // These are never shifted, and the decoder doesn't fill in the shift.
                op.ls.shift_type = ShiftType::LSL;
                op.ls.shift_imm = 0;
            } else if (op.ls.mode == AddrMode::Offset) {
                if (op.rd != 15 && op.ls.rn != 15) {
                    if (op.opcode == Opcode::LdrSB) {
                        op.opcode = Opcode::TLdrSBImm;
                    } else if (op.opcode == Opcode::LdrSH) {
                        op.opcode = Opcode::TLdrSHImm;
                    }
                }
                continue;
            }
            mem_form(op, op.opcode == Opcode::LdrH    ? Opcode::TLdrHLsl
                         : op.opcode == Opcode::LdrSB ? Opcode::TLdrSBLsl
                         : op.opcode == Opcode::LdrSH ? Opcode::TLdrSHLsl
                                                      : Opcode::TStrHLsl);
            continue;

        // Compare/subtract + branch: a handler per condition, with and without keeping the flags.
        case Opcode::FusedSubsBcc:
            if (op.fused.branch_cond == 1 && op.rd == op.fused.rn && op.fused.imm == 1 &&
                op.fused.branch_target == item.pc) {
                op.opcode = Opcode::TDelayLoop;
                op.fused.branch_cond = static_cast<u8>(op.ticks); // Ticks per iteration.
                continue;
            }
            [[fallthrough]];
        case Opcode::FusedCmpBcc:
        case Opcode::FusedCmpRegBcc:
        case Opcode::FusedSubsRegBcc:
        case Opcode::ThumbFusedCmpBcc:
        case Opcode::ThumbFusedCmpRegBcc:
        case Opcode::ThumbFusedSubsBcc: {
            const int cond = ConditionIndex(op.fused.branch_cond);
            if (cond < 0) {
                continue;
            }
            Opcode base = Opcode::TCmpImmBEq;
            if (op.opcode == Opcode::FusedCmpRegBcc || op.opcode == Opcode::ThumbFusedCmpRegBcc) {
                base = Opcode::TCmpRegBEq;
            } else if (op.opcode == Opcode::FusedSubsRegBcc) {
                base = Opcode::TSubsRegBEq;
            } else if (op.opcode == Opcode::FusedSubsBcc) {
                base = Opcode::TSubsImmBEq;
            } else if (op.opcode == Opcode::ThumbFusedSubsBcc) {
                base = Opcode::TSubsImmBEq;
                op.fused.rn = op.rd;
            }
            op.opcode = Plus(base, cond * 2 + (item.flags_live ? 1 : 0));
            continue;
        }
        case Opcode::FusedTstBcc:
        case Opcode::FusedTstRegBcc:
        case Opcode::ThumbFusedTstBcc:
            if (!item.flags_live && op.fused.branch_cond <= 1) {
                op.opcode =
                    Plus(op.opcode == Opcode::FusedTstBcc ? Opcode::TTstImmBEq : Opcode::TTstRegBEq,
                         op.fused.branch_cond);
            }
            continue;

        case Opcode::Cmp:
            alu_form(op, Opcode::TCmpImm, false);
            continue;
        default:
            break;
        }

        if (op.rd == 15) {
            continue; // Writing the PC keeps the generic handler.
        }
        switch (op.opcode) {
        case Opcode::Add:
            alu_form(op, Opcode::TAddImm, true);
            break;
        case Opcode::Sub:
            alu_form(op, Opcode::TSubImm, true);
            break;
        case Opcode::Rsb:
            alu_form(op, Opcode::TRsbImm, true);
            break;
        case Opcode::And:
            alu_form(op, Opcode::TAndImm, true);
            break;
        case Opcode::Orr:
            alu_form(op, Opcode::TOrrImm, true);
            break;
        case Opcode::Eor:
            alu_form(op, Opcode::TEorImm, true);
            break;
        case Opcode::Bic:
            alu_form(op, Opcode::TBicImm, true);
            break;
        case Opcode::Mov:
            alu_form(op, Opcode::TMovImm, true);
            break;
        case Opcode::Mvn:
            alu_form(op, Opcode::TMvnImm, false);
            break;
        case Opcode::AddS:
            alu_form(op, Opcode::TAddSImm, false);
            break;
        case Opcode::SubS:
            alu_form(op, Opcode::TSubSImm, false);
            break;
        default:
            break;
        }
    }
}

void TraceBuilder::CombineTransfers() {
    // Lists of registers that follow each other, which is nearly all of them
    const auto use_row = [](DecodedInst& op) {
        constexpr u32 Link = 1u << 14;
        constexpr u32 Pc = 1u << 15;
        const u32 list = op.lsm.reg_list;
        const u32 row = list & ~(Link | Pc);
        const int first = std::countr_zero(row);
        const int length = std::popcount(row);
        if (row == 0 || (row >> first) != (1u << length) - 1 || first + length > 13 ||
            (list & (1u << op.lsm.rn)) != 0) {
            return;
        }
        const bool writes_back = (op.lsm.flags & 1) != 0;
        const bool stores = op.opcode == Opcode::TStm;
        if ((list & (Link | Pc)) == 0) {
            if (length >= 2 && length <= 4 && op.lsm.base_off == 0 &&
                (!writes_back || op.lsm.wb_delta == length * 4)) {
                op.opcode = Plus(stores ? Opcode::TStmRow2 : Opcode::TLdmRow2, length - 2);
                op.rd = static_cast<u8>(first);
            }
            return;
        }
        const int size = (length + 1) * 4;
        if (length > 9 || list == (row | Link | Pc) || op.lsm.rn != 13 || !writes_back) {
            return;
        }
        if (stores && (list & Link) != 0 && op.lsm.base_off == -size && op.lsm.wb_delta == -size) {
            op.opcode = Plus(Opcode::TPush1, length - 1);
        } else if (!stores && op.lsm.base_off == 0 && op.lsm.wb_delta == size) {
            op.opcode = Plus((list & Pc) != 0 ? Opcode::TPopPc1 : Opcode::TPopLr1, length - 1);
        } else {
            return;
        }
        op.rd = static_cast<u8>(first);
    };
    for (Item& item : items) {
        DecodedInst& op = item.op;
        switch (op.opcode) {
        case Opcode::Ldm:
            if (op.lsm.reg_list & 0x8000) {
                if (op.cond < Always) {
                    op.lsm.ret = 0; // Only unconditional returns continue in the trace.
                }
                op.opcode = Opcode::TLdmPc;
            } else if (op.lsm.reg_list != 0) {
                op.opcode = Opcode::TLdm;
            }
            use_row(op);
            break;
        case Opcode::Stm:
            if (op.lsm.reg_list != 0) {
                op.opcode = Opcode::TStm;
            }
            use_row(op);
            break;
        case Opcode::ThumbPush:
            op.opcode = Opcode::TStm;
            op.lsm.rn = 13;
            op.lsm.flags = 1; // Writeback
            use_row(op);
            break;
        case Opcode::ThumbPop:
            op.opcode = (op.lsm.reg_list & 0x8000) ? Opcode::TLdmPc : Opcode::TLdm;
            op.lsm.rn = 13;
            op.lsm.flags = 1;
            op.lsm.base_off = 0;
            use_row(op);
            break;
        case Opcode::VldmD:
        case Opcode::VstmD:
            if (op.vfp.sn != 0 && op.vfp.sn <= 16 && op.vfp.sd + op.vfp.sn <= 32) {
                op.opcode = op.opcode == Opcode::VldmD ? Opcode::TVldm : Opcode::TVstm;
                op.vfp.sd = static_cast<u8>(op.vfp.sd * 2); // In words, like the S forms.
                op.vfp.sn = static_cast<u8>(op.vfp.sn * 2);
            }
            break;
        case Opcode::VldmS:
        case Opcode::VstmS:
            if (op.vfp.sn != 0 && op.vfp.sd + op.vfp.sn <= 64) {
                op.opcode = op.opcode == Opcode::VldmS ? Opcode::TVldm : Opcode::TVstm;
            }
            break;
        default:
            break;
        }
    }

    // Runs: the first instruction's handler performs the following ones too.
    const auto same_run = [](const DecodedInst& a, const DecodedInst& b) {
        if (a.opcode != b.opcode || a.cond < Always || b.cond < Always) {
            return false;
        }
        switch (a.opcode) {
        case Opcode::LdrImm:
            return a.ls.rn == b.ls.rn && a.rd != a.ls.rn; // The base must survive.
        case Opcode::StrImm:
            return a.ls.rn == b.ls.rn;
        case Opcode::VldrS:
        case Opcode::VstrS:
            return a.vfp.rn == b.vfp.rn;
        default:
            return false;
        }
    };
    const auto offset_of = [](const DecodedInst& op) {
        return op.opcode == Opcode::LdrImm || op.opcode == Opcode::StrImm ? op.ls.offset
                                                                          : s32{op.vfp.offset};
    };
    for (std::size_t i = 0; i < items.size();) {
        // Offsets must keep going up or down, so that the first and last address bound the run.
        std::size_t count = 1;
        int direction = 0;
        while (count < 4 && i + count < items.size() &&
               same_run(items[i + count - 1].op, items[i + count].op)) {
            const s32 step = offset_of(items[i + count].op) - offset_of(items[i + count - 1].op);
            const int sign = step > 0 ? 1 : -1;
            if (step == 0 || (direction != 0 && sign != direction)) {
                break;
            }
            direction = sign;
            ++count;
        }
        if (count >= 2) {
            DecodedInst& head = items[i].op;
            const Opcode base = head.opcode == Opcode::LdrImm   ? Opcode::TLdrRun2
                                : head.opcode == Opcode::StrImm ? Opcode::TStrRun2
                                : head.opcode == Opcode::VldrS  ? Opcode::TVldrRun2
                                                                : Opcode::TVstrRun2;
            head.opcode = Plus(base, static_cast<int>(count) - 2);
        }
        i += count;
    }
}

void TraceBuilder::Emit(bool hot) {
    ops.clear();
    // Guarded: with enough time for all of it from the start, nothing in between has to check.
    const bool guarded = hot && options.lean &&
                         std::none_of(items.begin(), items.end(), [](const Item& item) {
                             return item.op.opcode == Opcode::TDelayLoop ||
                                    item.op.opcode == Opcode::TDivide ||
                                    item.op.opcode == Opcode::TFillRandom;
                         });
    if (guarded) {
        u32 most_ticks = 0;
        for (const Item& item : items) {
            most_ticks += std::max<u32>(item.op.ticks, 1);
        }
        ops.push_back(MakeOp(Opcode::TGuard, most_ticks));
    } else if (!hot && options.traces) {
        ops.push_back(MakeOp(Opcode::TCount, HotEntryCount));
    }

    // Lean: ticks of instructions that don't add their own. Guarded: also of skipped ones, as if
    // they had been skipped.
    u32 pending = 0;
    u32 known_return = 0; // What's in r14, if not 0
    u32 block_ticks = 0; // Ticks since the JIT would have started a block.
    // Conditional instructions that this block starts with if they aren't skipped.
    struct {
        bool active = false;
        std::size_t position{};
        u8 cond{};
        u32 ticks{};
    } start;
    FlagState flag_state = FlagState::Unknown;
    const auto by_flag_state = [&](Opcode generic, Opcode computed, Opcode subtraction, u8 cond) {
        if (options.conds && options.special) {
            if (flag_state == FlagState::Computed) {
                return computed;
            }
            if (const int index = ConditionIndex(cond);
                flag_state == FlagState::Subtraction && index >= 0) {
                return Plus(subtraction, index);
            }
        }
        return generic;
    };
    const auto emit = [&](const Item& item, u8 cond, bool charged) {
        DecodedInst op = item.op;
        op.cond = cond;
        block_ticks += op.ticks;
        if (guarded) {
            if (op.opcode == Opcode::TSeam) {
                pending += op.ticks;
                return;
            }
            if (op.opcode == Opcode::TSeamBl) {
                const u32 ticks = op.ticks;
                known_return = op.branch.lr;
                op = MakeOp(Opcode::TMovImm);
                op.rd = 14;
                op.dp.rm = 0xFF;
                op.dp.rs = 0xFF;
                op.dp.imm = known_return;
                ops.push_back(op);
                pending += ticks;
                return;
            }
            if (op.opcode == Opcode::TSeamBlx) {
                op.opcode = Opcode::TCallX;
            } else if (op.opcode == Opcode::TRet && op.branch.target == known_return &&
                       (known_return & 1) == (item.thumb ? 1 : 0)) {
                pending += op.ticks;
                return;
            }
            if (!KeepsLinkRegister(op)) {
                known_return = 0;
            }
        }
        if (options.lean && op.opcode == Opcode::Nop) {
            pending += charged ? 0 : op.ticks;
            return;
        }
        switch (op.opcode) {
        case Opcode::Swi:
        case Opcode::ThumbSwi: {
            const u32 number = op.imm32 & 0xFF;
            op.opcode = Opcode::TSwi;
            op.svc.number = number;
            op.svc.next_pc = item.pc + op.inst_size;
            op.svc.late_ticks = static_cast<u16>(block_ticks);
            if (start.active) {
                DecodedInst mark = MakeOp(Opcode::TMark, start.ticks);
                mark.cond = start.cond;
                ops.insert(ops.begin() + start.position, mark);
                start.active = false;
            }
            break;
        }
        case Opcode::Invalid:
            op.opcode = Opcode::TInvalid;
            op.cond = Always; // Stops whatever its condition.
            [[fallthrough]];
        case Opcode::Blx:
        case Opcode::ThumbBlxReg:
            if (options.lean) {
                // Lean handlers don't track the PC, but these use it.
                ops.push_back(MakeOp(Opcode::TPcSync, item.pc));
                if (!charged) {
                    ops.back().ticks = static_cast<u16>(pending);
                    pending = 0;
                } else if (op.opcode == Opcode::TInvalid) {
                    ops.back().ticks = static_cast<u16>(pending);
                }
            }
            break;
        default:
            break;
        }
        ops.push_back(op);
        if (!options.lean) {
            return;
        }
        pending += charged ? 0 : op.ticks;
        ops.back().ticks = 0;
        if (!ChargesTicks(op)) {
            return;
        }
        if (charged) {
            // If it's skipped, the code after it has the ticks.
            if (CanExit(op) || op.opcode == Opcode::TSwi) {
                ops.back().ticks = static_cast<u16>(pending);
            }
            return;
        }
        ops.back().ticks = static_cast<u16>(pending);
        if (!ChargesLeavingOnly(op)) {
            pending = 0;
        }
    };

    const auto branch_by_condition = [&](u8 cond) {
        return by_flag_state(cond == 0   ? Opcode::TCondBEq
                             : cond == 1 ? Opcode::TCondBNe
                                         : Opcode::TCondB,
                             Opcode::TCondBP, Opcode::TCondBSEq, cond);
    };

    for (std::size_t i = 0; i < items.size();) {
        const u8 cond = items[i].op.cond;
        if (cond >= Always || HandlesOwnCondition(items[i].op.opcode)) {
            Item& item = items[i++];
            if (item.turned) {
                item.op.opcode = branch_by_condition(cond ^ 1);
                emit(item, cond ^ 1, false);
                block_ticks = 0;
                start.active = false;
                continue;
            }
            if (HandlesOwnCondition(item.op.opcode)) {
                item.op.opcode =
                    by_flag_state(item.op.opcode, Opcode::TCondBP, Opcode::TCondBSEq, cond);
            }
            emit(item, cond, false);
            if (item.writes_cpsr || IsFusedBranch(item.op.opcode) ||
                IsSpecializedCompareBranch(item.op.opcode) ||
                item.op.opcode == Opcode::TDelayLoop) {
                flag_state = FlagStateAfter(item.op);
            }
            if (CanExit(item.op) || IsSeam(item.op.opcode) || (start.active && item.writes_cpsr)) {
                block_ticks = 0;
                start.active = false;
            }
            continue;
        }

        // Conditional instructions: the ones that share the condition are skipped together.
        std::size_t end = i;
        u32 group_ticks = 0;
        while (end < items.size() && items[end].op.cond == cond) {
            Item& member = items[end++];
            if (HandlesOwnCondition(member.op.opcode)) {
                member.op.opcode = Opcode::B; // The condition is known by now.
            }
            group_ticks += member.op.ticks;
            if (member.writes_cpsr || CanExit(member.op)) {
                break;
            }
        }
        block_ticks = 0;
        start.active = false;
        const std::size_t position = ops.size();
        const bool block_continues = !items[end - 1].writes_cpsr && !CanExit(items[end - 1].op);
        if (items[end - 1].turned) {
            // Leaves if the condition fails, for one tick each like a skip. The instructions before
            // the branch only run if the trace goes on.
            const auto count = static_cast<u32>(end - i);
            DecodedInst leave = items[end - 1].op;
            leave.cond = cond ^ 1;
            leave.opcode = branch_by_condition(leave.cond);
            leave.ticks = static_cast<u16>(pending + count);
            ops.push_back(leave);
            pending += group_ticks;
            for (; i < end - 1; ++i) {
                emit(items[i], Always, true);
            }
            ++i;
        } else if (!options.lean) {
            for (; i < end; ++i) {
                emit(items[i], i + 1 == end ? cond | LAST_SKIPPED : cond, false);
            }
        } else {
            const std::size_t skip = ops.size();
            const auto count = static_cast<u32>(end - i);
            if (guarded) {
                ops.push_back(MakeOp(by_flag_state(cond == 0   ? Opcode::TWhenEq
                                                   : cond == 1 ? Opcode::TWhenNe
                                                               : Opcode::TWhen,
                                                   Opcode::TWhenP, Opcode::TWhenSEq, cond)));
                ops.back().ticks = static_cast<u16>(group_ticks - count);
                pending += count;
            } else {
                ops.push_back(MakeOp(by_flag_state(cond == 0   ? Opcode::TSkipEq
                                                   : cond == 1 ? Opcode::TSkipNe
                                                               : Opcode::TSkip,
                                                   Opcode::TSkipP, Opcode::TSkipSEq, cond)));
                ops.back().ticks = static_cast<u16>(pending + group_ticks);
                ops.back().skip.fail_ticks = static_cast<u16>(pending + count);
                pending = 0;
            }
            ops.back().cond = cond;
            ops.back().skip.next_pc = items[end - 1].pc + items[end - 1].op.inst_size;
            for (; i < end; ++i) {
                emit(items[i], Always, true);
            }
            ops[skip].skip.count = static_cast<u16>(ops.size() - skip - 1);
        }
        if (items[end - 1].writes_cpsr) {
            flag_state = FlagState::Unknown; // Depends on whether they were skipped.
        }
        block_ticks = 0;
        start = {block_continues, position, cond, group_ticks};
    }

    // A failed skip has to land on something: leave where the code goes on.
    for (std::size_t i = 0; i < ops.size(); ++i) {
        if (IsSkip(ops[i].opcode) && i + 1 + ops[i].skip.count == ops.size()) {
            ops.push_back(MakeOp(Opcode::TEnd, ops[i].skip.next_pc));
            ops.back().ticks = static_cast<u16>(pending);
            break;
        }
    }

    link_count = 0;
    for (DecodedInst& op : ops) {
        op.link = 0;
        if (CanExit(op)) {
            op.link = static_cast<u8>(std::min<std::size_t>(link_count, 255));
            link_count = op.link + std::size_t{1};
        }
    }
    if (options.pieces) {
        UsePieces(ops);
    }
}

// ------------------------------------------------------------------------------------------------
// TraceStore
// ------------------------------------------------------------------------------------------------

namespace {

constexpr std::size_t PageCount = std::size_t{1} << (32 - NECTAR_PAGE_BITS);
constexpr std::size_t ChunkSize = 4 * 1024 * 1024;
/// Replaced and invalidated traces are only freed by a clear; this much memory forces one.
constexpr std::size_t MaxMemory = 512 * 1024 * 1024;

} // namespace

void TraceStore::FreeDeleter::operator()(void* p) const {
    std::free(p);
}

TraceStore::TraceStore(const TraceOptions& options, std::weak_ptr<Memory::PageTable> page_table_)
    : page_table{std::move(page_table_)}, builder{options, *this},
      pages{static_cast<Page**>(std::calloc(PageCount, sizeof(Page*)))} {
    ASSERT(pages);
}

TraceStore::~TraceStore() = default;

void* TraceStore::Allocate(std::size_t size) {
    size = (size + 7) & ~std::size_t{7};
    if (size > chunk_left) {
        chunks.push_back(std::unique_ptr<u8[]>(new u8[ChunkSize]));
        chunk_next = chunks.back().get();
        chunk_left = ChunkSize;
    }
    void* result = chunk_next;
    chunk_next += size;
    chunk_left -= size;
    memory_used += size;
    return result;
}

Trace* TraceStore::Build(const CodeReader& code, u32 key, bool hot) {
    if (!code.IsMapped(key)) {
        return nullptr;
    }
    if (memory_used > MaxMemory) {
        clear_requested = true;
    }
    builder.Build(code, key, hot);
    Trace* const trace = Create(key, hot);

    Page*& page = pages[key >> NECTAR_PAGE_BITS];
    if (!page) {
        page_storage.push_back(std::make_unique<Page>());
        page = page_storage.back().get();
        memory_used += sizeof(Page);
    }
    Trace*& entry = (*page)[(key & NECTAR_PAGE_MASK) >> 1];
    if (entry) {
        if (entry->key == key) { // If not, it's the other instruction set's.
            trace->direction = entry->direction;
            trace->careful = entry->hot ? entry->careful : entry;
        }
        Kill(*entry);
    }
    (*page)[(key & NECTAR_PAGE_MASK) >> 1] = trace;
    ++trace_count;

    for (const Trace::Range& range : builder.ranges) {
        const u32 last = (std::max(range.end, range.begin + 1) - 1) >> NECTAR_PAGE_BITS;
        for (u32 number = range.begin >> NECTAR_PAGE_BITS; number <= last; ++number) {
            std::vector<Trace*>& list = traces_by_page[number];
            if (list.empty() || list.back() != trace) {
                list.push_back(trace);
            }
        }
    }
    return trace;
}

Trace& TraceStore::Careful(const CodeReader& code, Trace& trace) {
    if (!trace.careful) {
        // Only this trace leads to it, so it's valid for as long.
        builder.Build(code, trace.key, false);
        trace.careful = Create(trace.key, false);
    }
    return *trace.careful;
}

Trace* TraceStore::Create(u32 key, bool hot) {
    // One allocation: the trace, its instructions, its links, its ranges.
    const std::size_t ops_size = (builder.ops.size() * sizeof(DecodedInst) + 7) & ~std::size_t{7};
    const std::size_t links_size = builder.link_count * sizeof(Trace::Link);
    const std::size_t ranges_size = builder.ranges.size() * sizeof(Trace::Range);
    u8* memory = static_cast<u8*>(Allocate(sizeof(Trace) + ops_size + links_size + ranges_size));
    Trace* trace = new (memory) Trace{};
    trace->key = key;
    trace->op_count = static_cast<u16>(builder.ops.size());
    trace->link_count = static_cast<u16>(builder.link_count);
    trace->range_count = static_cast<u16>(builder.ranges.size());
    trace->hot = hot;
    trace->links = reinterpret_cast<Trace::Link*>(memory + sizeof(Trace) + ops_size);
    trace->ranges = reinterpret_cast<Trace::Range*>(memory + sizeof(Trace) + ops_size + links_size);
    std::memcpy(static_cast<void*>(trace->Ops()), builder.ops.data(),
                builder.ops.size() * sizeof(DecodedInst));
    std::uninitialized_fill_n(trace->links, builder.link_count, Trace::Link{});
    if (!hot && builder.link_count >= 2) {
        // The branch that ends the block, if it does; the last exit is for when it isn't taken.
        trace->links[builder.link_count - 2].passes = 0;
    }
    std::memcpy(trace->ranges, builder.ranges.data(), ranges_size);
    return trace;
}

void TraceStore::FindDirection(Trace& trace) {
    constexpr u32 EnoughEntries = 16;
    const DecodedInst& count = *trace.Ops();
    if (trace.direction != Trace::Direction::Unknown || trace.link_count < 2 || trace.put_off ||
        count.opcode != Opcode::TCount) {
        return;
    }
    const u32 entries = HotEntryCount - count.imm32;
    if (entries < EnoughEntries) {
        return;
    }
    const bool is_taken = trace.links[trace.link_count - 2].passes * 2 > entries;
    trace.direction = is_taken ? Trace::Direction::Target : Trace::Direction::On;
    if (is_taken && taken) {
        taken->insert(trace.key);
    }
}

bool TraceStore::IsMostlyTaken(u32 key) {
    if (Trace* const trace = Find(key)) {
        FindDirection(*trace);
        if (trace->direction != Trace::Direction::Unknown) {
            return trace->direction == Trace::Direction::Target;
        }
    }
    return taken && taken->contains(key);
}

void TraceStore::Kill(Trace& trace) {
    if (trace.dead) {
        return;
    }
    trace.dead = true;
    trace.Ops()[0] = MakeOp(Opcode::TStale);
    Trace*& entry =
        (*pages[trace.key >> NECTAR_PAGE_BITS])[(trace.key & NECTAR_PAGE_MASK) >> 1];
    if (entry == &trace) {
        entry = nullptr;
    }
    --trace_count;
}

void TraceStore::Invalidate(u32 start, u32 length) {
    if (length == 0 || traces_by_page.empty()) {
        return;
    }
    const u64 end = u64{start} + length;
    const auto invalidate_list = [&](std::vector<Trace*>& list) {
        std::erase_if(list, [&](Trace* trace) {
            if (trace->dead) {
                return true;
            }
            const bool hit = std::any_of(
                trace->ranges, trace->ranges + trace->range_count,
                [&](const Trace::Range& range) { return range.begin < end && range.end > start; });
            if (hit) {
                Kill(*trace);
            }
            return hit;
        });
    };
    const u32 first_page = start >> NECTAR_PAGE_BITS;
    const u32 last_page = static_cast<u32>((end - 1) >> NECTAR_PAGE_BITS);
    if (last_page - first_page < traces_by_page.size()) {
        for (u32 number = first_page; number <= last_page; ++number) {
            if (const auto it = traces_by_page.find(number); it != traces_by_page.end()) {
                invalidate_list(it->second);
            }
        }
    } else {
        for (auto& [number, list] : traces_by_page) {
            if (number >= first_page && number <= last_page) {
                invalidate_list(list);
            }
        }
    }
    builder.ForgetLiveness();
}

void TraceStore::ApplyClear() {
    if (!clear_requested) {
        return;
    }
    clear_requested = false;
    builder.ForgetLiveness();
    if (chunks.empty()) {
        return;
    }
    pages.reset(static_cast<Page**>(std::calloc(PageCount, sizeof(Page*))));
    ASSERT(pages);
    page_storage.clear();
    traces_by_page.clear();
    chunks.clear();
    chunk_left = 0;
    chunk_next = nullptr;
    trace_count = 0;
    memory_used = 0;
}

} // namespace Core::Nectar
