// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include <algorithm>
#include <cmath>
#include <numbers>
#include "honeybee/mii_figure.h"

namespace Honeybee {

namespace {

constexpr float Pi = std::numbers::pi_v<float>;
constexpr int Sides = 24;
constexpr float BodyDepth = -4; ///< Where the middle of the body is, front to back
constexpr MiiPoint Shoulder{11.5f, -9, BodyDepth};
constexpr float ArmRadius = 4;
constexpr float HandRadius = 5.8f;
constexpr float HemHeight = -44.5f;
constexpr float LegsX = 6.9f;
constexpr float AnkleHeight = -78;

MiiPoint operator+(MiiPoint a, MiiPoint b) {
    return {a[0] + b[0], a[1] + b[1], a[2] + b[2]};
}
MiiPoint operator-(MiiPoint a, MiiPoint b) {
    return {a[0] - b[0], a[1] - b[1], a[2] - b[2]};
}
MiiPoint operator*(MiiPoint a, float by) {
    return {a[0] * by, a[1] * by, a[2] * by};
}
MiiPoint Between(MiiPoint a, MiiPoint b, float part) {
    return a + (b - a) * part;
}
MiiPoint Cross(MiiPoint a, MiiPoint b) {
    return {a[1] * b[2] - a[2] * b[1], a[2] * b[0] - a[0] * b[2], a[0] * b[1] - a[1] * b[0]};
}
float Length(MiiPoint a) {
    return std::hypot(a[0], a[1], a[2]);
}
MiiPoint Unit(MiiPoint a) {
    const float length = Length(a);
    return length > 0 ? a * (1 / length) : a;
}

/// Adds a skin around rings of points. Each ring has `Sides` of them.
void AddSkin(MiiBodyPart& part, int rings) {
    const auto first = static_cast<int>(part.positions.size()) - rings * Sides;
    for (int ring = 0; ring + 1 < rings; ++ring) {
        for (int side = 0; side < Sides; ++side) {
            const int a = first + ring * Sides + side;
            const int b = first + ring * Sides + (side + 1) % Sides;
            for (const int corner : {a, b, a + Sides, b, b + Sides, a + Sides}) {
                part.triangles.push_back(static_cast<std::uint16_t>(corner));
            }
        }
    }
}

struct Ring {
    MiiPoint middle;
    float wide;
    float deep;
};

/// Something upright: level rings around their middles
void AddUpright(MiiBodyPart& part, const std::vector<Ring>& rings) {
    for (const Ring& ring : rings) {
        for (int side = 0; side < Sides; ++side) {
            const float turn = 2 * Pi * side / Sides;
            part.positions.push_back(ring.middle + MiiPoint{ring.wide * std::cos(turn), 0,
                                                            ring.deep * std::sin(turn)});
        }
    }
    AddSkin(part, static_cast<int>(rings.size()));
}

void AddBall(MiiBodyPart& part, MiiPoint middle, MiiPoint radius) {
    constexpr int Rings = 11;
    std::vector<Ring> rings;
    for (int i = 0; i < Rings; ++i) {
        const float turn = Pi * i / (Rings - 1);
        rings.push_back({middle + MiiPoint{0, radius[1] * std::cos(turn), 0},
                         radius[0] * std::sin(turn), radius[2] * std::sin(turn)});
    }
    AddUpright(part, rings);
}

/// An arm that bends softly at the elbow
void AddArm(MiiBodyPart& part, MiiPoint shoulder, MiiPoint elbow, MiiPoint hand) {
    std::vector<MiiPoint> path;
    const MiiPoint before = Between(shoulder, elbow, 0.45f);
    const MiiPoint after = Between(elbow, hand, 0.55f);
    path.push_back(shoulder);
    constexpr int Steps = 10;
    for (int i = 0; i <= Steps; ++i) {
        const float at = static_cast<float>(i) / Steps;
        path.push_back(Between(Between(before, elbow, at), Between(elbow, after, at), at));
    }
    path.push_back(hand);
    // Each ring's directions follow from the ring before, so the skin doesn't twist.
    MiiPoint side = Cross(Unit(path[1] - path[0]), {0, 0, 1});
    side = Length(side) > 0.01f ? Unit(side) : MiiPoint{1, 0, 0};
    for (std::size_t i = 0; i < path.size(); ++i) {
        const MiiPoint along =
            Unit(path[std::min(i + 1, path.size() - 1)] - path[i == 0 ? 0 : i - 1]);
        const MiiPoint other = Unit(Cross(along, side));
        side = Unit(Cross(other, along));
        for (int k = 0; k < Sides; ++k) {
            const float turn = 2 * Pi * k / Sides;
            part.positions.push_back(path[i] + side * (ArmRadius * std::cos(turn)) +
                                     other * (ArmRadius * std::sin(turn)));
        }
    }
    AddSkin(part, static_cast<int>(path.size()));
    AddBall(part, shoulder, {ArmRadius, ArmRadius, ArmRadius});
    AddBall(part, hand, {HandRadius, HandRadius, HandRadius});
}

/// From 0 to 127, with 64 in the middle
float Choice(int value, float least, float middle, float most) {
    const float at = static_cast<float>(std::clamp(value, 0, 127));
    return at < 64 ? least + (middle - least) * at / 64 : middle + (most - middle) * (at - 64) / 63;
}

MiiPoint Mirrored(MiiPoint point) {
    return {-point[0], point[1], point[2]};
}

} // Anonymous namespace

MiiMotion MotionOf(MiiMood mood, double time) {
    const auto wave = [time](double seconds, double shift = 0) {
        return static_cast<float>(std::sin((time / seconds + shift) * 2 * std::numbers::pi));
    };
    MiiMotion motion;
    motion.breath = 0.5f + 0.5f * wave(3.2);
    motion.rise = 0.5f * wave(3.2);
    switch (mood) {
    case MiiMood::Calm: {
        const float sway = wave(3.2, -0.1);
        motion.arms[0] = {{-21, -24 + sway * 0.4f, -4}, {-31.5f + sway, -38.5f + sway * 0.7f, -3}};
        motion.arms[1] = {Mirrored(motion.arms[0].elbow), Mirrored(motion.arms[0].hand)};
        motion.head = {0.02f * wave(3.2, 0.1), 0.05f * wave(7.4), 0.035f * wave(6.4)};
        break;
    }
    case MiiMood::Thinking: {
        // One arm lies across the body and holds the other, whose hand is at the chin.
        const float tap = 0.6f * std::max(wave(1.6), 0.0f);
        motion.arms[0] = {{-17, -27, 7}, {7, -26, 17}};
        motion.arms[1] = {{14, -25, 15}, {6.5f, -4.5f + tap, 23}};
        motion.head = {-0.04f + 0.02f * wave(3.2), 0.1f + 0.05f * wave(5.2),
                       -0.11f + 0.03f * wave(4.1)};
        break;
    }
    case MiiMood::Happy: {
        // One arm goes up and waves, with a few hops.
        const float hop = std::abs(wave(0.9));
        const float left = std::max(0.0f, 1 - static_cast<float>(time) / 1.8f);
        motion.jump = 9 * hop * left;
        const float swing = wave(0.6);
        motion.arms[0] = {{-19, -21, -2}, {-27, -31 + 3 * hop * left, 4}};
        motion.arms[1] = {{25, -2, 0}, {36 + 3 * swing, 21 + std::abs(swing), 5}};
        motion.head = {-0.05f, 0.04f * swing, 0.06f + 0.03f * swing};
        break;
    }
    }
    return motion;
}

MiiMotion Blend(const MiiMotion& from, const MiiMotion& to, float part) {
    MiiMotion result;
    for (std::size_t i = 0; i < 2; ++i) {
        result.arms[i] = {Between(from.arms[i].elbow, to.arms[i].elbow, part),
                          Between(from.arms[i].hand, to.arms[i].hand, part)};
    }
    result.head = Between(from.head, to.head, part);
    result.rise = std::lerp(from.rise, to.rise, part);
    result.jump = std::lerp(from.jump, to.jump, part);
    result.breath = std::lerp(from.breath, to.breath, part);
    return result;
}

std::vector<MiiBodyPart> BuildMiiBody(const MiiLook& look, const MiiMotion& motion) {
    using Kind = MiiBodyPart::Kind;
    const float tall = Choice(look.height, 0.74f, 1, 1.18f);
    const float wide = Choice(look.width, 0.8f, 1, 1.32f);
    const float flare = look.gender == 1 ? 1.0f : 0.35f;
    const float chest = 1 + 0.025f * motion.breath;

    MiiBodyPart shirt{Kind::Shirt};
    const auto ring = [&](float y, float width, float extra) {
        const float across = (width + extra * flare) * wide * chest;
        // The top stays in the head's neck, whatever the height.
        const float height = (y > 0 ? y : y * tall) + motion.rise * (1 - y / HemHeight);
        return Ring{{0, height, BodyDepth}, across, across * 0.78f};
    };
    AddUpright(shirt, {ring(5, 0, 0), ring(5, 8, 0), ring(1, 8.6f, 0), ring(-1.5f, 10.4f, 0),
                       ring(-5, 12.6f, 0), ring(-10, 13.4f, 0), ring(-21, 13.4f, 0),
                       ring(-29, 13.8f, 0.9f), ring(-37, 14.3f, 2.7f), ring(HemHeight, 14.7f, 4.3f),
                       ring(HemHeight, 0, 0)});

    std::vector<MiiBodyPart> parts;
    parts.push_back(std::move(shirt));
    for (std::size_t i = 0; i < 2; ++i) {
        const float to_side = i == 0 ? -1.0f : 1.0f;
        const auto place = [&](MiiPoint point) {
            const float height = point[1] < 0 ? point[1] * tall : point[1];
            return MiiPoint{point[0] + to_side * Shoulder[0] * (wide - 1), height + motion.rise,
                            point[2] + std::max(point[2], 0.0f) * 0.6f * (wide - 1)};
        };
        MiiBodyPart arm{Kind::Arm};
        AddArm(arm, place({to_side * Shoulder[0], Shoulder[1], Shoulder[2]}),
               place(motion.arms[i].elbow), place(motion.arms[i].hand));
        parts.push_back(std::move(arm));
    }
    MiiBodyPart legs{Kind::Legs};
    for (const float to_side : {-1.0f, 1.0f}) {
        const float x = to_side * LegsX * (0.35f + 0.65f * wide);
        const float thick = 0.4f + 0.6f * wide;
        AddUpright(legs, {{{x, -36 * tall, BodyDepth}, 5.5f * thick, 5.5f * thick},
                          {{x, HemHeight * tall, BodyDepth}, 5.4f * thick, 5.4f * thick},
                          {{x, AnkleHeight * tall, BodyDepth}, 4.6f * thick, 4.6f * thick},
                          {{x, (AnkleHeight - 3) * tall, BodyDepth}, 4.6f * thick, 4.6f * thick}});
        AddBall(legs, {x + to_side * 0.2f, AnkleHeight * tall - 3.2f, BodyDepth + 3},
                {5.4f * thick, 4.9f, 8.4f});
    }
    parts.push_back(std::move(legs));
    for (MiiBodyPart& part : parts) {
        for (MiiPoint& point : part.positions) {
            point[1] += motion.jump;
        }
    }
    return parts;
}

} // namespace Honeybee
