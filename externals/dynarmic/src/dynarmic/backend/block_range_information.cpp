/* This file is part of the dynarmic project.
 * Copyright (c) 2018 MerryMage
 * SPDX-License-Identifier: 0BSD
 */

#include "dynarmic/backend/block_range_information.h"

#include <boost/icl/interval_map.hpp>
#include <boost/icl/interval_set.hpp>
#include <mcl/stdint.hpp>
#include <tsl/robin_set.h>

namespace Dynarmic::Backend {

template<typename ProgramCounterType>
void BlockRangeInformation<ProgramCounterType>::AddRange(boost::icl::discrete_interval<ProgramCounterType> range, IR::LocationDescriptor location) {
    if (boost::icl::is_empty(range)) {
        return;
    }
    const ProgramCounterType first = boost::icl::first(range);
    const ProgramCounterType last = boost::icl::last(range);
    for (ProgramCounterType page = first >> page_bits;; page++) {
        pages[page].push_back(Entry{first, last, location});
        if (page == (last >> page_bits)) {
            break;
        }
    }
}

template<typename ProgramCounterType>
void BlockRangeInformation<ProgramCounterType>::ClearCache() {
    pages.clear();
}

template<typename ProgramCounterType>
tsl::robin_set<IR::LocationDescriptor> BlockRangeInformation<ProgramCounterType>::InvalidateRanges(const boost::icl::interval_set<ProgramCounterType>& ranges) {
    tsl::robin_set<IR::LocationDescriptor> erase_locations;
    // Collects every block overlapping [first, last] and drops its entries: the blocks are about
    // to be erased, and a block that is compiled again is added again. A block spanning several
    // pages keeps its entries in the other pages; those can only cause extra, harmless
    // invalidations.
    const auto invalidate_page = [&](std::vector<Entry>& entries, ProgramCounterType first, ProgramCounterType last) {
        for (size_t i = 0; i < entries.size();) {
            if (entries[i].first <= last && entries[i].last >= first) {
                erase_locations.insert(entries[i].location);
                entries[i] = entries.back();
                entries.pop_back();
            } else {
                i++;
            }
        }
    };
    for (const auto& interval : ranges) {
        if (boost::icl::is_empty(interval)) {
            continue;
        }
        const ProgramCounterType first = boost::icl::first(interval);
        const ProgramCounterType last = boost::icl::last(interval);
        const ProgramCounterType first_page = first >> page_bits;
        const ProgramCounterType last_page = last >> page_bits;
        if (last_page - first_page >= pages.size()) {
            for (auto it = pages.begin(); it != pages.end(); ++it) {
                if (it->first >= first_page && it->first <= last_page) {
                    invalidate_page(it.value(), first, last);
                }
            }
        } else {
            for (ProgramCounterType page = first_page;; page++) {
                if (const auto it = pages.find(page); it != pages.end()) {
                    invalidate_page(it.value(), first, last);
                }
                if (page == last_page) {
                    break;
                }
            }
        }
    }
    return erase_locations;
}

template class BlockRangeInformation<u32>;
template class BlockRangeInformation<u64>;

}  // namespace Dynarmic::Backend
