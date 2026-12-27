// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include <algorithm>
#include <array>
#include <cstring>
#include <fmt/format.h>
#include "common/color.h"
#include "common/file_derived.h"
#include "common/file_util.h"
#include "common/logging/log.h"
#include "common/string_util.h"
#include "core/file_sys/cia_container.h"
#include "core/hle/service/am/am.h"
#include "core/hle/service/fs/archive.h"
#include "core/loader/loader.h"
#include "core/loader/smdh.h"
#include "honeybee/game_files.h"

namespace Honeybee {
namespace {

constexpr u64 MiiDataTitle = 0x0004009B00010202;
constexpr u32 GameTitles = 0x00040000; ///< The upper half of the IDs of games
constexpr unsigned MaxDepth = 8;       ///< Of folders in folders

std::string LowerExtension(const std::string& path) {
    const std::size_t name = path.find_last_of("/\\");
    const std::size_t dot = path.rfind('.');
    if (dot == std::string::npos || (name != std::string::npos && dot < name)) {
        return {};
    }
    return Common::ToLower(path.substr(dot + 1));
}

bool IsCompressedType(const std::string& extension) {
    constexpr std::array Compressed{"zcci", "zcxi", "z3dsx", "zcia", "z3ds"};
    return std::find(Compressed.begin(), Compressed.end(), extension) != Compressed.end();
}

/// The type of a game or package by its name, without the dot. For a compressed file it's the type
/// of what's in it.
std::string TypeOf(const std::string& path) {
    const std::string extension = LowerExtension(path);
    if (!IsCompressedType(extension)) {
        return extension;
    }
    FileUtil::IOFile file(path, "rb");
    const auto inside =
        file.IsOpen() ? FileUtil::Z3DSReadIOFile::GetUnderlyingFileMagic(&file) : std::nullopt;
    if (inside == FileUtil::MakeMagic('N', 'C', 'S', 'D')) {
        return "cci";
    }
    if (inside == FileUtil::MakeMagic('N', 'C', 'C', 'H')) {
        return "cxi";
    }
    if (inside == FileUtil::MakeMagic('3', 'D', 'S', 'X')) {
        return "3dsx";
    }
    if (inside == FileUtil::MakeMagic('C', 'I', 'A', '\0')) {
        return "cia";
    }
    return {};
}

std::string NameOf(const std::string& path) {
    const std::size_t name = path.find_last_of("/\\");
    return name == std::string::npos ? path : path.substr(name + 1);
}

/// On one line, without spaces at the ends
template <std::size_t N>
std::string ToLine(const std::array<char16_t, N>& text) {
    const auto end = std::find(text.begin(), text.end(), u'\0');
    const std::string utf8 = Common::UTF16ToUTF8(std::u16string(text.begin(), end));
    std::string line;
    for (const char c : utf8) {
        const bool space = c == '\n' || c == '\r' || c == ' ';
        if (!space) {
            line += c;
        } else if (!line.empty() && line.back() != ' ') {
            line += ' ';
        }
    }
    if (!line.empty() && line.back() == ' ') {
        line.pop_back();
    }
    return line;
}

GameRegion ToRegion(const Loader::SMDH& smdh) {
    using Region = Loader::SMDH::GameRegion;
    const std::vector<Region> regions = smdh.GetRegions();
    if (regions.size() >= 6) {
        return GameRegion::Everywhere;
    }
    // European games are also allowed in Australia.
    if (std::find(regions.begin(), regions.end(), Region::Europe) != regions.end()) {
        return GameRegion::Europe;
    }
    if (regions.empty()) {
        return GameRegion::Unknown;
    }
    switch (regions.front()) {
    case Region::Japan:
        return GameRegion::Japan;
    case Region::NorthAmerica:
        return GameRegion::America;
    case Region::Australia:
        return GameRegion::Australia;
    case Region::China:
        return GameRegion::China;
    case Region::Korea:
        return GameRegion::Korea;
    case Region::Taiwan:
        return GameRegion::Taiwan;
    default:
        return GameRegion::Unknown;
    }
}

void ReadSmdh(const std::vector<u8>& data, GameInfo& info) {
    if (!Loader::IsValidSMDH(data)) {
        return;
    }
    Loader::SMDH smdh;
    std::memcpy(&smdh, data.data(), sizeof(smdh));

    // English, or else the first language there is
    constexpr auto English = static_cast<std::size_t>(Loader::SMDH::TitleLanguage::English);
    const Loader::SMDH::Title* title = &smdh.titles[English];
    if (ToLine(title->short_title).empty()) {
        const auto other = std::find_if(smdh.titles.begin(), smdh.titles.end(), [](const auto& t) {
            return !ToLine(t.short_title).empty();
        });
        title = other != smdh.titles.end() ? &*other : title;
    }
    info.title = ToLine(title->long_title);
    if (info.title.empty()) {
        info.title = ToLine(title->short_title);
    }
    info.publisher = ToLine(title->publisher);
    info.region = ToRegion(smdh);

    const std::vector<u16> icon = smdh.GetIcon(true);
    info.icon.reserve(icon.size() * 4);
    for (const u16 pixel : icon) {
        const auto color = Common::Color::DecodeRGB565(reinterpret_cast<const u8*>(&pixel));
        info.icon.insert(info.icon.end(), {color.r(), color.g(), color.b(), 255});
    }
}

std::optional<u64> ReadPackageId(const std::string& path) {
    const auto file = OpenToRead(path);
    FileSys::CIAContainer container;
    if (!file->IsOpen() || container.Load(file.get()) != Loader::ResultStatus::Success) {
        return std::nullopt;
    }
    return container.GetTitleMetadata().GetTitleID();
}

/// A name for a file that every system takes
std::string ToFileName(std::string title) {
    std::replace_if(
        title.begin(), title.end(),
        [](char c) { return static_cast<u8>(c) < 0x20 || std::strchr("/\\:*?\"<>|", c); }, '-');
    return title;
}

/// Takes an installed game's program out of the 3DS's SD card.
InstalledPackage MoveToGames(u64 id, const std::string& games_folder) {
    const auto media = Service::AM::GetTitleMediaType(id);
    const std::string program = Service::AM::GetTitleContentPath(media, id);
    const auto info = ReadGameInfo(program);
    InstalledPackage result;
    if (!info) {
        result.problem = "There's no game in it.";
    } else {
        std::string name =
            (info->title.empty() ? fmt::format("{:016X}", id) : ToFileName(info->title)) + ".app";
        if (FileUtil::Exists(games_folder + "/" + name)) {
            const auto other = ReadGameInfo(games_folder + "/" + name);
            result.known = other && other->id == id;
            if (!result.known) {
                // The same title from another region
                name = fmt::format("{} ({:016X}).app", name.substr(0, name.size() - 4), id);
                result.known = FileUtil::Exists(games_folder + "/" + name);
            }
        }
        if (!result.known) {
            if (FileUtil::Rename(program, games_folder + "/" + name)) {
                result.game = name;
            } else {
                result.problem = "It couldn't be saved.";
            }
        }
    }
    // Only the content: the game's saves are next to it.
    FileUtil::DeleteDirRecursively(Service::AM::GetTitlePath(media, id) + "content/");
    return result;
}

void FindFilesIn(const std::string& folder, unsigned depth, std::vector<FoundFile>& found) {
    FileUtil::ForeachDirectoryEntry(
        nullptr, folder,
        [&found, depth](u64*, const std::string& directory, const std::string& name) {
            if (name.empty() || name.front() == '.') {
                return true;
            }
            const std::string path = directory + "/" + name;
            if (FileUtil::IsDirectory(path)) {
                if (depth < MaxDepth) {
                    FindFilesIn(path, depth + 1, found);
                }
            } else if (auto file = LookAtFile(path)) {
                found.push_back(std::move(*file));
            }
            return true;
        });
}

} // Anonymous namespace

std::unique_ptr<FileUtil::IOFileBase> OpenToRead(const std::string& path) {
    auto file = std::make_unique<FileUtil::IOFile>(path, "rb");
    if (file->IsOpen() && FileUtil::Z3DSReadIOFile::IsZ3DSIOFile(file.get())) {
        return std::make_unique<FileUtil::Z3DSReadIOFile>(std::move(file));
    }
    return file;
}

bool IsGameName(const std::string& name) {
    constexpr std::array Games{"3ds", "cci", "cxi", "3dsx", "app"};
    const std::string extension = LowerExtension(name);
    return std::find(Games.begin(), Games.end(), extension) != Games.end() ||
           (IsCompressedType(extension) && extension != "zcia");
}

std::optional<GameInfo> ReadGameInfo(const std::string& path) {
    const auto loader = Loader::GetLoader(path);
    // Nothing can be read from a compressed file without its end.
    if (!loader || !OpenToRead(path)->IsGood()) {
        return std::nullopt;
    }
    GameInfo info;
    loader->ReadProgramId(info.id);
    bool executable = false;
    info.encrypted = loader->IsExecutable(executable) == Loader::ResultStatus::ErrorEncrypted;
    std::vector<u8> smdh;
    if (loader->ReadIcon(smdh) == Loader::ResultStatus::Success) {
        ReadSmdh(smdh, info);
    }
    return info;
}

std::optional<FoundFile> LookAtFile(const std::string& path) {
    const std::string type = TypeOf(path);
    const auto is = [&](FileKind kind) {
        return FoundFile{path, kind, FileUtil::GetSize(path)};
    };
    if (Common::ToLower(NameOf(path)) == "cfl_res.dat") {
        return is(FileKind::MiiData);
    }
    if (type == "cia") {
        const auto id = ReadPackageId(path);
        if (!id) {
            return std::nullopt;
        }
        return is(*id == MiiDataTitle ? FileKind::MiiData : FileKind::Package);
    }
    if (type.empty() || !IsGameName(path)) {
        return std::nullopt;
    }
    // The Mii data is an app too, but nothing to play.
    if (type == "app" || type == "cxi") {
        const auto loader = Loader::GetLoader(path);
        u64 id = 0;
        if (loader && loader->ReadProgramId(id) == Loader::ResultStatus::Success &&
            id == MiiDataTitle) {
            return is(FileKind::MiiData);
        }
        if (!loader) {
            return std::nullopt;
        }
    }
    FoundFile game = is(FileKind::Game);
    game.homebrew = type == "3dsx";
    return game;
}

std::vector<FoundFile> FindFiles(const std::string& folder) {
    std::vector<FoundFile> found;
    FindFilesIn(folder, 0, found);
    std::sort(found.begin(), found.end(),
              [](const FoundFile& a, const FoundFile& b) { return a.path < b.path; });
    return found;
}

InstalledPackage InstallPackage(const std::string& path, const std::string& games_folder,
                                const Progress& progress) {
    const auto id = ReadPackageId(path);
    if (!id) {
        return {"It isn't a cia file."};
    }
    switch (Service::AM::InstallCIA(path, [&progress](std::size_t done, std::size_t total) {
        if (progress) {
            progress(done, total);
        }
    })) {
    case Service::AM::InstallStatus::Success:
        break;
    case Service::AM::InstallStatus::ErrorEncrypted:
        return {"It's encrypted."};
    case Service::AM::InstallStatus::ErrorFailedToOpenFile:
    case Service::AM::InstallStatus::ErrorFileNotFound:
        return {"The file couldn't be opened."};
    default:
        return {"It couldn't be installed."};
    }
    if (static_cast<u32>(*id >> 32) == GameTitles) {
        return MoveToGames(*id, games_folder);
    }
    return {};
}

} // namespace Honeybee
