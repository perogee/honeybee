// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include <algorithm>
#include <cstring>
#include <new>
#include <span>
#include "common/zeroed_memory.h"

#ifdef _WIN32
#include <windows.h>
#else
#include <sys/mman.h>
#include <unistd.h>
#endif

namespace Common {

#ifdef _WIN32

ZeroedMemory::ZeroedMemory(std::size_t size_)
    : data{static_cast<u8*>(
          VirtualAlloc(nullptr, size_, MEM_RESERVE | MEM_COMMIT, PAGE_READWRITE))},
      size{size_} {
    if (!data) {
        throw std::bad_alloc{};
    }
}

ZeroedMemory::~ZeroedMemory() {
    VirtualFree(data, 0, MEM_RELEASE);
}

void ZeroedMemory::Clear(std::size_t offset, std::size_t length) {
    std::memset(data + offset, 0, length);
}

void ZeroedMemory::GiveBackZeros() {}

#else

namespace {
void* MapZeros(void* where, std::size_t size) {
    return mmap(where, size, PROT_READ | PROT_WRITE,
                MAP_PRIVATE | MAP_ANON | (where ? MAP_FIXED : 0), -1, 0);
}
} // Anonymous namespace

ZeroedMemory::ZeroedMemory(std::size_t size_) : size{size_} {
    void* const mapped = MapZeros(nullptr, size);
    if (mapped == MAP_FAILED) {
        throw std::bad_alloc{};
    }
    data = static_cast<u8*>(mapped);
}

ZeroedMemory::~ZeroedMemory() {
    munmap(data, size);
}

void ZeroedMemory::Clear(std::size_t offset, std::size_t length) {
    constexpr std::size_t WorthMapping = 0x40000; // Small parts are filled sooner than mapped.
    const auto page = static_cast<std::size_t>(getpagesize());
    const std::size_t end = offset + length;
    const std::size_t first = (offset + page - 1) / page * page;
    const std::size_t last = end / page * page;
    if (last < first + WorthMapping || MapZeros(data + first, last - first) == MAP_FAILED) {
        std::memset(data + offset, 0, length);
        return;
    }
    std::memset(data + offset, 0, first - offset);
    std::memset(data + last, 0, end - last);
}

void ZeroedMemory::GiveBackZeros() {
    constexpr std::size_t Part = 0x100000;
    for (std::size_t offset = 0; offset + Part <= size; offset += Part) {
        const std::span words{reinterpret_cast<const u64*>(data + offset), Part / sizeof(u64)};
        if (std::ranges::all_of(words, [](u64 word) { return word == 0; })) {
            Clear(offset, Part);
        }
    }
}

#endif

} // namespace Common
