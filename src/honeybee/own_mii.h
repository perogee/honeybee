// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#pragma once

#include <string>
#include <vector>

// The player's own Mii, which games get from the Mii picker and as "my Mii", and which names the
// 3DS. It's saved the way a 3DS keeps a Mii; this is what the Mii maker edits.
namespace Honeybee {

struct MiiLook {
    std::string name;       ///< Up to MaxMiiName units of UTF-16
    int birthday_month = 0; ///< 1 to 12, or 0 for none
    int birthday_day = 0;
    int gender = 0; ///< 0 = male, 1 = female
    int favorite_color = 0;
    int height = 64;
    int width = 64;

    int face_type = 0;
    int skin_color = 0;
    int wrinkles = 0;
    int makeup = 0;

    int hair_style = 0;
    int hair_color = 0;
    int hair_flip = 0;

    int eye_type = 0;
    int eye_color = 0;
    int eye_scale = 0;
    int eye_aspect = 0;
    int eye_rotate = 0;
    int eye_x = 0;
    int eye_y = 0;

    int brow_style = 0;
    int brow_color = 0;
    int brow_scale = 0;
    int brow_aspect = 0;
    int brow_rotate = 0;
    int brow_x = 0;
    int brow_y = 0;

    int nose_type = 0;
    int nose_scale = 0;
    int nose_y = 0;

    int mouth_type = 0;
    int mouth_color = 0;
    int mouth_scale = 0;
    int mouth_aspect = 0;
    int mouth_y = 0;

    int mustache_type = 0;
    int mustache_scale = 0;
    int mustache_y = 0;
    int beard_type = 0;
    int beard_color = 0;

    int glasses_type = 0;
    int glasses_color = 0;
    int glasses_scale = 0;
    int glasses_y = 0;

    int mole_type = 0;
    int mole_scale = 0;
    int mole_x = 0;
    int mole_y = 0;

    bool operator==(const MiiLook&) const = default;
};

constexpr std::size_t MaxMiiName = 10;

/// The pages of the Mii maker
enum class MiiPart { Body, Face, Hair, Eyes, Eyebrows, Nose, Mouth, Beard, Glasses, Mole };

/// Something that can be changed, from 0 to `max`. `color`: chosen from colors, not a slider.
struct MiiSetting {
    MiiPart part;
    const char* name;
    int MiiLook::* value;
    int max;
    bool color = false;
};

const std::vector<MiiSetting>& GetMiiSettings();

/// The one that's saved, or the stand-in that games get before one is made
MiiLook GetOwnMii();
/// Whether one was saved, at least with a name
bool HasOwnMii();
/// Whether somebody chose what it looks like
bool HasOwnLook();
/// Somebody new, with the own Mii's name and birthday if there are any
MiiLook RandomMii();
bool SaveOwnMii(const MiiLook& mii);

/**
 * Takes the Mii data (the shapes and pictures that Miis are made of) from a file of the player's:
 * CFL_Res.dat itself, or a decrypted dump of the Mii data title (0004009B00010202) that has it.
 * Games then draw Miis with it. Returns why it couldn't, or an empty string.
 */
std::string ImportMiiData(const std::string& path);
/// Whether Mii data was imported
bool HasMiiData();
/// Without imported Mii data, imports it from the Mii data title if that's installed (homebrew can
/// do that). Not while a game runs.
void TakeInstalledMiiData();

/// Puts the Mii in the running game's 3DS, with its name and birthday, if one was made. Not while a
/// recording plays.
void GiveMiiToSystem();

} // namespace Honeybee
