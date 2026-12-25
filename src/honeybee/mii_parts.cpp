// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include <cmath>
#include <cstring>
#include <mutex>
#include "common/file_util.h"
#include "core/hle/mii.h"
#include "honeybee/mii_parts.h"

namespace Honeybee::MiiParts {

namespace {

constexpr u32 Magic = 0x05090014;
constexpr int SectionCount = 20;
// An offset's top bits: for an empty entry, the entry to use in its place, counted from 1
constexpr u32 OffsetMask = 0x3FFFFF;
constexpr int InsteadShift = 22;
// Bytes in front of the shape: places of other parts in face lines, numbers about hair.
constexpr std::size_t FaceLineHead = 36;
constexpr std::size_t HairHead = 72;

std::mutex g_lock;
std::vector<u8> g_data;

u16 Read16(std::size_t at) {
    u16 value;
    std::memcpy(&value, g_data.data() + at, sizeof(value));
    return value;
}

u32 Read32(std::size_t at) {
    u32 value;
    std::memcpy(&value, g_data.data() + at, sizeof(value));
    return value;
}

float ReadFloat(std::size_t at) {
    float value;
    std::memcpy(&value, g_data.data() + at, sizeof(value));
    return value;
}

/// Where a part's bytes are, or an empty range
struct Range {
    std::size_t begin = 0;
    std::size_t end = 0;
};

int SectionCountOf(int section) {
    if (g_data.empty()) {
        return 0;
    }
    return static_cast<int>(Read32(Read32(4 + 4 * section)) & 0xFFFF);
}

Range Find(int section, int index) {
    if (g_data.empty() || index < 0 || index >= SectionCountOf(section)) {
        return {};
    }
    const std::size_t start = Read32(4 + 4 * section);
    const std::size_t count = Read32(start) & 0xFFFF;
    const std::size_t table_end = start + 4 + 4 * (count + 1);
    const auto range = [&](std::size_t entry) -> Range {
        const std::size_t begin = table_end + (Read32(start + 4 + 4 * entry) & OffsetMask);
        const std::size_t end = table_end + (Read32(start + 8 + 4 * entry) & OffsetMask);
        if (end <= begin || end > g_data.size()) {
            return {};
        }
        return {begin, end};
    };
    const Range own = range(index);
    const u32 instead = Read32(start + 4 + 4 * index) >> InsteadShift;
    if (own.end != 0 || instead == 0 || instead > count) {
        return own;
    }
    return range(instead - 1);
}

std::optional<Shape> ReadShape(std::size_t at, std::size_t end) {
    if (at + 8 > end) {
        return std::nullopt;
    }
    const std::size_t count = Read16(at);
    const bool normals = Read16(at + 2) == count;
    const bool one_normal = Read16(at + 2) == 1 && count != 1;
    const bool uvs = Read16(at + 4) == count;
    const bool one_uv = Read16(at + 4) == 1 && count != 1;
    const std::size_t stride = 3 + (normals ? 3 : 0) + (uvs ? 2 : 0);
    std::size_t p = at + 8 + count * stride * 2 + (one_normal ? 6 : 0) + (one_uv ? 4 : 0);
    if (count == 0 || p + 4 > end) {
        return std::nullopt;
    }
    const std::size_t index_count = Read16(p + 2);
    const bool wide = count > 255;
    p += 4;
    if (p + index_count * (wide ? 2 : 1) > end || index_count % 3 != 0) {
        return std::nullopt;
    }
    Shape shape;
    std::size_t v = at + 8;
    const auto next = [&] {
        const auto value = static_cast<s16>(Read16(v));
        v += 2;
        return static_cast<float>(value);
    };
    for (std::size_t i = 0; i < count; i++) {
        // Positions are in 1/256ths, texture places in 1/8192ths.
        shape.positions.push_back({next() / 256, next() / 256, next() / 256});
        if (normals) {
            Vec3 n{next(), next(), next()};
            const float length = std::sqrt(n[0] * n[0] + n[1] * n[1] + n[2] * n[2]);
            if (length > 0) {
                n = {n[0] / length, n[1] / length, n[2] / length};
            }
            shape.normals.push_back(n);
        }
        if (uvs) {
            shape.uvs.push_back({next() / 8192, next() / 8192});
        }
    }
    for (std::size_t i = 0; i < index_count; i++) {
        const u16 index = wide ? Read16(p + 2 * i) : g_data[p + i];
        if (index >= count) {
            return std::nullopt;
        }
        shape.triangles.push_back(index);
    }
    if (one_normal) {
        // Flat shapes have one for all, after the positions.
        const Vec3 n{next() / 256, next() / 256, next() / 256};
        shape.normals.assign(count, n);
    }
    return shape;
}

} // namespace

bool Load() {
    std::scoped_lock lock{g_lock};
    if (!g_data.empty()) {
        return true;
    }
    FileUtil::IOFile file(Mii::GetImportedMiiPartsPath(), "rb");
    if (!file.IsOpen()) {
        return false;
    }
    std::vector<u8> data(static_cast<std::size_t>(file.GetSize()));
    if (file.ReadBytes(data.data(), data.size()) != data.size()) {
        return false;
    }
    if (!IsWhole(data)) {
        return false;
    }
    g_data = std::move(data);
    return true;
}

void Forget() {
    std::scoped_lock lock{g_lock};
    g_data.clear();
    g_data.shrink_to_fit();
}

bool IsWhole(const std::vector<u8>& file) {
    const auto read = [&](std::size_t at) {
        u32 value;
        std::memcpy(&value, file.data() + at, sizeof(value));
        return value;
    };
    if (file.size() < 4 + 4 * SectionCount || read(0) != Magic) {
        return false;
    }
    for (int i = 0; i < SectionCount; i++) {
        const std::size_t start = read(4 + 4 * i);
        if (start + 8 > file.size()) {
            return false;
        }
        const std::size_t count = read(start) & 0xFFFF;
        const std::size_t table_end = start + 8 + 4 * count;
        if (table_end > file.size() ||
            table_end + (read(table_end - 4) & OffsetMask) > file.size()) {
            return false;
        }
    }
    return true;
}

std::optional<Shape> GetShape(ShapeKind kind, int index) {
    std::scoped_lock lock{g_lock};
    const Range range = Find(static_cast<int>(kind), index);
    if (range.end == 0) {
        return std::nullopt;
    }
    std::size_t at = range.begin;
    if (kind == ShapeKind::FaceLine) {
        at += FaceLineHead;
    } else if (kind == ShapeKind::Hair) {
        at += HairHead;
    }
    return ReadShape(at, range.end);
}

FaceLinePlaces GetFaceLinePlaces(int face_type) {
    std::scoped_lock lock{g_lock};
    const Range range = Find(static_cast<int>(ShapeKind::FaceLine), face_type);
    FaceLinePlaces places;
    if (range.end < range.begin + FaceLineHead) {
        return places;
    }
    const auto read = [&](std::size_t at) {
        return Vec3{ReadFloat(at), ReadFloat(at + 4), ReadFloat(at + 8)};
    };
    places.hair = read(range.begin);
    places.nose = read(range.begin + 12);
    places.beard = read(range.begin + 24);
    return places;
}

std::optional<Picture> GetPicture(PictureKind kind, int index) {
    std::scoped_lock lock{g_lock};
    const Range range = Find(static_cast<int>(kind), index);
    if (range.end < range.begin + 8) {
        return std::nullopt;
    }
    Picture picture;
    picture.used_width = Read16(range.begin);
    picture.used_height = Read16(range.begin + 2);
    constexpr int LargestSide = 1024;
    if (std::max(picture.used_width, picture.used_height) > LargestSide) {
        return std::nullopt;
    }
    const u8 format = g_data[range.begin + 5];
    const auto padded = [](int size) {
        int value = 8;
        while (value < size) {
            value *= 2;
        }
        return value;
    };
    picture.width = padded(picture.used_width);
    picture.height = padded(picture.used_height);
    // 0: 4-bit light, 2: 4-bit coverage, 4: 4-bit light and 4-bit coverage, 10: four 4-bit channels
    const int bits = format == 0 || format == 2 ? 4 : format == 4 ? 8 : format == 10 ? 16 : 0;
    const std::size_t pixel_count = static_cast<std::size_t>(picture.width) * picture.height;
    if (bits == 0 || range.begin + 8 + pixel_count * bits / 8 > range.end) {
        return std::nullopt;
    }
    picture.channels = format == 10 ? 4 : format == 4 ? 2 : 1;
    picture.pixels.resize(pixel_count * picture.channels);
    const u8* const source = g_data.data() + range.begin + 8;
    // The pixels go in 8x8 tiles, each in Z order.
    const int tiles_across = picture.width / 8;
    for (int y = 0; y < picture.height; y++) {
        for (int x = 0; x < picture.width; x++) {
            int morton = 0;
            for (int b = 0; b < 3; b++) {
                morton |= ((x >> b) & 1) << (2 * b) | ((y >> b) & 1) << (2 * b + 1);
            }
            const std::size_t i = ((y / 8) * tiles_across + x / 8) * 64 + morton;
            u8* const out = &picture.pixels[(y * picture.width + x) * picture.channels];
            if (bits == 4) {
                const u8 value = (source[i / 2] >> (4 * (i & 1))) & 0xF;
                out[0] = static_cast<u8>(value * 17);
            } else if (bits == 8) {
                out[0] = static_cast<u8>((source[i] >> 4) * 17);
                out[1] = static_cast<u8>((source[i] & 0xF) * 17);
            } else {
                const u16 value = static_cast<u16>(source[2 * i] | source[2 * i + 1] << 8);
                for (int c = 0; c < 4; c++) {
                    out[c] = static_cast<u8>(((value >> (12 - 4 * c)) & 0xF) * 17);
                }
            }
        }
    }
    return picture;
}

} // namespace Honeybee::MiiParts
