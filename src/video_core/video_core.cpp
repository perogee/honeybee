// Copyright 2014-2026 Citra Emulator Project / Azahar Emulator Project
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include <chrono>
#include <cstdio>
#include <cstdlib>
#include <string>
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
#ifdef ENABLE_METAL
#include "video_core/renderer_metal/renderer_metal.h"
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

namespace {

// The frame log. Only the emulation thread touches it, and RestartPerfLog only while no game runs.
std::FILE* g_perf_file = nullptr;
bool g_perf_opened = false;
std::string g_perf_path;
u64 g_perf_frame = 0;
std::chrono::steady_clock::time_point g_perf_last_time;
std::vector<u64> g_perf_last;

std::FILE* OpenPerfLog() {
    const char* env = std::getenv("HONEYBEE_PERF_LOG");
    const std::string path = !g_perf_path.empty() ? g_perf_path : env ? env : "";
    std::FILE* f = path.empty() ? nullptr : std::fopen(path.c_str(), "w");
    if (f) {
        std::fputs("frame,work_us,wall_us", f);
        ForEachCounter([f](const char* name, u64) { std::fprintf(f, ",%s", name); });
        // qpc_us: when the frame ended, on steady_clock (QueryPerformanceCounter on Windows),
        // so rows can be aligned with recordings and PresentMon captures.
        std::fputs(",qpc_us\n", f);
    }
    return f;
}

} // Anonymous namespace

void RestartPerfLog(const std::string& path) {
    if (g_perf_file) {
        std::fclose(g_perf_file);
    }
    g_perf_file = nullptr;
    g_perf_opened = false;
    g_perf_path = path;
    g_perf_frame = 0;
    g_perf_last.clear();
}

void LogFramePerf(u64 work_us) {
    if (!g_perf_opened) {
        g_perf_opened = true;
        g_perf_file = OpenPerfLog();
        g_perf_last_time = std::chrono::steady_clock::now();
        // Rows show what changed in their frame, from where the counters are now.
        g_perf_last.clear();
        ForEachCounter([](const char*, u64 value) { g_perf_last.push_back(value); });
    }
    std::FILE* const file = g_perf_file;
    if (!file) {
        return;
    }

    std::vector<u64> now_values;
    ForEachCounter([&now_values](const char*, u64 value) { now_values.push_back(value); });
    g_perf_last.resize(now_values.size());

    const auto now = std::chrono::steady_clock::now();
    const auto wall_us =
        std::chrono::duration_cast<std::chrono::microseconds>(now - g_perf_last_time).count();
    g_perf_last_time = now;

    std::fprintf(file, "%llu,%llu,%lld", static_cast<unsigned long long>(g_perf_frame++),
                 static_cast<unsigned long long>(work_us), static_cast<long long>(wall_us));
    for (std::size_t i = 0; i < now_values.size(); ++i) {
        std::fprintf(file, ",%llu",
                     static_cast<unsigned long long>(now_values[i] - g_perf_last[i]));
    }
    std::fprintf(
        file, ",%lld\n",
        static_cast<long long>(
            std::chrono::duration_cast<std::chrono::microseconds>(now.time_since_epoch()).count()));
    g_perf_last = std::move(now_values);
    if (g_perf_frame % 60 == 0) {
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
#ifdef ENABLE_METAL
    case Settings::GraphicsAPI::Metal:
        return std::make_unique<Metal::RendererMetal>(system, pica, emu_window);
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
