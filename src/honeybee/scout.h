// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#pragma once

#include <functional>
#include <string>
#include "common/common_types.h"

// Plays the beginning of a game, unseen, unheard and as fast as the device can, so that its shaders
// are there by its first real start. Nothing it saves is kept: it has a console folder of its own,
// which is deleted afterwards.
namespace Honeybee {

/**
 * Starts on a thread of its own. `done` is called there at the end, with false if it was stopped.
 * Returns false, without calling it, while a game or another scout runs.
 */
bool Scout(const std::string& path, std::function<void(bool finished)> done);

/// Ends it soon.
void StopScout();
/// Ends it and waits until it's gone.
void WaitForScout();

/// While they're held back, no scout starts, and the one that's there ends.
void HoldScouts(bool hold);

/// Where the shaders of a game are listed
std::string GetShaderListPath(u64 game);

} // namespace Honeybee
