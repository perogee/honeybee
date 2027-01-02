// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#pragma once

#include <algorithm>
#include <array>
#include <mutex>
#include <optional>
#include "common/common_types.h"

namespace Metal {

/**
 * Queen's watch: when the GPU has to be done with the next picture for the display to show it on
 * time. How far pictures are finished ahead of the display differs from one start to the next, and
 * their pace from one display or speed to another, so both come from when the last ones were shown.
 * Times are in seconds, by the display's clock.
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
            return; // Never shown, or an older one
        }
        if (last != 0) {
            paces[count++ % paces.size()] =
                (shown - last_shown) / static_cast<double>(picture - last);
            if (count >= paces.size()) {
                // Most of them: a late one or a pause doesn't change it.
                auto sorted = paces;
                std::ranges::nth_element(sorted, sorted.begin() + sorted.size() / 2);
                pace = sorted[sorted.size() / 2];
            }
        }
        last = picture;
        last_shown = shown;
        // The shortest time that was enough is as much as it needs.
        lead = lead > 0.0 ? std::min(lead, shown - finished) : shown - finished;
    }

    /// How long the GPU has from `now` on, in seconds. Nothing if it isn't known.
    std::optional<double> TimeLeft(double now) const {
        std::scoped_lock lock{mutex};
        const u64 ahead = sent + 1 - last;
        if (pace <= 0.0 || ahead > MostAhead) {
            return std::nullopt;
        }
        return last_shown + static_cast<double>(ahead) * pace - lead - now;
    }

    double Lead() const {
        std::scoped_lock lock{mutex};
        return lead;
    }

private:
    static constexpr u64 MostAhead = 6; ///< More are only in between after a pause.

    mutable std::mutex mutex;
    u64 sent = 0;
    u64 last = 0; ///< The newest that was shown
    double last_shown = 0.0;
    double lead = 0.0;              ///< From the GPU's end of a picture to the display showing it
    std::array<double, 15> paces{}; ///< Between the last ones
    std::size_t count = 0;
    double pace = 0.0; ///< Usually
};

/**
 * How often the stand-ins' pixels have to be halved, by the GPU's times for the last pictures.
 * Part of a picture's time doesn't depend on its pixels, and how much isn't known. So one that was
 * halved only says how long it takes at most with twice as many.
 */
class MeasuredDetail {
public:
    /// The GPU is done with a picture.
    /// @param halvings Of its stand-ins
    /// @param plain Milliseconds for the rest of the picture
    /// @param stand_ins Those for the stand-ins
    /// @param available Those it had
    void Add(u32 halvings, double plain, double stand_ins, double available) {
        if (plain + stand_ins > available) {
            least = halvings + 1;
            enough.reset();
            return;
        }
        const bool fits_with_more = plain + stand_ins * 2.0 <= available;
        least = halvings != 0 && fits_with_more ? halvings - 1 : halvings;
        enough = least;
    }

    /// Another scene begins.
    void Forget() {
        least = 0;
        enough.reset();
    }

    u32 Least() const {
        return least;
    }

    /// More aren't needed as long as the scene is the same. Nothing if that isn't known.
    std::optional<u32> Enough() const {
        return enough;
    }

private:
    u32 least = 0;
    std::optional<u32> enough;
};

} // namespace Metal
