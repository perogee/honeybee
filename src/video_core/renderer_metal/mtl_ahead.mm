// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include <algorithm>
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
#include "video_core/renderer_metal/mtl_common.h"
#include "video_core/renderer_metal/mtl_pipeline_cache.h"
#include "video_core/renderer_metal/mtl_texture_runtime.h"
#include "video_core/renderer_metal/renderer_metal.h"

namespace Metal {

namespace {

std::mutex g_mutex;
Common::WorkThread g_thread; // Under g_mutex
std::atomic_bool g_stop{};
std::atomic_bool g_preparing{};
std::mutex g_wish_mutex; ///< For g_everything and the end of g_preparing
bool g_everything = false;
std::atomic_int g_percent = -1;
/// The thread's while there is one, otherwise under g_mutex
std::unique_ptr<PipelineCache> g_cache;

bool IsOn() {
    // For tests: HONEYBEE_PREPARE=0
    const char* value = std::getenv("HONEYBEE_PREPARE");
    return !value || *value != '0';
}

NSString* const PreparedKey = @"shaders prepared";
NSString* const DeclinedKey = @"shaders not prepared";

/// Whether it was decided for this version's shaders
bool IsDecided(NSString* key) {
    return [[NSUserDefaults.standardUserDefaults stringForKey:key] isEqualToString:FinishedKey()];
}

bool HasFinished() {
    static const bool has = HasFinishedPipelines(MTLCreateSystemDefaultDevice());
    return has;
}

bool WantsEverything() {
    std::scoped_lock lock{g_wish_mutex};
    return g_everything;
}

void CountPrepared() {
    g_percent = std::min(static_cast<int>(g_cache->Prepared() * 100.0), 99);
}

/// Everything, once what every game needs is there.
void PrepareRest() {
    using namespace std::chrono_literals;
    @autoreleasepool {
        g_cache->PrepareEverything();
    }
    while (!g_stop && !g_cache->IsPrepared()) {
        std::this_thread::sleep_for(20ms);
        @autoreleasepool {
            g_cache->CollectWhileWaiting();
        }
        CountPrepared();
    }
    if (g_stop) {
        g_cache->StopPreparing();
        return;
    }
    @autoreleasepool {
        [NSUserDefaults.standardUserDefaults setObject:FinishedKey() forKey:PreparedKey];
    }
}

void Prepare() {
    using namespace std::chrono_literals;
    constexpr auto Longest = 60s;
    Common::SetCurrentThreadName("Shaders");
    const auto start = std::chrono::steady_clock::now();
    @autoreleasepool {
        if (!g_cache) {
            g_cache = std::make_unique<PipelineCache>();
        }
        g_cache->SetAlone(true);
        if (!g_stop) {
            BlitPipelines::Get();
        }
        if (!g_stop) {
            PrepareScreens();
        }
    }
    while (!g_stop && !g_cache->IsPrepared() &&
           (std::chrono::steady_clock::now() - start < Longest || WantsEverything())) {
        std::this_thread::sleep_for(2ms);
        @autoreleasepool {
            g_cache->CollectWhileWaiting();
        }
        if (WantsEverything()) {
            CountPrepared();
        }
    }
    if (!g_stop && g_cache->IsPrepared() && g_cache->WantsCosts()) {
        g_cache->LoadBlocks();
        g_cache->MeasureCosts([] { return g_stop.load(); });
    }
    const std::chrono::duration<double> time = std::chrono::steady_clock::now() - start;
    LOG_INFO(Render, "Metal: what every game needs is {} after {:.1f} s",
             g_cache->IsPrepared() ? "ready" : "partly there", time.count());
    for (bool has_blocks = false;;) {
        bool everything = false;
        {
            std::scoped_lock lock{g_wish_mutex};
            everything = g_everything;
            if (g_stop || (has_blocks && !everything)) {
                g_cache->SetAlone(false);
                g_percent = -1;
                g_preparing = false;
                return;
            }
        }
        if (!everything) {
            g_cache->PrepareBlocks([] { return g_stop || WantsEverything(); });
            has_blocks = true;
            continue;
        }
        PrepareRest();
        std::scoped_lock lock{g_wish_mutex};
        g_everything = false;
        has_blocks = false;
    }
}

} // Anonymous namespace

void PrepareAhead() {
    std::scoped_lock lock{g_mutex};
    if (!IsOn() || g_thread || (g_cache && !g_cache->WantsBlocks() && !g_cache->WantsCosts())) {
        return;
    }
    g_stop = false;
    g_preparing = true;
    {
        std::scoped_lock wish{g_wish_mutex};
        g_everything = !HasFinished() && IsDecided(PreparedKey);
    }
    g_thread = Common::WorkThread{Prepare};
}

bool CanPrepareEverything() {
    return IsOn() && !HasFinished() && !IsDecided(PreparedKey) && !IsDecided(DeclinedKey);
}

void PrepareEverything() {
    std::scoped_lock lock{g_mutex};
    {
        std::scoped_lock wish{g_wish_mutex};
        g_everything = true;
        g_percent = 0;
        if (g_preparing) {
            return; // It goes on with that.
        }
    }
    if (g_thread) {
        g_thread.Join();
    }
    g_stop = false;
    g_preparing = true;
    g_thread = Common::WorkThread{Prepare};
}

void PrepareNoMore() {
    [NSUserDefaults.standardUserDefaults setObject:FinishedKey() forKey:DeclinedKey];
}

std::optional<int> PreparedPercent() {
    const int percent = g_percent;
    return percent < 0 ? std::nullopt : std::optional{percent};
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
    cache->CollectWhileWaiting(); // What just finished doesn't count as compiling.
    if (!IsOn() || g_thread || g_cache || !cache->IsPrepared() || cache->IsCompiling() ||
        cache->NumShaders() > MostShaders) {
        return;
    }
    cache->ForgetGame();
    g_cache = std::move(cache);
}

} // namespace Metal
