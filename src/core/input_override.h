// Copyright 2026 Honeybee Emulator Project
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#pragma once

#include <atomic>
#include <cstddef>
#include <deque>
#include <mutex>
#include <optional>
#include "common/common_types.h"

namespace Core {

/**
 * Input injected by automation tooling (e.g. the RPC scripting server). The injected state is
 * combined with the state read from the host input devices by the HID and IR:RST services:
 * buttons are ORed in, while an injected circle pad / c-stick / touch position replaces the
 * physical one while it is active.
 *
 * Two layers are supported:
 *  - a "held" state that stays active until it is replaced or cleared;
 *  - a FIFO of timed presses. Each press is held for a number of emulated ticks, followed by a
 *    release gap, before the next queued press starts. Timing is measured in emulated time, so
 *    presses behave the same regardless of emulation speed and do not advance while paused.
 *
 * All functions are thread-safe.
 */
class InputOverride {
public:
    /// Button bits use the HID PadState layout (A = bit 0 ... Y = bit 11), plus ZL/ZR below.
    static constexpr u32 BUTTON_ZL = 1u << 14;
    static constexpr u32 BUTTON_ZR = 1u << 15;
    /// Bits handled by the HID service (A, B, Select, Start, D-pad, R, L, X, Y, Debug, GPIO14).
    static constexpr u32 HID_BUTTONS_MASK = 0x3FFF;

    struct Stick {
        float x; ///< -1.0 (left) to 1.0 (right)
        float y; ///< -1.0 (down) to 1.0 (up)
    };

    struct Touch {
        u16 x; ///< Bottom screen pixel, 0-319
        u16 y; ///< Bottom screen pixel, 0-239
    };

    struct State {
        u32 buttons = 0;
        std::optional<Stick> circle_pad;
        std::optional<Stick> c_stick;
        std::optional<Touch> touch;
    };

    static InputOverride& Instance();

    /// Replaces the persistent held state. An empty State releases everything held.
    void SetHeld(const State& state);

    /// Queues a timed press. The press starts once all previously queued presses have finished.
    void QueuePress(const State& state, u64 hold_ticks, u64 release_ticks);

    /// Drops all queued presses (including the one currently active).
    void ClearQueue();

    /// Number of queued presses that have not finished yet (including the active one).
    std::size_t GetPendingPressCount() const;

    /// Returns the currently held (persistent) state.
    State GetHeld() const;

    /**
     * Returns the injected state for the given emulated time, advancing the press queue.
     * Called by the input services on the emulation thread.
     */
    State Sample(u64 now_ticks);

private:
    struct Press {
        State state;
        u64 hold_ticks;
        u64 release_ticks;
        std::optional<u64> start_ticks;
    };

    void UpdateActiveFlag();

    mutable std::mutex mutex;
    State held;
    std::deque<Press> presses;
    /// Fast path for the input services: false when nothing is injected at all.
    std::atomic_bool active{false};
};

} // namespace Core
