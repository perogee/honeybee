// Copyright 2026 Honeybee Emulator Project
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#pragma once

#include <array>
#include <span>
#include "common/common_types.h"

namespace Pica {

/// What AnalyzeGeometryShader needs to know about the draw.
struct GeometryAnalysisInput {
    std::span<const u32> program;
    std::span<const u32> swizzle;
    u32 entry_point;
    u16 bool_uniforms;
    std::array<u32, 4> loop_counts; ///< x of the integer uniforms: a loop runs x + 1 times
    /// Output registers (in output_mask) and the components of each that the rasterizer uses
    std::array<u8, 16> used_outputs;
};

struct GeometryAnalysis {
    /// Why runs of the program can't be separated, or nullptr when they can.
    const char* problem{};
    u32 max_triangles{}; ///< Most triangles one run can emit
};

/**
 * A geometry shader unit keeps its registers between runs, so in principle each run depends on
 * the one before it. This follows every path through the program to check that it never uses
 * anything left over (nor emits it), in which case the runs can go in any order, and finds out how
 * many triangles a run can emit. Programs it can't follow are reported as a problem.
 *
 * Input registers don't count: programs can't write them, so one that the draw doesn't fill has the
 * same value in all of the draw's runs.
 */
GeometryAnalysis AnalyzeGeometryShader(const GeometryAnalysisInput& input);

} // namespace Pica
