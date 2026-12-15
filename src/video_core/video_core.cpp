// Copyright 2014-2026 Citra Emulator Project / Azahar Emulator Project
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include <chrono>
#include <cstdio>
#include <cstdlib>
#include <vector>
#include "common/logging/log.h"
#include "common/settings.h"
#include "video_core/gpu.h"
#include "video_core/perf_counters.h"
#ifdef ENABLE_OPENGL
#include "video_core/renderer_opengl/renderer_opengl.h"
#endif
#ifdef ENABLE_SOFTWARE_RENDERER
#include "video_core/renderer_software/renderer_software.h"
#endif
#ifdef ENABLE_VULKAN
#include "video_core/renderer_vulkan/renderer_vulkan.h"
#endif
#include "video_core/video_core.h"

#ifdef ENABLE_SDL2
#include <SDL.h>
#endif

namespace VideoCore {

PerfCounters g_perf_counters;

bool PerfLogEnabled() {
    static const bool enabled = [] {
        const char* path = std::getenv("HONEYBEE_PERF_LOG");
        return path && *path;
    }();
    return enabled;
}

void LogFramePerf(u64 work_us) {
    static std::FILE* file = [] {
        const char* path = std::getenv("HONEYBEE_PERF_LOG");
        std::FILE* f = path && *path ? std::fopen(path, "w") : nullptr;
        if (f) {
            std::fputs("frame,work_us,wall_us", f);
            ForEachCounter([f](const char* name, u64) { std::fprintf(f, ",%s", name); });
            // qpc_us: when the frame ended, on steady_clock (QueryPerformanceCounter on Windows),
            // so rows can be aligned with recordings and PresentMon captures.
            std::fputs(",qpc_us\n", f);
        }
        return f;
    }();
    if (!file) {
        return;
    }

    static u64 frame = 0;
    static auto last_time = std::chrono::steady_clock::now();
    static std::vector<u64> last;
    std::vector<u64> now_values;
    ForEachCounter([&now_values](const char*, u64 value) { now_values.push_back(value); });
    last.resize(now_values.size());

    const auto now = std::chrono::steady_clock::now();
    const auto wall_us =
        std::chrono::duration_cast<std::chrono::microseconds>(now - last_time).count();
    last_time = now;

    std::fprintf(file, "%llu,%llu,%lld", static_cast<unsigned long long>(frame++),
                 static_cast<unsigned long long>(work_us), static_cast<long long>(wall_us));
    for (std::size_t i = 0; i < now_values.size(); ++i) {
        std::fprintf(file, ",%llu", static_cast<unsigned long long>(now_values[i] - last[i]));
    }
    std::fprintf(
        file, ",%lld\n",
        static_cast<long long>(
            std::chrono::duration_cast<std::chrono::microseconds>(now.time_since_epoch()).count()));
    last = std::move(now_values);
    if (frame % 60 == 0) {
        std::fflush(file);
    }
}

std::unique_ptr<RendererBase> CreateRenderer(Frontend::EmuWindow& emu_window,
                                             Frontend::EmuWindow* secondary_window,
                                             Pica::PicaCore& pica, Core::System& system) {
    const auto graphics_api = Settings::GetWorkingGraphicsAPI();
    switch (graphics_api) {
#ifdef ENABLE_SOFTWARE_RENDERER
    case Settings::GraphicsAPI::Software:
        return std::make_unique<SwRenderer::RendererSoftware>(system, pica, emu_window);
#endif
#ifdef ENABLE_VULKAN
    case Settings::GraphicsAPI::Vulkan:
#if defined(ENABLE_SDL2) && !defined(__APPLE__)
        // TODO: When we migrate to SDL3, refactor so that we don't need to init here.
        if (SDL_WasInit(SDL_INIT_VIDEO) == 0) {
            SDL_Init(SDL_INIT_VIDEO);
        }
#endif // ENABLE_SDL2
        return std::make_unique<Vulkan::RendererVulkan>(system, pica, emu_window, secondary_window);
#endif
#ifdef ENABLE_OPENGL
    case Settings::GraphicsAPI::OpenGL:
        return std::make_unique<OpenGL::RendererOpenGL>(system, pica, emu_window, secondary_window);
#endif
    default:
        LOG_CRITICAL(Render,
                     "Unknown or unsupported graphics API {}, falling back to available default",
                     graphics_api);
#ifdef ENABLE_OPENGL
        return std::make_unique<OpenGL::RendererOpenGL>(system, pica, emu_window, secondary_window);
#elif ENABLE_VULKAN
        return std::make_unique<Vulkan::RendererVulkan>(system, pica, emu_window, secondary_window);
#elif ENABLE_SOFTWARE_RENDERER
        return std::make_unique<SwRenderer::RendererSoftware>(system, pica, emu_window);
#else
// TODO: Add a null renderer backend for this, perhaps.
#error "At least one renderer must be enabled."
#endif
    }
}

} // namespace VideoCore
