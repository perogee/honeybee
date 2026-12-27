// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include <algorithm>
#include <chrono>
#include <cstring>
#include <optional>
#include <random>
#include <string_view>
#include "common/file_util.h"
#include "common/logging/log.h"
#include "common/string_util.h"
#include "core/core.h"
#include "core/hle/mii.h"
#include "core/hle/service/am/am.h"
#include "core/hle/service/cfg/cfg.h"
#include "core/hle/service/fs/archive.h"
#include "honeybee/game_files.h"
#include "honeybee/mii_list.h"
#include "honeybee/mii_parts.h"
#include "honeybee/own_mii.h"

namespace Honeybee {

namespace {

MiiLook ToLook(const Mii::MiiData& data) {
    MiiLook mii;
    std::u16string name;
    for (const char16_t c : data.mii_name) {
        if (c == 0) {
            break;
        }
        name.push_back(c);
    }
    mii.name = Common::UTF16ToUTF8(name);
    mii.birthday_month = data.mii_details.bday_month;
    mii.birthday_day = data.mii_details.bday_day;
    mii.gender = data.mii_details.gender;
    mii.favorite_color = data.mii_details.favorite_color;
    mii.height = data.height;
    mii.width = data.width;
    mii.face_type = data.face_style.type;
    mii.skin_color = data.face_style.skin_color;
    mii.wrinkles = data.face_details.wrinkles;
    mii.makeup = data.face_details.makeup;
    mii.hair_style = data.hair_style;
    mii.hair_color = data.hair_details.color;
    mii.hair_flip = data.hair_details.flip;
    mii.eye_type = data.eye_details.type;
    mii.eye_color = data.eye_details.color;
    mii.eye_scale = data.eye_details.scale;
    mii.eye_aspect = data.eye_details.aspect;
    mii.eye_rotate = data.eye_details.rotate;
    mii.eye_x = data.eye_details.x;
    mii.eye_y = data.eye_details.y;
    mii.brow_style = data.eyebrow_details.style;
    mii.brow_color = data.eyebrow_details.color;
    mii.brow_scale = data.eyebrow_details.scale;
    mii.brow_aspect = data.eyebrow_details.aspect;
    mii.brow_rotate = data.eyebrow_details.rotate;
    mii.brow_x = data.eyebrow_details.x;
    mii.brow_y = data.eyebrow_details.y;
    mii.nose_type = data.nose_details.type;
    mii.nose_scale = data.nose_details.scale;
    mii.nose_y = data.nose_details.y;
    mii.mouth_type = data.mouth_details.type;
    mii.mouth_color = data.mouth_details.color;
    mii.mouth_scale = data.mouth_details.scale;
    mii.mouth_aspect = data.mouth_details.aspect;
    mii.mouth_y = data.mustache_details.mouth_y;
    mii.mustache_type = data.mustache_details.mustache_type;
    mii.beard_type = data.beard_details.type;
    mii.beard_color = data.beard_details.color;
    mii.mustache_scale = data.beard_details.scale;
    mii.mustache_y = data.beard_details.y;
    mii.glasses_type = data.glasses_details.type;
    mii.glasses_color = data.glasses_details.color;
    mii.glasses_scale = data.glasses_details.scale;
    mii.glasses_y = data.glasses_details.y;
    mii.mole_type = data.mole_details.type;
    mii.mole_scale = data.mole_details.scale;
    mii.mole_x = data.mole_details.x;
    mii.mole_y = data.mole_details.y;
    return mii;
}

/// Fills a name field, which needn't end with a zero.
void SetName(Mii::Nickname& field, const std::string& text) {
    field.fill(0);
    const std::u16string name = Common::UTF8ToUTF16(text);
    std::size_t size = std::min(name.size(), field.size());
    if (size < name.size() && size > 0 && (name[size - 1] & 0xFC00) == 0xD800) {
        --size; // Half of a pair would be no character.
    }
    std::copy_n(name.begin(), size, field.begin());
}

Mii::MiiData ToData(const MiiLook& mii, Mii::MiiData data) {
    // Only values that fit in their fields get written.
    const auto clamp = [](int value, int max) { return std::clamp(value, 0, max); };
    SetName(data.mii_name, mii.name);
    SetName(data.author_name, mii.name);
    data.mii_details.bday_month.Assign(clamp(mii.birthday_month, 12));
    data.mii_details.bday_day.Assign(mii.birthday_month ? clamp(mii.birthday_day, 31) : 0);
    data.mii_details.gender.Assign(clamp(mii.gender, 1));
    data.mii_details.favorite_color.Assign(clamp(mii.favorite_color, 11));
    data.height = static_cast<u8>(clamp(mii.height, 127));
    data.width = static_cast<u8>(clamp(mii.width, 127));
    data.face_style.type.Assign(clamp(mii.face_type, 11));
    data.face_style.skin_color.Assign(clamp(mii.skin_color, 5));
    data.face_details.wrinkles.Assign(clamp(mii.wrinkles, 11));
    data.face_details.makeup.Assign(clamp(mii.makeup, 11));
    data.hair_style = static_cast<u8>(clamp(mii.hair_style, 131));
    data.hair_details.color.Assign(clamp(mii.hair_color, 7));
    data.hair_details.flip.Assign(clamp(mii.hair_flip, 1));
    data.eye_details.type.Assign(clamp(mii.eye_type, 59));
    data.eye_details.color.Assign(clamp(mii.eye_color, 5));
    data.eye_details.scale.Assign(clamp(mii.eye_scale, 7));
    data.eye_details.aspect.Assign(clamp(mii.eye_aspect, 6));
    data.eye_details.rotate.Assign(clamp(mii.eye_rotate, 7));
    data.eye_details.x.Assign(clamp(mii.eye_x, 12));
    data.eye_details.y.Assign(clamp(mii.eye_y, 18));
    data.eyebrow_details.style.Assign(clamp(mii.brow_style, 24));
    data.eyebrow_details.color.Assign(clamp(mii.brow_color, 7));
    data.eyebrow_details.scale.Assign(clamp(mii.brow_scale, 8));
    data.eyebrow_details.aspect.Assign(clamp(mii.brow_aspect, 6));
    data.eyebrow_details.rotate.Assign(clamp(mii.brow_rotate, 11));
    data.eyebrow_details.x.Assign(clamp(mii.brow_x, 12));
    data.eyebrow_details.y.Assign(clamp(mii.brow_y, 18));
    data.nose_details.type.Assign(clamp(mii.nose_type, 17));
    data.nose_details.scale.Assign(clamp(mii.nose_scale, 8));
    data.nose_details.y.Assign(clamp(mii.nose_y, 18));
    data.mouth_details.type.Assign(clamp(mii.mouth_type, 35));
    data.mouth_details.color.Assign(clamp(mii.mouth_color, 4));
    data.mouth_details.scale.Assign(clamp(mii.mouth_scale, 8));
    data.mouth_details.aspect.Assign(clamp(mii.mouth_aspect, 6));
    data.mustache_details.mouth_y.Assign(clamp(mii.mouth_y, 18));
    data.mustache_details.mustache_type.Assign(clamp(mii.mustache_type, 5));
    data.beard_details.type.Assign(clamp(mii.beard_type, 5));
    data.beard_details.color.Assign(clamp(mii.beard_color, 7));
    data.beard_details.scale.Assign(clamp(mii.mustache_scale, 8));
    data.beard_details.y.Assign(clamp(mii.mustache_y, 16));
    data.glasses_details.type.Assign(clamp(mii.glasses_type, 8));
    data.glasses_details.color.Assign(clamp(mii.glasses_color, 5));
    data.glasses_details.scale.Assign(clamp(mii.glasses_scale, 7));
    data.glasses_details.y.Assign(clamp(mii.glasses_y, 20));
    data.mole_details.type.Assign(clamp(mii.mole_type, 1));
    data.mole_details.scale.Assign(clamp(mii.mole_scale, 8));
    data.mole_details.x.Assign(clamp(mii.mole_x, 16));
    data.mole_details.y.Assign(clamp(mii.mole_y, 30));
    return data;
}

/// A new Mii gets a new ID: when it was made, in 2-second steps since 2010, like on a 3DS. The
/// top bit is that of every Mii that isn't special.
u32 NewMiiId() {
    constexpr s64 Since2010 = 1262304000;
    const s64 now = std::chrono::duration_cast<std::chrono::seconds>(
                        std::chrono::system_clock::now().time_since_epoch())
                        .count();
    return 0x80000000u | (static_cast<u32>(std::max<s64>(now - Since2010, 0) / 2) & 0x0FFFFFFFu);
}

/// How CFL_Res.dat starts
constexpr u8 MiiDataMagic[] = {0x14, 0x00, 0x09, 0x05};
/// Smaller ones are stand-ins without the real shapes.
constexpr std::size_t MinMiiDataSize = 256 * 1024;

u32 Read32(const std::vector<u8>& data, std::size_t at) {
    u32 value;
    std::memcpy(&value, data.data() + at, sizeof(value));
    return value;
}

u64 Read64(const std::vector<u8>& data, std::size_t at) {
    u64 value;
    std::memcpy(&value, data.data() + at, sizeof(value));
    return value;
}

/**
 * Finds CFL_Res.dat in a decrypted RomFS somewhere in the data (a title's .app, .cxi or .cia): by
 * its name in the RomFS's file table, whose header says where the files' data starts.
 */
std::optional<std::vector<u8>> FindInRomFS(const std::vector<u8>& data) {
    static const std::u16string name = u"CFL_Res.dat";
    const std::string_view bytes{reinterpret_cast<const char*>(name.data()),
                                 name.size() * sizeof(char16_t)};
    const std::string_view all{reinterpret_cast<const char*>(data.data()), data.size()};
    for (std::size_t found = all.find(bytes); found != std::string_view::npos;
         found = all.find(bytes, found + 1)) {
        // A file's entry: parent, sibling, data offset, data size, hash sibling, name length.
        if (found < 0x20) {
            continue;
        }
        const std::size_t entry = found - 0x20;
        const u64 offset = Read64(data, entry + 8);
        const u64 size = Read64(data, entry + 16);
        if (Read32(data, entry + 28) != bytes.size()) {
            continue;
        }
        // The RomFS header (0x28 bytes, starting with its size) is before the file table.
        for (std::size_t header = entry & ~std::size_t{3}; header + 0x100000 > entry && header >= 4;
             header -= 4) {
            // Its first table (the directories' hash table) always comes right after it.
            if (Read32(data, header) != 0x28 || Read32(data, header + 4) != 0x28) {
                continue;
            }
            const u32 table = Read32(data, header + 0x1C);
            const u32 table_size = Read32(data, header + 0x20);
            const u32 data_offset = Read32(data, header + 0x24);
            if (header + table > entry || entry >= header + table + table_size) {
                continue;
            }
            if (offset > data.size()) {
                continue;
            }
            const u64 start = header + data_offset + offset;
            if (data_offset >= table + table_size && start <= data.size() &&
                size <= data.size() - start) {
                return std::vector<u8>(data.begin() + start, data.begin() + start + size);
            }
        }
    }
    return std::nullopt;
}

} // namespace

const std::vector<MiiSetting>& GetMiiSettings() {
    using P = MiiPart;
    static const std::vector<MiiSetting> settings{
        {P::Body, "Height", &MiiLook::height, 127},
        {P::Body, "Build", &MiiLook::width, 127},
        {P::Body, "Gender", &MiiLook::gender, 1},
        {P::Body, "Favorite Color", &MiiLook::favorite_color, 11, true},
        {P::Face, "Shape", &MiiLook::face_type, 11},
        {P::Face, "Skin", &MiiLook::skin_color, 5, true},
        {P::Face, "Wrinkles", &MiiLook::wrinkles, 11},
        {P::Face, "Makeup", &MiiLook::makeup, 11},
        {P::Hair, "Style", &MiiLook::hair_style, 131},
        {P::Hair, "Color", &MiiLook::hair_color, 7, true},
        {P::Hair, "Part", &MiiLook::hair_flip, 1},
        {P::Eyes, "Type", &MiiLook::eye_type, 59},
        {P::Eyes, "Color", &MiiLook::eye_color, 5, true},
        {P::Eyes, "Size", &MiiLook::eye_scale, 7},
        {P::Eyes, "Stretch", &MiiLook::eye_aspect, 6},
        {P::Eyes, "Rotation", &MiiLook::eye_rotate, 7},
        {P::Eyes, "Spacing", &MiiLook::eye_x, 12},
        {P::Eyes, "Height", &MiiLook::eye_y, 18},
        {P::Eyebrows, "Type", &MiiLook::brow_style, 24},
        {P::Eyebrows, "Color", &MiiLook::brow_color, 7, true},
        {P::Eyebrows, "Size", &MiiLook::brow_scale, 8},
        {P::Eyebrows, "Stretch", &MiiLook::brow_aspect, 6},
        {P::Eyebrows, "Rotation", &MiiLook::brow_rotate, 11},
        {P::Eyebrows, "Spacing", &MiiLook::brow_x, 12},
        {P::Eyebrows, "Height", &MiiLook::brow_y, 18},
        {P::Nose, "Type", &MiiLook::nose_type, 17},
        {P::Nose, "Size", &MiiLook::nose_scale, 8},
        {P::Nose, "Height", &MiiLook::nose_y, 18},
        {P::Mouth, "Type", &MiiLook::mouth_type, 35},
        {P::Mouth, "Color", &MiiLook::mouth_color, 4, true},
        {P::Mouth, "Size", &MiiLook::mouth_scale, 8},
        {P::Mouth, "Stretch", &MiiLook::mouth_aspect, 6},
        {P::Mouth, "Height", &MiiLook::mouth_y, 18},
        {P::Beard, "Mustache", &MiiLook::mustache_type, 5},
        {P::Beard, "Mustache Size", &MiiLook::mustache_scale, 8},
        {P::Beard, "Mustache Height", &MiiLook::mustache_y, 16},
        {P::Beard, "Beard", &MiiLook::beard_type, 5},
        {P::Beard, "Color", &MiiLook::beard_color, 7, true},
        {P::Glasses, "Type", &MiiLook::glasses_type, 8},
        {P::Glasses, "Color", &MiiLook::glasses_color, 5, true},
        {P::Glasses, "Size", &MiiLook::glasses_scale, 7},
        {P::Glasses, "Height", &MiiLook::glasses_y, 20},
        {P::Mole, "Mole", &MiiLook::mole_type, 1},
        {P::Mole, "Size", &MiiLook::mole_scale, 8},
        {P::Mole, "Across", &MiiLook::mole_x, 16},
        {P::Mole, "Height", &MiiLook::mole_y, 30},
    };
    return settings;
}

MiiLook GetOwnMii() {
    return ToLook(Mii::GetOwnMii());
}

bool HasOwnMii() {
    return Mii::LoadOwnMii().has_value();
}

bool HasOwnLook() {
    const auto saved = Mii::LoadOwnMii();
    if (!saved) {
        return false;
    }
    const MiiLook own = ToLook(*saved);
    const MiiLook stand_in = ToLook(Mii::MakeStandInMii());
    return std::ranges::any_of(GetMiiSettings(), [&](const MiiSetting& setting) {
        return own.*(setting.value) != stand_in.*(setting.value);
    });
}

MiiLook RandomMii() {
    MiiLook mii = GetOwnMii();
    if (!HasOwnMii()) {
        // Those are the stand-in's.
        mii.name.clear();
        mii.birthday_month = 0;
        mii.birthday_day = 0;
    }
    std::mt19937 random{std::random_device{}()};
    const auto any = [&](int MiiLook::* value) {
        for (const MiiSetting& setting : GetMiiSettings()) {
            if (setting.value == value) {
                mii.*value = std::uniform_int_distribution<int>{0, setting.max}(random);
            }
        }
    };
    for (int MiiLook::* const value :
         {&MiiLook::gender, &MiiLook::favorite_color, &MiiLook::face_type, &MiiLook::skin_color,
          &MiiLook::hair_style, &MiiLook::hair_color, &MiiLook::hair_flip, &MiiLook::eye_type,
          &MiiLook::eye_color, &MiiLook::brow_style, &MiiLook::nose_type, &MiiLook::mouth_type}) {
        any(value);
    }
    mii.brow_color = mii.hair_color;
    mii.beard_color = mii.hair_color;
    return mii;
}

bool SaveOwnMii(const MiiLook& mii) {
    const auto saved = Mii::LoadOwnMii();
    Mii::MiiData data = ToData(mii, saved.value_or(Mii::MakeStandInMii()));
    if (!saved) {
        data.mii_id = NewMiiId();
        data.mii_options.allow_copying.Assign(1);
    }
    return Mii::SaveOwnMii(data);
}

std::string ImportMiiData(const std::string& path) {
    constexpr u64 MostSize = 256 * 1024 * 1024; // All of it is read into memory.
    constexpr const char* NothingInIt = "That file has no Mii data. It's CFL_Res.dat, from the Mii "
                                        "data title 0004009B00010202 of a 3DS (decrypted).";
    const auto file = OpenToRead(path);
    if (!file->IsOpen()) {
        return "The file couldn't be opened.";
    }
    if (file->GetSize() > MostSize) {
        return NothingInIt;
    }
    std::vector<u8> data(static_cast<std::size_t>(file->GetSize()));
    if (data.empty() || file->ReadBytes(data.data(), data.size()) != data.size()) {
        return "The file couldn't be read.";
    }
    const auto is_mii_data = [](const std::vector<u8>& bytes) {
        return bytes.size() >= sizeof(MiiDataMagic) &&
               std::equal(std::begin(MiiDataMagic), std::end(MiiDataMagic), bytes.begin());
    };
    if (!is_mii_data(data)) {
        const auto found = FindInRomFS(data);
        if (!found || !is_mii_data(*found)) {
            return NothingInIt;
        }
        data = *found;
    }
    if (data.size() < MinMiiDataSize) {
        return "That's a stand-in without the real Mii parts.";
    }
    if (!MiiParts::IsWhole(data)) {
        return "The Mii data is damaged.";
    }
    const std::string target = Mii::GetImportedMiiPartsPath();
    FileUtil::CreateFullPath(target);
    FileUtil::IOFile out(target, "wb");
    if (!out.IsOpen() || out.WriteBytes(data.data(), data.size()) != data.size()) {
        return "The Mii data couldn't be saved.";
    }
    out.Close();
    MiiParts::Forget();
    return {};
}

bool HasMiiData() {
    return FileUtil::Exists(Mii::GetImportedMiiPartsPath());
}

void TakeInstalledMiiData() {
    if (HasMiiData()) {
        return;
    }
    constexpr u64 MiiDataTitle = 0x0004009B00010202;
    const std::string path =
        Service::AM::GetTitleContentPath(Service::FS::MediaType::NAND, MiiDataTitle);
    if (!FileUtil::Exists(path)) {
        return;
    }
    const std::string error = ImportMiiData(path);
    LOG_INFO(Frontend, "Mii data from the installed title: {}", error.empty() ? "taken" : error);
}

void GiveMiiToSystem() {
    Core::System& system = Core::System::GetInstance();
    const auto mii = Mii::LoadOwnMii();
    if (!mii || system.Movie().GetPlayMode() == Core::Movie::PlayMode::Playing) {
        return;
    }
    PutFirstInMiiList(*mii);
    const MiiLook look = ToLook(*mii);
    const auto cfg = Service::CFG::GetModule(system);
    if (!cfg) {
        return;
    }
    const std::u16string name = Common::UTF8ToUTF16(look.name);
    const auto [month, day] = cfg->GetBirthday();
    const bool has_birthday = look.birthday_month != 0 && look.birthday_day != 0;
    const bool same_birthday =
        !has_birthday || (month == look.birthday_month && day == look.birthday_day);
    if (name.empty() || (cfg->GetUsername() == name && same_birthday)) {
        return;
    }
    cfg->SetUsername(name.substr(0, MaxMiiName));
    if (has_birthday) {
        cfg->SetBirthday(static_cast<u8>(look.birthday_month), static_cast<u8>(look.birthday_day));
    }
    cfg->UpdateConfigNANDSavegame();
}

} // namespace Honeybee
