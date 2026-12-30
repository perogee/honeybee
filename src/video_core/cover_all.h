// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#pragma once

#include <algorithm>
#include <span>
#include <boost/container/small_vector.hpp>
#include "common/math_util.h"

namespace VideoCore {

/// Up to the edge at any scale: far less than a pixel is missing.
constexpr float CoverEdge = 0.9999f;

/// Whether rectangles cover everything from -x to x and from -y to y, without a gap
inline bool CoverAll(std::span<const Common::Rectangle<float>> boxes, float x, float y) {
    boost::container::small_vector<float, 18> rows{-y, y};
    for (const auto& box : boxes) {
        for (const float edge : {box.bottom, box.top}) {
            if (edge > -y && edge < y) {
                rows.push_back(edge);
            }
        }
    }
    std::sort(rows.begin(), rows.end());
    for (std::size_t row = 0; row + 1 < rows.size(); ++row) {
        if (rows[row] == rows[row + 1]) {
            continue;
        }
        // As far as they reach without a gap, in this row
        float reached = -x;
        for (bool further = true; further && reached < x;) {
            further = false;
            for (const auto& box : boxes) {
                if (box.bottom <= rows[row] && box.top >= rows[row + 1] && box.left <= reached &&
                    box.right > reached) {
                    reached = box.right;
                    further = true;
                }
            }
        }
        if (reached < x) {
            return false;
        }
    }
    return true;
}

} // namespace VideoCore
