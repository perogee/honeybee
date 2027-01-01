// Copyright 2023-2025 Citra Emulator Project / Azahar Emulator Project
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#pragma once

#include "common/hash.h"
#include "common/math_util.h"
#include "video_core/pica/regs_rasterizer.h"
#include "video_core/rasterizer_cache/slot_id.h"
#include "video_core/rasterizer_cache/surface_params.h"

namespace VideoCore {

class SurfaceBase;

/// The rows of a framebuffer to draw to, counted as in the viewport
struct RowLimit {
    u32 first = 0;
    u32 last = ~0u;
    bool operator==(const RowLimit&) const = default;
};

struct ViewportInfo {
    s32 x;
    s32 y;
    s32 width;
    s32 height;
};

struct FramebufferParams {
    SurfaceId color_id;
    SurfaceId depth_id;
    u32 color_level;
    u32 depth_level;
    bool shadow_rendering;
    INSERT_PADDING_BYTES(3);

    bool operator==(const FramebufferParams& params) const noexcept {
        return std::memcmp(this, &params, sizeof(FramebufferParams)) == 0;
    }

    u64 Hash() const noexcept {
        return Common::ComputeHash64(this, sizeof(FramebufferParams));
    }

    u32 Index(VideoCore::SurfaceType type) const noexcept {
        switch (type) {
        case VideoCore::SurfaceType::Color:
            return 0;
        case VideoCore::SurfaceType::Depth:
        case VideoCore::SurfaceType::DepthStencil:
            return 1;
        default:
            LOG_CRITICAL(HW_GPU, "Unknown surface type in framebuffer");
            return 0;
        }
    }
};
static_assert(std::has_unique_object_representations_v<FramebufferParams>,
              "FramebufferParams is not suitable for hashing");

template <class T>
class RasterizerCache;

/**
 * @brief FramebufferHelper is a RAII wrapper over backend specific framebuffer handle that
 * provides the viewport/scissor/draw rectanges and performs automatic rasterizer cache invalidation
 * when out of scope.
 */
template <class T>
class FramebufferHelper {
public:
    explicit FramebufferHelper(RasterizerCache<T>* res_cache_, typename T::Framebuffer* fb_,
                               bool flip_rect, const Pica::RasterizerRegs& regs,
                               Common::Rectangle<u32> surfaces_rect, RowLimit rows = {},
                               bool half_width_ = false)
        : res_cache{res_cache_}, fb{fb_}, half_width{half_width_} {
        const u32 res_scale = fb->Scale();
        const auto columns = [&](s32 x) {
            return x * static_cast<s32>(res_scale) >> (half_width ? 1 : 0);
        };
        const u32 height = surfaces_rect.GetHeight() / res_scale;

        // Determine the draw rectangle (render area + scissor)
        Common::Rectangle viewport_rect = regs.GetViewportRect();
        Common::Rectangle drawn_rect = viewport_rect;
        if (rows != RowLimit{}) {
            drawn_rect.bottom = std::max(drawn_rect.bottom, static_cast<s32>(rows.first));
            drawn_rect.top = std::max(std::min(drawn_rect.top, static_cast<s32>(rows.last)),
                                      drawn_rect.bottom);
        }
        if (flip_rect) {
            viewport_rect = viewport_rect.VerticalMirror(height);
            drawn_rect = drawn_rect.VerticalMirror(height);
        }

        draw_rect.left =
            std::clamp<s32>(static_cast<s32>(surfaces_rect.left) + columns(drawn_rect.left),
                            surfaces_rect.left, surfaces_rect.right);
        draw_rect.top =
            std::clamp<s32>(static_cast<s32>(surfaces_rect.bottom) + drawn_rect.top * res_scale,
                            surfaces_rect.bottom, surfaces_rect.top);
        draw_rect.right =
            std::clamp<s32>(static_cast<s32>(surfaces_rect.left) + columns(drawn_rect.right),
                            surfaces_rect.left, surfaces_rect.right);
        draw_rect.bottom = std::clamp<s32>(static_cast<s32>(surfaces_rect.bottom) +
                                               drawn_rect.bottom * res_scale,
                                           surfaces_rect.bottom, surfaces_rect.top);

        // Update viewport
        viewport.x = static_cast<s32>(surfaces_rect.left) + columns(viewport_rect.left);
        viewport.y = static_cast<s32>(surfaces_rect.bottom) + viewport_rect.bottom * res_scale;
        viewport.width = columns(viewport_rect.GetWidth());
        viewport.height = static_cast<s32>(viewport_rect.GetHeight() * res_scale);

        // Scissor checks are window-, not viewport-relative, which means that if the cached texture
        // sub-rect changes, the scissor bounds also need to be updated.
        scissor_rect.left = static_cast<s32>(surfaces_rect.left) + columns(regs.scissor_test.x1);
        scissor_rect.bottom =
            static_cast<s32>(surfaces_rect.bottom + regs.scissor_test.y1 * res_scale);

        // x2, y2 have +1 added to cover the entire pixel area, otherwise you might get cracks when
        // scaling or doing multisampling.
        scissor_rect.right =
            static_cast<s32>(surfaces_rect.left) + columns(regs.scissor_test.x2 + 1);
        scissor_rect.top =
            static_cast<s32>(surfaces_rect.bottom + (regs.scissor_test.y2 + 1) * res_scale);

        if (flip_rect) {
            scissor_rect = scissor_rect.VerticalMirror(height);
        }
    }

    ~FramebufferHelper() {
        Common::Rectangle draw_rect_unscaled{draw_rect / fb->Scale()};
        if (half_width) {
            const u32 scale = fb->Scale();
            draw_rect_unscaled.left = (draw_rect.left * 2 + scale - 1) / scale;
            draw_rect_unscaled.right = (draw_rect.right * 2 + scale - 1) / scale;
        }
        const auto invalidate = [&](SurfaceId surface_id, u32 level) {
            const auto& surface = res_cache->GetSurface(surface_id);
            const SurfaceInterval interval = surface.GetSubRectInterval(draw_rect_unscaled, level);
            const PAddr addr = boost::icl::first(interval);
            const u32 size = boost::icl::length(interval);
            res_cache->InvalidateRegion(addr, size, surface_id);
        };
        if (fb->color_id) {
            invalidate(fb->color_id, fb->color_level);
        }
        if (fb->depth_id) {
            invalidate(fb->depth_id, fb->depth_level);
        }
    }

    typename T::Framebuffer* Framebuffer() const noexcept {
        return fb;
    }

    Common::Rectangle<u32> DrawRect() const noexcept {
        return draw_rect;
    }

    Common::Rectangle<s32> Scissor() const noexcept {
        return scissor_rect;
    }

    ViewportInfo Viewport() const noexcept {
        return viewport;
    }

private:
    RasterizerCache<T>* res_cache;
    typename T::Framebuffer* fb;
    bool half_width; ///< See SurfaceParams
    Common::Rectangle<s32> scissor_rect;
    Common::Rectangle<u32> draw_rect;
    ViewportInfo viewport;
};

} // namespace VideoCore

namespace std {
template <>
struct hash<VideoCore::FramebufferParams> {
    std::size_t operator()(const VideoCore::FramebufferParams& params) const noexcept {
        return params.Hash();
    }
};
} // namespace std
