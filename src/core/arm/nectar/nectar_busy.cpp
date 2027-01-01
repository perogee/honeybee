// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include <algorithm>
#include <array>
#include <utility>
#include <fmt/format.h>
#include "common/file_util.h"
#include "common/logging/log.h"
#include "core/arm/nectar/nectar_busy.h"

namespace Core::Nectar {

namespace {

constexpr u32 Magic = 0x59535542; // "BUSY"
constexpr u32 Version = 2;
/// More would take too long as a program loads.
constexpr std::size_t MostRemembered = 32768;
constexpr std::size_t MostTaken = 65536;

struct Header {
    u32 magic;
    u32 version;
    u32 code_size;
    u32 count;
    u32 taken_count; ///< These follow the others.
};

void Write(const std::string& path, u32 code_size, const std::vector<u32>& keys,
           const std::vector<u32>& taken) {
    // A whole one or none, even if the app is closed meanwhile
    const std::string part = path + ".part";
    {
        FileUtil::IOFile file{part, "wb"};
        const Header header{Magic, Version, code_size, static_cast<u32>(keys.size()),
                            static_cast<u32>(taken.size())};
        if (!file.IsOpen() || file.WriteBytes(&header, sizeof(header)) != sizeof(header) ||
            file.WriteArray(keys.data(), keys.size()) != keys.size() ||
            file.WriteArray(taken.data(), taken.size()) != taken.size()) {
            LOG_WARNING(Core_ARM11, "Nectar: busy code can't be written to {}", path);
            return;
        }
    }
    FileUtil::Delete(path);
    FileUtil::Rename(part, path);
}

} // Anonymous namespace

std::string BusyCodePath(u64 program_id) {
    return fmt::format("{}nectar/{:016X}.busy",
                       FileUtil::GetUserPath(FileUtil::UserPath::ShaderDir), program_id);
}

BusyCode::BusyCode(u64 program_id, u32 code_size_)
    : path(program_id != 0 ? BusyCodePath(program_id) : std::string{}), code_size(code_size_) {
    if (path.empty() || !FileUtil::Exists(path)) {
        return;
    }
    FileUtil::IOFile file{path, "rb"};
    Header header{};
    if (!file.IsOpen() || file.ReadBytes(&header, sizeof(header)) != sizeof(header) ||
        header.magic != Magic || header.version != Version || header.code_size != code_size ||
        header.count > MostRemembered || header.taken_count > MostTaken) {
        return;
    }
    remembered.resize(header.count);
    std::vector<u32> taken_keys(header.taken_count);
    if (file.ReadArray(remembered.data(), remembered.size()) != remembered.size() ||
        file.ReadArray(taken_keys.data(), taken_keys.size()) != taken_keys.size()) {
        remembered.clear();
        taken_keys.clear();
    }
    known.insert(remembered.begin(), remembered.end());
    taken.insert(taken_keys.begin(), taken_keys.end());
}

BusyCode::~BusyCode() {
    Save();
    if (writer.joinable()) {
        writer.join();
    }
}

void BusyCode::Add(u32 key) {
    if (added.insert(key).second) {
        busy.push_back(key);
    }
}

void BusyCode::SaveSometimes() {
    constexpr std::size_t Enough = 256;
    constexpr std::chrono::seconds Between{20};
    const auto now = std::chrono::steady_clock::now();
    if (busy.size() - saved >= Enough && now - last_save >= Between) {
        last_save = now;
        Save();
    }
}

void BusyCode::Save() {
    if (path.empty() || busy.size() == saved) {
        return;
    }
    saved = busy.size();
    // What's remembered was busy before and is fast already, so it isn't noticed again. New code
    // goes last; if there's too much, the oldest is forgotten.
    std::vector<u32> keys = remembered;
    for (const u32 key : busy) {
        if (!known.contains(key)) {
            keys.push_back(key);
        }
    }
    if (keys.size() > MostRemembered) {
        keys.erase(keys.begin(), keys.end() - MostRemembered);
    }
    std::vector<u32> taken_keys(taken.begin(), taken.end());
    taken_keys.resize(std::min(taken_keys.size(), MostTaken));
    if (writer.joinable()) {
        writer.join();
    }
    writer = std::thread([path = path, size = code_size, keys = std::move(keys),
                          taken_keys = std::move(taken_keys)] {
        FileUtil::CreateFullPath(path);
        Write(path, size, keys, taken_keys);
    });
}

} // namespace Core::Nectar
