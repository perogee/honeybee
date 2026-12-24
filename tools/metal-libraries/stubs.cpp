// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

// The little of common/ the shader generators call, for the library tool alone.

#include <cstdio>
#include <cstdlib>
#include "common/assert.h"
#include "common/logging/log.h"

namespace Common::Log {

void FmtLogMessageImpl(Class, Level, const char* filename, unsigned int line_num, const char*,
                       fmt::string_view format, const fmt::format_args& args) {
    std::fprintf(stderr, "%s:%u: %s\n", filename, line_num, fmt::vformat(format, args).c_str());
}

void Stop() {}

} // namespace Common::Log
