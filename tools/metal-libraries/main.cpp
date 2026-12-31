// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

// Writes the sources of the shader libraries Metal needs from the start, each with the hash the
// app checks, so the build can compile them ahead of time (see build.sh).

#include <cstdio>
#include <fstream>
#include <string>
#include <fmt/format.h>
#include "honeybee/ios/banner_shaders.h"
#include "honeybee/ios/mii_shaders.h"
#include "video_core/renderer_metal/mini_test.h"
#include "video_core/renderer_metal/mtl_libraries.h"

int main(int argc, char** argv) {
    if (argc != 2) {
        std::fprintf(stderr, "usage: %s <output folder>\n", argv[0]);
        return 1;
    }
    const std::string folder = argv[1];
    auto libraries = Metal::Libraries::All(Metal::Libraries::MakeProfile());
    libraries.push_back({"banners", BannerShaderSource, true});
    libraries.push_back({"miis", MiiShaderSource, true});
    for (const auto& library : libraries) {
        std::ofstream{folder + "/" + library.name + ".metal", std::ios::binary} << library.source;
        std::ofstream{folder + "/" + library.name + ".hash", std::ios::binary}
            << fmt::format("{:016x}", Metal::Libraries::SourceHash(
                                          library.key.empty() ? library.source : library.key));
        if (library.is_plain) {
            std::ofstream{folder + "/" + library.name + ".plain", std::ios::binary};
        }
    }
    // For each group its script, and the libraries it's made of
    std::ofstream groups{folder + "/groups", std::ios::binary};
    for (u32 i = 0; i < Metal::Libraries::FinishedGroups.size(); ++i) {
        const std::string name{Metal::Libraries::FinishedGroups[i]};
        const auto script = Metal::Libraries::PipelinesScript(i);
        std::ofstream{folder + "/" + name + ".mtl4-json", std::ios::binary} << script.text;
        groups << name;
        for (const auto& library : script.libraries) {
            groups << " " << library;
        }
        groups << "\n";
    }
    // For tests: every way to have a shader for a draw, and scripts to finish the blocks with
    for (const auto& library : Metal::MiniTest::All(Metal::Libraries::MakeProfile())) {
        std::ofstream{folder + "/mini/" + library.name + ".metal", std::ios::binary}
            << library.source;
    }
    const auto script = [&folder](const std::string& name, std::string_view key,
                                  std::string_view inside = "") {
        std::ofstream{folder + "/mini/" + name, std::ios::binary}
            << Metal::MiniTest::BlocksScript(key, inside);
    };
    script("blocks.mtlp-json", "");
    script("guess1.mtl4-json", "binary_function_descriptors");
    script("guess2.mtl4-json", "binary_function_descriptors", "function_descriptors");
    script("guess3.mtl4-json", "binary_function_descriptors", "pipeline_descriptors");
    script("guess4.mtl4-json", "binary_function_descriptors", "binary_functions");
    script("guess5.mtl4-json", "binary_functions");
    return 0;
}
