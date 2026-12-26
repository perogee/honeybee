// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include <atomic>
#include <mutex>
#include <utility>
#include "common/warm_up.h"
#ifdef __APPLE__
#include "common/apple_utils.h"
#endif

namespace Common::WarmUp {

namespace {

std::atomic<bool> on{false};
std::atomic<bool> queen_busy{false};
std::mutex drawing_mutex;
std::function<void()> drawing_start;
std::atomic<u64> frame_number{0};
thread_local u64 counted_frame = 0;
thread_local std::chrono::microseconds used{0}; ///< In counted_frame

} // namespace

bool IsOn() {
    return on.load(std::memory_order_relaxed);
}

bool IsAllowed() {
    return IsOn() && !queen_busy.load(std::memory_order_relaxed);
}

void SetQueenBusy(bool busy) {
    queen_busy.store(busy, std::memory_order_relaxed);
}

void SetDrawingStart(std::function<void()> start) {
    std::scoped_lock lock{drawing_mutex};
    drawing_start = std::move(start);
}

void StartDrawing() {
    if (!IsAllowed()) {
        return;
    }
    std::scoped_lock lock{drawing_mutex};
    if (drawing_start) {
        drawing_start();
    }
}

std::chrono::microseconds Left() {
    if (const u64 now = frame_number.load(std::memory_order_relaxed); now != counted_frame) {
        counted_frame = now;
        used = {};
    }
    return std::max(Limit - used, std::chrono::microseconds{0});
}

void Run(std::chrono::microseconds duration) {
    Left(); // Starts a new frame's count.
    const auto start = std::chrono::steady_clock::now();
    auto now = start;
    while (now - start < duration && IsAllowed()) {
        for (int i = 0; i < 16; ++i) {
#if defined(__aarch64__)
            __asm__ volatile("isb sy"); // Waits without doing much.
#endif
        }
        now = std::chrono::steady_clock::now();
    }
    used += std::chrono::duration_cast<std::chrono::microseconds>(now - start);
}

void NextFrame() {
    const u64 frame = frame_number.fetch_add(1, std::memory_order_relaxed);
#ifdef __APPLE__
    if (constexpr u64 HeatCheck = 30; frame % HeatCheck == 0) {
        on.store(AppleUtils::HeatLevel() == 0, std::memory_order_relaxed);
    }
#else
    static_cast<void>(frame);
#endif
}

} // namespace Common::WarmUp
