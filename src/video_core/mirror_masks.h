// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#pragma once

#include <algorithm>
#include <array>
#include <memory>
#include <optional>
#include <vector>
#include "common/common_types.h"
#include "core/frontend/framebuffer_layout.h"

namespace VideoCore {

/// Which layer of a texture has the mask of which mirror. A mask keeps its layer while other
/// mirrors come and go, and for as long as no other one needs it.
class MirrorMasks {
public:
    using Mirror = Layout::FramebufferLayout::Mirror;
    using Mask = std::shared_ptr<const std::vector<u8>>;

    static constexpr u32 Size = 256; ///< Of each side, as Honeybee::MirrorMaskSize
    static constexpr u32 Bytes = Size * Size;
    static constexpr u32 Layers = 16;

    /// The layers that have to be filled for this layout. Get has what goes there. If it has more
    /// masks than there are layers, the last ones get none.
    std::vector<u32> Update(const Layout::FramebufferLayout& layout) {
        ++updates;
        for (const Mirror& mirror : layout.mirrors) {
            if (const auto layer = Find(mirror)) {
                layers[*layer].last_use = updates;
            }
        }
        std::vector<u32> added;
        for (const Mirror& mirror : layout.mirrors) {
            if (!HasMask(mirror) || Find(mirror)) {
                continue;
            }
            const auto oldest = std::ranges::min_element(layers, {}, &Layer::last_use);
            if (oldest->last_use == updates) {
                break;
            }
            *oldest = {mirror.mask, updates};
            added.push_back(static_cast<u32>(oldest - layers.begin()));
        }
        return added;
    }

    /// Nothing if it has no mask, or if that isn't there.
    std::optional<u32> Find(const Mirror& mirror) const {
        if (!HasMask(mirror)) {
            return std::nullopt;
        }
        const auto found = std::ranges::find(layers, mirror.mask, &Layer::mask);
        return found == layers.end() ? std::nullopt
                                     : std::optional{static_cast<u32>(found - layers.begin())};
    }

    const std::vector<u8>& Get(u32 layer) const {
        return *layers[layer].mask;
    }

private:
    static bool HasMask(const Mirror& mirror) {
        return mirror.mask && mirror.mask->size() == Bytes;
    }

    struct Layer {
        Mask mask;
        u64 last_use{};
    };
    std::array<Layer, Layers> layers{};
    u64 updates{};
};

} // namespace VideoCore
