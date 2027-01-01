// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#pragma once

#include <memory>
#include <utility>
#include <vector>
#include "common/common_types.h"

namespace Pica {

struct DrawPlan;

/// Command lists as they were when they ran, to run them again later (the game rewrites them)
using ListCopies = std::vector<std::pair<PAddr, std::vector<u8>>>;

/// A command list that waits for the ones before it
struct WaitingList {
    std::shared_ptr<const void> owner; ///< Of what the pointers point to
    const ListCopies* copies;
    const std::vector<DrawPlan>* plans;
    PAddr addr;
    u32 size;
    bool allowed;                        ///< Whether its draws are to be drawn
    std::shared_ptr<const bool> dropped; ///< If it points to true, they aren't after all.
};
using WaitingLists = std::vector<std::shared_ptr<const WaitingList>>;

} // namespace Pica
