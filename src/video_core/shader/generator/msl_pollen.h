// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#pragma once

#include <array>
#include <optional>
#include <string>
#include <string_view>
#include <vector>
#include "video_core/shader/generator/msl_shader_gen.h"

/**
 * Pollen: small shaders made ahead of time that between them do all the PICA's color stages can.
 * What makes them different from each other is only what each step reads. All the rest is numbers
 * (UberStage, WideSlot). No step asks for its settings, or reads or works out anything a draw has
 * no use for.
 */
namespace Pica::Shader::Generator::MSL::Pollen {

/// What a step can read, in the order the shaders have them
enum Source : u32 {
    VertexColor,
    DiffuseLight,
    SpecularLight,
    Texture0,
    Texture1,
    Texture2,
    ProceduralTexture,
    Buffer,   ///< What an earlier step saved
    Previous, ///< What the step before hands on
    NumSources,
};

struct Step {
    u32 sources = 0; ///< A bit for each
    /**
     * Not a sum of up to three sources and their products, but limit(u) * v + w, with u, v and w
     * sums of any parts of its sources. That can be every operation there is.
     */
    bool wide = false;
    /// For a wide one: how often it reads each source. Only parts that differ need another time.
    std::array<u8, NumSources> slots{};

    /// How often it has to read a source for what another step does
    u32 Slots(u32 source) const {
        return wide ? slots[source] : sources >> source & 1;
    }

    auto operator<=>(const Step&) const = default;
};

struct Mini {
    u32 count = 0;
    /// Steps read what was in the buffer before the last one saved, as the PICA's stages do.
    /// Otherwise the steps are in an order where that doesn't matter.
    bool delayed = false;
    std::array<Step, 6> steps{};

    auto operator<=>(const Mini&) const = default;

    /// All that its steps read
    u32 Sources() const;
    /// Whether this one can draw whatever other can
    bool Covers(const Mini& other) const;
    /// Like "V0_P". Wide steps have an x first.
    std::string Name() const;
};

/// The one that does just what a configuration's color stages come to. There is one for all.
Mini Find(const GLSL::UberFSConfigData& config);

/// A source as a wide step reads it, WideSlot in the shaders
struct WideSlot {
    std::array<f32, 4> color_part; ///< How much of each of its parts all three colors get
    std::array<f32, 4> alpha_part;
    std::array<f32, 4> uv; ///< How much of that u's color and alpha get, then v's
    std::array<f32, 4> w;  ///< The same for w, then how much of its own three the colors get
};
static_assert(sizeof(WideSlot) == 64);

struct StepNumbers {
    std::array<UberStage, 6> stages{};
    std::vector<WideSlot> slots; ///< Those of all wide steps, one after another
};

/// The numbers for a draw. Nothing if the mini shader doesn't cover the configuration.
std::optional<StepNumbers> Numbers(const Mini& mini, const GLSL::UberFSConfigData& config,
                                   const FSUniformData& fs);

/// A configuration without what makes no difference: lights that no color stage reads. For draws
/// without a color target, only what decides whether a pixel is drawn is left.
GLSL::UberFSConfigData Needed(const GLSL::UberFSConfigData& config, bool has_color);

/// Everything about a shader besides its color stages: what there is before and after them
struct Finish {
    /// Without lights, fog or anything rare: a textured layer (IsSimpleLayer)
    bool simple = false;
    bool opaque = false;     ///< No alpha test, scissor or blending
    bool lit = false;
    u32 light_tier = 0;      ///< If lit, LightsTier
    bool everything = false; ///< Shadow cubes, procedural textures, gas
    bool depth_output = false;
    bool self_blend = false;
    bool shadow = false; ///< Draws into a shadow map

    auto operator<=>(const Finish&) const = default;

    /// The stencil test keeps the shader from running. For the others, it comes after them.
    bool TestsFirst() const {
        return opaque && !depth_output && !everything;
    }

