// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#pragma once

#include <chrono>
#include <string>
#include <thread>
#include <unordered_set>
#include <vector>
#include "common/common_types.h"

namespace Core::Nectar {

/// Where a program's remembered code is kept.
std::string BusyCodePath(u64 program_id);

/**
 * Remembers which code of a program gets busy and where its branches mostly go, so the next time
 * it's rebuilt as fast traces while the program loads. These are only addresses: the traces are
 * always made from the code that is there, so a wrong one costs a little time and nothing else.
 */
class BusyCode {
public:
    /// code_size: a program with other code (an update) starts over.
    BusyCode(u64 program_id, u32 code_size);
    ~BusyCode();

    /// From earlier runs, the oldest first
    const std::vector<u32>& Remembered() const {
        return remembered;
    }
    bool IsRemembered(u32 key) const {
        return known.contains(key);
    }
    void Add(u32 key);
    /// Blocks that end with a branch that is mostly taken; see TraceStore::RememberTaken.
    std::unordered_set<u32>& Taken() {
        return taken;
    }
    /// Writes what is new now and then, on another thread.
    void SaveSometimes();

private:
    void Save();

    std::string path;
    u32 code_size;
    std::vector<u32> remembered;
    std::unordered_set<u32> known; ///< Those in remembered
    std::vector<u32> busy;         ///< In this run, in the order they were rebuilt
    std::unordered_set<u32> added; ///< Those in busy
    std::unordered_set<u32> taken;
    std::size_t saved = 0;         ///< How many of busy are in the file
    std::chrono::steady_clock::time_point last_save = std::chrono::steady_clock::now();
    std::thread writer;
};

} // namespace Core::Nectar
