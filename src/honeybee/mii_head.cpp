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
constexpr Placement EyePlacement{5.0334f, 1.3347f, 53.7452f, -1.5677f, 18.4451f,
                                 15.7981f, 0.1707f, 0.1051f, -3.9188f, 0.3929f};
constexpr Placement BrowPlacement{6.4f, 1.4f, 57.0f, -1.57f, 14.0f, 7.0f, 0.1f, 0.1f, 0.0f, 5.0f};
constexpr Placement MouthPlacement{0.0f, 0.0f, 38.3443f, -1.632f, 22.725f,
                                   17.5209f, 0.1584f, 0.0341f, 0.0f, 0.0f};
constexpr float MouthWidthAspect = 0.0066f;
// The nose: from the face line's nose place
constexpr float NoseY0 = 11.8573f;
constexpr float NoseY1 = -1.4735f;
constexpr float NoseDepth = 3.9033f;
constexpr float NoseScale = 1.0832f;
constexpr float NoseScaleStep = 0.1613f;

constexpr std::array<std::array<std::uint8_t, 3>, 8> HairColors{{{49, 38, 34},
                                                                 {78, 43, 28},
                                                                 {103, 37, 24},
                                                                 {130, 64, 31},
                                                                 {127, 119, 126},
                                                                 {90, 67, 28},
                                                                 {140, 90, 34},
                                                                 {207, 157, 76}}};
constexpr std::array<std::array<std::uint8_t, 3>, 6> SkinColors{{{252, 208, 172},
                                                                 {252, 182, 109},
                                                                 {221, 123, 70},
                                                                 {252, 170, 141},
                                                                 {174, 85, 46},
                                                                 {103, 50, 31}}};
constexpr std::array<std::array<std::uint8_t, 3>, 6> EyeColors{{{49, 49, 48},
                                                                {139, 140, 135},
                                                                {132, 96, 83},
                                                                {130, 126, 86},
                                                                {109, 117, 173},
                                                                {95, 139, 114}}};
constexpr std::array<std::array<std::uint8_t, 3>, 5> LipColors{
    {{216, 82, 8}, {240, 12, 8}, {245, 72, 72}, {240, 154, 116}, {140, 80, 64}}};
constexpr std::array<std::array<std::uint8_t, 3>, 6> GlassesColors{
    {{20, 20, 20}, {128, 88, 50}, {160, 40, 40}, {66, 81, 134}, {200, 140, 40}, {150, 142, 134}}};

template <std::size_t N>
std::array<std::uint8_t, 3> Pick(const std::array<std::array<std::uint8_t, 3>, N>& colors,
                                 int index) {
    return colors[static_cast<std::size_t>(std::clamp(index, 0, static_cast<int>(N) - 1))];
}

using Rgb = std::array<float, 3>;

Rgb ToRgb(std::array<std::uint8_t, 3> color) {
    return {color[0] / 255.0f, color[1] / 255.0f, color[2] / 255.0f};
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

/// Draws a pair of parts (eyes, eyebrows): the picture is the Mii's left one, on the viewer's
/// right.
void DrawPair(MiiImage& image, PictureKind kind, int type, const Paint& paint,
              const Placement& place, int x, int y, int scale, int aspect, int rotate) {
    const auto picture = MiiParts::GetPicture(kind, type);
    if (!picture) {
        return;
    }
    const float size = 1 + place.scale_step * (scale - 4);
    const float width = place.width * size;
    const float height = place.height * size * (1 + place.aspect_step * (aspect - 3));
    const float cx = place.x0 + place.x1 * x;
    const float cy = place.y0 + place.y1 * y;
    const float degrees = place.rotate0 + place.rotate1 * rotate;
    Draw(image, *picture, paint, cx, cy, width, height, degrees, false);
    Draw(image, *picture, paint, -cx, cy, width, height, -degrees, true);
}

MiiImage MakeFaceImage(const MiiLook& look) {
    MiiImage image{FaceImageSize, FaceImageSize};
    image.rgba.assign(static_cast<std::size_t>(FaceImageSize) * FaceImageSize * 4, 0);
    const Rgb black{0, 0, 0};
    Paint brow;
    brow.rest = ToRgb(Pick(HairColors, look.brow_color));
    DrawPair(image, PictureKind::Eyebrow, look.brow_style, brow, BrowPlacement, look.brow_x,
             look.brow_y, look.brow_scale, look.brow_aspect, look.brow_rotate);
    Paint eye;
    eye.rest = black;
    eye.third = ToRgb(Pick(EyeColors, look.eye_color));
    DrawPair(image, PictureKind::Eye, look.eye_type, eye, EyePlacement, look.eye_x, look.eye_y,
             look.eye_scale, look.eye_aspect, look.eye_rotate);
    if (const auto mouth = MiiParts::GetPicture(PictureKind::Mouth, look.mouth_type)) {
        Paint lips;
        lips.first = lips.third = ToRgb(Pick(LipColors, look.mouth_color));
        lips.rest = black;
        const float size = 1 + MouthPlacement.scale_step * (look.mouth_scale - 4);
        const float aspect = static_cast<float>(look.mouth_aspect - 3);
        Draw(image, *mouth, lips, 0, MouthPlacement.y0 + MouthPlacement.y1 * look.mouth_y,
             MouthPlacement.width * size * (1 + MouthWidthAspect * aspect),
             MouthPlacement.height * size * (1 + MouthPlacement.aspect_step * aspect), 0, false);
    }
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
    add(MiiParts::GetShape(ShapeKind::FaceLine, look.face_type), MiiMesh::Look::Skin, skin);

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
        add(std::move(shape), kind == ShapeKind::Hair ? MiiMesh::Look::Hair : MiiMesh::Look::Skin,
            kind == ShapeKind::Hair ? hair : skin);
    }

    const float nose_scale = NoseScale * (1 + NoseScaleStep * (look.nose_scale - 4));
    const Vec3 nose_place =
        Add(places.nose, {0, NoseY0 + NoseY1 * look.nose_y, NoseDepth});
    if (auto nose = MiiParts::GetShape(ShapeKind::Nose, look.nose_type)) {
        Move(*nose, nose_place, nose_scale);
        add(std::move(nose), MiiMesh::Look::Skin, skin);
    }

    head.images.push_back(MakeFaceImage(look));
    add(MiiParts::GetShape(ShapeKind::Mask, look.face_type), MiiMesh::Look::Picture, skin, 0);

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

} // namespace Honeybee
