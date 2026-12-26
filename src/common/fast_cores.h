// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#pragma once

#include <algorithm>
#include <chrono>
#include "common/common_types.h"

/**
 * Testing aid: ways to keep the threads each frame waits for on the fast cores (Apple only).
 * HONEYBEE_FAST_CORES has one or more of these words:
 * - priority: a fixed priority that the system doesn't lower over time
 * - deadline: how much work each frame has, and by when it must be done
 * - warmup: the threads stay lightly busy where they would sleep. It stops while the device is hot,
 *   and for a while when it doesn't help. HONEYBEE_WARMUP_US limits it for each thread and frame.
 */
namespace Common::FastCores {

/// Asks for the calling thread, once.
void AskFor();

/// True while the threads should stay busy instead of sleeping.
bool WarmsUp();

/// Stays lightly busy for this long.
void Exercise(std::chrono::microseconds duration);

/// The most a thread warms up in a frame
std::chrono::microseconds Limit();

/// What's left of it for the calling thread in this frame
std::chrono::microseconds Left();

/// Waits lightly busy until `done` returns true, for 20 ms or what's left of the limit at most.
/// Does nothing without warm-up.
template <typename Func>
void ExerciseUntil(Func&& done) {
    using namespace std::chrono_literals;
    const auto end = std::chrono::steady_clock::now() +
                     std::min<std::chrono::microseconds>(20ms, Left());
    while (WarmsUp() && !done() && std::chrono::steady_clock::now() < end) {
        Exercise(5us);
    }
}

/// After every frame: the app's CPU use so far, and how hot the device is (0 to 3).
void OnFrame(u64 cpu_us, u64 fast_us, u64 cycles, int heat);

/// The time spent on warm-ups so far, on all threads.
u64 ExerciseUs();

} // namespace Common::FastCores
