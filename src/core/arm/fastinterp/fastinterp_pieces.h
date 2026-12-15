// Copyright 2026 Honeybee Emulator Project
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#pragma once

#include <vector>
#include "core/arm/fastinterp/fastinterp_types.h"

// Pieces: handlers that run several instructions of a trace in one go. They are made ahead of time
// by tools/fastinterp/make_pieces.py, which joins the bodies of the normal handlers, for sequences
// that are common across many games. Traces are matched against them when they are built.

namespace Core::FastInterp {

/**
 * Makes every instruction that starts a piece run that piece. The instructions themselves stay in
 * place: pieces read their operands from them, and anything may still jump in between.
 */
void UsePieces(std::vector<DecodedInst>& ops);

} // namespace Core::FastInterp
