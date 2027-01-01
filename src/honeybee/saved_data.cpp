// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include <algorithm>
#include <array>
#include <cctype>
#include <sstream>
#include <string_view>
#include <fmt/format.h>
#include "common/common_paths.h"
#include "common/file_util.h"
#include "core/file_sys/archive_extsavedata.h"
#include "core/loader/loader.h"
#include "honeybee/saved_data.h"

namespace Honeybee {
namespace {

/// Marks a cheat that's on. The core knows both.
constexpr std::string_view OnMark = "*honeybee_enabled";
constexpr std::string_view OtherOnMark = "*citra_enabled";

struct SaveFolders {
    std::string data;  ///< Empty if the game can't be read
    std::string extra; ///< Empty if it has none
};

u64 ReadExtraId(const std::string& path) {
    u64 id = 0;
    const auto loader = Loader::GetLoader(path);
    return loader && loader->ReadExtdataId(id) == Loader::ResultStatus::Success ? id : 0;
}

SaveFolders FindSaveFolders(const std::string& path) {
    SaveFolders folders;
    const auto loader = Loader::GetLoader(path);
    u64 id = 0;
    if (!loader || loader->ReadProgramId(id) != Loader::ResultStatus::Success || id == 0) {
        return folders;
    }
    const std::string sd = FileUtil::GetUserPath(FileUtil::UserPath::SDMCDir);
    folders.data = fmt::format("{}Nintendo 3DS/{}/{}/title/{:08x}/{:08x}/data", sd, SYSTEM_ID,
                               SDCARD_ID, static_cast<u32>(id >> 32), static_cast<u32>(id));
    u64 extra = 0;
    if (loader->ReadExtdataId(extra) == Loader::ResultStatus::Success && extra != 0) {
        // In capital letters, as the game's own access makes it
        folders.extra = fmt::format("{}{:08X}/{:08X}", FileSys::GetExtDataContainerPath(sd, false),
                                    static_cast<u32>(extra >> 32), static_cast<u32>(extra));
    }
    return folders;
}

std::string_view Trim(std::string_view text) {
    constexpr std::string_view Blanks = " \t\r";
    const std::size_t start = text.find_first_not_of(Blanks);
    return start == std::string_view::npos
               ? std::string_view{}
               : text.substr(start, text.find_last_not_of(Blanks) - start + 1);
}

/// "12345678 90ABCDEF", or nothing
std::optional<std::string> TidyLine(std::string_view line) {
    constexpr std::size_t Digits = 8;
    std::string tidy;
    std::size_t blanks = 0;
    for (const char letter : line) {
        if (letter == ' ' || letter == '\t') {
            ++blanks;
            continue;
        }
        if (!std::isxdigit(static_cast<unsigned char>(letter))) {
            return std::nullopt;
        }
        if (blanks > 0) {
            if (tidy.size() != Digits) {
                return std::nullopt;
            }
            tidy += ' ';
            blanks = 0;
        }
        tidy += static_cast<char>(std::toupper(static_cast<unsigned char>(letter)));
    }
    return tidy.size() == 2 * Digits + 1 && tidy[Digits] == ' ' ? std::optional{tidy}
                                                                : std::nullopt;
}

/// @param strict Nothing at the first line that isn't part of a cheat, which else is left out
std::optional<std::vector<CheatEntry>> Parse(const std::string& text, bool strict) {
    std::vector<CheatEntry> cheats;
    std::optional<CheatEntry> cheat;
    const auto finish = [&] {
        // A name without any code can be a heading.
        if (cheat && !cheat->code.empty()) {
            cheats.push_back(std::move(*cheat));
        }
        cheat.reset();
    };
    std::istringstream lines{text.starts_with("\xEF\xBB\xBF") ? text.substr(3) : text};
    for (std::string whole; std::getline(lines, whole);) {
        const std::string_view line = Trim(whole);
        if (line.empty()) {
            continue;
        }
        if (line.size() > 2 && line.front() == '[' && line.back() == ']') {
            finish();
            cheat = CheatEntry{.name = std::string{Trim(line.substr(1, line.size() - 2))}};
        } else if (line == OnMark || line == OtherOnMark) {
            if (cheat) {
                cheat->enabled = true;
            }
        } else if (line.front() == '*') {
            if (cheat) {
                cheat->description += cheat->description.empty() ? "" : "\n";
                cheat->description += line.substr(line.starts_with("* ") ? 2 : 1);
            }
        } else if (const auto code = TidyLine(line); code && cheat) {
            cheat->code += cheat->code.empty() ? "" : "\n";
            cheat->code += *code;
        } else if (strict) {
            return std::nullopt;
        }
    }
    finish();
    return cheats;
}

std::string CheatPath(u64 game) {
    return fmt::format("{}{:016X}.txt", FileUtil::GetUserPath(FileUtil::UserPath::CheatsDir), game);
}

} // Anonymous namespace

void DeleteSaveData(const std::string& path, const std::vector<std::string>& others) {
    const SaveFolders folders = FindSaveFolders(path);
    if (!folders.data.empty() && FileUtil::Exists(folders.data)) {
        FileUtil::DeleteDirRecursively(folders.data);
    }
    if (folders.extra.empty() || !FileUtil::Exists(folders.extra)) {
        return;
    }
    const u64 extra = ReadExtraId(path);
    const bool shared = std::ranges::any_of(
        others, [&](const std::string& other) { return ReadExtraId(other) == extra; });
    if (!shared) {
        FileUtil::DeleteDirRecursively(folders.extra);
    }
}

bool HasSaveData(const std::string& path) {
    const SaveFolders folders = FindSaveFolders(path);
    return (!folders.data.empty() && FileUtil::Exists(folders.data)) ||
           (!folders.extra.empty() && FileUtil::Exists(folders.extra));
}

std::vector<CheatEntry> ReadCheats(u64 game) {
    std::string text;
    FileUtil::ReadFileToString(true, CheatPath(game), text);
    return *Parse(text, false);
}

bool WriteCheats(u64 game, const std::vector<CheatEntry>& cheats) {
    std::string text;
    for (const CheatEntry& cheat : cheats) {
        text += fmt::format("[{}]\n", cheat.name);
        if (cheat.enabled) {
            text += fmt::format("{}\n", OnMark);
        }
        std::istringstream lines{cheat.description};
        for (std::string line; std::getline(lines, line);) {
            text += fmt::format("*{}\n", line);
        }
        text += cheat.code + "\n\n";
    }
    const std::string path = CheatPath(game);
    const std::string whole = path + ".new";
    if (!FileUtil::CreateFullPath(path) ||
        FileUtil::WriteStringToFile(true, whole, text) != text.size()) {
        FileUtil::Delete(whole);
        return false;
    }
    return FileUtil::Rename(whole, path);
}

void DeleteCheats(u64 game) {
    FileUtil::Delete(CheatPath(game));
}

std::optional<std::string> TidyCheatCode(const std::string& code) {
    std::string tidy;
    std::istringstream lines{code};
    for (std::string whole; std::getline(lines, whole);) {
        const std::string_view line = Trim(whole);
        if (line.empty()) {
            continue;
        }
        const auto tidy_line = TidyLine(line);
        if (!tidy_line) {
            return std::nullopt;
        }
        tidy += tidy.empty() ? "" : "\n";
        tidy += *tidy_line;
    }
    return tidy.empty() ? std::nullopt : std::optional{tidy};
}

std::optional<std::vector<CheatEntry>> ParseCheats(const std::string& text) {
    constexpr std::size_t MostText = 4 * 1024 * 1024;
    if (text.size() > MostText || text.find('\0') != std::string::npos) {
        return std::nullopt;
    }
    auto cheats = Parse(text, true);
    if (!cheats || cheats->empty() ||
        std::ranges::any_of(*cheats, [](const auto& cheat) { return cheat.name.empty(); })) {
        return std::nullopt;
    }
    for (CheatEntry& cheat : *cheats) {
        cheat.enabled = false;
    }
    return cheats;
}

} // namespace Honeybee
