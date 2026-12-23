// Copyright 2026 Honeybee Emulator Project
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#pragma once

#include <atomic>
#include <chrono>
#include <string>
#include "common/common_types.h"

namespace VideoCore {

/**
 * Lightweight renderer counters for performance investigation.
 * Monotonic totals; consumers compute per-interval deltas by sampling.
 * All fields are relaxed atomics so any thread may bump or read them.
 */
struct PerfCounters {
    /// Draws whose specialized pipeline was not ready when first needed.
    std::atomic<u64> pipeline_misses{0};
    /// Draws where the emulation stalled (or recorded a wait) on a pipeline build.
    std::atomic<u64> pipeline_waits{0};
    /// Draws skipped because no pipeline was ready (async shader mode).
    std::atomic<u64> draws_skipped{0};
    /// Draws rendered with an ubershader fallback pipeline.
    std::atomic<u64> uber_draws{0};
    /**
     * Draws whose fragment config the ubershader cannot render (e.g. shadows) while their
     * specialized pipeline was not ready.
     */
    std::atomic<u64> uber_uncovered_draws{0};
    /// Ubershader pipelines that had to be created on demand (not prewarmed).
    std::atomic<u64> uber_pipelines_on_demand{0};
    /**
     * PICA draw commands (DrawArrays + DrawImmediate). Replays of a movie that stay in sync issue
     * the same ones, so comparing their running totals shows where two replays diverged.
     */
    std::atomic<u64> pica_draws{0};
    /**
     * Sum of the hashes of all PICA command lists processed (only while the frame log is on, see
     * PerfLogEnabled). The command lists carry every draw's state, so replays that stay in sync
     * have identical per-frame values.
     */
    std::atomic<u64> cmdlist_hash{0};
    /// Fast links of graphics pipeline libraries, and their total time (us).
    std::atomic<u64> gpl_links{0};
    std::atomic<u64> gpl_link_us{0};
    /// Draws rendered with a fast-linked (GPL) ubershader pipeline.
    std::atomic<u64> gpl_draws{0};
    /**
     * Hardware-shader draws redirected to the software vertex path because their vertex shader
     * or pipeline was still compiling.
     */
    std::atomic<u64> sw_fallback_draws{0};
    /**
     * Hardware-shader draws whose vertex shader ran on the GPU vertex interpreter (their own
     * vertex shader or its pipeline was still compiling).
     */
    std::atomic<u64> vs_interp_draws{0};
    /// Subsets of uber_draws that exercised fragment lighting / fog / procedural textures.
    std::atomic<u64> uber_lit_draws{0};
    std::atomic<u64> uber_fog_draws{0};
    std::atomic<u64> uber_proctex_draws{0};
    /// Draws with a quick version of their fragment shader (see Shader::quick).
    std::atomic<u64> quick_draws{0};
    /// Newly seen fragment shader configurations.
    std::atomic<u64> new_fs_configs{0};
    /// Newly seen programmable vertex shader configurations.
    std::atomic<u64> new_vs_configs{0};
    /// Graphics pipelines compiled by the driver (including ubershader pipelines).
    std::atomic<u64> pipelines_compiled{0};
    /// Total microseconds spent in vkCreateGraphicsPipelines.
    std::atomic<u64> pipeline_compile_us{0};
    /**
     * Where Metal's part of that time goes (us, summed over threads), as measured by MoltenVK
     * while the per-frame log is on: turning SPIR-V into Metal's source code, compiling the source
     * code, setting the constants of a function, and making the GPU's code.
     */
    std::atomic<u64> metal_translate_us{0};
    std::atomic<u64> metal_source_us{0};
    std::atomic<u64> metal_constants_us{0};
    std::atomic<u64> metal_gpu_code_us{0};
    std::atomic<u64> metal_sources{0}; ///< Source codes compiled
    /// Native Metal renderer, the parts of a draw (ns): framebuffer and textures, shader and
    /// pipeline, encoding, and copying the vertex data on the GPU path.
    std::atomic<u64> metal_setup_ns{0};
    std::atomic<u64> metal_shader_ns{0};
    std::atomic<u64> metal_encode_ns{0};
    std::atomic<u64> metal_vertex_ns{0};
    /// Whole Metal rasterizer calls (ns): draws (both vertex paths), cache flushes/invalidations,
    /// and transfers/fills.
    std::atomic<u64> metal_draw_calls_ns{0};
    std::atomic<u64> metal_cache_calls_ns{0};
    std::atomic<u64> metal_transfer_calls_ns{0};
    /// Draws whose vertex program ran on the GPU, and the time (us) of those the CPU ran.
    /// Fragment shaders made by Bloom (the prebuilt ubershader specialized for one configuration).
    std::atomic<u64> bloom_shaders{0};
    std::atomic<u64> gpu_vertex_draws{0};
    std::atomic<u64> cpu_vertex_us{0};
    /// GPU->CPU surface downloads (each one waits for the GPU to go idle).
    std::atomic<u64> surface_downloads{0};
    /// Surfaces filled on the GPU from one at the same address with another stride.
    std::atomic<u64> stride_copies{0};
    /// Total accelerated + software draws.
    std::atomic<u64> draws{0};
    /// Emulation-thread time (us) spent processing PICA command lists (includes draws).
    std::atomic<u64> cmdlist_us{0};
    /// Emulation-thread time (us) decoding + staging guest textures for upload.
    std::atomic<u64> upload_us{0};
    /// Number of surface uploads.
    std::atomic<u64> uploads{0};
    /// Emulation-thread time (us) spent in surface downloads, including the GPU wait.
    std::atomic<u64> download_us{0};
    /// Emulation-thread time (us) spent in display transfers / texture copies / fills.
    std::atomic<u64> transfer_us{0};
    /**
     * Draws using a PICA geometry shader (always processed on the CPU), their vertex count and
     * the emulation-thread time spent on them.
     */
    std::atomic<u64> gs_draws{0};
    std::atomic<u64> gs_vertices{0};
    std::atomic<u64> gs_draw_us{0};
    std::atomic<u64> gs_gpu_draws{0}; ///< Geometry shader draws that ran on the GPU
    /// Emulation-thread time (us) spent selecting shaders and binding pipelines (Vulkan).
    std::atomic<u64> shader_emu_us{0};
    /**
     * Core-side totals (us): all HLE SVC time (includes IPC), HLE service IPC time (includes
     * GPU command handling), GSP GPU command handling, and frame swap/present.
     */
    std::atomic<u64> hle_svc_us{0};
    std::atomic<u64> hle_ipc_us{0};
    std::atomic<u64> gsp_gpu_us{0};
    std::atomic<u64> swap_us{0};
    /// TEMP: what the frame limiter asked to sleep, and how much longer the sleep took (us).
    std::atomic<u64> limiter_sleep_us{0};
    std::atomic<u64> limiter_oversleep_us{0};
    /**
     * CPU emulation: time inside the ARM JIT (translation + execution, includes SVC time),
     * JIT cache clears / range invalidations (+ bytes), and time in core timing event handlers.
     */
    std::atomic<u64> jit_run_us{0};
    std::atomic<u64> jit_run_core1_us{0}; ///< The part of jit_run_us on the second core
    std::atomic<u64> jit_run_core2_us{0}; ///< And on the New 3DS's third core
    std::atomic<u64> jit_cache_clears{0};
    std::atomic<u64> jit_invalidations{0};
    std::atomic<u64> jit_invalidated_bytes{0};
    std::atomic<u64> timing_event_us{0};
    /// Instructions read by the JIT for translation (each translated instruction is read once).
    std::atomic<u64> jit_translated_instructions{0};
    /**
     * JIT block compilation (dynarmic): blocks and IR instructions compiled, time (us) per
     * stage (translate = decode to IR, optimize = IR passes, verify = IR verification,
     * emit = x64 code generation), bytes of x64 code emitted and full code-cache clears.
     */
    std::atomic<u64> jit_blocks{0};
    std::atomic<u64> jit_ir_instructions{0};
    std::atomic<u64> jit_translate_us{0};
    std::atomic<u64> jit_optimize_us{0};
    std::atomic<u64> jit_verify_us{0};
    std::atomic<u64> jit_emit_us{0};
    std::atomic<u64> jit_code_bytes{0};
    std::atomic<u64> jit_full_clears{0};
    /**
     * Ahead-of-time JIT compilation: blocks compiled on worker threads and their time (us, summed
     * over threads), blocks adopted / dropped by the JIT, and emulation-thread time adopting.
     */
    std::atomic<u64> aot_blocks{0};
    std::atomic<u64> aot_us{0};
    std::atomic<u64> aot_adopted{0};
    std::atomic<u64> aot_dropped{0};
    std::atomic<u64> aot_adopt_us{0};
    std::atomic<u64> aot_idle_adopt_us{0}; ///< Adoption in the frame limiter's idle time.
    std::atomic<u64> nectar_lookups{0};    ///< Exits whose next trace had to be searched for.
    std::atomic<u64> nectar_builds{0};     ///< Traces built while the game runs (not at boot)
    std::atomic<u64> nectar_build_ns{0};   ///< Time for those, in nanoseconds
    /// Time (us) spent blocked waiting for the Vulkan worker thread or the GPU.
    std::atomic<u64> vk_wait_us{0};
    /**
     * Time (us) the GPU spent on the emulated frames, counted after the work has finished. Only
     * measured while the per-frame log is on.
     */
    std::atomic<u64> gpu_us{0};
    /// The part of vk_wait_us spent waiting for the worker thread to record and submit.
    std::atomic<u64> worker_wait_us{0};
    /// Render passes begun.
    std::atomic<u64> render_passes{0};
    /// Passes that ended only because the next draw to the same target covers another area.
    std::atomic<u64> pass_area_restarts{0};
    /// Passes on the target of the pass before, which something else had ended (a copy, say).
    std::atomic<u64> pass_resumes{0};
    /// Pixels of all render areas. Each one is loaded (unless cleared) and stored by its pass.
    std::atomic<u64> pass_pixels{0};
    /// Swarm: copies left out (nothing changed), made to wait, done inside the open pass, and
    /// times the waiting ones went out.
    std::atomic<u64> swarm_skipped{0};
    std::atomic<u64> swarm_deferred{0};
    std::atomic<u64> swarm_tiled{0};
    std::atomic<u64> swarm_flushes{0};
    std::atomic<u64> swarm_snapshots{0};
    std::atomic<u64> swarm_early_submits{0};
    /// With HONEYBEE_METAL_LIGHT_STATS=1: lights of lit draws, those with no specular color, and
    /// those with no color at all (what the shaders' zero skip leaves out).
    std::atomic<u64> lit_lights{0};
    std::atomic<u64> lit_lights_no_specular{0};
    std::atomic<u64> lit_lights_dark{0};
    /// Frames finished by the renderer (thread-safe mirror of RendererBase::current_frame).
    std::atomic<u64> frames_presented{0};
};

/// Global instance, defined in video_core.cpp.
extern PerfCounters g_perf_counters;

/// Calls func(name, value) for every counter, in declaration order.
template <typename Func>
void ForEachCounter(Func&& func) {
    const auto& c = g_perf_counters;
#define HONEYBEE_PERF_COUNTER(name) func(#name, c.name.load(std::memory_order_relaxed))
    HONEYBEE_PERF_COUNTER(pipeline_misses);
    HONEYBEE_PERF_COUNTER(pipeline_waits);
    HONEYBEE_PERF_COUNTER(draws_skipped);
    HONEYBEE_PERF_COUNTER(uber_draws);
    HONEYBEE_PERF_COUNTER(uber_uncovered_draws);
    HONEYBEE_PERF_COUNTER(uber_pipelines_on_demand);
    HONEYBEE_PERF_COUNTER(pica_draws);
    HONEYBEE_PERF_COUNTER(cmdlist_hash);
    HONEYBEE_PERF_COUNTER(gpl_links);
    HONEYBEE_PERF_COUNTER(gpl_link_us);
    HONEYBEE_PERF_COUNTER(gpl_draws);
    HONEYBEE_PERF_COUNTER(sw_fallback_draws);
    HONEYBEE_PERF_COUNTER(vs_interp_draws);
    HONEYBEE_PERF_COUNTER(uber_lit_draws);
    HONEYBEE_PERF_COUNTER(uber_fog_draws);
    HONEYBEE_PERF_COUNTER(uber_proctex_draws);
    HONEYBEE_PERF_COUNTER(quick_draws);
    HONEYBEE_PERF_COUNTER(new_fs_configs);
    HONEYBEE_PERF_COUNTER(new_vs_configs);
    HONEYBEE_PERF_COUNTER(pipelines_compiled);
    HONEYBEE_PERF_COUNTER(pipeline_compile_us);
    HONEYBEE_PERF_COUNTER(metal_translate_us);
    HONEYBEE_PERF_COUNTER(metal_source_us);
    HONEYBEE_PERF_COUNTER(metal_constants_us);
    HONEYBEE_PERF_COUNTER(metal_gpu_code_us);
    HONEYBEE_PERF_COUNTER(metal_sources);
    HONEYBEE_PERF_COUNTER(metal_setup_ns);
    HONEYBEE_PERF_COUNTER(metal_shader_ns);
    HONEYBEE_PERF_COUNTER(metal_encode_ns);
    HONEYBEE_PERF_COUNTER(metal_vertex_ns);
    HONEYBEE_PERF_COUNTER(metal_draw_calls_ns);
    HONEYBEE_PERF_COUNTER(metal_cache_calls_ns);
    HONEYBEE_PERF_COUNTER(metal_transfer_calls_ns);
    HONEYBEE_PERF_COUNTER(bloom_shaders);
    HONEYBEE_PERF_COUNTER(gpu_vertex_draws);
    HONEYBEE_PERF_COUNTER(cpu_vertex_us);
    HONEYBEE_PERF_COUNTER(surface_downloads);
    HONEYBEE_PERF_COUNTER(stride_copies);
    HONEYBEE_PERF_COUNTER(draws);
    HONEYBEE_PERF_COUNTER(cmdlist_us);
    HONEYBEE_PERF_COUNTER(upload_us);
    HONEYBEE_PERF_COUNTER(uploads);
    HONEYBEE_PERF_COUNTER(download_us);
    HONEYBEE_PERF_COUNTER(transfer_us);
    HONEYBEE_PERF_COUNTER(gs_draws);
    HONEYBEE_PERF_COUNTER(gs_vertices);
    HONEYBEE_PERF_COUNTER(gs_draw_us);
    HONEYBEE_PERF_COUNTER(gs_gpu_draws);
    HONEYBEE_PERF_COUNTER(shader_emu_us);
    HONEYBEE_PERF_COUNTER(hle_svc_us);
    HONEYBEE_PERF_COUNTER(hle_ipc_us);
    HONEYBEE_PERF_COUNTER(gsp_gpu_us);
    HONEYBEE_PERF_COUNTER(swap_us);
    HONEYBEE_PERF_COUNTER(limiter_sleep_us);
    HONEYBEE_PERF_COUNTER(limiter_oversleep_us);
    HONEYBEE_PERF_COUNTER(jit_run_us);
    HONEYBEE_PERF_COUNTER(jit_run_core1_us);
    HONEYBEE_PERF_COUNTER(jit_run_core2_us);
    HONEYBEE_PERF_COUNTER(jit_cache_clears);
    HONEYBEE_PERF_COUNTER(jit_invalidations);
    HONEYBEE_PERF_COUNTER(jit_invalidated_bytes);
    HONEYBEE_PERF_COUNTER(timing_event_us);
    HONEYBEE_PERF_COUNTER(jit_translated_instructions);
    HONEYBEE_PERF_COUNTER(jit_blocks);
    HONEYBEE_PERF_COUNTER(jit_ir_instructions);
    HONEYBEE_PERF_COUNTER(jit_translate_us);
    HONEYBEE_PERF_COUNTER(jit_optimize_us);
    HONEYBEE_PERF_COUNTER(jit_verify_us);
    HONEYBEE_PERF_COUNTER(jit_emit_us);
    HONEYBEE_PERF_COUNTER(jit_code_bytes);
    HONEYBEE_PERF_COUNTER(jit_full_clears);
    HONEYBEE_PERF_COUNTER(aot_blocks);
    HONEYBEE_PERF_COUNTER(aot_us);
    HONEYBEE_PERF_COUNTER(aot_adopted);
    HONEYBEE_PERF_COUNTER(aot_dropped);
    HONEYBEE_PERF_COUNTER(aot_adopt_us);
    HONEYBEE_PERF_COUNTER(aot_idle_adopt_us);
    HONEYBEE_PERF_COUNTER(nectar_lookups);
    HONEYBEE_PERF_COUNTER(nectar_builds);
    HONEYBEE_PERF_COUNTER(nectar_build_ns);
    HONEYBEE_PERF_COUNTER(vk_wait_us);
    HONEYBEE_PERF_COUNTER(gpu_us);
    HONEYBEE_PERF_COUNTER(worker_wait_us);
    HONEYBEE_PERF_COUNTER(render_passes);
    HONEYBEE_PERF_COUNTER(pass_area_restarts);
    HONEYBEE_PERF_COUNTER(pass_resumes);
    HONEYBEE_PERF_COUNTER(pass_pixels);
    HONEYBEE_PERF_COUNTER(swarm_skipped);
    HONEYBEE_PERF_COUNTER(swarm_deferred);
    HONEYBEE_PERF_COUNTER(swarm_tiled);
    HONEYBEE_PERF_COUNTER(swarm_flushes);
    HONEYBEE_PERF_COUNTER(swarm_snapshots);
    HONEYBEE_PERF_COUNTER(swarm_early_submits);
    HONEYBEE_PERF_COUNTER(lit_lights);
    HONEYBEE_PERF_COUNTER(lit_lights_no_specular);
    HONEYBEE_PERF_COUNTER(lit_lights_dark);
    HONEYBEE_PERF_COUNTER(frames_presented);
#undef HONEYBEE_PERF_COUNTER
}

/**
 * Appends one CSV row per emulated frame (frame time plus counter deltas) to the file named by the
 * HONEYBEE_PERF_LOG environment variable. No-op when the variable is unset.
 * @param work_us Time spent emulating the frame, excluding frame limiting.
 */
void LogFramePerf(u64 work_us);

/// Starts the frame log over in `path`. Only while no game runs.
void RestartPerfLog(const std::string& path);

/// True when the per-frame log is enabled (HONEYBEE_PERF_LOG set); gates measurement-only work.
bool PerfLogEnabled();

inline void Bump(std::atomic<u64>& counter, u64 amount = 1) {
    counter.fetch_add(amount, std::memory_order_relaxed);
}

/// Adds the time since the last call, in nanoseconds, to a counter (for parts of a function).
class PerfLap {
public:
    PerfLap() : last{std::chrono::steady_clock::now()} {}
    void Lap(std::atomic<u64>& counter) {
        const auto now = std::chrono::steady_clock::now();
        Bump(counter, static_cast<u64>(
                          std::chrono::duration_cast<std::chrono::nanoseconds>(now - last).count()));
        last = now;
    }

private:
    std::chrono::steady_clock::time_point last;
};

/// Adds the lifetime of the scope, in nanoseconds, to a counter.
class ScopedPerfTimerNs {
public:
    explicit ScopedPerfTimerNs(std::atomic<u64>& counter_) : counter{counter_} {}
    ~ScopedPerfTimerNs() {
        lap.Lap(counter);
    }

private:
    std::atomic<u64>& counter;
    PerfLap lap;
};

/// Adds the lifetime of the scope, in microseconds, to a counter.
class ScopedPerfTimer {
public:
    explicit ScopedPerfTimer(std::atomic<u64>& counter_)
        : counter{counter_}, start{std::chrono::steady_clock::now()} {}
    ~ScopedPerfTimer() {
        const auto elapsed = std::chrono::steady_clock::now() - start;
        Bump(counter, static_cast<u64>(
                          std::chrono::duration_cast<std::chrono::microseconds>(elapsed).count()));
    }

private:
    std::atomic<u64>& counter;
    std::chrono::steady_clock::time_point start;
};

} // namespace VideoCore
