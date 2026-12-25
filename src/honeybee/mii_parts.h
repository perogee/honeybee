// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#pragma once

#include <array>
#include <cstdint>
#include <optional>
#include <string>
#include <vector>

// Reads the Mii parts from the player's own Mii data (CFL_Res.dat): the shapes of heads, hair and
// noses, and the pictures of eyes, mouths and the rest. Nothing of it ships with Honeybee.
namespace Honeybee::MiiParts {

enum class ShapeKind {
    Beard = 0,
    HairExtra = 1, ///< Hair ties, ribbons and what else goes in or on the hair
    FaceLine = 2,
    Forehead = 3,
    Glasses = 4,
    Hair = 5,
    Mask = 6,
    NoseLine = 7,
    Nose = 8,
};

enum class PictureKind {
    HairExtra = 9, ///< By hair style
    Eye = 10,
    Eyebrow = 11,
    Beard = 12,
    Wrinkles = 13,
    Makeup = 14,
    Glasses = 15,
    Mole = 16,
    Mouth = 17,
    Mustache = 18,
    NoseLine = 19,
};

using Vec2 = std::array<float, 2>;
using Vec3 = std::array<float, 3>;

struct Shape {
    std::vector<Vec3> positions;
    std::vector<Vec3> normals; ///< One for each position, or empty
    std::vector<Vec2> uvs;     ///< One for each position, or empty
    std::vector<std::uint16_t> triangles;
};

/// A part's picture, top row first. Each byte of `pixels` is one channel, coverage last: four for
/// color pictures, two for light and coverage (glasses), else one, which is light for what goes in
/// the hair. The picture is stored a power of two wide and high; only `used_width` by
/// `used_height` from its top left is the part.
struct Picture {
    int width = 0;
    int height = 0;
    int used_width = 0;
    int used_height = 0;
    int channels = 1;
    std::vector<std::uint8_t> pixels;
};

/// Where a face line puts the hair, the nose and the beard
struct FaceLinePlaces {
    Vec3 hair{};
    Vec3 nose{};
    Vec3 beard{};
};

/// Loads the Mii data if it isn't yet; false if it isn't there or can't be read.
bool Load();
/// Lets go of it, for a new file
void Forget();
/// Whether the file has everything that its tables say. Part of it can't be used.
bool IsWhole(const std::vector<std::uint8_t>& file);

std::optional<Shape> GetShape(ShapeKind kind, int index);
std::optional<Picture> GetPicture(PictureKind kind, int index);
FaceLinePlaces GetFaceLinePlaces(int face_type);

} // namespace Honeybee::MiiParts
