// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#pragma once

#include <array>
#include <condition_variable>
#include <functional>
#include <mutex>
#include <optional>
#include <span>
#include <thread>
#include <unordered_set>
#include <vector>
#include "common/common_types.h"

namespace Pica::Shader {

/**
 * Bloom: finds the color stages that a game will draw with in its memory, where many games keep
 * them as finished GPU commands long before a draw needs them, so shaders can be made ahead.
 */
class StageSearch {
public:
    /// A stage's sources, modifiers, operations and scales, as in its registers
    using Stage = std::array<u32, 4>;
    using Stages = std::array<Stage, 6>;

    /// @param memory The game's, as long as this exists
    explicit StageSearch(std::span<const u8> memory);
    ~StageSearch();

    /// Once per frame: the next part of the memory, on a thread of its own.
    void Continue();
    /// Stages found and not taken yet
    std::optional<Stages> Take();

    /// Calls found for the stages whose commands begin within a part of the memory.
    static void Search(std::span<const u32> memory, std::size_t begin, std::size_t end,
                       const std::function<void(const Stages&)>& found);

private:
    void Run();

    std::span<const u32> words;
    std::mutex mutex;
    std::condition_variable next;
    bool go_on = false;
    bool stop = false;
    std::unordered_set<u64> known;
    std::vector<Stages> results; ///< Not taken yet
    std::thread thread;
};

} // namespace Pica::Shader
