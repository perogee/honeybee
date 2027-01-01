// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#pragma once

#include <optional>
#include "common/common_types.h"
#include "core/arm/nectar/nectar_decode.h"
#include "core/arm/nectar/nectar_types.h"

// Routines that compilers put into many games, run natively. Registers, flags, memory and ticks
// end up exactly as if the game's code had run. Where that can't be guaranteed (time may run out
// on the way, memory that isn't plain RAM), they leave it to that code, which follows them in the
// trace.

namespace Core::Nectar {

/// Size of the unsigned 64-bit division and its table.
constexpr u32 DivisionSize = 0x2F0;

/// Whether the ARM code at `pc` is the compiler library's unsigned 64-bit division.
bool IsDivision(const CodeReader& code, u32 pc);

/// Runs it up to its return, whose target is then in the PC. False if nothing was done.
bool RunDivision(InterpreterState& state, u64& executed, u64 budget);

/// The TFillRandom for the ARM code at `pc`, if that is a loop which seeds a Mersenne Twister.
std::optional<DecodedInst> MatchRandomFill(const CodeReader& code, u32 pc);

/// Runs all but the last of the iterations that are left, or that there is time for.
void RunRandomFill(InterpreterState& state, const DecodedInst& inst, u64& executed, u64 budget);

} // namespace Core::Nectar
