// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#pragma once

#include <algorithm>
#include <array>
#include <cstddef>

namespace Metal {

/// What the GPU has to do for a picture, or for a part of it
struct PictureWork {
    double passes = 0.0;
    double draws = 0.0;
    double pixels = 0.0; ///< Millions of the stand-ins', as many as would take a wide one as long
};

/**
 * What the GPU takes for each kind of work in a picture. Only the time for all of it is known, so
 * each picture corrects all kinds a little: those most that cost the most in it.
 */
class PictureCosts {
public:
    /// @param pass Milliseconds to begin and end one, as measured
    /// @param pixels Those for a million of the stand-ins' pixels
    /// @param whole Those for all of a picture's pixels with a wide one
    /// @param draw Those for a draw that covers as much as usual with that
    void Start(double pass, double pixels, double whole, double draw) {
        // How much the game's own draws take isn't known before the first pictures.
        costs = {0.0, pass, 0.0, pixels};
        spread = {whole, pass, draw, pixels};
        started = true;
    }

    bool IsStarted() const {
        return started;
    }

    /// The GPU is done with a picture.
    void Learn(const PictureWork& work, double time) {
        constexpr double Step = 0.3;
        constexpr double Noise = 0.3; // Square milliseconds: light pictures say little.
        const std::array<double, Kinds> amounts = Amounts(work);
        std::array<double, Kinds> parts;
        double all = Noise;
        for (std::size_t i = 0; i < Kinds; ++i) {
            parts[i] = spread[i] * spread[i] * amounts[i];
            all += parts[i] * amounts[i];
        }
        const double missed = time - Time(work);
        for (std::size_t i = 0; i < Kinds; ++i) {
            costs[i] = std::max(costs[i] + Step * missed * parts[i] / all, 0.0);
        }
        // They can't be that much faster than measured.
        costs[Pixels] = std::max(costs[Pixels], spread[Pixels] / 4.0);
    }

    /// Milliseconds for all of it
    double Time(const PictureWork& work) const {
        return Rest(work) + work.pixels * costs[Pixels];
    }

    /// Those without the stand-ins' pixels
    double Rest(const PictureWork& work) const {
        return costs[Fixed] + work.passes * costs[Passes] + work.draws * costs[Draws];
    }

    double PerPixels() const {
        return costs[Pixels];
    }

    const auto& All() const {
        return costs;
    }

private:
    enum Kind : std::size_t { Fixed, Passes, Draws, Pixels, Kinds };

    static std::array<double, Kinds> Amounts(const PictureWork& work) {
        return {1.0, work.passes, work.draws, work.pixels};
    }

    std::array<double, Kinds> costs{};
    std::array<double, Kinds> spread{}; ///< How far off the first ones may be
    bool started = false;
};

} // namespace Metal