    std::string Name() const;
};

/// @param reads_color It has to blend by itself, with the color that's there already.
/// @param has_depth There's a depth buffer.
Finish FindFinish(const GLSL::UberFSConfigData& config, const Profile& profile, bool reads_color,
                  bool has_depth);

/// One library with all of these shaders for a finish, each a function with its name
/// @param light_blocks Lit ones call a block for their lights, from a table with all of them
///                     (Binding::LightBlocks, in the order of LightKinds), instead of having the
///                     lighting in them.
std::string Generate(const Profile& profile, const Finish& finish, const std::vector<Mini>& minis,
                     bool light_blocks = false);

/// Blocks are a few steps each, finished on their own. A shader that calls them one after another
/// (GenerateCaller) can draw whatever no ready mini shader fits. First come the small ones, each a
/// single step: all that there can be. Then the big ones, runs of steps that often go together.
const std::vector<Mini>& Blocks();
constexpr u32 NumSmallBlocks = 4640;
constexpr u32 MostBlockSteps = 4;
std::string BlockName(const Mini& block);

/// Which blocks a mini shader comes to, as the shaders have it
struct BlockCalls {
    struct Call {
        u32 block = 0; ///< Its place in Blocks
        u32 stage = 0; ///< Where its numbers start
        u32 slot = 0;  ///< The same for its wide steps
        u32 unused = 0;
    };
    u32 count = 0;
    std::array<u32, 3> unused{};
    std::array<Call, 6> calls{};
};
/// The biggest block that fits, as long as one does, then small ones for the rest. No calls if its
/// steps can't be split.
BlockCalls Split(const Mini& mini);

/**
 * What makes a pixel take long, each as a share of what it takes with an ubershader. Every device
 * measures its own (CostDraws, CostsFrom). These are for the time before that.
 */
struct Costs {
    double base = 0.0;
    double work = 0.022;      ///< For each bit of work: steps, what they read, textures
    double wide_read = 0.022; ///< What a wide step's reads take on top of that
    std::array<double, 4> lights{0.528, 0.176, 0.264, 0.352}; ///< By LightsTier
    double call = 0.4; ///< Each block that's called
    /// What a shader takes longer just because it calls some: without lights, then by LightsTier
    std::array<double, 5> kept{0.0, 2.4, 0.4, 0.4, 0.4};
    /// The part of its time that a pixel still takes where a shader leaves it out by itself,
    /// in blocks that are 2, 4 and 8 pixels wide
    std::array<double, 3> left_out{1.0, 0.5, 0.25};

