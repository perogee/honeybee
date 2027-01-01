// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include <algorithm>
#include "common/hash.h"
#include "common/thread.h"
#include "video_core/shader/stage_search.h"

#ifdef __APPLE__
#include <pthread.h>
#include <sys/mman.h>
#include <unistd.h>
#endif

namespace Pica::Shader {
namespace {
/// A stage's registers are written as one command: the first value, the header (all bytes, four
/// more values, one register after another), the other values.
constexpr u32 Header = 0x804F0000;
constexpr std::array<u32, 6> Registers = {0xC0, 0xC8, 0xD0, 0xD8, 0xF0, 0xF8};
constexpr std::size_t CommandWords = 6;
/// Other commands may come between two stages, but not many.
constexpr std::size_t MostBetween = 24;
/// Passes the previous color on
constexpr StageSearch::Stage Nothing = {0x0FFF0FFF, 0, 0, 0};

/// Whether they can be a stage's registers: other memory can look like a command by chance.
bool IsPossible(const StageSearch::Stage& stage) {
    constexpr u32 Sources = 0b1110'0000'0111'1111; // The ones that exist, one bit each
    for (const u32 offset : {0, 4, 8, 16, 20, 24}) {
        if (((Sources >> ((stage[0] >> offset) & 0xF)) & 1) == 0) {
            return false;
        }
    }
    constexpr u32 LastOperation = 9;
    return (stage[2] & 0xFFF0FFF0) == 0 && (stage[2] & 0xF) <= LastOperation &&
           (stage[2] >> 16) <= LastOperation;
}

/// Whether something is there: memory the game never used shouldn't become used by reading it.
bool IsUsed(const u32* begin, std::size_t count) {
#ifdef __APPLE__
    static const std::size_t page = static_cast<std::size_t>(getpagesize());
    const auto address = reinterpret_cast<uintptr_t>(begin);
    const uintptr_t first = address & ~(page - 1);
    const std::size_t size = address + count * sizeof(u32) - first;
    std::vector<char> pages((size + page - 1) / page);
    if (mincore(reinterpret_cast<const void*>(first), size, pages.data()) != 0) {
        return false;
    }
    return std::ranges::any_of(pages, [](char state) { return (state & MINCORE_INCORE) != 0; });
#else
    return begin && count;
#endif
}
} // Anonymous namespace

void StageSearch::Search(std::span<const u32> memory, std::size_t begin, std::size_t end,
                         const std::function<void(const Stages&)>& found) {
    const std::size_t last = memory.size() < CommandWords ? 0 : memory.size() - CommandWords;
    end = std::min(end, last);
    for (std::size_t at = std::max<std::size_t>(begin, 1); at < end; ++at) {
        if (memory[at] != (Header | Registers[0])) {
            continue;
        }
        Stages stages;
        stages.fill(Nothing);
        std::size_t place = at;
        for (std::size_t stage = 0; stage < stages.size(); ++stage) {
            const std::size_t limit = stage == 0 ? at + 1 : std::min(place + MostBetween, last);
            while (place < limit && memory[place] != (Header | Registers[stage])) {
                ++place;
            }
            if (place >= limit) {
                break;
            }
            stages[stage] = {memory[place - 1], memory[place + 1], memory[place + 2],
                             memory[place + 4]};
            place += CommandWords - 1;
        }
        if (std::ranges::all_of(stages, IsPossible)) {
            found(stages);
        }
    }
}

StageSearch::StageSearch(std::span<const u8> memory)
    : words{reinterpret_cast<const u32*>(memory.data()), memory.size() / sizeof(u32)},
      thread{[this] { Run(); }} {}

StageSearch::~StageSearch() {
    {
        std::scoped_lock lock{mutex};
        stop = true;
    }
    next.notify_one();
    thread.join();
}

void StageSearch::Continue() {
    {
        std::scoped_lock lock{mutex};
        go_on = true;
    }
    next.notify_one();
}

std::optional<StageSearch::Stages> StageSearch::Take() {
    std::scoped_lock lock{mutex};
    if (results.empty()) {
        return std::nullopt;
    }
    const Stages stages = results.back();
    results.pop_back();
    return stages;
}

void StageSearch::Run() {
    Common::SetCurrentThreadName("StageSearch");
#ifdef __APPLE__
    pthread_set_qos_class_self_np(QOS_CLASS_UTILITY, 0);
#else
    Common::SetCurrentThreadPriority(Common::ThreadPriority::Low);
#endif
    constexpr std::size_t Part = 0x100000; // 4 MB
    constexpr std::size_t Pages = 0x4000;  // 64 KB
    constexpr std::size_t Most = 1024;     // More are no longer what a game draws with.
    std::size_t place = 0;
    while (true) {
        {
            std::unique_lock lock{mutex};
            next.wait(lock, [this] { return go_on || stop; });
            if (stop) {
                return;
            }
            go_on = false;
        }
        const std::size_t end = std::min(place + Part, words.size());
        for (std::size_t at = place; at < end; at += Pages) {
            if (!IsUsed(words.data() + at, std::min(Pages, end - at))) {
                continue;
            }
            Search(words, at, std::min(at + Pages, end), [this](const Stages& stages) {
                const u64 hash = Common::ComputeHash64(stages.data(), sizeof(stages));
                if (known.size() < Most && known.insert(hash).second) {
                    std::scoped_lock lock{mutex};
                    results.push_back(stages);
                }
            });
        }
        place = end == words.size() ? 0 : end;
    }
}

} // namespace Pica::Shader
