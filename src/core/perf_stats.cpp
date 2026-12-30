// Copyright 2017-2026 Citra Emulator Project / Azahar Emulator Project
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include <algorithm>
#include <chrono>
#include <cstdlib>
#include <iterator>
#include <mutex>
#include <numeric>
#include <sstream>
#include <thread>
#include <fmt/chrono.h>
#include <fmt/format.h>
#include "common/file_util.h"
#include "common/settings.h"
#include "common/warm_up.h"
#include "core/core_timing.h"
#include "core/perf_stats.h"
#include "video_core/perf_counters.h"
#include "video_core/gpu.h"

#ifdef _WIN32
#include <windows.h>
#ifndef CREATE_WAITABLE_TIMER_HIGH_RESOLUTION
#define CREATE_WAITABLE_TIMER_HIGH_RESOLUTION 0x00000002
#endif
#endif

using namespace std::chrono_literals;
using DoubleSecs = std::chrono::duration<double, std::chrono::seconds::period>;
using std::chrono::duration_cast;
using std::chrono::microseconds;

constexpr double FRAME_LENGTH = 1.0 / SCREEN_REFRESH_RATE;
// Purposefully ignore the first five frames, as there's a significant amount of overhead in
// booting that we shouldn't account for
constexpr std::size_t IgnoreFrames = 5;

namespace {

/// Windows rounds a plain sleep up to its timer tick, about 15.6 ms, so frames came out uneven.
void Sleep(microseconds duration) {
#ifdef _WIN32
    thread_local const HANDLE timer = CreateWaitableTimerExW(
        nullptr, nullptr, CREATE_WAITABLE_TIMER_HIGH_RESOLUTION, TIMER_ALL_ACCESS);
    if (timer) {
        LARGE_INTEGER due;
        due.QuadPart = -static_cast<LONGLONG>(duration.count()) * 10; // Relative, in 100 ns
        if (SetWaitableTimer(timer, &due, 0, nullptr, nullptr, FALSE)) {
            WaitForSingleObject(timer, INFINITE);
            return;
        }
    }
#endif
    std::this_thread::sleep_for(duration);
}

/// Sleeps until then, but wakes for a warm-up right before it.
void SleepAndWarmUp(std::chrono::steady_clock::time_point end) {
    using Clock = std::chrono::steady_clock;
    // The longer a sleep, the later it can end, so the last ones are short.
    const auto warm_up = end - Common::WarmUp::Left();
    for (auto left = warm_up - Clock::now(); left > 200us; left = warm_up - Clock::now()) {
        Sleep(duration_cast<microseconds>(left) * 2 / 3);
    }
    if (const auto left = end - Clock::now(); left > left.zero()) {
        Common::WarmUp::StartDrawing();
        Common::WarmUp::Run(duration_cast<microseconds>(left));
    }
    if (const auto left = end - Clock::now(); left > left.zero()) {
        Sleep(duration_cast<microseconds>(left)); // It ended early.
    }
}

void SleepPrecisely(microseconds duration) {
    if (Common::WarmUp::IsOn()) {
        SleepAndWarmUp(std::chrono::steady_clock::now() + duration);
    } else {
        Sleep(duration);
    }
}

} // Anonymous namespace