    static constexpr std::size_t NumValues = 16;
    std::array<double, NumValues> Values() const;
    static Costs FromValues(const std::array<double, NumValues>& values);
};

/// What those calls add to a pixel's time with a ready mini shader (PixelShare)
double CallsShare(const BlockCalls& calls, const Finish& finish, const Costs& costs);

/// One library with some of the blocks, each a function with its name. They can be called through
/// a table, or joined to one function (WireBlocks).
std::string GenerateBlocks(const Profile& profile, const std::vector<Mini>& blocks);
/// All of them come in this many libraries. Block n is in library n % NumBlockParts.
constexpr u32 NumBlockParts = 8;
std::vector<Mini> BlocksOfPart(u32 part);
/// Different whenever that library is, but much quicker to write
std::string BlocksKey(const Profile& profile, u32 part);
/// The shader that calls them, fs_uber in its library. For the finishes in Frames.
std::string GenerateCaller(const Profile& profile, const Finish& finish);

/// A mini shader made of ready-made pieces: what each piece's result goes into. Metal joins them
/// into one function, in which nothing is left of the calls.
struct Wiring {
    /// What it's given, in the order of LinkedSteps' arguments. Numbers from NumInputs on are
    /// nodes.
    enum Input : u32 {
        Zero,
        FirstBuffer,
        FirstSource, ///< VertexColor to ProceduralTexture
        Stages = FirstSource + Buffer,
        Slots,
        NumInputs,
    };
    struct Node {
        std::string piece; ///< Its function in GeneratePieces' library or one of the blocks'
        std::vector<u32> inputs;
    };
    std::vector<Node> nodes; ///< Each after those it needs. The last one's result is the color.
};

Wiring Wire(const Mini& mini);
/// The same from the blocks that Split gives, big ones as long as one fits, then small ones.
/// Nothing if its steps can't be split.
std::optional<Wiring> WireBlocks(const Mini& mini);

/// One library with every piece there is
std::string GeneratePieces(const Profile& profile);

/// A mini shader that comes finished with the app
struct ReadyMini {
    Mini mini;
    u32 finish = 0;        ///< Its place in ReadyFinishes
    bool color = true;     ///< There's one for draws with a color target,
    bool no_color = false; ///< and for those without.
};

/// The finishes those have, the ones that ask for the least first
const std::vector<Finish>& ReadyFinishes();
/**
 * Mini shaders to have from the start. Most have only what the steps they're for need. For steps
 * that none of those fits, each finish has some that can do more, up to everything there is.
 */
const std::vector<ReadyMini>& ReadyMinis();
/// One library with all of a finish's, each a function with its name
std::string GenerateReady(const Profile& profile, u32 finish);
/// Different whenever that library is, but much quicker to write
std::string ReadyKey(const Profile& profile, u32 finish);
/// The place in ReadyMinis of the one that can draw a configuration with the least work
std::optional<u32> FindReady(const Mini& mini, const Finish& finish, bool has_color);

/// Whether that one does no more than the configuration needs
bool Fits(u32 ready, const Mini& mini, const Finish& finish);

/// What a pixel takes with one, as a share of what it takes with an ubershader
double PixelShare(const Mini& mini, const Finish& finish, const Costs& costs);

/// What to draw to find out about the costs, each with a ready mini shader and with called blocks
struct CostDraw {
    GLSL::UberFSConfigData config{};
    Mini mini{};
    Finish finish{};
    u32 ready = 0; ///< The place in ReadyMinis of the one that draws it, which may do more
    u32 frame = 0; ///< Its place in Frames
    BlockCalls calls{};
};
/// Settings for all of them
FSUniformData CostSettings();
/// Nothing if there's no ready mini shader or no block for one
std::optional<std::vector<CostDraw>> CostDraws(const Profile& profile);
/// One that leaves out pixels by itself: a lit one with an alpha test that all of them pass
std::optional<CostDraw> LeftOutDraw(const Profile& profile);
struct CostTimes {
    double ready = 0.0;
    double called = 0.0;
};
/// @param uber The time with an ubershader
/// @param times For each of CostDraws, in the same unit
/// Nothing if they make no sense
std::optional<Costs> CostsFrom(const std::vector<CostDraw>& draws, double uber,
                               const std::vector<CostTimes>& times);

/// The finishes there are whole shaders for, that only miss their color stages and lights
const std::vector<Finish>& Frames();
/// The place in Frames of the one for a finish. Nothing if it blends by itself.
std::optional<u32> FindFrame(const Finish& finish);
/// That shader, fs_uber in its library. It calls two functions that have to be linked to it.
std::string GenerateFrame(const Profile& profile, const Finish& finish);
/// Their names as the compiler writes them
constexpr const char* LinkedSteps =
    "_Z12linked_stepsDv4_fS_S_S_S_S_S_S_S_PU11MTLconstantK9UberStagePU11MTLconstantK8WideSlot";
constexpr const char* LinkedLights =
    "_Z13linked_lightsDv3_fS_S_S_PU11MTLconstantK8UberDrawPU11MTLconstantK7UberCfg"
    "PU11MTLconstantK6FSDataPU9MTLdeviceKDv2_f";

/// What makes a block for lights different from the others: the tables any of its lights reads
enum LightPart : u32 {
    LightDistance = 1 << 0,
    LightSpot = 1 << 1,
    LightFresnel = 1 << 2,
    LightSpecular = 1 << 3, ///< Those after it are only there with it.
    LightD0 = 1 << 4,
    LightD1 = 1 << 5,
    LightRed = 1 << 6,    ///< One reflection table for all three colors
    LightColors = 1 << 7, ///< One for each; asks which ones there are
    /// Alone: asks for everything. For tables read by something they usually aren't.
    LightAsks = 1 << 8,
    LightGeometry = 1 << 9, ///< With LightSpecular: a light's geometry factors
};

/// All the kinds there can be, each a sum of LightParts
const std::vector<u32>& LightKinds();

/// The place in LightKinds of the one a draw needs
/// @param config The configuration as PrepareUberDraw leaves it. The shaders have the place in its
///               light[3][3].
u32 FindLights(const GLSL::UberFSConfigData& config, const UberDraw& draw);

/// One library with a block for each of these kinds, each a function with its name
/// @param pieces To be linked to a frame, instead of called through a table
std::string GenerateLights(const Profile& profile, const std::vector<u32>& kinds,
                           bool pieces = false);

std::string LightName(u32 kind);

/// The code of a mini shader's steps, from previous, buffer_color and its sources by their names
/// @param keeps_buffer Whether more steps come after them, which can read the buffer.
std::string StepsCode(const Mini& mini, std::string_view stages, bool keeps_buffer = false);

} // namespace Pica::Shader::Generator::MSL::Pollen
