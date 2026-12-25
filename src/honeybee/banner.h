// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#pragma once

#include <array>
#include <optional>
#include <string>
#include <vector>
#include "common/common_types.h"
#include "honeybee/game_files.h"

// The little moving scene that a game brings for the 3DS's HOME Menu: models with bones, textures
// and an animation that repeats. This reads it and works out every moment of it, up to the colors
// and places of the corners. Drawing it, light included, is up to whoever shows it.
namespace Honeybee {

using Color4 = std::array<float, 4>;

struct BannerTexture {
    std::string name;
    int width = 0;
    int height = 0;
    int sides = 1;        ///< 6 for a cube: right, left, top, bottom, front, back
    std::vector<u8> rgba; ///< Bottom row first, as the coordinates count
};

/// How strong something about light is, by an angle's cosine
struct BannerLightCurve {
    static constexpr int Size = 256;
    std::string name;
    /// If it's only for cosines above 0, those are all of it. Otherwise the second half is for
    /// the ones below 0.
    bool above_zero = false;
    std::array<std::array<float, 2>, Size> values{}; ///< Each, and how far it is to the next
};

/// How two or three colors are combined, as the 3DS's graphics chip does it
struct BannerStage {
    u32 sources = 0x0F0F0F0F;
    u32 operands = 0;
    u32 combine = 0;
    u32 scale = 0;
    int constant = 0; ///< Into the material's colors
};

struct BannerMaterial {
    enum Color { Emission, Ambient, Diffuse, Specular0, Specular1, Constant0, ColorCount = 11 };
    struct Texture {
        int index = -1; ///< Into Banner::textures
        u32 config = 0; ///< The chip's wrap and filter settings
    };
    struct Coordinates {
        int source = 0;  ///< Which of the corners' coordinates
        int mapping = 0; ///< 0 = those, 1 = a cube around it, 2 = a ball around it, 3 = projected
        std::array<float, 2> scale{1, 1};
        float turn = 0;
        std::array<float, 2> shift{};
    };
    /// What the chip does with the light at every point of a picture
    struct Light {
        enum Curve { Red, Green, Blue, Shine0, Shine1, Edge, CurveCount };
        struct Use {
            int curve = -1; ///< Into Banner::light_curves. -1: always 1
            int angle = 0;  ///< Between the normal and the half-angle, and so on, as on the chip
            float scale = 1;
        };
        std::array<Use, CurveCount> curves;
        bool edge_of_light = false; ///< The alpha of what the lights give comes from Edge.
        bool edge_of_shine = false;
        bool shine_needs_light = false;
        bool soft_shine0 = false;
        bool soft_shine1 = false;
        int bumps = -1; ///< Which of the textures has the surface's directions
        bool bumps_need_height = false;
    };
    std::string name;
    std::array<Color4, ColorCount> colors{};
    std::array<Texture, 3> textures;
    std::array<int, 3> texture_coordinates{0, 1, 2};
    std::array<Coordinates, 3> coordinates;
    Light light;
    int coordinates_style = 0; ///< Which 3D program's idea of moving pictures: 0 = Maya, 1, 2
    std::array<BannerStage, 6> stages;
    u32 buffer_updates = 0;  ///< Which stages keep their result for later ones
    u32 buffer_color = 0;    ///< What's kept before the first
    u32 alpha_test = 0;      ///< The chip's setting
    u32 blend_equation = 0;  ///< The same
    u32 blend_factors = 0;   ///< The same
    u32 depth_compare = 0;   ///< The same. 1 is always
    bool blends = false;
    bool depth_test = true;
    bool depth_write = true;
    int cull = 0; ///< 0 = none, 1 = front, 2 = back
    int layer = 0;
    bool lit = false;        ///< Uses the lights for each pixel
    bool lit_by_sky = false; ///< Lighter from above than from below
};

struct BannerCorner {
    std::array<float, 3> position{};
    std::array<float, 3> normal{0, 0, 1};
    std::array<float, 3> tangent{1, 0, 0};
    Color4 color{1, 1, 1, 1};
    std::array<std::array<float, 2>, 3> uvs{};
    std::array<u8, 4> bones{};
    std::array<float, 4> weights{1, 0, 0, 0};
};

struct BannerMesh {
    int material = 0;
    int priority = 0;
    bool visible = true;
    bool has_colors = false;
    enum class Skin { OneBone, BoneForEach, Smooth } skin = Skin::OneBone;
    std::vector<BannerCorner> corners;
    std::vector<u16> triangles;
};

struct BannerCurve {
    struct Key {
        float frame;
        float value;
        float slope_in;
        float slope_out;
    };
    enum class Between { Steps, Lines, Curves } between = Between::Curves;
    std::vector<Key> keys; ///< Empty: nothing changes
    float At(float frame) const;
};

struct BannerBone {
    std::string name;
    int parent = -1;
    int billboard = 0; ///< 0 = none, 1 to 4 = faces the viewer, 5 and 6 = only around its height
    std::array<float, 9> still{1, 1, 1, 0, 0, 0, 0, 0, 0}; ///< Scale, turns, place
    std::array<float, 12> back{}; ///< From the model to the bone, rows first
    std::array<BannerCurve, 9> curves;
    /// Its scale, turns and place for each frame instead of the curves
    std::array<std::vector<std::array<float, 3>>, 3> baked;
};

struct BannerModel {
    std::vector<BannerMesh> meshes;
    std::vector<BannerMaterial> materials;
    std::vector<BannerBone> bones;
    std::array<float, 9> stand{1, 1, 1, 0, 0, 0, 0, 0, 0};
    struct MaterialCurves {
        int material;
        enum class What { Color, Scale, Turn, Shift } what;
        int index; ///< Which color or coordinates
        std::array<BannerCurve, 4> curves;
    };
    std::vector<MaterialCurves> material_curves;
};

struct BannerLight {
    enum class Kind { FarAway, Near, Ambient, Sky } kind = Kind::FarAway;
    Color4 ambient{};
    Color4 diffuse{};
    Color4 shine0{};
    Color4 shine1{};
    std::array<float, 3> place{0, 0, 1}; ///< Or the direction to it, if it's far away
};

struct Banner {
    std::vector<BannerModel> models;
    std::vector<BannerTexture> textures;
    std::vector<BannerLight> lights;
    std::vector<BannerLightCurve> light_curves;
    float frames = 0; ///< How long the animation is, 60 a second. 0: it doesn't move
};

/// A corner at one moment, from where the viewer is
struct BannerPoint {
    std::array<float, 3> position;
    std::array<float, 3> normal;
    std::array<float, 3> tangent;
    std::array<float, 3> mirrored; ///< Which way the viewer sees in it, if it was a mirror
    Color4 color;
    std::array<std::array<float, 2>, 3> uvs; ///< For each texture
};

struct BannerPart {
    const BannerMaterial* material;
    const BannerMesh* mesh;
    std::array<Color4, BannerMaterial::ColorCount> colors;
    std::vector<BannerPoint> points;
};

/// How the scene stands before the viewer, who looks along the negative z axis
struct BannerView {
    float distance = 0;             ///< Of the viewer from the scene's origin
    float height = 0;               ///< Of the viewer above it
    std::array<float, 2> turns{};   ///< Radians: around the height, and up and down
};

/// Everything there is to draw at a time, in the order to draw it in
std::vector<BannerPart> BannerAt(const Banner& banner, float seconds, const BannerView& view);

/// The lights that shine on each point of a picture, from where the viewer is
std::vector<BannerLight> BannerLightsAt(const Banner& banner, const BannerView& view);

/// About how much room the scene takes, as wide and high as things are at its origin. Things that
/// only pass by count less.
struct BannerExtent {
    std::array<float, 2> middle{};
    std::array<float, 2> half{};
};
BannerExtent MeasureBanner(const Banner& banner, float distance);

/// `data` is the game's banner. Nothing if it isn't understood.
std::optional<Banner> ReadBanner(const std::vector<u8>& data, GameRegion region);
std::optional<Banner> ReadGameBanner(const std::string& path);

} // namespace Honeybee
