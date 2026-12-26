// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#pragma once

#include <algorithm>
#include <chrono>
#include <functional>
#include "common/common_types.h"

/**
 * Queen's warm-ups. The system slows the CPU down to what the last frames needed, and a frame with
 * more work then starts slowly. So the threads each frame waits for stay lightly busy for a moment
 * right before its work. Queen's own work comes first: while she has any, there are no warm-ups,
 * and none once the device is warm. Apple devices only; elsewhere nothing here does anything.
 */
namespace Common::WarmUp {

/// The most a thread warms up in a frame
constexpr std::chrono::microseconds Limit{2000};

/// Whether threads warm up at all now, and whether one may at this moment.
bool IsOn();
bool IsAllowed();

/// Tells whether Queen has work.
void SetQueenBusy(bool busy);

/// Sets what starts the drawing thread's warm-up; nothing with an empty function.
void SetDrawingStart(std::function<void()> start);
void StartDrawing();

/// What's left of the limit for the calling thread in this frame
std::chrono::microseconds Left();

/// Stays lightly busy for this long. Queen's work ends it early.
void Run(std::chrono::microseconds duration);

/// Stays lightly busy until `done` returns true, for what's left of the limit at most.
template <typename Func>
void RunUntil(Func&& done) {
    const auto end = std::chrono::steady_clock::now() + Left();
    while (IsAllowed() && !done() && std::chrono::steady_clock::now() < end) {
        Run(std::chrono::microseconds{5});
    }
}

/// After every frame: the limit starts over, and the device's heat is checked now and then.
void NextFrame();

} // namespace Common::WarmUp
