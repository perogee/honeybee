// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include <cstdlib>
#include <map>
#include <mutex>
#include <set>
#include <utility>
#include <lodepng.h>
#include "common/common_types.h"
#include "honeybee/archive.h"

namespace Honeybee {
namespace {

constexpr u32 LocalHeader = 0x04034b50;
constexpr u32 CentralHeader = 0x02014b50;
constexpr u32 EndOfDirectory = 0x06054b50;
constexpr u16 Stored = 0;
constexpr u16 Deflated = 8;
constexpr u16 Utf8Names = 0x0800;
constexpr u16 Encrypted = 0x0001;
constexpr u16 Version = 20;
constexpr u16 Date = 1 << 5 | 1; // 1 January 1980, so the same files give the same archive
constexpr std::size_t MaxFiles = 4096;

void Put16(std::string& out, u16 value) {
    out += static_cast<char>(value & 255);
    out += static_cast<char>(value >> 8);
}

void Put32(std::string& out, u32 value) {
    Put16(out, static_cast<u16>(value & 0xffff));
    Put16(out, static_cast<u16>(value >> 16));
}

u16 Get16(std::string_view bytes, std::size_t at) {
    return static_cast<u16>(static_cast<unsigned char>(bytes[at]) |
                            static_cast<unsigned char>(bytes[at + 1]) << 8);
}

u32 Get32(std::string_view bytes, std::size_t at) {
    return Get16(bytes, at) | static_cast<u32>(Get16(bytes, at + 2)) << 16;
}

u32 Crc(std::string_view data) {
    return lodepng_crc32(reinterpret_cast<const unsigned char*>(data.data()), data.size());
}

/// Nothing if packing doesn't make it smaller
std::optional<std::string> Deflate(const std::string& data, u32 crc) {
    // Packing a big font takes a second or two, and a honeycomb is saved again and again with
    // the same ones.
    static std::mutex mutex;
    static std::map<std::pair<std::size_t, u32>, std::optional<std::string>> packed_before;
    static std::size_t kept = 0;
    constexpr std::size_t MinKept = 256 * 1024;
    constexpr std::size_t MaxKept = 64 * 1024 * 1024;
    const std::pair key{data.size(), crc};
    if (data.size() >= MinKept) {
        std::scoped_lock lock{mutex};
        if (const auto found = packed_before.find(key); found != packed_before.end()) {
            return found->second;
        }
    }

    LodePNGCompressSettings settings;
    lodepng_compress_settings_init(&settings);
    settings.windowsize = 32768;
    settings.nicematch = 258;
    unsigned char* out = nullptr;
    std::size_t size = 0;
    const unsigned failed = lodepng_deflate(
        &out, &size, reinterpret_cast<const unsigned char*>(data.data()), data.size(), &settings);
    std::optional<std::string> packed;
    if (!failed && size < data.size()) {
        packed.emplace(reinterpret_cast<const char*>(out), size);
    }
    std::free(out);
    if (data.size() >= MinKept) {
        std::scoped_lock lock{mutex};
        if (kept + data.size() > MaxKept) {
            packed_before.clear();
            kept = 0;
        }
        packed_before.emplace(key, packed);
        kept += data.size();
    }
    return packed;
}

std::optional<std::string> Inflate(std::string_view packed, std::size_t size) {
    LodePNGDecompressSettings settings;
    lodepng_decompress_settings_init(&settings);
    settings.max_output_size = size == 0 ? 1 : size; // 0 would mean no limit
    unsigned char* out = nullptr;
    std::size_t out_size = 0;
    const unsigned failed =
        lodepng_inflate(&out, &out_size, reinterpret_cast<const unsigned char*>(packed.data()),
                        packed.size(), &settings);
    std::optional<std::string> data;
    if (!failed && out_size == size) {
        data.emplace(reinterpret_cast<const char*>(out), out_size);
    }
    std::free(out);
    return data;
}

} // Anonymous namespace

bool IsArchive(std::string_view bytes) {
    return bytes.size() >= 4 && Get32(bytes, 0) == LocalHeader;
}

std::string WriteArchive(const std::vector<ArchiveFile>& files) {
    std::string out;
    std::string directory;
    for (const ArchiveFile& file : files) {
        const u32 crc = Crc(file.data);
        const std::optional<std::string> packed =
            file.compress ? Deflate(file.data, crc) : std::nullopt;
        const std::string& body = packed ? *packed : file.data;
        const u16 method = packed ? Deflated : Stored;
        const u32 offset = static_cast<u32>(out.size());
        const auto put_common = [&](std::string& to) {
            Put16(to, Version);
            Put16(to, Utf8Names);
            Put16(to, method);
            Put16(to, 0);
            Put16(to, Date);
            Put32(to, crc);
            Put32(to, static_cast<u32>(body.size()));
            Put32(to, static_cast<u32>(file.data.size()));
            Put16(to, static_cast<u16>(file.name.size()));
            Put16(to, 0);
        };
        Put32(out, LocalHeader);
        put_common(out);
        out += file.name;
        out += body;

        Put32(directory, CentralHeader);
        Put16(directory, Version);
        put_common(directory);
        Put16(directory, 0); // Comment
        Put16(directory, 0); // Disk
        Put16(directory, 0); // Attributes
        Put32(directory, 0);
        Put32(directory, offset);
        directory += file.name;
    }
    const u32 directory_offset = static_cast<u32>(out.size());
    out += directory;
    Put32(out, EndOfDirectory);
    Put16(out, 0);
    Put16(out, 0);
    Put16(out, static_cast<u16>(files.size()));
    Put16(out, static_cast<u16>(files.size()));
    Put32(out, static_cast<u32>(directory.size()));
    Put32(out, directory_offset);
    Put16(out, 0);
    return out;
}

std::optional<std::vector<ArchiveFile>> ReadArchive(std::string_view bytes, std::size_t max_size,
                                                    std::string& error) {
    const auto broken = [&error]() -> std::optional<std::vector<ArchiveFile>> {
        error = "The file is broken.";
        return std::nullopt;
    };
    // The end record is last, after a comment of up to 64 KB.
    if (bytes.size() < 22) {
        return broken();
    }
    std::size_t end = bytes.size() - 22;
    const std::size_t lowest = end > 65535 ? end - 65535 : 0;
    while (Get32(bytes, end) != EndOfDirectory) {
        if (end == lowest) {
            return broken();
        }
        --end;
    }
    const std::size_t count = Get16(bytes, end + 10);
    const std::size_t directory_size = Get32(bytes, end + 12);
    std::size_t at = Get32(bytes, end + 16);
    if (count > MaxFiles || at + directory_size > end) {
        return broken();
    }

    std::vector<ArchiveFile> files;
    std::set<std::string> names;
    std::size_t total = 0;
    for (std::size_t i = 0; i < count; ++i) {
        if (at + 46 > end || Get32(bytes, at) != CentralHeader) {
            return broken();
        }
        const u16 flags = Get16(bytes, at + 8);
        const u16 method = Get16(bytes, at + 10);
        const u32 crc = Get32(bytes, at + 16);
        const std::size_t packed_size = Get32(bytes, at + 20);
        const std::size_t size = Get32(bytes, at + 24);
        const std::size_t name_size = Get16(bytes, at + 28);
        const std::size_t skip = name_size + Get16(bytes, at + 30) + Get16(bytes, at + 32);
        const std::size_t offset = Get32(bytes, at + 42);
        if (at + 46 + skip > end) {
            return broken();
        }
        std::string name{bytes.substr(at + 46, name_size)};
        at += 46 + skip;

        if ((flags & Encrypted) || (method != Stored && method != Deflated)) {
            error = "This archive is packed in a way Honeybee can't read.";
            return std::nullopt;
        }
        total += size;
        if (total > max_size) {
            error = "The file is too big.";
            return std::nullopt;
        }
        if (offset + 30 > bytes.size() || Get32(bytes, offset) != LocalHeader) {
            return broken();
        }
        const std::size_t start =
            offset + 30 + Get16(bytes, offset + 26) + Get16(bytes, offset + 28);
        if (start + packed_size > bytes.size() || !names.insert(name).second) {
            return broken();
        }
        const std::string_view body = bytes.substr(start, packed_size);
        std::optional<std::string> data;
        if (method == Stored) {
            if (packed_size == size) {
                data.emplace(body);
            }
        } else {
            data = Inflate(body, size);
        }
        if (!data || Crc(*data) != crc) {
            return broken();
        }
        files.push_back({std::move(name), std::move(*data)});
    }
    return files;
}

} // namespace Honeybee
