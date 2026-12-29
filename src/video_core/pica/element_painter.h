// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#pragma once

#include <array>
#include <memory>
#include <optional>
#include <vector>
#include "common/common_types.h"
#include "common/math_util.h"
#include "common/vector_math.h"
#include "video_core/pica/element_look.h"
#include "video_core/pica/regs_internal.h"

namespace Memory {
class MemorySystem;
}

namespace Pica {

struct ElementDrawing;

/// How an element was drawn. It doesn't need the game's memory anymore.
struct ElementRecipe {
    struct Corner {
        Common::Vec2<float> position; ///< In the box: right and down, 0 to 1
        std::array<Common::Vec2<float>, 3> texcoords;
        Common::Vec4<float> color;
    };

    /// The part of a texture that's needed
    struct Texture {
        TexturingRegs::TextureFormat format;
        s32 width; ///< Of the whole texture
        s32 height;
        s32 left; ///< Where the part is, from the texture's top left
        s32 top;
        s32 part_width;
        s32 part_height;
        bool smooth;
        TexturingRegs::TextureConfig::WrapMode wrap_s;
        TexturingRegs::TextureConfig::WrapMode wrap_t;
        std::vector<u8> data;
        /// If the game has drawn it itself: how. There's no data then.
        std::shared_ptr<const ElementDrawing> drawing;
    };

    enum class Blending { Opaque, Alpha, Add, AddAlpha, Multiplied, Darken };

    std::array<Corner, 4> corners; ///< The first three are a triangle.
    float width;                   ///< Of the box, in pixels
    float height;
    std::array<std::optional<Texture>, 3> textures;
    TexturingRegs texturing;
    FramebufferRegs framebuffer;
    u64 id = 0; ///< The same for what looks the same
    FramebufferRegs::CompareFunc alpha_test;
    u8 alpha_reference;
    Blending blending;
};

/// A texture that the game draws itself, like a line of text
struct ElementDrawing {
    struct Layer {
        Common::Rectangle<float> box;  ///< In pixels, from the top left
        Common::Rectangle<float> clip; ///< Nothing is drawn outside of this.
        std::shared_ptr<const ElementRecipe> recipe;
    };
    u32 width;
    u32 height;
    Common::Vec4<u8> start; ///< The color that's everywhere before the first layer
    std::vector<Layer> layers;
};

/// The color that the combiners make out of the vertices' color and those of the textures
Common::Vec4<u8> CombineColors(const TexturingRegs& texturing, const Common::Vec4<u8>& primary,
                               const std::array<Common::Vec4<u8>, 4>& textures);

/// Which of the first three textures count for the color
std::array<bool, 3> GetUsedTextures(const TexturingRegs& texturing);

/// Which color channels are written, one bit for each
u32 GetChannels(const FramebufferRegs& regs);

/// Whether the color depends on these channels of a texture
bool NeedsChannels(const ElementRecipe& recipe, std::size_t index, u32 channels);

/// Everything except the textures. Nothing if it can't be drawn elsewhere.
std::optional<ElementRecipe> StartRecipe(const RegsInternal& regs,
                                         const std::array<ElementRecipe::Corner, 4>& corners,
                                         float width, float height);

/// The part of a texture that's drawn, in texels from its top left
Common::Rectangle<float> GetUsedPart(const ElementRecipe& recipe, std::size_t index);

/// Uses a texture that the game has drawn. False if it's only a part of that.
bool AddDrawing(ElementRecipe& recipe, std::size_t index,
                std::shared_ptr<const ElementDrawing> drawing);

/// Copies the part of a texture that the recipe needs. False if it can't be read.
bool AddTexture(ElementRecipe& recipe, std::size_t index, Memory::MemorySystem& memory);

} // namespace Pica
