// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include <algorithm>
#include <chrono>
#include "common/string_util.h"
#include "core/core.h"
#include "core/hle/mii.h"
#include "core/hle/service/cfg/cfg.h"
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
    std::copy_n(name.begin(), std::min(name.size(), field.size()), field.begin());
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

const char* NameOf(MiiPart part) {
    switch (part) {
    case MiiPart::Body:
        return "Body";
    case MiiPart::Face:
        return "Face";
    case MiiPart::Hair:
        return "Hair";
    case MiiPart::Eyes:
        return "Eyes";
    case MiiPart::Eyebrows:
        return "Brows";
    case MiiPart::Nose:
        return "Nose";
    case MiiPart::Mouth:
        return "Mouth";
    case MiiPart::Beard:
        return "Beard";
    case MiiPart::Glasses:
        return "Glasses";
    default:
        return "Mole";
    }
}

MiiLook GetOwnMii() {
    return ToLook(Mii::GetOwnMii());
}

bool HasOwnMii() {
    return Mii::LoadOwnMii().has_value();
}

MiiLook GetStandInMii() {
    return ToLook(Mii::MakeStandInMii());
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

void ApplyMiiToProfile() {
    Core::System& system = Core::System::GetInstance();
    const auto mii = Mii::LoadOwnMii();
    if (!mii || system.Movie().GetPlayMode() == Core::Movie::PlayMode::Playing) {
        return;
    }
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
