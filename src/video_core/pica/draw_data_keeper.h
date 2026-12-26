// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#pragma once

#include <memory>
#include <span>
#include <unordered_map>
#include <vector>
#include "common/common_types.h"

namespace Pica {

/**
 * Copies of the memory draws read their vertices and indices from. While the bytes at a place stay
 * the same, its copy is shared, and its version tells what uses it that nothing changed.
 */
class DrawDataKeeper {
public:
    using Bytes = std::shared_ptr<const std::vector<u8>>;

    struct Kept {
        Bytes bytes;
        u64 slot;    ///< One for each address and size, never 0
        u64 version; ///< Never 0
    };

    /// The copy of what is at `start` now.
    Kept Keep(PAddr start, std::span<const u8> data);

    /// Once per screen refresh: lets go of what no draw used for a while.
    void OnRefresh();

private:
    struct Slot {
        std::shared_ptr<std::vector<u8>> bytes;
        u64 number = 0;
        u64 version = 0;
        u64 refresh = 0; ///< Used last
    };
    std::unordered_map<u64, Slot> slots;
    std::size_t total_bytes = 0;
    u64 last_number = 0;
    u64 refresh = 0;
};

} // namespace Pica
