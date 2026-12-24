// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include <algorithm>
#include <cstring>
#include <memory>
#include <optional>
#include <string_view>
#include <utility>
#include <vector>
#include <boost/crc.hpp>
#include "common/file_util.h"
#include "core/file_sys/archive_backend.h"
#include "core/file_sys/archive_extsavedata.h"
#include "core/file_sys/file_backend.h"
#include "core/hle/service/ptm/ptm.h"
#include "honeybee/mii_list.h"

namespace Honeybee {

namespace {

// The list is in two sections, each with a checksum at its end: the Miis made on this 3DS, and the
// ones it met.
constexpr std::string_view ListMagic{"CFOG\0\1\0\0", 8};
constexpr std::size_t FirstMii = 0x8;
constexpr std::size_t MaxMiis = 100;
constexpr std::string_view OrderMagic{"CFHE\xFF\xFF\xFF\xFF", 8};
constexpr std::size_t OrderStart = 0x23F8;
constexpr std::size_t FirstLink = OrderStart + 8;
constexpr std::size_t LinkSize = 14;
constexpr std::size_t LinkCount = 3000;
constexpr std::string_view NoNeighbors{"\xFF\x7F\xFF\x7F", 4};
constexpr std::size_t OwnChecksum = 0xC81E;
constexpr std::string_view MetMagic{"CFRA", 4};
constexpr std::size_t MetStart = 0xC820;
constexpr std::size_t MetChecksum = 0xE4BE;
constexpr std::size_t ListSize = 310560;

const FileSys::Path ListPath{"/CFL_DB.dat"};

u16 Checksum(const std::vector<u8>& list, std::size_t start, std::size_t end) {
    return boost::crc<16, 0x1021, 0, 0, false, false>(list.data() + start, end - start);
}

void WriteChecksum(std::vector<u8>& list, std::size_t start, std::size_t at) {
    const u16 sum = Checksum(list, start, at);
    list[at] = static_cast<u8>(sum >> 8);
    list[at + 1] = static_cast<u8>(sum);
}

bool IsList(const std::vector<u8>& list) {
    return std::memcmp(list.data(), ListMagic.data(), ListMagic.size()) == 0 &&
           Checksum(list, 0, OwnChecksum) == (list[OwnChecksum] << 8 | list[OwnChecksum + 1]);
}

std::vector<u8> MakeList() {
    std::vector<u8> list(ListSize);
    const auto put = [&list](std::size_t at, std::string_view text) {
        std::copy(text.begin(), text.end(), list.begin() + at);
    };
    put(0, ListMagic);
    put(OrderStart, OrderMagic);
    for (std::size_t i = 0; i < LinkCount; ++i) {
        put(FirstLink + (i + 1) * LinkSize - NoNeighbors.size(), NoNeighbors);
    }
    put(MetStart, MetMagic);
    WriteChecksum(list, 0, OwnChecksum);
    WriteChecksum(list, MetStart, MetChecksum);
    return list;
}

Mii::MiiData MiiAt(const std::vector<u8>& list, std::size_t index) {
    Mii::MiiData mii;
    std::memcpy(&mii, list.data() + FirstMii + index * sizeof(mii), sizeof(mii));
    return mii;
}

void SetMiiAt(std::vector<u8>& list, std::size_t index, const Mii::MiiData& mii) {
    std::memcpy(list.data() + FirstMii + index * sizeof(mii), &mii, sizeof(mii));
}

} // namespace

bool PutFirstInMiiList(const Mii::MiiData& mii) {
    FileSys::ArchiveFactory_ExtSaveData factory(FileUtil::GetUserPath(FileUtil::UserPath::NANDDir),
                                                FileSys::ExtSaveDataType::Shared);
    auto opened = factory.Open(Service::PTM::ptm_shared_extdata_id, 0);
    if (!opened.Succeeded()) {
        return false;
    }
    const std::unique_ptr<FileSys::ArchiveBackend> archive = std::move(opened).Unwrap();
    FileSys::Mode mode{};
    mode.read_flag.Assign(1);
    mode.write_flag.Assign(1);

    const auto open = [&archive, &mode]() -> std::unique_ptr<FileSys::FileBackend> {
        auto file = archive->OpenFile(ListPath, mode);
        return file.Succeeded() ? std::move(file).Unwrap() : nullptr;
    };
    std::vector<u8> list(ListSize);
    std::unique_ptr<FileSys::FileBackend> file = open();
    const bool is_new = !file;
    if (is_new) {
        if (!archive->CreateFile(ListPath, ListSize).IsSuccess() || !(file = open())) {
            return false;
        }
        list = MakeList();
    }
    if (!is_new) {
        const auto read = file->Read(0, list.size(), list.data());
        if (file->GetSize() != ListSize || !read.Succeeded() || *read != ListSize ||
            !IsList(list)) {
            file->Close();
            return false;
        }
    }

    const std::vector<u8> before = list;
    std::optional<std::size_t> place;
    for (std::size_t i = 0; i < MaxMiis && !place; ++i) {
        const Mii::MiiData other = MiiAt(list, i);
        if (other.mii_id == mii.mii_id && other.mac == mii.mac) {
            place = i;
        }
    }
    for (std::size_t i = 0; i < MaxMiis && !place; ++i) {
        if (MiiAt(list, i).mii_id == 0u) {
            place = i;
        }
    }
    if (place) {
        // The one that was first takes this one's place
        if (*place != 0) {
            SetMiiAt(list, *place, MiiAt(list, 0));
        }
        SetMiiAt(list, 0, mii);
        WriteChecksum(list, 0, OwnChecksum);
        if (is_new || list != before) {
            if (!file->Write(0, list.size(), true, false, list.data()).Succeeded()) {
                place.reset();
            }
        }
    }
    file->Close();
    return place.has_value();
}

} // namespace Honeybee
