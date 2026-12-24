// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include <algorithm>
#include <cmath>
#include "honeybee/mii_head.h"

namespace Honeybee {

namespace {

using MiiParts::PictureKind;
using MiiParts::ShapeKind;
using MiiParts::Vec3;

// The face picture covers the mask's texture: this square of the face, in the shapes' units.
constexpr float FaceLeft = -50.13f;
constexpr float FaceBottom = -19.68f;
constexpr float FaceSize = 100.3f;
constexpr int FaceImageSize = 256;

// How the settings place the parts, worked out by comparing with Mii Maker's own pictures.
// Each is a start and a step for each setting point.
struct Placement {
    float x0, x1;           ///< Distance from the middle
    float y0, y1;           ///< Height
    float width, height;    ///< At the middle size
    float scale_step;       ///< Size change for each size point from the middle (4)
    float aspect_step;      ///< Height change for each point from the middle (3)
    float rotate0, rotate1; ///< Degrees
};
constexpr Placement EyePlacement{-0.15f, 1.3987f, 50.45f, -1.6023f, 19.65f,
                                 16.75f, 0.152f, 0.118f, -43.4f, 11.25f};
constexpr float EyeTurnPoint = 0.5f; ///< The inner edge, in widths from the middle
// Eyebrows are placed and turned by their inner end.
constexpr Placement BrowPlacement{0.2f, 1.336f, 54.55f, -1.656f, 18.4f,
                                  17.0f, 0.16f, 0.12f, -68.4f, 11.25f};
// Each eye and eyebrow type starts some turn steps around.
constexpr std::array<int, 60> EyeTurns{
    1, 0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0, 0, 1, 1, 0, 0, 0, 1, 1,
    0, 1, 0, 1, 1, 0, 1, 0, 0, 1, 0, 0, 0, 1, 1, 1, 0, 0, 1, 1,
    1, 0, 0, 1, 1, 1, 1, 1, 1, 1, 1, 1, 0, 0, 0, 0, 1, 0, 0, 1};
constexpr std::array<int, 24> BrowTurns{
    0, 0, 1, -1, 0, -1, 0, -1, 2, -1, 0, -2, 1, 1, 0, 0, -1, -1, 0, 0, 1, 0, -1, 0};

int ForType(const auto& table, int type) {
    return type >= 0 && type < static_cast<int>(table.size()) ? table[type] : 0;
}
constexpr Placement MouthPlacement{0.0f, 0.0f, 35.0f, -1.7017f, 22.2f,
                                   17.3f, 0.157f, 0.118f, 0.0f, 0.0f};
// Moles: across, down and size, for each setting point
constexpr float MoleX0 = -22.2f, MoleX1 = 2.78f;
constexpr float MoleY0 = 52.3f, MoleY1 = -1.69f;
constexpr float MoleSize = 3.08f * 16 / 12; ///< The picture's dot is 12 of its 16 pixels
constexpr float MoleScaleStep = 0.133f;
// Mustaches: two mirrored halves that meet in the middle
constexpr float MustacheY0 = 30.4f, MustacheY1 = -1.667f;
constexpr float MustacheWidth = 16.5f, MustacheHeight = 33.0f; ///< One half
constexpr float MustacheScaleStep = 0.16f;
// Glasses: a picture on a flat shape, from the face line's nose place
constexpr float GlassesY0 = 21.5f, GlassesY1 = -1.503f;
constexpr float GlassesDepth = 2.5f;
constexpr float GlassesScaleStep = 0.15f;
// The darkest a pattern on what goes in the hair gets, of 255
constexpr float ExtraDarkest = 136;
// The nose: from the face line's nose place
constexpr float NoseY0 = 11.8573f;
constexpr float NoseY1 = -1.4735f;
constexpr float NoseDepth = 3.9033f;
constexpr float NoseScale = 1.0832f;
constexpr float NoseScaleStep = 0.1613f;

// The colors before the light falls on them (MiiLight)
constexpr std::array<std::array<std::uint8_t, 3>, 8> HairColors{{{30, 26, 24},
                                                                 {64, 32, 16},
                                                                 {92, 24, 10},
                                                                 {123, 58, 20},
                                                                 {119, 119, 128},
                                                                 {78, 62, 16},
                                                                 {135, 87, 24},
                                                                 {206, 158, 73}}};
constexpr std::array<std::array<std::uint8_t, 3>, 6> SkinColors{{{252, 206, 168},
                                                                 {252, 179, 104},
                                                                 {220, 119, 64},
                                                                 {252, 167, 136},
                                                                 {171, 79, 40},
                                                                 {98, 44, 24}}};
constexpr std::array<std::array<std::uint8_t, 3>, 6> EyeColors{{{0, 0, 0},
                                                                {102, 119, 119},
                                                                {102, 68, 51},
                                                                {102, 102, 51},
                                                                {68, 85, 170},
                                                                {51, 119, 85}}};
// The lower lip, and the upper one, which is darker
constexpr std::array<std::array<std::uint8_t, 3>, 5> LipColors{{{221, 85, 0},
                                                                {238, 17, 0},
                                                                {238, 68, 68},
                                                                {238, 153, 119},
                                                                {136, 85, 68}}};
constexpr std::array<std::array<std::uint8_t, 3>, 5> UpperLipColors{{{136, 51, 17},
                                                                     {119, 17, 17},
                                                                     {136, 34, 34},
                                                                     {221, 119, 85},
                                                                     {68, 34, 17}}};
constexpr std::array<std::array<std::uint8_t, 3>, 6> GlassesColors{{{23, 22, 22},
                                                                    {94, 53, 15},
                                                                    {165, 15, 7},
                                                                    {30, 46, 100},
                                                                    {165, 93, 0},
                                                                    {117, 109, 100}}};
constexpr std::array<std::array<std::uint8_t, 3>, 12> FavoriteColors{{{210, 30, 20},
                                                                      {255, 110, 25},
                                                                      {255, 216, 32},
                                                                      {120, 210, 32},
                                                                      {0, 120, 48},
                                                                      {10, 72, 180},
                                                                      {60, 170, 222},
                                                                      {245, 90, 125},
                                                                      {115, 40, 173},
                                                                      {72, 56, 24},
                                                                      {224, 224, 224},
                                                                      {24, 24, 20}}};

using Rgb = std::array<float, 3>;
constexpr Rgb WrinkleColor{0.55f, 0.42f, 0.35f};

template <std::size_t N>
std::array<std::uint8_t, 3> Pick(const std::array<std::array<std::uint8_t, 3>, N>& colors,
                                 int index) {
    return colors[static_cast<std::size_t>(std::clamp(index, 0, static_cast<int>(N) - 1))];
}

Rgb ToRgb(std::array<std::uint8_t, 3> color) {
    return {color[0] / 255.0f, color[1] / 255.0f, color[2] / 255.0f};
}

/// The face's picture has 16 steps for each color.
Rgb ToPaint(std::array<std::uint8_t, 3> color) {
    const auto step = [](std::uint8_t c) { return std::round(c / 17.0f) / 15; };
    return {step(color[0]), step(color[1]), step(color[2])};
}

/// The colors for a picture's masks: the first, the second, the third, and the rest.
struct Paint {
    Rgb first{}, second{1, 1, 1}, third{}, rest{};
};

/// Puts `picture` on `image` with its middle at (cx, cy) in the face's units.
void Draw(MiiImage& image, const MiiParts::Picture& picture, const Paint& paint, float cx,
          float cy, float width, float height, float degrees, bool mirror) {
    if (picture.used_width <= 0 || picture.used_height <= 0 || width <= 0 || height <= 0) {
        return;
    }
    const float units = FaceSize / image.width;
    const float radians = degrees * 3.14159265f / 180.0f;
    const float c = std::cos(radians);
    const float s = std::sin(radians);
    const float reach = 0.5f * std::sqrt(width * width + height * height);
    const auto column_of = [&](float x) { return (x - FaceLeft) / units; };
    const auto row_of = [&](float y) { return (FaceBottom + FaceSize - y) / units; };
    const int left = std::max(0, static_cast<int>(column_of(cx - reach)));
    const int right = std::min(image.width - 1, static_cast<int>(column_of(cx + reach)) + 1);
    const int top = std::max(0, static_cast<int>(row_of(cy + reach)));
    const int bottom = std::min(image.height - 1, static_cast<int>(row_of(cy - reach)) + 1);
    const auto sample = [&](float u, float v, int channel) {
        // Bilinear, inside the used part only
        const float x = std::clamp(u * picture.used_width - 0.5f, 0.0f,
                                   static_cast<float>(picture.used_width - 1));
        const float y = std::clamp(v * picture.used_height - 0.5f, 0.0f,
                                   static_cast<float>(picture.used_height - 1));
        const int x0 = static_cast<int>(x);
        const int y0 = static_cast<int>(y);
        const int x1 = std::min(x0 + 1, picture.used_width - 1);
        const int y1 = std::min(y0 + 1, picture.used_height - 1);
        const auto at = [&](int px, int py) {
            return picture.pixels[(static_cast<std::size_t>(py) * picture.width + px) *
                                      picture.channels +
                                  channel] /
                   255.0f;
        };
        const float fx = x - x0;
        const float fy = y - y0;
        return (at(x0, y0) * (1 - fx) + at(x1, y0) * fx) * (1 - fy) +
               (at(x0, y1) * (1 - fx) + at(x1, y1) * fx) * fy;
    };
    for (int row = top; row <= bottom; row++) {
        for (int column = left; column <= right; column++) {
            const float dx = FaceLeft + (column + 0.5f) * units - cx;
            const float dy = FaceBottom + FaceSize - (row + 0.5f) * units - cy;
            float u = (c * dx + s * dy) / width + 0.5f;
            const float v = 0.5f - (-s * dx + c * dy) / height;
            if (mirror) {
                u = 1 - u;
            }
            if (u < 0 || u >= 1 || v < 0 || v >= 1) {
                continue;
            }
            Rgb color;
            float alpha;
            if (picture.channels == 4) {
                const float m0 = sample(u, v, 0);
                const float m1 = sample(u, v, 1);
                const float m2 = sample(u, v, 2);
                alpha = sample(u, v, 3);
                const float rest = 1 - std::min(1.0f, m0 + m1 + m2);
                for (int k = 0; k < 3; k++) {
                    color[k] = paint.rest[k] * rest + paint.first[k] * m0 +
                               paint.second[k] * m1 + paint.third[k] * m2;
                }
            } else if (picture.channels == 2) {
                const float light = sample(u, v, 0);
                alpha = sample(u, v, 1);
                for (int k = 0; k < 3; k++) {
                    color[k] = paint.rest[k] * light;
                }
            } else {
                alpha = sample(u, v, 0);
                color = paint.rest;
            }
            if (alpha <= 0) {
                continue;
            }
            std::uint8_t* const out =
                &image.rgba[(static_cast<std::size_t>(row) * image.width + column) * 4];
            const float under = out[3] / 255.0f;
            const float total = alpha + under * (1 - alpha);
            for (int k = 0; k < 3; k++) {
                const float mixed =
                    (color[k] * alpha + out[k] / 255.0f * under * (1 - alpha)) / total;
                out[k] = static_cast<std::uint8_t>(std::clamp(mixed, 0.0f, 1.0f) * 255 + 0.5f);
            }
            out[3] = static_cast<std::uint8_t>(std::clamp(total, 0.0f, 1.0f) * 255 + 0.5f);
        }
    }
}

/// Draws a pair of eyes: the picture is the Mii's right one, on the viewer's left.
void DrawEyes(MiiImage& image, int type, const Paint& paint,
              const Placement& place, int x, int y, int scale, int aspect, int rotate) {
    const auto picture = MiiParts::GetPicture(PictureKind::Eye, type);
    if (!picture) {
        return;
    }
    const float size = 1 + place.scale_step * (scale - 4);
    const float width = place.width * size;
    const float height = place.height * size * (1 + place.aspect_step * (aspect - 3));
    const float degrees =
        place.rotate0 + place.rotate1 * (rotate + ForType(EyeTurns, type));
    // Eyes are placed and turned by their inner edge.
    const float radians = degrees * 3.14159265f / 180.0f;
    const float reach = EyeTurnPoint * width;
    const float cx = place.x0 + place.x1 * x + reach * std::cos(radians);
    const float cy = place.y0 + place.y1 * y + reach * std::sin(radians);
    Draw(image, *picture, paint, cx, cy, width, height, degrees, true);
    Draw(image, *picture, paint, -cx, cy, width, height, -degrees, false);
}

/// The eyebrow picture is the Mii's right one, on the viewer's left. Each is placed and turned by
/// its inner end.
void DrawBrows(MiiImage& image, const MiiLook& look, const Paint& paint) {
    const auto picture = MiiParts::GetPicture(PictureKind::Eyebrow, look.brow_style);
    if (!picture) {
        return;
    }
    const Placement& place = BrowPlacement;
    const float size = 1 + place.scale_step * (look.brow_scale - 4);
    const float width = place.width * size;
    const float height = place.height * size * (1 + place.aspect_step * (look.brow_aspect - 3));
    const float degrees =
        place.rotate0 + place.rotate1 * (look.brow_rotate + ForType(BrowTurns, look.brow_style));
    const float radians = degrees * 3.14159265f / 180.0f;
    const float cx = place.x0 + place.x1 * look.brow_x + 0.5f * width * std::cos(radians);
    const float cy = place.y0 + place.y1 * look.brow_y + 0.5f * width * std::sin(radians);
    Draw(image, *picture, paint, cx, cy, width, height, degrees, true);
    Draw(image, *picture, paint, -cx, cy, width, height, -degrees, false);
}

MiiImage MakeFaceImage(const MiiLook& look) {
    MiiImage image{FaceImageSize, FaceImageSize};
    image.rgba.assign(static_cast<std::size_t>(FaceImageSize) * FaceImageSize * 4, 0);
    const Rgb black{0, 0, 0};
    Paint eye;
    eye.rest = black;
    eye.first = {0, 0.933f, 0.933f}; // Eye shadow
    eye.third = ToPaint(Pick(EyeColors, look.eye_color));
    DrawEyes(image, look.eye_type, eye, EyePlacement, look.eye_x, look.eye_y,
             look.eye_scale, look.eye_aspect, look.eye_rotate);
    // Eyebrows go over the eyes.
    Paint brow;
    brow.rest = ToPaint(Pick(HairColors, look.brow_color));
    DrawBrows(image, look, brow);
    if (const auto mouth = MiiParts::GetPicture(PictureKind::Mouth, look.mouth_type)) {
        Paint lips;
        lips.second = ToPaint(Pick(UpperLipColors, look.mouth_color));
        lips.first = ToPaint(Pick(LipColors, look.mouth_color));
        lips.third = {1, 1, 1};
        lips.rest = black;
        const float size = 1 + MouthPlacement.scale_step * (look.mouth_scale - 4);
        const float aspect = static_cast<float>(look.mouth_aspect - 3);
        Draw(image, *mouth, lips, 0, MouthPlacement.y0 + MouthPlacement.y1 * look.mouth_y,
             MouthPlacement.width * size,
             MouthPlacement.height * size * (1 + MouthPlacement.aspect_step * aspect), 0, false);
    }
    if (look.mustache_type > 0) {
        if (const auto mustache = MiiParts::GetPicture(PictureKind::Mustache, look.mustache_type)) {
            Paint hair;
            hair.rest = ToPaint(Pick(HairColors, look.beard_color));
            const float size = 1 + MustacheScaleStep * (look.mustache_scale - 4);
            const float width = MustacheWidth * size;
            const float height = MustacheHeight * size;
            const float cy = MustacheY0 + MustacheY1 * look.mustache_y;
            // The picture is the viewer's left half; its right edge is the middle.
            Draw(image, *mustache, hair, -width / 2, cy, width, height, 0, false);
            Draw(image, *mustache, hair, width / 2, cy, width, height, 0, true);
        }
    }
    if (look.mole_type > 0) {
        if (const auto mole = MiiParts::GetPicture(PictureKind::Mole, look.mole_type)) {
            Paint dot;
            dot.rest = black;
            const float size = MoleSize * (1 + MoleScaleStep * (look.mole_scale - 4));
            Draw(image, *mole, dot, MoleX0 + MoleX1 * look.mole_x, MoleY0 + MoleY1 * look.mole_y,
                 size, size, 0, false);
        }
    }
    return image;
}

/// The face line's picture: the skin with makeup, wrinkles and a drawn beard over it. It's half the
/// face, the middle at its right edge; the shape mirrors it for the other half.
MiiImage MakeFaceLineImage(const MiiLook& look) {
    const auto pick = [](PictureKind kind, int index) {
        return index > 0 ? MiiParts::GetPicture(kind, index) : std::nullopt;
    };
    const auto makeup = pick(PictureKind::Makeup, look.makeup);
    const auto wrinkles = pick(PictureKind::Wrinkles, look.wrinkles);
    const auto beard = look.beard_type >= 4 ? pick(PictureKind::Beard, look.beard_type - 3)
                                           : std::nullopt;
    constexpr int Width = 32;
    constexpr int Height = 64;
    MiiImage image{Width, Height};
    const auto skin = Pick(SkinColors, look.skin_color);
    image.rgba.resize(static_cast<std::size_t>(Width) * Height * 4);
    for (std::size_t i = 0; i < image.rgba.size(); i += 4) {
        image.rgba[i] = skin[0];
        image.rgba[i + 1] = skin[1];
        image.rgba[i + 2] = skin[2];
        image.rgba[i + 3] = 255;
    }
    const auto over = [&](const std::optional<MiiParts::Picture>& picture, Rgb tint) {
        if (!picture || picture->width != Width || picture->height != Height) {
            return;
        }
        for (int y = 0; y < Height; y++) {
            for (int x = 0; x < Width; x++) {
                const std::size_t at = static_cast<std::size_t>(y) * Width + x;
                const std::uint8_t* const in = &picture->pixels[at * picture->channels];
                const float alpha = in[picture->channels - 1] / 255.0f;
                std::uint8_t* const out = &image.rgba[at * 4];
                for (int k = 0; k < 3; k++) {
                    const float color = picture->channels == 4 ? in[k] / 255.0f : tint[k];
                    out[k] = static_cast<std::uint8_t>(
                        std::clamp(out[k] / 255.0f * (1 - alpha) + color * alpha, 0.0f, 1.0f) *
                            255 +
                        0.5f);
                }
            }
        }
    };
    over(makeup, {});
    over(wrinkles, WrinkleColor);
    over(beard, ToRgb(Pick(HairColors, look.beard_color)));
    return image;
}

Vec3 Add(Vec3 a, Vec3 b) {
    return {a[0] + b[0], a[1] + b[1], a[2] + b[2]};
}

void Move(MiiParts::Shape& shape, Vec3 by, float scale = 1, Vec3 around = {}) {
    for (auto& p : shape.positions) {
        for (int k = 0; k < 3; k++) {
            p[k] = around[k] + (p[k] - around[k]) * scale + by[k];
        }
    }
}

void Mirror(MiiParts::Shape& shape) {
    for (auto& p : shape.positions) {
        p[0] = -p[0];
    }
    for (auto& n : shape.normals) {
        n[0] = -n[0];
    }
    for (std::size_t i = 0; i + 2 < shape.triangles.size(); i += 3) {
        std::swap(shape.triangles[i + 1], shape.triangles[i + 2]);
    }
}

} // namespace

std::optional<MiiHead> BuildMiiHead(const MiiLook& look) {
    if (!MiiParts::Load()) {
        return std::nullopt;
    }
    MiiHead head;
    const auto places = MiiParts::GetFaceLinePlaces(look.face_type);
    const Rgb skin = ToRgb(Pick(SkinColors, look.skin_color));
    const Rgb hair = ToRgb(Pick(HairColors, look.hair_color));
    const auto add = [&](std::optional<MiiParts::Shape> shape, MiiMesh::Look kind, Rgb color,
                         int image = -1) {
        if (shape) {
            head.meshes.push_back({std::move(*shape), kind, color, image});
        }
    };
    head.images.push_back(MakeFaceLineImage(look));
    add(MiiParts::GetShape(ShapeKind::FaceLine, look.face_type), MiiMesh::Look::Solid, skin, 0);

    // Hair and the forehead under it: each style has a second shape for under a hat.
    const int hair_index = look.hair_style * 2;
    for (const ShapeKind kind : {ShapeKind::Hair, ShapeKind::Forehead}) {
        auto shape = MiiParts::GetShape(kind, hair_index);
        if (!shape) {
            continue;
        }
        if (look.hair_flip) {
            Mirror(*shape);
        }
        Move(*shape, places.hair);
        add(std::move(shape), MiiMesh::Look::Solid, kind == ShapeKind::Hair ? hair : skin);
    }
    // Hair ties, ribbons and caps are in the favorite color, some with a pattern.
    if (auto extra = MiiParts::GetShape(ShapeKind::HairExtra, hair_index)) {
        const Rgb color = ToRgb(Pick(FavoriteColors, look.favorite_color));
        int pattern = -1;
        const auto picture = MiiParts::GetPicture(PictureKind::HairExtra, look.hair_style);
        if (picture && picture->channels == 1 && !extra->uvs.empty()) {
            MiiImage image{picture->width, picture->height};
            image.rgba.reserve(picture->pixels.size() * 4);
            for (const std::uint8_t light : picture->pixels) {
                const float shown = std::max<float>(light, ExtraDarkest);
                for (const float c : color) {
                    image.rgba.push_back(static_cast<std::uint8_t>(c * shown + 0.5f));
                }
                image.rgba.push_back(255);
            }
            pattern = static_cast<int>(head.images.size());
            head.images.push_back(std::move(image));
        }
        if (look.hair_flip) {
            Mirror(*extra);
        }
        Move(*extra, places.hair);
        add(std::move(extra), MiiMesh::Look::Solid, color, pattern);
    }

    const float nose_scale = NoseScale * (1 + NoseScaleStep * (look.nose_scale - 4));
    const Vec3 nose_place =
        Add(places.nose, {0, NoseY0 + NoseY1 * look.nose_y, NoseDepth});
    if (auto nose = MiiParts::GetShape(ShapeKind::Nose, look.nose_type)) {
        Move(*nose, nose_place, nose_scale);
        add(std::move(nose), MiiMesh::Look::Solid, skin);
    }

    head.images.push_back(MakeFaceImage(look));
    add(MiiParts::GetShape(ShapeKind::Mask, look.face_type), MiiMesh::Look::Picture, skin,
        static_cast<int>(head.images.size()) - 1);

    if (auto line = MiiParts::GetShape(ShapeKind::NoseLine, look.nose_type)) {
        if (const auto picture = MiiParts::GetPicture(PictureKind::NoseLine, look.nose_type)) {
            MiiImage image{picture->width, picture->height};
            image.rgba.resize(static_cast<std::size_t>(image.width) * image.height * 4, 0);
            for (std::size_t i = 0; i < picture->pixels.size(); i++) {
                image.rgba[i * 4 + 3] = picture->pixels[i];
            }
            head.images.push_back(std::move(image));
            Move(*line, nose_place, nose_scale);
            add(std::move(line), MiiMesh::Look::Picture, {0, 0, 0},
                static_cast<int>(head.images.size()) - 1);
        }
    }
    if (look.beard_type >= 1 && look.beard_type <= 3) {
        if (auto beard = MiiParts::GetShape(ShapeKind::Beard, look.beard_type)) {
            Move(*beard, places.beard);
            add(std::move(beard), MiiMesh::Look::Solid, ToRgb(Pick(HairColors, look.beard_color)));
        }
    }

    if (look.glasses_type > 0) {
        auto glasses = MiiParts::GetShape(ShapeKind::Glasses, 0);
        const auto picture = MiiParts::GetPicture(PictureKind::Glasses, look.glasses_type);
        if (glasses && picture && picture->channels == 2) {
            const auto color = ToRgb(Pick(GlassesColors, look.glasses_color));
            MiiImage image{picture->width, picture->height};
            image.rgba.resize(static_cast<std::size_t>(image.width) * image.height * 4);
            for (std::size_t i = 0; i < picture->pixels.size() / 2; i++) {
                const float light = picture->pixels[i * 2] / 255.0f;
                for (int k = 0; k < 3; k++) {
                    image.rgba[i * 4 + k] = static_cast<std::uint8_t>(color[k] * light * 255 + 0.5f);
                }
                image.rgba[i * 4 + 3] = picture->pixels[i * 2 + 1];
            }
            head.images.push_back(std::move(image));
            const float scale = 1 + GlassesScaleStep * (look.glasses_scale - 4);
            Move(*glasses,
                 Add(places.nose, {0, GlassesY0 + GlassesY1 * look.glasses_y, GlassesDepth}),
                 scale);
            // The picture is the left half, mirrored for the right.
            add(std::move(glasses), MiiMesh::Look::Picture, color,
                static_cast<int>(head.images.size()) - 1);
        }
    }
    return head;
}

std::array<std::uint8_t, 3> MiiHairColor(int index) {
    return Pick(HairColors, index);
}
std::array<std::uint8_t, 3> MiiSkinColor(int index) {
    return Pick(SkinColors, index);
}
std::array<std::uint8_t, 3> MiiEyeColor(int index) {
    return Pick(EyeColors, index);
}
std::array<std::uint8_t, 3> MiiLipColor(int index) {
    return Pick(LipColors, index);
}
std::array<std::uint8_t, 3> MiiGlassesColor(int index) {
    return Pick(GlassesColors, index);
}
std::array<std::uint8_t, 3> MiiFavoriteColor(int index) {
    return Pick(FavoriteColors, index);
}

} // namespace Honeybee
