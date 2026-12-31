// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include <atomic>
#include <chrono>
#include <cstdlib>
#include <memory>
#include <mutex>
#include <thread>
#include <utility>
#include "common/logging/log.h"
#include "common/thread.h"
#include "common/work_thread.h"
#include "video_core/renderer_metal/mtl_ahead.h"
#include "video_core/renderer_metal/mtl_pipeline_cache.h"
#include "video_core/renderer_metal/mtl_texture_runtime.h"
#include "video_core/renderer_metal/renderer_metal.h"

namespace Metal {

namespace {

std::mutex g_mutex;
Common::WorkThread g_thread; // Under g_mutex
std::atomic_bool g_stop{};
std::atomic_bool g_preparing{};
/// The thread's while there is one, otherwise under g_mutex
std::unique_ptr<PipelineCache> g_cache;

bool IsOn() {
    // For tests: HONEYBEE_PREPARE=0
    const char* value = std::getenv("HONEYBEE_PREPARE");
    return !value || *value != '0';
}

void Prepare() {
    using namespace std::chrono_literals;
    constexpr auto Longest = 60s;
    Common::SetCurrentThreadName("Shaders");
    const auto start = std::chrono::steady_clock::now();
    @autoreleasepool {
        g_cache = std::make_unique<PipelineCache>();
        g_cache->SetAlone(true);
        if (!g_stop) {
            BlitPipelines::Get();
        }
        if (!g_stop) {
            PrepareScreens();
        }
    }
    while (!g_stop && !g_cache->IsPrepared() &&
           std::chrono::steady_clock::now() - start < Longest) {
        std::this_thread::sleep_for(2ms);
        @autoreleasepool {
            g_cache->CollectWhileWaiting();
        }
    }
    if (!g_stop && g_cache->IsPrepared()) {
        g_cache->MeasureUbershaders();
    }
    const std::chrono::duration<double> time = std::chrono::steady_clock::now() - start;
    LOG_INFO(Render, "Metal: what every game needs is {} after {:.1f} s",
             g_cache->IsPrepared() ? "ready" : "partly there", time.count());
    g_cache->SetAlone(false);
    g_preparing = false;
}

} // Anonymous namespace

void PrepareAhead() {
    std::scoped_lock lock{g_mutex};
    if (!IsOn() || g_thread || g_cache) {
        return;
    }
    g_stop = false;
    g_preparing = true;
    g_thread = Common::WorkThread{Prepare};
}

bool IsPreparing() {
    return g_preparing;
}

std::unique_ptr<PipelineCache> TakePipelineCache() {
    std::scoped_lock lock{g_mutex};
    g_stop = true;
    g_thread.Join();
    return g_cache ? std::move(g_cache) : std::make_unique<PipelineCache>();
}

void KeepPipelineCache(std::unique_ptr<PipelineCache> cache) {
    // More than any one game has. They'd only take up memory.
    constexpr std::size_t MostShaders = 2000;
    std::scoped_lock lock{g_mutex};
    if (!IsOn() || g_thread || g_cache || !cache->IsPrepared() || cache->IsCompiling() ||
        cache->NumShaders() > MostShaders) {
        return;
    }
    cache->ForgetGame();
    g_cache = std::move(cache);
}

} // namespace Metal
