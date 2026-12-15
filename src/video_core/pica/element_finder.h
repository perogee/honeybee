// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#pragma once

#include <array>
#include <atomic>
#include <mutex>
#include <optional>
#include <unordered_map>
#include <vector>
#include "common/common_types.h"
#include "common/math_util.h"
#include "common/vector_math.h"
#include "video_core/pica/output_vertex.h"

namespace Memory {
class MemorySystem;
}

namespace Pica {

class PicaCore;
class ShaderEngine;
struct DisplayTransferConfig;
struct MemoryFillConfig;

namespace Texture {
struct TextureInfo;
}

/**
 * A piece of a texture. It's recognized by what's in it, not by where it is. What has no texture
 * is always the same piece, with only this format.
 */
struct TexturePiece {
    static constexpr u32 NoTexture = 16;

    u64 texels; ///< Hash of the colors
    u32 format;
    u32 texture_width;
    u32 texture_height;
    u32 width;
    u32 height;

    bool operator==(const TexturePiece&) const = default;
};

/// A rectangle that a game drew with a piece of a texture, like an icon or a letter
struct Element {
    TexturePiece piece;
    Common::Rectangle<float> box; ///< On the 3DS's screen, from its top left
    bool is_flat;                 ///< Not an effect somewhere in a 3D world
    Common::Vec4<u8> color;       ///< How white is drawn
    PAddr texture;
    s32 texture_x; ///< Where the piece is in there, from the bottom left
    s32 texture_y;
};

/// What to look for
struct WantedPiece {
    TexturePiece piece;
    /**
     * Anything from such a texture that's as wide or about as high. Bars are cut off or
     * stretched, and the letters of a font aren't all the same.
     */
    bool any_length;

    bool operator==(const WantedPiece&) const = default;
};

/**
 * Finds out which elements are on the 3DS's screens, from what the game tells the GPU to draw.
 * Nothing is read back from the GPU. The elements of a picture are kept while it's passed on to
 * other textures and to the screens, and for as long as a screen shows it.
 */
class ElementFinder {
public:
    explicit ElementFinder(PicaCore& pica, Memory::MemorySystem& memory);
    ~ElementFinder();

    /// Looks only for these. With an empty list, it does nothing. For any thread.
    void Watch(std::vector<WantedPiece> pieces);

    /// Looks for everything, which takes time. For any thread.
    void WatchAll();

    struct Screen {
        u64 pictures =
            0; ///< Goes up with every new picture. It's unknown what's there while it's 0.
        std::vector<Element> elements; ///< In the order they were drawn
    };
    /// What's on the top (0) and the bottom screen (1) at the moment. For any thread.
    std::array<Screen, 2> GetScreens() const;

    struct OtherPiece {
        u64 texels;
        u32 across; ///< How much there is in the first and the last column
        u32 down;   ///< The same for rows
        u32 holes;  ///< How many closed ones a letter has, like two in an 8
    };
    /**
     * What a piece of that size and format would be at another place. Nothing if it's all the
     * same there. Only while the game stands still.
     */
    std::optional<OtherPiece> LookAt(const TexturePiece& piece, PAddr texture, s32 texture_x,
                                     s32 texture_y) const;

    // Called by the GPU
    bool IsActive() const {
        return active.load(std::memory_order_relaxed);
    }
    void OnDraw(ShaderEngine& shader_engine, bool is_indexed);
    void OnFill(const MemoryFillConfig& config);
    void OnTransfer(const DisplayTransferConfig& config);
    void OnVBlank();

private:
    struct Surface {
        PAddr address;
        u32 width;
        u32 height;
        u32 size;                      ///< In bytes
        std::vector<Element> elements; ///< Boxes from the start of its memory, row by row
        bool whole;                    ///< It was watched from its start.
        u64 picture; ///< The one that was being made when something was drawn last
        u64 version;
        u64 last_use;
    };

    struct Vertex {
        Common::Vec2<float> position; ///< In pixels
        Common::Vec2<float> texcoord;
        float w;
        Common::Vec4<float> color;
    };

    struct Texels {
        PAddr address;
        u32 format;
        u32 texture_width;
        u32 texture_height;
        Common::Rectangle<s32> place;
    };

    void Start(bool all, std::vector<WantedPiece> pieces);
    Surface* Find(PAddr address);
    Surface& Use(PAddr address, u32 width, u32 height, u32 size);
    static void Add(Surface& surface, const Element& element);
    void Shade(ShaderEngine& shader_engine, bool is_indexed);
    void AddQuad(Surface& target, const std::array<const Vertex*, 4>& corners,
                 const Surface* source);
    Common::Vec4<u8> GetColor(const Common::Vec4<float>& vertex_color) const;
    static Texture::TextureInfo GetInfo(const Texels& texels);
    u64 HashTexels(const Texels& texels) const;

    PicaCore& pica;
    Memory::MemorySystem& memory;

    std::atomic<bool> active{};
    mutable std::mutex mutex; ///< Guards the next ones
    bool changed{};
    bool restart{};
    bool next_all{};
    std::vector<WantedPiece> next_wanted;
    std::array<Screen, 2> screens;

    // Only for the GPU's thread
    bool all{};
    std::vector<WantedPiece> wanted;
    std::vector<Surface> surfaces;
    bool is_plain{}; ///< Whether what's drawn now has no texture
    bool covers{};   ///< Whether it can hide what's below it
    std::array<u64, 2> shown_versions{};
    u64 version{};
    u64 picture{}; ///< Another one after every transfer. 0: it wasn't watched from its start.
    std::vector<AttributeBuffer> shaded;
    std::vector<u16> shaded_ids;
    std::vector<Vertex> vertices;
    std::vector<std::array<u32, 3>> triangles;
    std::unordered_map<u64, u64> hashes; ///< Of the texels that were looked at in this frame
    /// Big draws, and at which VBlank nothing that's wanted was in them. 0: there was something.
    std::unordered_map<u64, u64> useless_draws;
    u64 vblanks{};
    std::size_t num_found{};
};

} // namespace Pica
