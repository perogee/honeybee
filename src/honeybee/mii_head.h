// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#pragma once

#include <array>
#include <cstdint>
#include <optional>
#include <vector>
#include "honeybee/mii_parts.h"
#include "honeybee/own_mii.h"

// Puts a Mii's head together from the player's Mii data: the shapes, where they go, and the
// picture of the face that goes on the mask. Drawing it is up to whoever shows it.
namespace Honeybee {

/// A picture, top row first, four bytes a pixel (red, green, blue, coverage)
struct MiiImage {
    int width = 0;
    int height = 0;
    std::vector<std::uint8_t> rgba;
};

struct MiiMesh {
    enum class Look {
        Solid,   ///< In `color`, or in `image` if it has one, mirrored across its right edge
        Picture, ///< `image` over the shape, which shows only where the picture does
    };
    MiiParts::Shape shape;
    Look look = Look::Solid;
    std::array<float, 3> color{}; ///< 0 to 1
    int image = -1;               ///< Into MiiHead::images
};

struct MiiHead {
    std::vector<MiiMesh> meshes;
    std::vector<MiiImage> images;
};

/// Mii Maker's light, the same for every part: with n the way the surface faces (z towards the
/// viewer) and h halfway between `from` and the viewer, what shows is
/// color * (ambient + diffuse * n.from) + glow + soft * n.from + shine * n.h ^ shine_power
struct MiiLight {
    static constexpr std::array<float, 3> from{-0.527f, 0.459f, 0.715f};
    static constexpr float ambient = 0.9286f;
    static constexpr float diffuse = 0.0816f;
    static constexpr float glow = 0.0051f;
    static constexpr float soft = 0.0042f;
    static constexpr float shine = 0.3176f;
    static constexpr float shine_power = 9.54f;
};

/// Empty without the Mii data.
std::optional<MiiHead> BuildMiiHead(const MiiLook& look);

/// The colors a Mii can choose from, 0 to 255
std::array<std::uint8_t, 3> MiiHairColor(int index);
std::array<std::uint8_t, 3> MiiSkinColor(int index);
std::array<std::uint8_t, 3> MiiEyeColor(int index);
std::array<std::uint8_t, 3> MiiLipColor(int index);
std::array<std::uint8_t, 3> MiiGlassesColor(int index);
std::array<std::uint8_t, 3> MiiFavoriteColor(int index);

} // namespace Honeybee
