// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#pragma once

#include <memory>
#include <utility>
#include <vector>
#include "common/common_types.h"

namespace Pica {

struct ElementRecipe;

/// What's needed to draw an element again somewhere else, without what's behind it
struct ElementLook {
    std::shared_ptr<const ElementRecipe> recipe; ///< Nothing if it isn't known

    // Its picture is made as it was drawn first. Since then, it can have been turned: these say
    // where a spot of the element is on the picture, both from 0 to 1.
    bool swapped = false; ///< Across is down on the picture. That comes before the next two.
    bool flip_x = false;
    bool flip_y = false;

    /// The same for one more turn: where a spot of the new element is on the one before.
    void Turn(bool new_swapped, bool new_flip_x, bool new_flip_y) {
        flip_x ^= swapped ? new_flip_y : new_flip_x;
        flip_y ^= swapped ? new_flip_x : new_flip_y;
        swapped ^= new_swapped;
    }

    std::pair<float, float> Find(float x, float y) const {
        if (swapped) {
            std::swap(x, y);
        }
        return {flip_x ? 1 - x : x, flip_y ? 1 - y : y};
    }

    bool operator==(const ElementLook&) const = default;
};

/// Red, green, blue and alpha, from top to bottom. The colors are already multiplied by alpha.
struct ElementPicture {
    u32 width = 0;
    u32 height = 0;
    std::vector<u8> pixels;
};

/// Takes a while for big ones. For any thread.
ElementPicture Paint(const ElementRecipe& recipe);

} // namespace Pica
