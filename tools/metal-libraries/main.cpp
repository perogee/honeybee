// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

// Writes the sources of the shader libraries Metal needs from the start, each with the hash the
// app checks, so the build can compile them ahead of time (see build.sh).

#include <cstdio>
#include <fstream>
#include <string>
#include <fmt/format.h>
#include "video_core/renderer_metal/mtl_libraries.h"

int main(int argc, char** argv) {
    if (argc != 2) {
        std::fprintf(stderr, "usage: %s <output folder>\n", argv[0]);
        return 1;
    }
    const std::string folder = argv[1];
    const auto profile = Metal::Libraries::MakeProfile();
    for (const auto& library : Metal::Libraries::All(profile)) {
        std::ofstream{folder + "/" + library.name + ".metal", std::ios::binary} << library.source;
        std::ofstream{folder + "/" + library.name + ".hash", std::ios::binary}
            << fmt::format("{:016x}", Metal::Libraries::SourceHash(library.source));
    }
    return 0;
}
