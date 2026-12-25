// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#pragma once

#include <array>
#include <cstdint>
#include <vector>
#include "honeybee/mii_head.h"

// A Mii from head to toe. The head is made of the player's Mii data; the body is Honeybee's own,
// and is put together anew for every picture so that it can move. Lengths are the head's: the
// chin is at the height 0 and the top of the hair around 70.
namespace Honeybee {

using MiiPoint = std::array<float, 3>;

enum class MiiMood { Calm, Thinking, Happy };

/// Where everything is at one moment. The first arm is the viewer's left one.
struct MiiMotion {
    struct Arm {
        MiiPoint elbow;
        MiiPoint hand;
    };
    std::array<Arm, 2> arms;
    MiiPoint head{};     ///< Turns in radians: up and down, to the sides, tilted
    float rise = 0;      ///< How far the body and head are above where they stand
    float jump = 0;      ///< How far everything is above the ground
    float breath = 0;    ///< 0 to 1
};

/// `time` is in seconds since the mood began.
MiiMotion MotionOf(MiiMood mood, double time);
/// From one to the other, 0 to 1
MiiMotion Blend(const MiiMotion& from, const MiiMotion& to, float part);

struct MiiBodyPart {
    enum class Kind { Shirt, Arm, Legs };
    Kind kind;
    std::vector<MiiPoint> positions;
    std::vector<std::uint16_t> triangles;
};

/// The motion's arms are where a Mii of medium height and build has them.
std::vector<MiiBodyPart> BuildMiiBody(const MiiLook& look, const MiiMotion& motion);
/// The point the head turns around
constexpr MiiPoint MiiNeck{0, 4, -4};
/// Where the middle of the body is, front to back
constexpr float MiiBodyDepth = -4;

constexpr std::array<float, 3> MiiLegsColor{0x3c / 255.0f, 0x3d / 255.0f, 0x43 / 255.0f};

} // namespace Honeybee
