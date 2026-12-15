// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#pragma once

#include <array>
#include <cmath>

/**
 * Finds out which way the acceleration of a controller points. Apple documents the same axes for
 * it as for the rotation, but others (SDL, Moonlight) get it turned by 90 degrees around x. When
 * the controller turns, only the right one moves the way the rotation says.
 */
class GravityCheck {
public:
    using Vector = std::array<float, 3>;

    /**
     * Returns the acceleration with the same axes as the rotation.
     * @param rotation In radians per second.
     * @param seconds Since the last call.
     */
    Vector Update(const Vector& acceleration, const Vector& rotation, float seconds) {
        const std::array<Vector, 2> candidates = {Turned(acceleration), acceleration};
        const bool usable = seconds > 0 && seconds < 0.1f && IsCalm(acceleration);
        if (!usable) {
            elapsed = -1; // Start over
        } else if (elapsed >= 0) {
            elapsed += seconds;
            for (Vector& vector : expected) {
                vector = Turn(vector, rotation, seconds);
            }
        }
        if (elapsed < 0 || elapsed > 0.15f) {
            if (elapsed > 0) {
                Compare(candidates);
            }
            expected = candidates;
            elapsed = usable ? 0 : -1;
        }
        return candidates[best];
    }

    /// Whether the documented axes are the right ones, as far as it's known.
    bool IsDocumented() const {
        return best == 1;
    }

private:
    static Vector Turned(const Vector& v) {
        return {v[0], -v[2], v[1]};
    }

    /// Only gravity, without much movement
    static bool IsCalm(const Vector& v) {
        return std::abs(std::sqrt(v[0] * v[0] + v[1] * v[1] + v[2] * v[2]) - 1) < 0.15f;
    }

    /// How something that stands still moves when seen from something that turns
    static Vector Turn(const Vector& v, const Vector& rotation, float seconds) {
        const auto& r = rotation;
        return {v[0] - (r[1] * v[2] - r[2] * v[1]) * seconds,
                v[1] - (r[2] * v[0] - r[0] * v[2]) * seconds,
                v[2] - (r[0] * v[1] - r[1] * v[0]) * seconds};
    }

    void Compare(const std::array<Vector, 2>& now) {
        for (std::size_t i = 0; i < now.size(); ++i) {
            float error = 0;
            for (std::size_t axis = 0; axis < 3; ++axis) {
                const float difference = now[i][axis] - expected[i][axis];
                error += difference * difference;
            }
            errors[i] = errors[i] * 0.95f + error;
        }
        const std::size_t other = 1 - best;
        if (errors[best] > 0.3f && errors[best] > errors[other] * 4) {
            best = other;
        }
    }

    std::array<Vector, 2> expected{};
    std::array<float, 2> errors{};
    float elapsed = -1;
    std::size_t best = 1; ///< What a DualSense has
};
