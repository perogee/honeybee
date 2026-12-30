// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#pragma once

#include <functional>
#include <string>
#include "common/common_types.h"

// Plays the beginning of a game before anyone else does, unseen, unheard and as fast as the device
// can, so that the shaders it needs are there by its first real start. The 3DS it plays on is an
// empty one that's thrown away afterwards: nothing the game saves is kept, and its first real start
// is its first one.
namespace Honeybee {

struct ScoutOptions {
    std::string path;
    void* surface = nullptr; ///< Only for tests on a PC, where the renderer needs one
    bool use_jit = false;    ///< The same
    unsigned seconds = 60;   ///< How much of the game, in its own time
};

/**
 * Starts on a thread of its own. `done` is called there at the end, with false if something came
 * in between, so that it's worth another try. Returns false, without calling it, while a game or
 * another scout is there.
 */
bool Scout(const ScoutOptions& options, std::function<void(bool finished)> done);

/// Ends it soon.
void StopScout();
/// Ends it and waits until it's gone.
void WaitForScout();

/// While they're held back, no scout starts, and the one that's there ends.
void HoldScouts(bool hold);

/// Where the shaders of a game are listed
std::string GetShaderListPath(u64 game);

} // namespace Honeybee
