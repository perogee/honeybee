// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include <atomic>
#include <cstdlib>
#include <mutex>
#include <string_view>
#include <utility>
#include "common/fast_cores.h"
#include "common/logging/log.h"
#ifdef __APPLE__
#include <mach/mach.h>
#include <mach/mach_time.h>
#include <pthread.h>
#include <sched.h>
#endif

namespace Common::FastCores {

namespace {

/// Frames the device is judged over
constexpr u32 WindowFrames = 30;
/// Slow windows in a row until a warm-up counts as no help
constexpr u32 SlowWindows = 4;
/// Windows it then rests for
constexpr u32 RestWindows = 40;

bool Has(std::string_view word) {
    static const std::string_view asked = [] {
        const char* value = std::getenv("HONEYBEE_FAST_CORES");
        return std::string_view{value ? value : ""};
    }();
    return asked.find(word) != std::string_view::npos;
}

std::atomic<bool> warm{Has("warmup")};
std::atomic<bool> cool{true}; ///< The device isn't getting hot.
std::atomic<u64> exercise_us{0};
std::atomic<u64> beside_queen_us{0};
std::atomic<u32> queen_running{0};
std::atomic<u32> queen_waiting{0};
std::mutex drawing_mutex;
std::function<void()> drawing_warm_up;
std::atomic<u64> frame_number{0};
thread_local u64 counted_frame = 0;
thread_local std::chrono::microseconds used{0}; ///< In counted_frame

} // namespace

void AskFor() {
#ifdef __APPLE__
    if (Has("priority")) {
        sched_param param{};
        param.sched_priority = 45;
        const int result = pthread_setschedparam(pthread_self(), SCHED_RR, &param);
        LOG_INFO(Common, "Fixed priority: {}", result);
    }
    if (Has("deadline")) {
        mach_timebase_info_data_t timebase{};
        mach_timebase_info(&timebase);
        const auto ticks = [&timebase](u64 us) {
            return static_cast<u32>(us * 1000 * timebase.denom / timebase.numer);
        };
        thread_time_constraint_policy_data_t policy{};
        policy.period = ticks(16'667);
        policy.computation = ticks(10'000);
        policy.constraint = ticks(16'000);
        policy.preemptible = 1;
        const kern_return_t result = thread_policy_set(
            pthread_mach_thread_np(pthread_self()), THREAD_TIME_CONSTRAINT_POLICY,
            reinterpret_cast<thread_policy_t>(&policy), THREAD_TIME_CONSTRAINT_POLICY_COUNT);
        LOG_INFO(Common, "Frame deadline: {}", result);
    }
#endif
}

bool WarmsUp() {
    return warm.load(std::memory_order_relaxed);
}

bool ByQueen() {
    static const bool by_queen = Has("queen");
    return by_queen;
}

void QueenHas(u32 running, u32 waiting) {
    queen_running.store(running, std::memory_order_relaxed);
    queen_waiting.store(waiting, std::memory_order_relaxed);
}

u32 QueenRunning() {
    return queen_running.load(std::memory_order_relaxed);
}

u32 QueenWaiting() {
    return queen_waiting.load(std::memory_order_relaxed);
}

bool MayExercise() {
    return WarmsUp() && !(ByQueen() && QueenRunning() + QueenWaiting() > 0);
}

bool WarmsUpGraphics() {
    static const bool graphics = Has("graphics");
    return graphics;
}

bool MayWarmUpGraphics() {
    return WarmsUpGraphics() && cool.load(std::memory_order_relaxed);
}

void SetDrawingWarmUp(std::function<void()> start) {
    std::scoped_lock lock{drawing_mutex};
    drawing_warm_up = std::move(start);
}

void StartDrawingWarmUp() {
    if (!ByQueen() || !MayExercise()) {
        return;
    }
    std::scoped_lock lock{drawing_mutex};
    if (drawing_warm_up) {
        drawing_warm_up();
    }
}

std::chrono::microseconds Limit() {
    static const std::chrono::microseconds limit = [] {
        const char* value = std::getenv("HONEYBEE_WARMUP_US");
        return std::chrono::microseconds{value ? std::atoi(value) : 1'000'000};
    }();
    return limit;
}

std::chrono::microseconds Left() {
    if (const u64 now = frame_number.load(std::memory_order_relaxed); now != counted_frame) {
        counted_frame = now;
        used = {};
    }
    return std::max(Limit() - used, std::chrono::microseconds{0});
}

void Exercise(std::chrono::microseconds duration) {
    Left(); // Starts a new frame's count.
    const auto start = std::chrono::steady_clock::now();
    auto now = start;
    while (now - start < duration && MayExercise()) {
        for (int i = 0; i < 16; ++i) {
#if defined(__aarch64__)
            __asm__ volatile("isb sy"); // Waits without doing much.
#endif
        }
        now = std::chrono::steady_clock::now();
    }
    const auto spent = std::chrono::duration_cast<std::chrono::microseconds>(now - start);
    used += spent;
    exercise_us.fetch_add(static_cast<u64>(spent.count()), std::memory_order_relaxed);
    if (QueenRunning() + QueenWaiting() > 0) {
        beside_queen_us.fetch_add(static_cast<u64>(spent.count()), std::memory_order_relaxed);
    }
}

void NextFrame() {
    frame_number.fetch_add(1, std::memory_order_relaxed);
}

void OnFrame(u64 cpu_us, u64 fast_us, u64 cycles, int heat) {
    static u64 last_cpu = 0;
    static u64 last_fast = 0;
    static u64 last_cycles = 0;
    static u32 frames = 0;
    static u32 slow_windows = 0;
    static u32 rest = 0;
    cool = heat < 1;
    if (!Has("warmup") || ++frames < WindowFrames) {
        return;
    }
    frames = 0;
    const u64 cpu = cpu_us - last_cpu;
    const u64 fast = fast_us - last_fast;
    const u64 mhz = cpu ? (cycles - last_cycles) / cpu : 0;
    last_cpu = cpu_us;
    last_fast = fast_us;
    last_cycles = cycles;
    const bool slow = fast * 100 < cpu * 85 || mhz < 1500;
    if (rest > 0) {
        --rest;
    } else {
        slow_windows = slow ? slow_windows + 1 : 0;
        if (slow_windows >= SlowWindows) {
            slow_windows = 0;
            rest = RestWindows;
        }
    }
    warm = rest == 0 && heat < (ByQueen() ? 1 : 2);
}

u64 ExerciseUs() {
    return exercise_us.load(std::memory_order_relaxed);
}

u64 ExerciseBesideQueenUs() {
    return beside_queen_us.load(std::memory_order_relaxed);
}

} // namespace Common::FastCores
