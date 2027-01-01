// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#pragma once

#include <optional>

namespace Metal {

/// Starts making, on a thread of its own, the shaders and pipelines that every game needs, unless
/// they're there already. A game that starts takes them over, as far as they are.
void PrepareAhead();

/// Whether that's still going on.
bool IsPreparing();

/// Whether the player can decide to have this device make the shaders that others got with the app:
/// if there are none for its GPU, and it wasn't decided yet for this version's.
bool CanPrepareEverything();

/// Makes all of them, which can take minutes. Later starts have them from the beginning.
void PrepareEverything();

/// Only what every game needs, then, until there's a version with other shaders.
void PrepareNoMore();

/// How far PrepareEverything is, in percent. Nothing if it isn't going on.
std::optional<int> PreparedPercent();

} // namespace Metal
