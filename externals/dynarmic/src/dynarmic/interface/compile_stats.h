/* This file is part of the dynarmic project.
 * Copyright (c) 2026 MerryMage
 * SPDX-License-Identifier: 0BSD
 */

#pragma once

#include <atomic>
#include <cstdint>

namespace Dynarmic {

/// Cumulative block-compilation statistics over all Jit instances, for host-side profiling.
struct CompileStats {
    std::atomic<std::uint64_t> blocks{0};
    std::atomic<std::uint64_t> ir_instructions{0};
    std::atomic<std::uint64_t> translate_ns{0};
    std::atomic<std::uint64_t> optimize_ns{0};
    std::atomic<std::uint64_t> verify_ns{0};
    std::atomic<std::uint64_t> emit_ns{0};
    std::atomic<std::uint64_t> code_bytes{0};
    std::atomic<std::uint64_t> full_cache_clears{0};
    /// Ahead-of-time compilation (on AotCompiler threads): blocks compiled, time spent, blocks
    /// adopted by their Jit and blocks dropped (invalidated meanwhile or already compiled).
    std::atomic<std::uint64_t> aot_blocks{0};
    std::atomic<std::uint64_t> aot_ns{0};
    std::atomic<std::uint64_t> aot_adopted{0};
    std::atomic<std::uint64_t> aot_dropped{0};
    std::atomic<std::uint64_t> aot_skipped{0};  ///< Could not be compiled (see AotCompiler).
};

CompileStats& GetCompileStats();

}  // namespace Dynarmic
