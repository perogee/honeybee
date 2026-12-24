// Copyright 2026 Honeybee Emulator Project
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#pragma once

namespace Core::SamplingProfiler {

/**
 * Starts sampling the calling thread's call stack (about once per millisecond) when the
 * HONEYBEE_SAMPLE_PROFILE environment variable names an output path. Each sample is tagged with
 * the current emulated frame so hitches can be profiled on their own. No-op when the variable is
 * unset, when already running, or on platforms other than Windows.
 */
void StartForCurrentThread();

/// Stops sampling and writes <path>.syms (id, symbol) and <path>.samples (frame, leaf-first ids).
void StopAndWrite();

} // namespace Core::SamplingProfiler
