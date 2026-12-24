// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#pragma once

#include "core/hle/mii.h"

namespace Honeybee {

/**
 * Puts a Mii first in the 3DS's own list of Miis (Mii Maker's CFL_DB.dat), which is where some
 * games look for the player's Mii. Makes the list if there's none yet. Other Miis stay in it.
 * Returns whether the Mii is in the list.
 */
bool PutFirstInMiiList(const Mii::MiiData& mii);

} // namespace Honeybee
