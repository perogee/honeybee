// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include <atomic>
#include <cstring>
#include <iterator>
#include "video_core/pica/draw_data_keeper.h"

namespace Pica {

DrawDataKeeper::Kept DrawDataKeeper::Keep(PAddr start, std::span<const u8> data) {
    Slot& slot = slots[u64{start} << 32 | static_cast<u32>(data.size())];
    if (slot.number == 0) {
        slot.number = ++last_number;
    }
    slot.refresh = refresh;
    if (!slot.bytes || std::memcmp(slot.bytes->data(), data.data(), data.size()) != 0) {
        if (slot.bytes && slot.bytes.use_count() == 1) {
            // No draw reads it anymore, and what the last one did with it is over.
            std::atomic_thread_fence(std::memory_order_acquire);
            std::memcpy(slot.bytes->data(), data.data(), data.size());
        } else {
            slot.bytes = std::make_shared<std::vector<u8>>(data.begin(), data.end());
        }
        ++slot.version;
    }
    return {slot.bytes, slot.number, slot.version};
}

void DrawDataKeeper::OnRefresh() {
    constexpr u64 Unused = 64;
    if (++refresh % Unused != 0) {
        return;
    }
    for (auto it = slots.begin(); it != slots.end();) {
        it = it->second.refresh + Unused < refresh ? slots.erase(it) : std::next(it);
    }
}

} // namespace Pica