namespace Core {

bool PerfStats::game_frames_updated = true;

PerfStats::PerfStats(u64 title_id) : title_id(title_id) {}

PerfStats::~PerfStats() {
    if (!Settings::values.record_frame_times || title_id == 0) {
        return;
    }

    const std::time_t t = std::time(nullptr);
    std::ostringstream stream;
    std::copy(perf_history.begin() + IgnoreFrames, perf_history.begin() + current_index,
              std::ostream_iterator<double>(stream, "\n"));
    const std::string& path = FileUtil::GetUserPath(FileUtil::UserPath::LogDir);
    // %F Date format expanded is "%Y-%m-%d"
    const std::string filename =
        fmt::format("{}/{:%F-%H-%M}_{:016X}.csv", path, *std::localtime(&t), title_id);
    FileUtil::IOFile file(filename, "w");
    file.WriteString(stream.str());
}

void PerfStats::BeginSVCProcessing() {
    start_svc_time = Clock::now();
}

void PerfStats::EndSVCProcessing() {
    const auto elapsed_hle_svc_us = Clock::now() - start_svc_time;
    accumulated_svc_time += elapsed_hle_svc_us;
    VideoCore::Bump(VideoCore::g_perf_counters.hle_svc_us,
                    static_cast<u64>(std::chrono::duration_cast<std::chrono::microseconds>(
                                         elapsed_hle_svc_us)
                                         .count()));
}

void PerfStats::BeginIPCProcessing() {
    start_ipc_time = Clock::now();
}

void PerfStats::EndIPCProcessing() {
    const auto elapsed_hle_ipc_us = Clock::now() - start_ipc_time;
    accumulated_ipc_time += elapsed_hle_ipc_us;
    VideoCore::Bump(VideoCore::g_perf_counters.hle_ipc_us,
                    static_cast<u64>(std::chrono::duration_cast<std::chrono::microseconds>(
                                         elapsed_hle_ipc_us)
                                         .count()));
}

void PerfStats::BeginGPUProcessing() {
    start_gpu_time = Clock::now();
}

void PerfStats::EndGPUProcessing() {
    const auto elapsed_gsp_gpu_us = Clock::now() - start_gpu_time;
    accumulated_gpu_time += elapsed_gsp_gpu_us;
    VideoCore::Bump(VideoCore::g_perf_counters.gsp_gpu_us,
                    static_cast<u64>(std::chrono::duration_cast<std::chrono::microseconds>(
                                         elapsed_gsp_gpu_us)
                                         .count()));
}

void PerfStats::StartSwap() {
    start_swap_time = Clock::now();
}

void PerfStats::EndSwap() {
    const auto elapsed_swap_us = Clock::now() - start_swap_time;
    accumulated_swap_time += elapsed_swap_us;
    VideoCore::Bump(VideoCore::g_perf_counters.swap_us,
                    static_cast<u64>(std::chrono::duration_cast<std::chrono::microseconds>(
                                         elapsed_swap_us)
                                         .count()));
}

void PerfStats::BeginSystemFrame() {
    std::scoped_lock lock{object_mutex};

    frame_begin = Clock::now();
}

void PerfStats::EndSystemFrame() {
    std::scoped_lock lock{object_mutex};

    auto frame_end = Clock::now();
    const auto frame_time = frame_end - frame_begin;
    if (current_index < perf_history.size()) {
        perf_history[current_index++] =
            std::chrono::duration<double, std::milli>(frame_time).count();
    }
    accumulated_frametime += frame_time;
    system_frames += 1;

    // TODO: Track previous frame times in a less stupid way. -OS
    previous_previous_frame_length = previous_frame_length;

    previous_frame_length = frame_end - previous_frame_end;
    previous_frame_end = frame_end;
}

void PerfStats::EndGameFrame() {
    std::scoped_lock lock{object_mutex};

    game_frames += 1;
    PerfStats::game_frames_updated = true;
}

double PerfStats::GetMeanFrametime() const {
    std::scoped_lock lock{object_mutex};

    if (current_index <= IgnoreFrames) {
        return 0;
    }

    const double sum = std::accumulate(perf_history.begin() + IgnoreFrames,
                                       perf_history.begin() + current_index, 0.0);
    return sum / static_cast<double>(current_index - IgnoreFrames);
}

PerfStats::Results PerfStats::GetAndResetStats(microseconds current_system_time_us) {
    std::scoped_lock lock{object_mutex};

    const auto now = Clock::now();
    // Walltime elapsed since stats were reset
    const auto interval = duration_cast<DoubleSecs>(now - reset_point).count();

    const auto system_us_per_second = (current_system_time_us - reset_point_system_us) / interval;

    last_stats.system_fps = static_cast<double>(system_frames) / interval;
    last_stats.game_fps = static_cast<double>(game_frames) / interval;
    last_stats.time_vblank_interval =
        system_frames ? (duration_cast<DoubleSecs>(accumulated_frametime).count() /
                         static_cast<double>(system_frames))
                      : 0;
    last_stats.time_hle_svc =
        system_frames
            ? (duration_cast<DoubleSecs>(accumulated_svc_time - accumulated_ipc_time).count() /
               static_cast<double>(system_frames))
            : 0;
    last_stats.time_hle_ipc =
        system_frames
            ? (duration_cast<DoubleSecs>(accumulated_ipc_time - accumulated_gpu_time).count() /
               static_cast<double>(system_frames))
            : 0;
    last_stats.time_gpu = system_frames ? (duration_cast<DoubleSecs>(accumulated_gpu_time).count() /
                                           static_cast<double>(system_frames))
                                        : 0;
    last_stats.time_swap = system_frames
                               ? (duration_cast<DoubleSecs>(accumulated_swap_time).count() /
                                  static_cast<double>(system_frames))
                               : 0;

    last_stats.time_remaining =
        system_frames ? (duration_cast<DoubleSecs>((accumulated_frametime - accumulated_svc_time) -
                                                   accumulated_swap_time)
                             .count() /
                         static_cast<double>(system_frames))
                      : 0;
    last_stats.emulation_speed = system_us_per_second.count() / 1'000'000.0;
    last_stats.artic_transmitted = static_cast<double>(artic_transmitted) / interval;
    last_stats.artic_events.raw = artic_events.raw | prev_artic_event.raw;

    // Reset counters
    reset_point = now;
    reset_point_system_us = current_system_time_us;
    accumulated_frametime = Clock::duration::zero();
    system_frames = 0;
    accumulated_svc_time = Clock::duration::zero();
    accumulated_ipc_time = Clock::duration::zero();
    accumulated_gpu_time = Clock::duration::zero();
    accumulated_swap_time = Clock::duration::zero();
    game_frames = 0;
    artic_transmitted = 0;
    prev_artic_event.raw &= artic_events.raw;

    return last_stats;
}

PerfStats::Results PerfStats::GetLastStats() {
    std::scoped_lock lock{object_mutex};

    return last_stats;
}

double PerfStats::GetLastFrameTimeScale() const {
    std::scoped_lock lock{object_mutex};

    return duration_cast<DoubleSecs>(previous_frame_length).count() / FRAME_LENGTH;
}

double PerfStats::GetStableFrameTimeScale() const {
    std::scoped_lock lock{object_mutex};

    const double stable_previous_frame_length =
        (duration_cast<DoubleSecs>(previous_frame_length).count() +
         duration_cast<DoubleSecs>(previous_previous_frame_length).count()) /
        2;
    return stable_previous_frame_length / FRAME_LENGTH;
}

void FrameLimiter::WaitOnce() {
    if (frame_advancing_enabled) {
        // Frame advancing is enabled: wait on event instead of doing framelimiting
        frame_advance_event.Wait();
        frame_advance_event.Reset();
    }
}

void FrameLimiter::DoFrameLimiting(microseconds current_system_time_us) {
    if (frame_advancing_enabled) {
        // Frame advancing is enabled: wait on event instead of doing framelimiting
        frame_advance_event.Wait();
        frame_advance_event.Reset();
        return;
    }

    auto now = Clock::now();
    double sleep_scale = Settings::GetFrameLimit() / 100.0;

    if (Settings::GetFrameLimit() == 0) {
        return;
    }

    // Max lag caused by slow frames. Shouldn't be more than the length of a frame at the current
    // speed percent or it will clamp too much and prevent this from properly limiting to that
    // percent. High values means it'll take longer after a slow frame to recover and start limiting
    const microseconds max_lag_time_us = duration_cast<microseconds>(
        std::chrono::duration<double, std::chrono::microseconds::period>(25ms / sleep_scale));
    frame_limiting_delta_err += duration_cast<microseconds>(
        std::chrono::duration<double, std::chrono::microseconds::period>(
            (current_system_time_us - previous_system_time_us) / sleep_scale));
    frame_limiting_delta_err -= duration_cast<microseconds>(now - previous_walltime);
    if (current_system_time_us < previous_system_time_us) {
        is_starting = true; // Another game, whose time begins again
    }
    if (frame_limiting_delta_err <= -max_lag_time_us) {
        head_start = microseconds::zero(); // It's somewhere else now.
    }
    frame_limiting_delta_err =
        std::clamp(frame_limiting_delta_err, -max_lag_time_us, max_lag_time_us);
    GetAhead();

    // Idle work first, leaving a millisecond for sleep granularity; it counts like sleeping.
    if (idle_task && frame_limiting_delta_err > 1ms) {
        idle_task(frame_limiting_delta_err - 1ms);
        const auto now_after_work = Clock::now();
        frame_limiting_delta_err -= duration_cast<microseconds>(now_after_work - now);
        now = now_after_work;
    }

    if (frame_limiting_delta_err > microseconds::zero()) {
        SleepPrecisely(frame_limiting_delta_err);
        auto now_after_sleep = Clock::now();
        frame_limiting_delta_err -= duration_cast<microseconds>(now_after_sleep - now);
        now = now_after_sleep;
    }

    previous_system_time_us = current_system_time_us;
    previous_walltime = now;
}

void FrameLimiter::GetAhead() {
    // For tests, HONEYBEE_HEAD_START: 0 for none, 1 for slowly as a game starts, too
    static const char set = [] {
        const char* value = std::getenv("HONEYBEE_HEAD_START");
        return value ? *value : '\0';
    }();
    constexpr microseconds a_frame{16667};
    constexpr microseconds most_at_once{200};
    if (set == '0' || frame_limiting_delta_err <= microseconds::zero()) {
        return;
    }
    const bool at_once = is_starting && set != '1';
    const microseconds less = std::min(
        {frame_limiting_delta_err, at_once ? a_frame : most_at_once, a_frame - head_start});
    frame_limiting_delta_err -= less;
    head_start += less;
    is_starting &= head_start < a_frame;
}

void FrameLimiter::SetIdleTask(std::function<void(std::chrono::microseconds)> task) {
    idle_task = std::move(task);
}

bool FrameLimiter::IsFrameAdvancing() const {
    return frame_advancing_enabled;
}

void FrameLimiter::SetFrameAdvancing(bool value) {
    const bool was_enabled = frame_advancing_enabled.exchange(value);
    if (was_enabled && !value) {
        // Set the event to let emulation continue
        frame_advance_event.Set();
    }
}

void FrameLimiter::AdvanceFrame() {
    frame_advance_event.Set();
}

} // namespace Core
