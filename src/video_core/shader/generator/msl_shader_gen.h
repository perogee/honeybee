// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#pragma once

#include <array>
#include <optional>
#include <string>
#include <vector>
#include "video_core/shader/generator/glsl_fs_uber_shader_gen.h"
#include "video_core/shader/generator/pica_fs_config.h"
#include "video_core/shader/generator/shader_uniforms.h"

/**
 * Metal Shading Language for the native Metal renderer: the same math as the GLSL generator
 * (glsl_fs_shader_gen.cpp), written for Metal.
 */
namespace Pica {
struct ShaderSetup;
}

namespace Pica::Shader::Generator {
struct PicaVSConfig;
struct ExtraVSConfig;
} // namespace Pica::Shader::Generator

namespace Pica::Shader::Generator::MSL {

/// Which layers an ubershader is for, see GetLayer
enum class LayerKind {
    Any,
    Plain,
    Shape,
    Pollen, ///< Its color stages are put in later, see Pollen::Generate
};

struct Layer {
    LayerKind kind = LayerKind::Any;
    u32 shape = 0;      ///< With LayerKind::Shape
    bool opaque = true; ///< No alpha or scissor test
    bool plain = false; ///< Fits the ubershader for plain layers too
    /// With LayerKind::Pollen: no fog, and texture 0 is a usual one without a border color
    bool simple = true;
};

/// Where the shaders find their resources.
namespace Binding {
// Vertex buffers (vertex stage): the uniforms at 0, vertex data from VertexBuffers on.
constexpr unsigned VSUniforms = 0;
constexpr unsigned VSPicaUniforms = 1; ///< The PICA program's uniforms (VSPicaUniformData)
constexpr unsigned VSInterpData = 2;   ///< The vertex interpreter's GLSL::VSInterpreterData
constexpr unsigned VertexData = 3;     ///< The vertex buffer, for the interpreter to read
constexpr unsigned VertexBuffers = 16;
// Fragment buffers
constexpr unsigned FSUniforms = 0;
constexpr unsigned LutLF = 1;
constexpr unsigned LutRG = 2;
constexpr unsigned LutRGBA = 3;
constexpr unsigned UberConfig = 4; ///< The ubershader's GLSL::UberFSConfigData
constexpr unsigned UberDraw = 5; ///< What the ubershader has worked out per draw (UberDraw)
constexpr unsigned LightBlocks = 6; ///< The functions for lights (Pollen::LightKinds)
constexpr unsigned WideSlots = 7;   ///< Pollen::StepNumbers' slots
constexpr unsigned BlockCalls = 8;  ///< Pollen::BlockCalls
constexpr unsigned Blocks = 9;      ///< The functions for steps (Pollen::Blocks)
// Fragment textures; samplers 0-2 go with textures 0-2, and the cube map uses sampler 0.
constexpr unsigned TextureCube = 3;
constexpr unsigned ShadowCubeFaces = 4; ///< 4 to 9
constexpr unsigned ShadowTexture = 10;
constexpr unsigned ShadowBuffer = 11;
} // namespace Binding

/// The vertex shader for vertices the CPU has processed (RasterizerAccelerated::HardwareVertex).
std::string GenerateTrivialVertexShader();

/**
 * The vertex shader that runs the PICA's vertex program (decompiled as for GLSL); its function is
 * "vs_main". Input register N is vertex attribute N. Empty if the program can't be decompiled.
 */
std::string GenerateVertexShader(const Pica::ShaderSetup& setup, const PicaVSConfig& config,
                                 const ExtraVSConfig& extra);

/**
 * The vertex interpreter ("vs_main"): runs any PICA vertex program, decoded by
 * GLSL::DecodeJellyProgram and given as GLSL::PackVertexInterpreterData writes it (buffer
 * VSInterpData), reading the vertices itself from buffer VertexData. It fetches only the inputs the
 * program reads (GLSL::JellyInputMaskWord). It draws while a program's own shader compiles.
 */
std::string GenerateVertexInterpreterShader();

/// Whether the fragment shader reads the color already in the framebuffer.
bool ReadsDestination(const FSConfig& config, const Profile& profile);

/// The fragment shader for a PICA configuration; its function is "fs_main".
std::string GenerateFragmentShader(const FSConfig& config, const Profile& profile);

/**
 * Whether the ubershader draws the configuration exactly like its own shader would. Shadow
 * rendering and custom normal maps are left to their own shaders.
 */
bool IsUberShaderCompatible(const FSConfig& config, const UserConfig& user, const Profile& profile);

/**
 * The fragment ubershader, the same as GLSL's (glsl_fs_uber_shader_gen.cpp); its function is
 * "fs_uber".
 * @param self_blend Blends, applies the logic op and masks the color itself, reading the color in
 *                   the framebuffer. The pipeline then has no blending, and writes all of it.
 * @param use_constants The configuration comes from function constants: constant N is word N of
 *                      GLSL::UberFSConfigData. Otherwise it's in the buffer Binding::UberConfig.
 * @param depth_output Writes the depth: General, or a lean one for the W-buffer. False for targets
 *                     without a depth buffer.
 * @param shadow The General ubershader for shadow rendering, which writes no color.
 * @param light_tier Without the lighting parts the tier leaves out: LightingTier, or without
 *                   use_constants UberLightingTier.
 * @param simple_combiners Without the combiner operations UsesSimpleCombiners rules out, or without
 *                         use_constants for stages that UberDraw has the numbers for (StagesReady).
 * @param material_only With use_constants: what ClearSceneSettings and ClearDrawSettings clear
 *                      comes from the buffers.
 * @param layer Only for configurations that are such layers (GetLayer).
 */
std::string GenerateUberFragmentShader(const Profile& profile, GLSL::UberVariant variant,
                                       bool self_blend, bool use_constants = false,
                                       bool depth_output = true, bool shadow = false,
                                       u32 light_tier = 0, bool simple_combiners = false,
                                       bool material_only = false, const Layer& layer = {});

/**
 * Clears what a scene sets rather than a material: the fog, how many lights there are and what each
 * does. What's left is the same wherever a game uses the material. False if the configuration
 * can't be split like that.
 */
bool ClearSceneSettings(GLSL::UberFSConfigData& config);

/**
 * Clears what else a material's shader reads from the buffers: alpha test, scissor, and the
 * textures' types and borders. What's left is how colors and light are worked out, which a game's
 * shaders share far more often than all of their settings.
 */
void ClearDrawSettings(GLSL::UberFSConfigData& config);

/// One light for the ubershader, in the order of the light loop: UberLight in msl_shader_defs.h.
struct UberLight {
    std::array<f32, 4> position;
    std::array<f32, 4> spot_direction;
    std::array<f32, 4> specular_0;
    std::array<f32, 4> specular_1;
    std::array<f32, 4> diffuse;
    std::array<f32, 4> ambient;
    std::array<f32, 4> atten;
    std::array<s32, 4> info;
};
static_assert(sizeof(UberLight) == 128);

/// A color stage as start + x * X + y * Y + z * Z + w * W + xy * X * Y + xz * X * Z + yz * Y * Z,
/// with X to W up to four of its sources. Or, limited first, start + x * X + y * Y + w * W +
/// xy * X * Y times xz + z * Z. UberStage in msl_shader_defs.h.
struct UberStage {
    std::array<f32, 4> start;
    std::array<f32, 4> x;
    std::array<f32, 4> y;
    std::array<f32, 4> z;
    std::array<f32, 4> w;
    std::array<f32, 4> xy;
    std::array<f32, 4> xz;
    std::array<f32, 4> yz;
    std::array<f32, 4> scale; ///< What it's multiplied with at the end, from rounded steps
    std::array<f32, 4> shift;
    /// X, Y, Z and W, with the source in bits 0-3, its part for the color in 4-6 and for the alpha
    /// in 7-8, and 9 if either isn't its own. X is always what the stage gets, for the first one
    /// the vertices' color (but not in the shapes of layers). In 0 also: 10, 16 and 17 there's a Y,
    /// a Z and a W; 18 it's limited, then multiplied; 11 it's written like this; 12 it can't be,
    /// and goes by its settings. Without 11 and 12 it hands on what it gets. 13: a later stage
    /// reads the combiner buffer; 14 and 15: the color and the alpha go there.
    std::array<u32, 4> how;
};
static_assert(sizeof(UberStage) == 176);

/// How a lighting table is read: UberTable in msl_shader_defs.h.
struct UberTable {
    f32 scale;
    f32 steps;
    f32 offset;
    f32 sided;
    std::array<f32, 4> usual_input;
};
static_assert(sizeof(UberTable) == 32);

struct UberDraw {
    std::array<UberLight, 8> lights;
    std::array<UberStage, 6> stages;
    std::array<UberTable, 7> tables;
};

/**
 * Works out once what is the same for all of a draw's pixels, for the ubershaders that take their
 * configuration from buffers: puts it into config, and returns the lights that add something, each
 * with its two table places and the tables' two-sided flag (taken, as the shaders do, from the
 * slot numbered like the light), and the color stages.
 * @param shape For the ready-made shader of that shape: the stages in its order.
 */
UberDraw PrepareUberDraw(GLSL::UberFSConfigData& config, const FSUniformData& fs,
                         std::optional<u32> shape = std::nullopt);

/// A small shader for one way to use the PICA's color stages: only the sources they read are fixed,
/// everything else is in UberStage's numbers.
struct MiniShader {
    std::string name;
    /// What each step reads, up to three: 0 to 2 for a texture, V for the vertices' color, P for
    /// what the step before hands on and B for what an earlier one saved
    std::vector<std::string> steps;
    enum class Join {
        Inside, ///< The steps are in the shader
        Block,  ///< Not a shader but a part of one, for Table and Linked
        Table,  ///< Calls a block for every group of steps, by a table and the numbers in it
        Linked, ///< Calls blocks that are put in its place when the pipeline is made
    } join = Join::Inside;
    u32 calls = 0;       ///< With Table and Linked: how many blocks
    std::string numbers; ///< The steps' numbers as an initializer, if they are fixed too
};

/// Where Table finds its blocks, and which ones to call
constexpr unsigned MiniTableBinding = 6;
constexpr unsigned MiniCallsBinding = 7;

/// One library with all of these shaders, each a function with its name.
std::string GenerateMiniShaders(const Profile& profile, const std::vector<MiniShader>& shaders);

/// How many shapes there are ready-made shaders for.
constexpr u32 NumLayerShapes = 12;
/// The first ones are a single step.
constexpr u32 NumOneStepShapes = 4;

/**
 * Whether a configuration is a layer without lights, fog or the W-buffer that a smaller shader can
 * draw: one of the ready-made shapes, whose stages only take certain sources, or a plain one, with
 * no alpha test and only color stages that UberDraw has the numbers for. Effects that cover whole
 * screens are mostly these, in every game.
 */
Layer GetLayer(const GLSL::UberFSConfigData& config);

/// Whether a configuration has none of what a layer can't have, whatever its color stages are.
bool IsSimpleLayer(const GLSL::UberFSConfigData& config);

/// Which lean lit ubershader a configuration fits: 0 none (unlit, or bump/tangent maps, green or
/// blue reflection tables, dot3 combiners); 2 with shadow or fresnel; 1 without them.
u32 LightingTier(const GLSL::UberFSConfigData& config);

/**
 * The same for the ubershaders that take their configuration from buffers. All of them are for
 * tables with the inputs that games usually give them and stages UberDraw has the numbers for:
 * 1 diffuse light only; 2 all but shadow and fresnel; 3 with those.
 */
u32 UberLightingTier(const GLSL::UberFSConfigData& config);

/// The same with any color stages: 0 is also for lights that need everything.
u32 LightsTier(const GLSL::UberFSConfigData& config);

/// Whether UberDraw has the numbers for all of a configuration's color stages.
bool StagesReady(const GLSL::UberFSConfigData& config);

/// Whether the active combiner stages use only replace, modulate and add.
bool UsesSimpleCombiners(const GLSL::UberFSConfigData& config);
/// Whether an active combiner stage uses a dot product.
bool UsesDot3(const GLSL::UberFSConfigData& config);

} // namespace Pica::Shader::Generator::MSL
