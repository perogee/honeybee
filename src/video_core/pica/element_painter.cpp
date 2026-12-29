// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include <algorithm>
#include <cmath>
#include <cstring>
#include "core/memory.h"
#include "video_core/pica/element_painter.h"
#include "video_core/renderer_software/sw_framebuffer.h"
#include "video_core/renderer_software/sw_texturing.h"
#include "video_core/texture/texture_decode.h"

namespace Pica {

namespace {

using Stage = TexturingRegs::TevStageConfig;
using TextureConfig = TexturingRegs::TextureConfig;
using Color = Common::Vec4<float>;

constexpr s32 BiggestPicture = 512; ///< On each side
constexpr s32 BlockSize = 8;        ///< Textures are stored in such blocks.

/// How many of a stage's sources count
u32 GetNumSources(Stage::Operation operation) {
    using Operation = Stage::Operation;
    switch (operation) {
    case Operation::Replace:
        return 1;
    case Operation::Lerp:
    case Operation::MultiplyThenAdd:
    case Operation::AddThenMultiply:
        return 3;
    default:
        return 2;
    }
}

s32 Wrap(s32 value, s32 size, TextureConfig::WrapMode mode, bool& is_border) {
    using Mode = TextureConfig::WrapMode;
    switch (mode) {
    case Mode::ClampToBorder:
    case Mode::ClampToBorder2:
        is_border |= value < 0 || value >= size;
        [[fallthrough]];
    case Mode::ClampToEdge:
    case Mode::ClampToEdge2:
        return std::clamp(value, 0, size - 1);
    case Mode::MirroredRepeat: {
        const s32 place = ((value % (2 * size)) + 2 * size) % (2 * size);
        return place < size ? place : 2 * size - 1 - place;
    }
    default:
        return ((value % size) + size) % size;
    }
}

std::vector<Common::Vec4<u8>> Draw(const ElementRecipe::Texture& texture);

/// All texels of the part, decoded once
struct DecodedTexture {
    DecodedTexture(const ElementRecipe::Texture& texture_, const TextureConfig& config)
        : texture{texture_}, border{static_cast<float>(config.border_color.r.Value()),
                                    static_cast<float>(config.border_color.g.Value()),
                                    static_cast<float>(config.border_color.b.Value()),
                                    static_cast<float>(config.border_color.a.Value())} {
        if (texture.drawing) {
            texels = Draw(texture);
            return;
        }
        Texture::TextureInfo info{};
        info.width = static_cast<u32>(texture.part_width);
        info.height = static_cast<u32>(texture.part_height);
        info.format = texture.format;
        info.SetDefaultStride();
        texels.reserve(static_cast<std::size_t>(texture.part_width * texture.part_height));
        for (u32 y = 0; y < info.height; ++y) {
            for (u32 x = 0; x < info.width; ++x) {
                texels.push_back(Texture::LookupTexture(texture.data.data(), x, y, info));
            }
        }
    }

    /// From the texture's top left. The part has everything that's really needed.
    Color Get(s32 x, s32 y) const {
        bool is_border = false;
        x = Wrap(x, texture.width, texture.wrap_s, is_border);
        // The texture coordinates start at the bottom.
        y = texture.height - 1 -
            Wrap(texture.height - 1 - y, texture.height, texture.wrap_t, is_border);
        if (is_border) {
            return border;
        }
        x = std::clamp(x - texture.left, 0, texture.part_width - 1);
        y = std::clamp(y - texture.top, 0, texture.part_height - 1);
        const auto& texel = texels[static_cast<std::size_t>(y * texture.part_width + x)];
        return {static_cast<float>(texel.x), static_cast<float>(texel.y),
                static_cast<float>(texel.z), static_cast<float>(texel.w)};
    }

