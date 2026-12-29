// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#pragma once

#include <optional>
#include <string>
#include <vector>
#include "common/common_types.h"

// What belongs to a game besides its file: its saves and its cheats. Only while it doesn't run.
namespace Honeybee {

/**
 * Deletes what the game saved by itself: its save data and its extra data. Updates and DLC stay,
 * and so do save states.
 * @param others The other games' files. Extra data that one of them uses too stays.
 */
void DeleteSaveData(const std::string& path, const std::vector<std::string>& others);
bool HasSaveData(const std::string& path);

struct CheatEntry {
    std::string name;
    std::string description; ///< Can have several lines
    std::string code;        ///< Lines of two hexadecimal numbers with 8 digits each
    bool enabled = false;

    bool operator==(const CheatEntry&) const = default;
};

/// The cheats of a game, by its title ID
std::vector<CheatEntry> ReadCheats(u64 game);
bool WriteCheats(u64 game, const std::vector<CheatEntry>& cheats);
void DeleteCheats(u64 game);

/// The code as it's saved, or nothing if a line of it isn't one
std::optional<std::string> TidyCheatCode(const std::string& code);

/**
 * The cheats in a text like this:
 *
 *     [Name]
 *     *Description
 *     12345678 90ABCDEF
 *
 * All of them are off. Nothing if the text is anything else.
 */
std::optional<std::vector<CheatEntry>> ParseCheats(const std::string& text);

} // namespace Honeybee
