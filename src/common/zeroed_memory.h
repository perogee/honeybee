// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#pragma once

#include <cstddef>
#include "common/common_types.h"

namespace Common {

/// A big piece of memory that begins as zeros. Its pages only take room once they're written.
class ZeroedMemory {
public:
    explicit ZeroedMemory(std::size_t size);
    ~ZeroedMemory();

    ZeroedMemory(const ZeroedMemory&) = delete;
    ZeroedMemory& operator=(const ZeroedMemory&) = delete;

    u8* get() const {
        return data;
    }

    /// Makes a part zeros again, and gives back the room its pages took where the system can.
    void Clear(std::size_t offset, std::size_t length);

    /// Gives back the room of long parts that are only zeros, for after all of it was copied from
    /// or to somewhere. Nothing else may write to it meanwhile.
    void GiveBackZeros();

private:
    u8* data;
    std::size_t size;
};

} // namespace Common