    Common::Vec4<u8> Sample(const Common::Vec2<float>& texcoord) const {
        const float x = texcoord.x * static_cast<float>(texture.width);
        const float y = (1 - texcoord.y) * static_cast<float>(texture.height);
        Color color;
        if (texture.smooth) {
            const float left = std::floor(x - 0.5f);
            const float top = std::floor(y - 0.5f);
            const float right_part = x - 0.5f - left;
            const float bottom_part = y - 0.5f - top;
            const auto column = static_cast<s32>(left);
            const auto row = static_cast<s32>(top);
            const Color above =
                Get(column, row) * (1 - right_part) + Get(column + 1, row) * right_part;
            const Color below =
                Get(column, row + 1) * (1 - right_part) + Get(column + 1, row + 1) * right_part;
            color = above * (1 - bottom_part) + below * bottom_part;
        } else {
            color = Get(static_cast<s32>(std::floor(x)), static_cast<s32>(std::floor(y)));
        }
        return {static_cast<u8>(color.x + 0.5f), static_cast<u8>(color.y + 0.5f),
                static_cast<u8>(color.z + 0.5f), static_cast<u8>(color.w + 0.5f)};
    }

    const ElementRecipe::Texture& texture;
    Color border;
    std::vector<Common::Vec4<u8>> texels;
};

bool PassesTest(FramebufferRegs::CompareFunc test, u8 alpha, u8 reference) {
    using Func = FramebufferRegs::CompareFunc;
    switch (test) {
    case Func::Never:
        return false;
    case Func::Equal:
        return alpha == reference;
    case Func::NotEqual:
        return alpha != reference;
    case Func::LessThan:
        return alpha < reference;
    case Func::LessThanOrEqual:
        return alpha <= reference;
    case Func::GreaterThan:
        return alpha > reference;
    case Func::GreaterThanOrEqual:
        return alpha >= reference;
    default:
        return true;
    }
}

ElementRecipe::Blending GetBlending(const FramebufferRegs& regs) {
    using Blending = ElementRecipe::Blending;
    using Factor = FramebufferRegs::BlendFactor;
    const auto& merger = regs.output_merger;
    if (merger.alphablend_enable == 0) {
        return Blending::Opaque;
    }
    const Factor source = merger.alpha_blending.factor_source_rgb;
    const Factor dest = merger.alpha_blending.factor_dest_rgb;
    if (source == Factor::One) {
        return dest == Factor::Zero                  ? Blending::Opaque
               : dest == Factor::OneMinusSourceAlpha ? Blending::Multiplied
                                                     : Blending::Add;
    }
    if (source == Factor::SourceAlpha) {
        return dest == Factor::One ? Blending::AddAlpha : Blending::Alpha;
    }
    if ((source == Factor::Zero && dest == Factor::SourceColor) ||
        (source == Factor::DestColor && dest == Factor::Zero)) {
        return Blending::Darken;
    }
    return Blending::Alpha;
}

/// Where a spot is in a triangle: how much each corner counts
std::array<float, 3> GetWeights(const std::array<const ElementRecipe::Corner*, 3>& corners,
                                const Common::Vec2<float>& spot) {
    const auto a = corners[1]->position - corners[0]->position;
    const auto b = corners[2]->position - corners[0]->position;
    const auto to = spot - corners[0]->position;
    const float area = a.x * b.y - a.y * b.x;
    if (area == 0) {
        return {-1, -1, -1};
    }
    const float second = (to.x * b.y - to.y * b.x) / area;
    const float third = (a.x * to.y - a.y * to.x) / area;
    return {1 - second - third, second, third};
}

/// The blocks from one side to the other, with what's next to it for smooth textures. All of them if
/// it's repeated or mirrored.
std::pair<s32, s32> GetBlocks(float from, float to, s32 size) {
    if (!(from > -0.5f && to < static_cast<float>(size) + 0.5f)) {
        return {0, size / BlockSize};
    }
    const s32 last = std::min(static_cast<s32>(std::ceil(to)) + 1, size - 1) / BlockSize;
    const s32 first = std::max(static_cast<s32>(std::floor(from)) - 1, 0) / BlockSize;
    return {std::min(first, last), last + 1};
}

u8 ToByte(float value) {
    return static_cast<u8>(std::clamp(value, 0.0f, 1.0f) * 255 + 0.5f);
}

/// Finds the color of every spot, as it is before blending.
class Painter {
public:
    explicit Painter(const ElementRecipe& recipe_)
        : recipe{recipe_}, first{&recipe.corners[0], &recipe.corners[1], &recipe.corners[2]},
          second{first} {
        for (std::size_t i = 0; i < textures.size(); ++i) {
            if (recipe.textures[i]) {
                textures[i].emplace(*recipe.textures[i], recipe.texturing.GetTextures()[i].config);
            }
        }
        // The two triangles have a side in common: the corner that's farthest from the last one
        // isn't on it.
        const auto& corners = recipe.corners;
        std::size_t opposite = 0;
        float farthest = -1;
        for (std::size_t i = 0; i < 3; ++i) {
            const float away = (corners[i].position - corners[3].position).Length2();
            if (away > farthest) {
                farthest = away;
                opposite = i;
            }
        }
        second[opposite] = &corners[3];
    }

