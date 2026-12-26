// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#pragma once

#include <algorithm>
#include <chrono>
#include <functional>
#include "common/common_types.h"

/**
 * Testing aid: ways to keep the threads each frame waits for on the fast cores (Apple only).
 * HONEYBEE_FAST_CORES has one or more of these words:
 * - priority: a fixed priority that the system doesn't lower over time
 * - deadline: how much work each frame has, and by when it must be done
 * - warmup: the threads stay lightly busy where they would sleep. It stops while the device is hot,
 *   and for a while when it doesn't help. HONEYBEE_WARMUP_US limits it for each thread and frame.
 * - queen: with warmup, Queen's work comes first. Threads only warm up while she has none, right
 *   before the next frame's work, and not at all once the device is warm.
 */
namespace Common::FastCores {

/// Asks for the calling thread, once.
void AskFor();

/// True while the threads should stay busy instead of sleeping.
bool WarmsUp();

/// True if Queen's work comes first.
bool ByQueen();

/// Tells how many jobs Queen has given out, and how many wait.
void QueenHas(u32 running, u32 waiting);
u32 QueenRunning();
u32 QueenWaiting();

/// Sets what starts the drawing thread's warm-up; nothing with an empty function.
void SetDrawingWarmUp(std::function<void()> start);

/// Starts the drawing thread's warm-up if Queen's work comes first.
void StartDrawingWarmUp();

/// Stays lightly busy for this long. Queen's work can end it early.
void Exercise(std::chrono::microseconds duration);

/// True while a thread may exercise right now.
bool MayExercise();

/// Whether the GPU warms up before a scene, and whether it may right now.
bool WarmsUpGraphics();
bool MayWarmUpGraphics();

/// The most a thread warms up in a frame
std::chrono::microseconds Limit();

/// What's left of it for the calling thread in this frame
std::chrono::microseconds Left();

/// Stays lightly busy until `done` returns true, for 20 ms or what's left of the limit at most.
template <typename Func>
void WarmUpUntil(Func&& done) {
    using namespace std::chrono_literals;
    const auto end = std::chrono::steady_clock::now() +
                     std::min<std::chrono::microseconds>(20ms, Left());
    while (MayExercise() && !done() && std::chrono::steady_clock::now() < end) {
        Exercise(5us);
    }
}

/// The same for a thread that waits anyway. If Queen's work comes first, it does nothing: the
/// thread is told when to warm up.
template <typename Func>
void ExerciseUntil(Func&& done) {
    if (!ByQueen()) {
        WarmUpUntil(done);
    }
}

/// After every frame: what a thread may warm up starts over.
void NextFrame();

/// After every frame: the app's CPU use so far, and how hot the device is (0 to 3).
void OnFrame(u64 cpu_us, u64 fast_us, u64 cycles, int heat);

/// The time spent on warm-ups so far, on all threads, and the part while Queen had work.
u64 ExerciseUs();
u64 ExerciseBesideQueenUs();

} // namespace Common::FastCores
