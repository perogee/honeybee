// Copyright 2023 Citra Emulator Project
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include <boost/crc.hpp>
#include <boost/serialization/binary_object.hpp>
#include "common/archives.h"
#include "common/file_util.h"
#include "core/hle/mii.h"

SERIALIZE_EXPORT_IMPL(Mii::MiiData)
SERIALIZE_EXPORT_IMPL(Mii::ChecksummedMiiData)

namespace Mii {
template <class Archive>
void MiiData::serialize(Archive& ar, const unsigned int) {
    ar& boost::serialization::make_binary_object(this, sizeof(MiiData));
}
SERIALIZE_IMPL(MiiData)

template <class Archive>
void ChecksummedMiiData::serialize(Archive& ar, const unsigned int) {
    ar& boost::serialization::make_binary_object(this, sizeof(ChecksummedMiiData));
}
SERIALIZE_IMPL(ChecksummedMiiData)

u16 ChecksummedMiiData::CalculateChecksum() {
    // Calculate the checksum of the selected Mii, see https://www.3dbrew.org/wiki/Mii#Checksum
    return boost::crc<16, 0x1021, 0, 0, false, false>(this, offsetof(ChecksummedMiiData, crc16));
}

MiiData MakeStandInMii() {
    // This data was obtained by writing the returned buffer in AppletManager::GlanceParameter of
    // the LLEd Mii picker of version system version 11.8.0 to a file and then matching the values
    // to the members of the MiiResult struct
    MiiData mii_data;
    mii_data.version = 0x03;
    mii_data.mii_options.raw = 0x00;
    mii_data.mii_pos.raw = 0x10;
    mii_data.console_identity.raw = 0x30;
    mii_data.system_id = 0xD285B6B300C8850A;
    mii_data.mii_id = 0x98391EE4;
    mii_data.mac = {0x40, 0xF4, 0x07, 0xB7, 0x37, 0x10};
    mii_data.pad = 0x0000;
    mii_data.mii_details.raw = 0xA600;
    mii_data.mii_name = {u'H', u'o', u'n', u'e', u'y', u'b', u'e', u'e', 0x0, 0x0};
    mii_data.height = 0x40;
    mii_data.width = 0x40;
    mii_data.face_style.raw = 0x00;
    mii_data.face_details.raw = 0x00;
    mii_data.hair_style = 0x21;
    mii_data.hair_details.raw = 0x01;
    mii_data.eye_details.raw = 0x02684418;
    mii_data.eyebrow_details.raw = 0x26344614;
    mii_data.nose_details.raw = 0x8112;
    mii_data.mouth_details.raw = 0x1768;
    mii_data.mustache_details.raw = 0x0D00;
    mii_data.beard_details.raw = 0x0029;
    mii_data.glasses_details.raw = 0x0052;
    mii_data.mole_details.raw = 0x4850;
    mii_data.author_name = {u'H', u'o', u'n', u'e', u'y', u'b', u'e', u'e', 0x0, 0x0};
    return mii_data;
}

std::string GetImportedMiiPartsPath() {
    return FileUtil::GetUserPath(FileUtil::UserPath::SysDataDir) + "CFL_Res.dat";
}

std::string GetOwnMiiPath() {
    return FileUtil::GetUserPath(FileUtil::UserPath::SysDataDir) + "mii.3dsmii";
}

std::optional<MiiData> LoadOwnMii() {
    FileUtil::IOFile file(GetOwnMiiPath(), "rb");
    ChecksummedMiiData data{};
    if (!file.IsOpen() || file.GetSize() != sizeof(data) ||
        file.ReadBytes(&data, sizeof(data)) != sizeof(data) || !data.IsChecksumValid()) {
        return std::nullopt;
    }
    return static_cast<MiiData>(data);
}

bool SaveOwnMii(const MiiData& mii) {
    ChecksummedMiiData data{};
    data = mii;
    const std::string path = GetOwnMiiPath();
    FileUtil::CreateFullPath(path);
    FileUtil::IOFile file(path, "wb");
    return file.IsOpen() && file.WriteBytes(&data, sizeof(data)) == sizeof(data);
}

MiiData GetOwnMii() {
    return LoadOwnMii().value_or(MakeStandInMii());
}
} // namespace Mii