    /// @param spot In the box, from 0 to 1. Nothing where nothing is drawn.
    std::optional<Common::Vec4<u8>> GetColor(const Common::Vec2<float>& spot) const {
        constexpr float outside = -0.001f;
        const auto* triangle = &first;
        auto weights = GetWeights(first, spot);
        if (std::ranges::min(weights) < outside) {
            triangle = &second;
            weights = GetWeights(second, spot);
            if (std::ranges::min(weights) < outside) {
                return std::nullopt;
            }
        }
        Common::Vec4<float> primary{};
        std::array<Common::Vec2<float>, 3> texcoords{};
        for (std::size_t i = 0; i < 3; ++i) {
            primary += (*triangle)[i]->color * weights[i];
            for (std::size_t j = 0; j < texcoords.size(); ++j) {
                texcoords[j] += (*triangle)[i]->texcoords[j] * weights[i];
            }
        }
        const Common::Vec4<u8> white{255, 255, 255, 255};
        std::array<Common::Vec4<u8>, 4> texels{white, white, white, white};
        for (std::size_t i = 0; i < textures.size(); ++i) {
            if (textures[i]) {
                texels[i] = textures[i]->Sample(texcoords[i]);
            }
        }
        const Common::Vec4<u8> color = CombineColors(
            recipe.texturing,
            {ToByte(primary.x), ToByte(primary.y), ToByte(primary.z), ToByte(primary.w)}, texels);
        if (!PassesTest(recipe.alpha_test, color.w, recipe.alpha_reference)) {
            return std::nullopt;
        }
        return color;
    }

