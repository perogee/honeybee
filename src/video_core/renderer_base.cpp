// Copyright 2015-2026 Citra Emulator Project / Azahar Emulator Project
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include <algorithm>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <set>
#include <string>
#include <fmt/format.h>
#include "common/logging/log.h"
#include "common/settings.h"
#include "common/warm_up.h"
#include "core/core.h"
#include "core/frontend/emu_window.h"
#include "core/tracer/recorder.h"
#include "video_core/debug_utils/debug_utils.h"
#include "video_core/perf_counters.h"
#include "video_core/renderer_base.h"

namespace VideoCore {

RendererBase::RendererBase(Core::System& system_, Frontend::EmuWindow& window,
                           Frontend::EmuWindow* secondary_window_)
    : system{system_}, render_window{window}, secondary_window{secondary_window_} {}

RendererBase::~RendererBase() = default;

u32 RendererBase::GetResolutionScaleFactor() {
    const auto graphics_api = Settings::GetWorkingGraphicsAPI();
    if (graphics_api == Settings::GraphicsAPI::Software) {
        // Software renderer always render at native resolution
        return 1;
    }

    // For tests: HONEYBEE_RESOLUTION=16 renders at 16 times the 3DS's own resolution, also above
    // the settings' maximum.
    static const u32 for_tests = [] {
        const char* const wanted = std::getenv("HONEYBEE_RESOLUTION");
        return wanted ? static_cast<u32>(std::strtoul(wanted, nullptr, 10)) : 0;
    }();
    if (for_tests != 0) {
        return for_tests;
    }

    const u32 scale_factor = Settings::values.resolution_factor.GetValue();
    return scale_factor != 0 ? scale_factor
                             : render_window.GetFramebufferLayout().GetScalingRatio();
}

void RendererBase::UpdateCurrentFramebufferLayout(bool is_portrait_mode) {
    const auto update_layout = [is_portrait_mode](Frontend::EmuWindow& window) {
        const Layout::FramebufferLayout& layout = window.GetFramebufferLayout();
        window.UpdateCurrentFramebufferLayout(layout.width, layout.height, is_portrait_mode);
    };
    update_layout(render_window);
    if (secondary_window != nullptr) {
        update_layout(*secondary_window);
    }
}

void RendererBase::RequestFrameScreenshot() {
    static const auto frames = [] {
        std::set<u64> set;
        const char* list = std::getenv("HONEYBEE_SCREENSHOT_FRAMES");
        for (const char* p = list ? list : ""; *p;) {
            char* end = nullptr;
            const unsigned long long frame = std::strtoull(p, &end, 10);
            if (end == p) {
                ++p;
                continue;
            }
            set.insert(frame);
            p = end;
        }
        return set;
    }();
    static const char* dir = std::getenv("HONEYBEE_SCREENSHOT_DIR");
    // The frame being presented now: the perf log row it ends gets this number.
    const u64 frame =
        VideoCore::g_perf_counters.frames_presented.load(std::memory_order_relaxed) + 1;
    if (!dir || !frames.contains(frame) || settings.screenshot_requested) {
        return;
    }
    // With HONEYBEE_SCREENSHOT_WINDOW the picture is laid out like the window, mirrors included.
    static const bool like_window = std::getenv("HONEYBEE_SCREENSHOT_WINDOW") != nullptr;
    const auto layout =
        like_window ? render_window.GetFramebufferLayout()
                    : Layout::FrameLayoutFromResolutionScale(GetResolutionScaleFactor(), false);
    frame_screenshot.assign(static_cast<std::size_t>(layout.width) * layout.height * 4, 0);
    const std::string path = fmt::format("{}/frame-{:06}.bmp", dir, frame);
    const u32 width = layout.width;
    const u32 height = layout.height;
    RequestScreenshot(
        frame_screenshot.data(),
        [this, path, width, height](bool invert_y) {
            // 32-bit BMP of the BGRA pixels; a negative height marks rows stored top-down.
            std::FILE* file = std::fopen(path.c_str(), "wb");
            if (!file) {
                LOG_ERROR(Render, "Can't write {}", path);
                return;
            }
            const u32 data_size = width * height * 4;
            const s32 bmp_height = invert_y ? static_cast<s32>(height) : -static_cast<s32>(height);
            const u32 file_size = 54 + data_size;
            u8 header[54] = {'B', 'M'};
            const auto put32 = [&header](int at, u32 value) {
                std::memcpy(header + at, &value, 4);
            };
            put32(2, file_size);
            put32(10, 54);
            put32(14, 40);
            put32(18, width);
            put32(22, static_cast<u32>(bmp_height));
            header[26] = 1;  // planes
            header[28] = 32; // bits per pixel
            put32(34, data_size);
            std::fwrite(header, 1, sizeof(header), file);
            std::fwrite(frame_screenshot.data(), 1, data_size, file);
            std::fclose(file);
            LOG_INFO(Render, "Frame screenshot saved to {}", path);
        },
        layout);
}

void RendererBase::EndFrame() {
    current_frame++;
    VideoCore::Bump(VideoCore::g_perf_counters.frames_presented);

    const bool elsewhere = frame_end_elsewhere.load(std::memory_order_relaxed);
    if (!elsewhere) {
        system.perf_stats->EndSystemFrame();
    }
    const auto now = std::chrono::steady_clock::now().time_since_epoch().count();
    VideoCore::LogFramePerf(
        static_cast<u64>(std::chrono::duration_cast<std::chrono::microseconds>(
                             std::chrono::steady_clock::duration{now - frame_work_start.load()})
                             .count()));
    Common::WarmUp::NextFrame();
    render_window.PollEvents();
    if (!elsewhere) {
        FinishFrame();
    }
}

void RendererBase::FinishFrame() {
    if (frame_end_elsewhere.load(std::memory_order_relaxed)) {
        system.perf_stats->EndSystemFrame();
    }
    render_window.OnFrameEnd();

    system.frame_limiter.DoFrameLimiting(system.CoreTiming().GetGlobalTimeUs());
    system.perf_stats->BeginSystemFrame();
    frame_work_start = std::chrono::steady_clock::now().time_since_epoch().count();
}

bool RendererBase::IsScreenshotPending() const {
    return settings.screenshot_requested;
}

void RendererBase::RequestScreenshot(void* data, std::function<void(bool)> callback,
                                     const Layout::FramebufferLayout& layout) {
    if (settings.screenshot_requested) {
        LOG_ERROR(Render, "A screenshot is already requested or in progress, ignoring the request");
        return;
    }
    settings.screenshot_bits = data;
    settings.screenshot_complete_callback = callback;
    settings.screenshot_framebuffer_layout = layout;
    settings.screenshot_requested = true;
}
} // namespace VideoCore
