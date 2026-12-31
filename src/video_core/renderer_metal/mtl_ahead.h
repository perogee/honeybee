// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#pragma once

namespace Metal {

/// Starts making, on a thread of its own, the shaders and pipelines that every game needs, unless
/// they're there already. A game that starts takes them over, as far as they are.
void PrepareAhead();

/// Whether that's still going on.
bool IsPreparing();

} // namespace Metal
