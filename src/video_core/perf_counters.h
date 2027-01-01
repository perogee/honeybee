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
    /// GPU->CPU surface downloads (each one waits for the GPU to go idle).
    std::atomic<u64> surface_downloads{0};
    /// Surfaces filled on the GPU from one at the same address with another stride.
    std::atomic<u64> stride_copies{0};
    /// Total accelerated + software draws.
    std::atomic<u64> draws{0};
    /// Emulation-thread time (us) spent processing PICA command lists (includes draws).
    std::atomic<u64> cmdlist_us{0};
    /**
     * The whole app, on all threads (Apple only): CPU time (us), the part of it on the fast cores,
     * and the cycles and instructions they ran. Cycles over time is the clock.
     */
    std::atomic<u64> cpu_us{0};
    std::atomic<u64> cpu_fast_us{0};
    std::atomic<u64> cpu_cycles{0};
    std::atomic<u64> cpu_fast_cycles{0};
    std::atomic<u64> cpu_instructions{0};
    /// Emulation-thread time (us) decoding + staging guest textures for upload.
    std::atomic<u64> upload_us{0};
    /// Number of surface uploads.
    std::atomic<u64> uploads{0};
    /// Of those, the ones that went to the GPU before the drawing (Swarm)
    std::atomic<u64> uploads_ahead{0};
    /// What the game read from its files, in bytes: a lot of it comes before new scenes.
    std::atomic<u64> file_bytes{0};
    /// What the GPU did only to stay awake (Metal::GpuAwake). Not in gpu_us.
    std::atomic<u64> awake_us{0};
    /// Pad readings played from a recording: added up, they're the position in it.
    std::atomic<u64> movie_readings{0};
    /// The game touched memory that the GPU's work uses: how often and how long it waited for that
    /// work, how much of it only for work sent later, and how long getting the memory took then.
    std::atomic<u64> access_waits{0};
    std::atomic<u64> access_wait_us{0};
    std::atomic<u64> access_later_us{0};
    std::atomic<u64> access_flush_us{0};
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
    std::atomic<u64> nectar_put_off{0};    ///< Traces that were left to idle time at first
    std::atomic<u64> nectar_idle_builds{0}; ///< Traces built in the frame limiter's idle time
    std::atomic<u64> lists_ahead{0};    ///< Command lists read ahead for their work
    std::atomic<u64> lists_ahead_us{0}; ///< Time for those
    std::atomic<u64> lists_waiting{0};  ///< Later ones of the same picture that were read with them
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
    /// Swarm: pictures that waited, those left out (and their draws), waits something cut short,
    /// and pictures that were needed after all.
    std::atomic<u64> swarm_held{0};
    std::atomic<u64> swarm_dropped{0};
    std::atomic<u64> swarm_dropped_draws{0};
    std::atomic<u64> swarm_forced{0};
    std::atomic<u64> swarm_late{0};
    /// Draws left out because only the right eye would get them
    std::atomic<u64> eye_draws{0};
    /// Draws of which only some rows were drawn, as the right eye would get the others
    std::atomic<u64> eye_narrowed{0};
    /// Swarm: draws that kept the setup of the one before.
    std::atomic<u64> repeated_draws{0};
    /// Draws with their material's shader while their own was made
    std::atomic<u64> material_draws{0};
    /// Metal: times a picture's work went to the GPU early, so newer shaders draw the rest
    std::atomic<u64> uber_pieces{0};
    /// Thousands of pixels that ubershader draws may cover, and the microseconds expected for them
    std::atomic<u64> uber_kpixels{0};
    std::atomic<u64> uber_expected_us{0};
    std::atomic<u64> checkered_draws{0}; ///< Ubershader draws that left blocks of pixels out
    std::atomic<u64> halvings{0};        ///< How often those halved the pixels, added up
    std::atomic<u64> simple_draws{0};    ///< With the ubershader for a shape of layers
    std::atomic<u64> pollen_draws{0};    ///< With a mini shader joined from pieces
    std::atomic<u64> found_stages{0};    ///< Bloom: color stages found in the game's memory
    std::atomic<u64> gap_fills{0};       ///< Pictures those were filled in for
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
    HONEYBEE_PERF_COUNTER(surface_downloads);
    HONEYBEE_PERF_COUNTER(stride_copies);
    HONEYBEE_PERF_COUNTER(draws);
    HONEYBEE_PERF_COUNTER(cmdlist_us);
    HONEYBEE_PERF_COUNTER(cpu_us);
    HONEYBEE_PERF_COUNTER(cpu_fast_us);
    HONEYBEE_PERF_COUNTER(cpu_cycles);
    HONEYBEE_PERF_COUNTER(cpu_fast_cycles);
    HONEYBEE_PERF_COUNTER(cpu_instructions);
    HONEYBEE_PERF_COUNTER(upload_us);
    HONEYBEE_PERF_COUNTER(uploads);
    HONEYBEE_PERF_COUNTER(uploads_ahead);
    HONEYBEE_PERF_COUNTER(file_bytes);
    HONEYBEE_PERF_COUNTER(awake_us);
    HONEYBEE_PERF_COUNTER(movie_readings);
    HONEYBEE_PERF_COUNTER(access_waits);
    HONEYBEE_PERF_COUNTER(access_wait_us);
    HONEYBEE_PERF_COUNTER(access_later_us);
    HONEYBEE_PERF_COUNTER(access_flush_us);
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
    HONEYBEE_PERF_COUNTER(nectar_put_off);
    HONEYBEE_PERF_COUNTER(nectar_idle_builds);
    HONEYBEE_PERF_COUNTER(lists_ahead);
    HONEYBEE_PERF_COUNTER(lists_ahead_us);
    HONEYBEE_PERF_COUNTER(lists_waiting);
    HONEYBEE_PERF_COUNTER(vk_wait_us);
    HONEYBEE_PERF_COUNTER(gpu_us);
    HONEYBEE_PERF_COUNTER(worker_wait_us);
    HONEYBEE_PERF_COUNTER(render_passes);
    HONEYBEE_PERF_COUNTER(pass_area_restarts);
    HONEYBEE_PERF_COUNTER(pass_resumes);
    HONEYBEE_PERF_COUNTER(pass_pixels);
    HONEYBEE_PERF_COUNTER(swarm_held);
    HONEYBEE_PERF_COUNTER(swarm_dropped);
    HONEYBEE_PERF_COUNTER(swarm_dropped_draws);
    HONEYBEE_PERF_COUNTER(swarm_forced);
    HONEYBEE_PERF_COUNTER(swarm_late);
    HONEYBEE_PERF_COUNTER(eye_draws);
    HONEYBEE_PERF_COUNTER(eye_narrowed);
    HONEYBEE_PERF_COUNTER(repeated_draws);
    HONEYBEE_PERF_COUNTER(material_draws);
    HONEYBEE_PERF_COUNTER(uber_pieces);
    HONEYBEE_PERF_COUNTER(uber_kpixels);
    HONEYBEE_PERF_COUNTER(uber_expected_us);
    HONEYBEE_PERF_COUNTER(checkered_draws);
    HONEYBEE_PERF_COUNTER(halvings);
    HONEYBEE_PERF_COUNTER(simple_draws);
    HONEYBEE_PERF_COUNTER(pollen_draws);
    HONEYBEE_PERF_COUNTER(found_stages);
    HONEYBEE_PERF_COUNTER(gap_fills);
    HONEYBEE_PERF_COUNTER(frames_presented);
#undef HONEYBEE_PERF_COUNTER
}

/**
 * Appends one CSV row per emulated frame (frame time plus counter deltas) to the frame log. No-op
 * without one (see RestartPerfLog).
 * @param work_us Time spent emulating the frame, excluding frame limiting.
 */
void LogFramePerf(u64 work_us);

/// Starts the frame log over in `path`. Only while no game runs.
void RestartPerfLog(const std::string& path);

/// True when the per-frame log is on; gates measurement-only work.
bool PerfLogEnabled();

inline void Bump(std::atomic<u64>& counter, u64 amount = 1) {
    counter.fetch_add(amount, std::memory_order_relaxed);
}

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