    /// How many texels of the first texture there are from one side to the other
    Common::Vec2<float> GetTexels() const {
        const auto& texture = recipe.textures[0];
        if (!texture) {
            return {};
        }
        const auto find = [this](const Common::Vec2<float>& spot) {
            const auto weights = GetWeights(first, spot);
            Common::Vec2<float> texcoord{};
            for (std::size_t i = 0; i < 3; ++i) {
                texcoord += first[i]->texcoords[0] * weights[i];
            }
            return texcoord;
        };
        const auto count = [&](const Common::Vec2<float>& to) {
            const auto moved = find(to) - find({0, 0});
            return std::max(std::abs(moved.x) * static_cast<float>(texture->width),
                            std::abs(moved.y) * static_cast<float>(texture->height));
        };
        return {count({1, 0}), count({0, 1})};
    }

private:
    const ElementRecipe& recipe;
    std::array<const ElementRecipe::Corner*, 3> first;
    std::array<const ElementRecipe::Corner*, 3> second;
    std::array<std::optional<DecodedTexture>, 3> textures;
};

/// Puts a color on another one, the way the GPU does it.
Common::Vec4<u8> Blend(const FramebufferRegs& regs, const Common::Vec4<u8>& color,
                       const Common::Vec4<u8>& below) {
    using Factor = FramebufferRegs::BlendFactor;
    const auto& merger = regs.output_merger;
    Common::Vec4<u8> result = color;
    if (merger.alphablend_enable != 0) {
        const Common::Vec4<u8> constant{static_cast<u8>(merger.blend_const.r.Value()),
                                        static_cast<u8>(merger.blend_const.g.Value()),
                                        static_cast<u8>(merger.blend_const.b.Value()),
                                        static_cast<u8>(merger.blend_const.a.Value())};
        const auto get = [&](Factor factor, std::size_t i) -> u8 {
            switch (factor) {
            case Factor::Zero:
                return 0;
            case Factor::SourceColor:
                return color[i];
            case Factor::OneMinusSourceColor:
                return static_cast<u8>(255 - color[i]);
            case Factor::DestColor:
                return below[i];
            case Factor::OneMinusDestColor:
                return static_cast<u8>(255 - below[i]);
            case Factor::SourceAlpha:
                return color.w;
            case Factor::OneMinusSourceAlpha:
                return static_cast<u8>(255 - color.w);
            case Factor::DestAlpha:
                return below.w;
            case Factor::OneMinusDestAlpha:
                return static_cast<u8>(255 - below.w);
            case Factor::ConstantColor:
                return constant[i];
            case Factor::OneMinusConstantColor:
                return static_cast<u8>(255 - constant[i]);
            case Factor::ConstantAlpha:
                return constant.w;
            case Factor::OneMinusConstantAlpha:
                return static_cast<u8>(255 - constant.w);
            case Factor::SourceAlphaSaturate:
                return i == 3 ? 255 : std::min(color.w, static_cast<u8>(255 - below.w));
            default:
                return 255;
            }
        };
        const auto& blending = merger.alpha_blending;
        const auto get_all = [&](Factor colors, Factor alpha) -> Common::Vec4<u8> {
            return {get(colors, 0), get(colors, 1), get(colors, 2), get(alpha, 3)};
        };
        const auto source = get_all(blending.factor_source_rgb, blending.factor_source_a);
        const auto dest = get_all(blending.factor_dest_rgb, blending.factor_dest_a);
        result = SwRenderer::EvaluateBlendEquation(color, source, below, dest,
                                                   blending.blend_equation_rgb);
        result.w = SwRenderer::EvaluateBlendEquation(color, source, below, dest,
                                                     blending.blend_equation_a)
                       .w;
    }
    return {merger.red_enable != 0 ? result.x : below.x,
            merger.green_enable != 0 ? result.y : below.y,
            merger.blue_enable != 0 ? result.z : below.z,
            merger.alpha_enable != 0 ? result.w : below.w};
}

/// Draws only the part that's needed.
std::vector<Common::Vec4<u8>> Draw(const ElementRecipe::Texture& texture) {
    std::vector<Common::Vec4<u8>> texels(
        static_cast<std::size_t>(texture.part_width * texture.part_height),
        texture.drawing->start);
    for (const auto& [box, clip, recipe] : texture.drawing->layers) {
        // Only pixels whose middle is inside
        const auto limit = [](float side, s32 first, s32 size) {
            return std::clamp(static_cast<s32>(std::ceil(side - 0.5f)), first, first + size);
        };
        const s32 left = limit(std::max(box.left, clip.left), texture.left, texture.part_width);
        const s32 right = limit(std::min(box.right, clip.right), texture.left, texture.part_width);
        const s32 top = limit(std::max(box.top, clip.top), texture.top, texture.part_height);
        const s32 bottom =
            limit(std::min(box.bottom, clip.bottom), texture.top, texture.part_height);
        if (left >= right || top >= bottom) {
            continue;
        }
        const Painter painter{*recipe};
        for (s32 y = top; y < bottom; ++y) {
            for (s32 x = left; x < right; ++x) {
                const auto color = painter.GetColor(
                    {(static_cast<float>(x) + 0.5f - box.left) / (box.right - box.left),
                     (static_cast<float>(y) + 0.5f - box.top) / (box.bottom - box.top)});
                if (color) {
                    auto& texel = texels[static_cast<std::size_t>(
                        (y - texture.top) * texture.part_width + x - texture.left)];
                    texel = Blend(recipe->framebuffer, *color, texel);
                }
            }
        }
    }
    return texels;
}

} // Anonymous namespace

Common::Vec4<u8> CombineColors(const TexturingRegs& texturing, const Common::Vec4<u8>& primary,
                               const std::array<Common::Vec4<u8>, 4>& textures) {
    const Common::Vec4<u8> white{255, 255, 255, 255};
    const auto& buffer_color = texturing.tev_combiner_buffer_color;
    Common::Vec4<u8> next_buffer{
        static_cast<u8>(buffer_color.r.Value()), static_cast<u8>(buffer_color.g.Value()),
        static_cast<u8>(buffer_color.b.Value()), static_cast<u8>(buffer_color.a.Value())};
    Common::Vec4<u8> buffer{};
    Common::Vec4<u8> output{};
    const auto stages = texturing.GetTevStages();
    for (u32 i = 0; i < stages.size(); ++i) {
        const Stage& stage = stages[i];
        const auto get = [&](Stage::Source source) -> Common::Vec4<u8> {
            switch (source) {
            case Stage::Source::PrimaryColor:
                return primary;
            case Stage::Source::Texture0:
                return textures[0];
            case Stage::Source::Texture1:
                return textures[1];
            case Stage::Source::Texture2:
                return textures[2];
            case Stage::Source::Texture3:
                return textures[3];
            case Stage::Source::PreviousBuffer:
                return buffer;
            case Stage::Source::Constant:
                return {
                    static_cast<u8>(stage.const_r.Value()), static_cast<u8>(stage.const_g.Value()),
                    static_cast<u8>(stage.const_b.Value()), static_cast<u8>(stage.const_a.Value())};
            case Stage::Source::Previous:
                return output;
            default:
                return white; // Lights
            }
        };
        const auto first = [&](Stage::Source source) {
            // There's nothing before the first stage.
            return i == 0 && source == Stage::Source::Previous ? stage.color_source3.Value()
                                                               : source;
        };
        const std::array<Common::Vec3<u8>, 3> colors{
            SwRenderer::GetColorModifier(stage.color_modifier1, get(first(stage.color_source1))),
            SwRenderer::GetColorModifier(stage.color_modifier2, get(first(stage.color_source2))),
            SwRenderer::GetColorModifier(stage.color_modifier3, get(stage.color_source3)),
        };
        const Common::Vec3<u8> color = SwRenderer::ColorCombine(stage.color_op, colors);
        u8 alpha = color.x;
        if (stage.color_op != Stage::Operation::Dot3_RGBA) {
            alpha = SwRenderer::AlphaCombine(
                stage.alpha_op,
                {SwRenderer::GetAlphaModifier(stage.alpha_modifier1, get(stage.alpha_source1)),
                 SwRenderer::GetAlphaModifier(stage.alpha_modifier2, get(stage.alpha_source2)),
                 SwRenderer::GetAlphaModifier(stage.alpha_modifier3, get(stage.alpha_source3))});
        }
        const auto multiply = [](u8 value, u32 by) {
            return static_cast<u8>(std::min(255U, value * by));
        };
        output = {multiply(color.x, stage.GetColorMultiplier()),
                  multiply(color.y, stage.GetColorMultiplier()),
                  multiply(color.z, stage.GetColorMultiplier()),
                  multiply(alpha, stage.GetAlphaMultiplier())};
        buffer = next_buffer;
        const auto& updates = texturing.tev_combiner_buffer_input;
        if (updates.TevStageUpdatesCombinerBufferColor(i)) {
            next_buffer = {output.x, output.y, output.z, next_buffer.w};
        }
        if (updates.TevStageUpdatesCombinerBufferAlpha(i)) {
            next_buffer.w = output.w;
        }
    }
    return output;
}

std::array<bool, 3> GetUsedTextures(const TexturingRegs& texturing) {
    std::array<bool, 3> used{};
    const auto use = [&used](u32 count, auto... sources) {
        u32 i = 0;
        const auto add = [&](Stage::Source source) {
            if (i++ < count && source >= Stage::Source::Texture0 &&
                source <= Stage::Source::Texture2) {
                used[static_cast<std::size_t>(source) -
                     static_cast<std::size_t>(Stage::Source::Texture0)] = true;
            }
        };
        (add(sources), ...);
    };
    for (const Stage& stage : texturing.GetTevStages()) {
        use(GetNumSources(stage.color_op), stage.color_source1.Value(),
            stage.color_source2.Value(), stage.color_source3.Value());
        use(GetNumSources(stage.alpha_op), stage.alpha_source1.Value(),
            stage.alpha_source2.Value(), stage.alpha_source3.Value());
    }
    return used;
}

u32 GetChannels(const FramebufferRegs& regs) {
    const auto& merger = regs.output_merger;
    return merger.red_enable | merger.green_enable << 1 | merger.blue_enable << 2 |
           merger.alpha_enable << 3;
}

bool NeedsChannels(const ElementRecipe& recipe, std::size_t index, u32 channels) {
    // If nothing changes with them, they aren't needed.
    const Common::Vec4<float>& own = recipe.corners[0].color;
    const Common::Vec4<u8> primary{ToByte(own.x), ToByte(own.y), ToByte(own.z), ToByte(own.w)};
    for (const u8 others : {0, 85, 170, 255}) {
        const Common::Vec4<u8> same{others, others, others, others};
        for (std::size_t channel = 0; channel < 4; ++channel) {
            if ((channels >> channel & 1) == 0) {
                continue;
            }
            std::array<Common::Vec4<u8>, 4> textures{same, same, same, same};
            textures[index][channel] = 0;
            const auto without = CombineColors(recipe.texturing, primary, textures);
            textures[index][channel] = 255;
            if (CombineColors(recipe.texturing, primary, textures) != without) {
                return true;
            }
        }
    }
    return false;
}

std::optional<ElementRecipe> StartRecipe(const RegsInternal& regs,
                                         const std::array<ElementRecipe::Corner, 4>& corners,
                                         float width, float height) {
    const auto& merger = regs.framebuffer.output_merger;
    if (GetChannels(regs.framebuffer) == 0) {
        return std::nullopt;
    }
    return ElementRecipe{corners,
                         width,
                         height,
                         {},
                         regs.texturing,
                         regs.framebuffer,
                         0,
                         merger.alpha_test.enable != 0 ? merger.alpha_test.func.Value()
                                                       : FramebufferRegs::CompareFunc::Always,
                         static_cast<u8>(merger.alpha_test.ref.Value()),
                         GetBlending(regs.framebuffer)};
}

Common::Rectangle<float> GetUsedPart(const ElementRecipe& recipe, std::size_t index) {
    const auto config = recipe.texturing.GetTextures()[index].config;
    const auto width = static_cast<float>(config.width.Value());
    const auto height = static_cast<float>(config.height.Value());
    Common::Rectangle<float> part{1e9f, 1e9f, -1e9f, -1e9f};
    for (const auto& corner : recipe.corners) {
        const auto [s, t] = corner.texcoords[index];
        part = {std::min(part.left, s * width), std::min(part.top, (1 - t) * height),
                std::max(part.right, s * width), std::max(part.bottom, (1 - t) * height)};
    }
    return part;
}

bool AddDrawing(ElementRecipe& recipe, std::size_t index,
                std::shared_ptr<const ElementDrawing> drawing) {
    using Type = TextureConfig::TextureType;
    const auto texture = recipe.texturing.GetTextures()[index];
    if (texture.config.width != drawing->width || texture.config.height != drawing->height ||
        (index == 0 && texture.config.type != Type::Texture2D)) {
        return false;
    }
    const auto width = static_cast<s32>(drawing->width);
    const auto height = static_cast<s32>(drawing->height);
    const auto used = GetUsedPart(recipe, index);
    const auto [first_column, last_column] = GetBlocks(used.left, used.right, width);
    const auto [first_row, last_row] = GetBlocks(used.top, used.bottom, height);
    recipe.textures[index] = {
        texture.format,
        width,
        height,
        first_column * BlockSize,
        first_row * BlockSize,
        (last_column - first_column) * BlockSize,
        (last_row - first_row) * BlockSize,
        texture.config.mag_filter == TextureConfig::TextureFilter::Linear,
        texture.config.wrap_s,
        texture.config.wrap_t,
        {},
        std::move(drawing),
    };
    return true;
}

bool AddTexture(ElementRecipe& recipe, std::size_t index, Memory::MemorySystem& memory) {
    using Type = TextureConfig::TextureType;
    const auto texture = recipe.texturing.GetTextures()[index];
    const auto width = static_cast<s32>(texture.config.width.Value());
    const auto height = static_cast<s32>(texture.config.height.Value());
    if (width < BlockSize || height < BlockSize ||
        (index == 0 && texture.config.type != Type::Texture2D)) {
        return false;
    }
    const u8* const data = memory.GetPhysicalPointer(texture.config.GetPhysicalAddress());
    if (!data) {
        return false;
    }

    const auto used = GetUsedPart(recipe, index);
    const auto [first_column, last_column] = GetBlocks(used.left, used.right, width);
    const auto [first_row, last_row] = GetBlocks(used.top, used.bottom, height);

    const std::size_t block = Texture::CalculateTileSize(texture.format);
    const std::size_t stride = block * static_cast<std::size_t>(width / BlockSize);
    const std::size_t line = block * static_cast<std::size_t>(last_column - first_column);
    ElementRecipe::Texture part{
        texture.format,
        width,
        height,
        first_column * BlockSize,
        first_row * BlockSize,
        (last_column - first_column) * BlockSize,
        (last_row - first_row) * BlockSize,
        texture.config.mag_filter == TextureConfig::TextureFilter::Linear,
        texture.config.wrap_s,
        texture.config.wrap_t,
        std::vector<u8>(line * static_cast<std::size_t>(last_row - first_row)),
        nullptr,
    };
    for (s32 row = first_row; row < last_row; ++row) {
        std::memcpy(part.data.data() + line * static_cast<std::size_t>(row - first_row),
                    data + stride * static_cast<std::size_t>(row) +
                        block * static_cast<std::size_t>(first_column),
                    line);
    }
    recipe.textures[index] = std::move(part);
    return true;
}

ElementPicture Paint(const ElementRecipe& recipe) {
    using Blending = ElementRecipe::Blending;
    const Painter painter{recipe};
    // As sharp as the first texture
    const auto texels = painter.GetTexels();
    const auto to_size = [](float size) {
        return std::clamp(static_cast<s32>(std::ceil(size - 0.05f)), 1, BiggestPicture);
    };
    const s32 width = to_size(std::max(recipe.width, texels.x));
    const s32 height = to_size(std::max(recipe.height, texels.y));

    ElementPicture picture{static_cast<u32>(width), static_cast<u32>(height), {}};
    picture.pixels.resize(static_cast<std::size_t>(width * height) * 4);
    u8* pixel = picture.pixels.data();
    for (s32 y = 0; y < height; ++y) {
        for (s32 x = 0; x < width; ++x, pixel += 4) {
            const auto found =
                painter.GetColor({(static_cast<float>(x) + 0.5f) / static_cast<float>(width),
                                  (static_cast<float>(y) + 0.5f) / static_cast<float>(height)});
            if (!found) {
                continue;
            }
            const Common::Vec4<u8> color = *found;
            const auto times_alpha = [&color](u8 value) {
                return static_cast<u8>((value * color.w + 127) / 255);
            };
            Common::Vec4<u8> result = color;
            switch (recipe.blending) {
            case Blending::Opaque:
                result.w = 255;
                break;
            case Blending::Multiplied:
                result.w = std::max({color.x, color.y, color.z, color.w});
                break;
            case Blending::Add:
                result.w = std::max({color.x, color.y, color.z});
                break;
            case Blending::Darken:
                result = {0, 0, 0, static_cast<u8>(255 - std::max({color.x, color.y, color.z}))};
                break;
            default:
                result = {times_alpha(color.x), times_alpha(color.y), times_alpha(color.z),
                          color.w};
                if (recipe.blending == Blending::AddAlpha) {
                    // Where it's dark, nothing was added.
                    result.w = std::max({result.x, result.y, result.z});
                }
                break;
            }
            pixel[0] = result.x;
            pixel[1] = result.y;
            pixel[2] = result.z;
            pixel[3] = result.w;
        }
    }
    return picture;
}

} // namespace Pica
