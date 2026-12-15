// Copyright 2026 Honeybee Emulator Project
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include "core/input_override.h"

namespace Core {

namespace {

bool IsEmpty(const InputOverride::State& state) {
    return state.buttons == 0 && !state.circle_pad && !state.c_stick && !state.touch;
}

void Merge(InputOverride::State& dst, const InputOverride::State& src) {
    dst.buttons |= src.buttons;
    if (src.circle_pad) {
        dst.circle_pad = src.circle_pad;
    }
    if (src.c_stick) {
        dst.c_stick = src.c_stick;
    }
    if (src.touch) {
        dst.touch = src.touch;
    }
}

} // Anonymous namespace

InputOverride& InputOverride::Instance() {
    static InputOverride instance;
    return instance;
}

void InputOverride::SetHeld(const State& state) {
    std::scoped_lock lock{mutex};
    held = state;
    UpdateActiveFlag();
}

void InputOverride::QueuePress(const State& state, u64 hold_ticks, u64 release_ticks) {
    std::scoped_lock lock{mutex};
    presses.push_back(Press{state, hold_ticks, release_ticks, std::nullopt});
    UpdateActiveFlag();
}

void InputOverride::ClearQueue() {
    std::scoped_lock lock{mutex};
    presses.clear();
    UpdateActiveFlag();
}

std::size_t InputOverride::GetPendingPressCount() const {
    std::scoped_lock lock{mutex};
    return presses.size();
}

InputOverride::State InputOverride::GetHeld() const {
    std::scoped_lock lock{mutex};
    return held;
}

InputOverride::State InputOverride::Sample(u64 now_ticks) {
    if (!active.load(std::memory_order_relaxed)) {
        return {};
    }

    std::scoped_lock lock{mutex};
    State result = held;
    while (!presses.empty()) {
        Press& press = presses.front();
        // A press starts on the first sample after it reaches the front of the queue. Time can
        // also go backwards when a save state is loaded; restart the press in that case.
        if (!press.start_ticks || now_ticks < *press.start_ticks) {
            press.start_ticks = now_ticks;
        }
        const u64 elapsed = now_ticks - *press.start_ticks;
        if (elapsed < press.hold_ticks) {
            Merge(result, press.state);
            break;
        }
        if (elapsed < press.hold_ticks + press.release_ticks) {
            // Release gap: nothing from this press is applied.
            break;
        }
        presses.pop_front();
    }
    UpdateActiveFlag();
    return result;
}

void InputOverride::UpdateActiveFlag() {
    active.store(!presses.empty() || !IsEmpty(held), std::memory_order_relaxed);
}

} // namespace Core
