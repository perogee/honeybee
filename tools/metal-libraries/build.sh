#!/bin/bash
# Copyright 2026 perogee
# Licensed under GPLv2 or any later version
# Refer to the license.txt file included.

# Compiles the shader libraries Metal needs from the start, with the options the app compiles them
# with at run time (PipelineCache::CompileOptions, or none for the plain ones), into
# <output folder>. Run from the repository.
set -euo pipefail
out=$1
work=$(mktemp -d)
G=src/video_core/shader/generator
# nihstro as in externals/CMakeLists.txt: a system header, with its specialization allowed.
clang++ -std=c++20 -O1 -DFMT_HEADER_ONLY -DXXH_INLINE_ALL -w -Wno-invalid-specialization \
    -Isrc -Iexternals/fmt/include -Iexternals/boost -isystem externals/nihstro/include -Iexternals/xxHash \
    tools/metal-libraries/main.cpp tools/metal-libraries/stubs.cpp \
    $G/msl_fs_uber_shader_gen.cpp $G/msl_shader_gen.cpp $G/msl_vs_shader_gen.cpp \
    $G/glsl_shader_gen.cpp $G/glsl_fs_uber_shader_gen.cpp $G/glsl_fs_shader_gen.cpp \
    $G/glsl_shader_decompiler.cpp $G/shader_gen.cpp $G/pica_fs_config.cpp \
    src/video_core/pica/shader_setup.cpp -o "$work/tool"
"$work/tool" "$work"
mkdir -p "$out"
for source in "$work"/*.metal; do
    name=$(basename "$source" .metal)
    options=(-fmetal-math-mode=safe -fpreserve-invariance)
    if [ -e "$work/$name.plain" ]; then
        options=(-fmetal-math-mode=fast)
    fi
    xcrun -sdk iphoneos metal -std=metal3.2 "${options[@]}" -mios-version-min=27.0 \
        -c "$source" -o "$work/$name.air"
    xcrun -sdk iphoneos metallib "$work/$name.air" -o "$out/$name.metallib"
    cp "$work/$name.hash" "$out/"
done
ls -la "$out"
