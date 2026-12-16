// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#pragma once

#include <array>
#include <mutex>
#include <optional>
#include <utility>
#include <vector>
#include "common/common_types.h"

namespace VideoCore {

/// One pixel of one of the 3DS's screens
struct PixelSpot {
    bool top = false;
    u32 x = 0; ///< In the screen's pixels, from its top left
    u32 y = 0;

    bool operator==(const PixelSpot&) const = default;
};

using PixelColor = std::array<u8, 3>; ///< Red, green and blue

/**
 * The colors of a few pixels of what the screens show. The renderer copies them with every picture
 * it draws, and has them a picture or two later, so it never waits for them.
 */
class PixelWatch {
public:
    /// For any thread. Nothing is known about new ones.
    void Watch(std::vector<PixelSpot> new_spots) {
        std::scoped_lock lock{mutex};
        if (new_spots == spots) {
            return;
        }
        spots = std::move(new_spots);
        colors.assign(spots.size(), std::nullopt);
        ++version;
        ++changes;
    }

    /// For the renderer: what to copy, and `version` to give back with the colors.
    std::vector<PixelSpot> GetSpots(u64& spots_version) const {
        std::scoped_lock lock{mutex};
        spots_version = version;
        return spots;
    }

    /// For the renderer. Colors of spots that were changed since are thrown away.
    void Publish(u64 spots_version, const std::vector<std::optional<PixelColor>>& new_colors) {
        std::scoped_lock lock{mutex};
        if (spots_version != version || new_colors.size() != colors.size()) {
            return;
        }
        bool changed = false;
        for (std::size_t i = 0; i < colors.size(); ++i) {
            if (new_colors[i] && new_colors[i] != colors[i]) {
                colors[i] = new_colors[i];
                changed = true;
            }
        }
        changes += changed ? 1 : 0;
    }

    /// In the order of Watch. False if nothing changed since `seen`, which this sets.
    bool GetColors(std::vector<std::optional<PixelColor>>& result, u64& seen) const {
        std::scoped_lock lock{mutex};
        if (seen == changes) {
            return false;
        }
        seen = changes;
        result = colors;
        return true;
    }

private:
    mutable std::mutex mutex;
    std::vector<PixelSpot> spots;
    std::vector<std::optional<PixelColor>> colors;
    u64 version = 0;
    u64 changes = 1;
};

inline PixelWatch& GetPixelWatch() {
    static PixelWatch watch;
    return watch;
}

} // namespace VideoCore
