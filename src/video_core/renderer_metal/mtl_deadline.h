// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#pragma once

#include <algorithm>
#include <mutex>
#include <optional>
#include "common/common_types.h"

namespace Metal {

/**
 * Queen's watch: when the GPU has to be done with the next picture for the display to show it on
 * time. How far pictures are finished ahead of the display differs from one start to the next, so
 * that comes from when the last ones were shown. Times are in seconds, by the display's clock.
 */
class DisplayClock {
public:
    /// The next picture was handed over. Returns its number for Shown.
    u64 Send() {
        std::scoped_lock lock{mutex};
        return ++sent;
    }

    /// The display shows a picture, which the GPU finished at `finished`. From any thread.
    void Shown(u64 picture, double shown, double finished) {
        std::scoped_lock lock{mutex};
        if (shown <= 0.0 || finished <= 0.0 || picture <= last || picture > sent) {
            return; // Never shown, or from before Forget
        }
        last = picture;
        last_shown = shown;
        // The shortest time that was enough is as much as it needs.
        lead = std::clamp(shown - finished, LeastLead, lead);
    }

    /// Pictures don't follow each other at the display's pace (anymore).
    void Forget() {
        std::scoped_lock lock{mutex};
        last = ++sent;
        last_shown = 0.0;
    }

    /// How long the GPU has from `now` on, in seconds. Nothing if it isn't known.
    std::optional<double> TimeLeft(double now) const {
        std::scoped_lock lock{mutex};
        const u64 ahead = sent + 1 - last;
        if (last_shown <= 0.0 || ahead > MostAhead) {
            return std::nullopt;
        }
        return last_shown + static_cast<double>(ahead) * Interval - lead - now;
    }

    double Lead() const {
        std::scoped_lock lock{mutex};
        return lead;
    }

private:
    static constexpr double Interval = 1.0 / 60.0;
    static constexpr double LeastLead = 0.001;
    static constexpr u64 MostAhead = 6; ///< More are only in between after a pause.

    mutable std::mutex mutex;
    u64 sent = 0;
    u64 last = 0; ///< The newest that was shown
    double last_shown = 0.0;
    double lead = Interval; ///< Between the GPU's end of a picture and the display showing it
};

} // namespace Metal
