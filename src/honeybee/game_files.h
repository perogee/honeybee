// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#pragma once

#include <cstddef>
#include <functional>
#include <memory>
#include <optional>
#include <string>
#include <vector>
#include "common/common_types.h"

namespace FileUtil {
class IOFileBase;
}

// What the menus have to know about files before a game runs
namespace Honeybee {

enum class GameRegion {
    Unknown,
    Everywhere,
    Japan,
    America,
    Europe,
    Australia,
    China,
    Korea,
    Taiwan
};

struct GameInfo {
    u64 id = 0;
    std::string title; ///< The long one, on one line
    std::string publisher;
    GameRegion region = GameRegion::Unknown;
    bool encrypted = false; ///< It can't be played.
    static constexpr unsigned IconSize = 48;
    std::vector<u8> icon; ///< RGBA, IconSize squared. Empty if there's none.
};

/// Opens a file to read it. From a compressed one (Z3DS) comes what's in it.
std::unique_ptr<FileUtil::IOFileBase> OpenToRead(const std::string& path);

/// Whether a file is a game, by its name
bool IsGameName(const std::string& name);
/// Nothing if it isn't a game
std::optional<GameInfo> ReadGameInfo(const std::string& path);

enum class FileKind {
    Game,    ///< To be copied to the games
    Package, ///< A cia: an update, DLC or a game, to be installed
    MiiData, ///< What Miis are made of
};
struct FoundFile {
    std::string path;
    FileKind kind;
    u64 size;
    bool homebrew = false; ///< A 3dsx file
};
/// Nothing for a file Honeybee has no use for
std::optional<FoundFile> LookAtFile(const std::string& path);
/// Everything of use in a folder and the folders in it
std::vector<FoundFile> FindFiles(const std::string& folder);

using Progress = std::function<void(std::size_t done, std::size_t total)>;
struct InstalledPackage {
    std::string problem; ///< Why it couldn't be installed, or empty
    std::string game;    ///< The game's file, if a game came out of it
    bool known = false;  ///< The game was there already.
};
/// Installs an update or DLC for its game. A game is put in `games_folder`, like other games.
/// Not while a game runs.
InstalledPackage InstallPackage(const std::string& path, const std::string& games_folder,
                           const Progress& progress);

} // namespace Honeybee
