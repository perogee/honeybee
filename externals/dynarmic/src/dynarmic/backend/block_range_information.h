/* This file is part of the dynarmic project.
 * Copyright (c) 2018 MerryMage
 * SPDX-License-Identifier: 0BSD
 */

#pragma once

#include <set>
#include <vector>

#include <boost/icl/interval_map.hpp>
#include <boost/icl/interval_set.hpp>
#include <tsl/robin_map.h>
#include <tsl/robin_set.h>

#include "dynarmic/ir/location_descriptor.h"

namespace Dynarmic::Backend {

template<typename ProgramCounterType>
class BlockRangeInformation {
public:
    void AddRange(boost::icl::discrete_interval<ProgramCounterType> range, IR::LocationDescriptor location);
    void ClearCache();
    void Reserve(size_t pages_count) {
        pages.reserve(pages_count);
    }
    tsl::robin_set<IR::LocationDescriptor> InvalidateRanges(const boost::icl::interval_set<ProgramCounterType>& ranges);

private:
    struct Entry {
        ProgramCounterType first;
        ProgramCounterType last;
        IR::LocationDescriptor location;
    };
    static constexpr int page_bits = 12;
    /// Blocks by guest page; a block is listed in every page its [first, last] range touches.
    tsl::robin_map<ProgramCounterType, std::vector<Entry>> pages;
};

}  // namespace Dynarmic::Backend
