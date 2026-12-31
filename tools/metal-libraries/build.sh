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
    $G/msl_fs_uber_shader_gen.cpp $G/msl_pollen.cpp $G/msl_shader_gen.cpp \
    $G/msl_vs_shader_gen.cpp \
    $G/glsl_shader_gen.cpp $G/glsl_fs_uber_shader_gen.cpp $G/glsl_fs_shader_gen.cpp \
    $G/glsl_shader_decompiler.cpp $G/shader_gen.cpp $G/pica_fs_config.cpp \
    src/video_core/pica/shader_setup.cpp -o "$work/tool"
mkdir "$work/mini" "$work/finishes"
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
    if [[ $name == frame_* ]]; then
        # Functions are missing that the app links to it. If that can't be packed, the app compiles
        # it.
        xcrun -sdk iphoneos metallib "$work/$name.air" -o "$out/$name.metallib" || {
            rm -f "$out/$name.metallib"
            continue
        }
    else
        xcrun -sdk iphoneos metallib "$work/$name.air" -o "$out/$name.metallib"
    fi
    cp "$work/$name.hash" "$out/"
done
# How the compiler writes their names (Pollen::LinkedSteps, LinkedLights)
xcrun -sdk iphoneos metal-nm "$work/frame_0.air" "$work/frame_4.air" | grep linked_ || true
ls -la "$out"

# For tests: mini shaders, some of them with finished code for every GPU. The app does without what
# fails here.
mini() {
    cd "$work/mini"
    time find . -name '*.metal' -print0 | xargs -0 -P 3 -I {} xcrun -sdk iphoneos metal \
        -std=metal3.2 -fmetal-math-mode=safe -fpreserve-invariance -mios-version-min=27.0 \
        -c {} -o {}.air
    for source in *.metal; do
        name=${source%.metal}
        mv "$source.air" "$name.air" || continue
        [ "$name" = mini_linked ] || xcrun -sdk iphoneos metallib "$name.air" -o "$name.metallib"
    done
    xcrun -sdk iphoneos metal-nm mini_linked.air | tee names.txt || true
    grep -oE '_Z[A-Za-z0-9_]*linked_block[0-9][A-Za-z0-9_]*' names.txt | sort -u >mini_names.txt || true
    time xcrun -sdk iphoneos metal-tt -target air64-apple-ios27.0 mini_short.metallib \
        mini.mtlp-json -o mini_ready.binary.metallib ||
        time xcrun -sdk iphoneos metal-tt -target air64-apple-ios27.0 mini.mtlp-json \
            -o mini_ready.binary.metallib || true
    # Whether it also makes pipelines with their format and blending left open
    xcrun -sdk iphoneos metal-tt -target air64-apple-ios27.0 mini_short.metallib \
        mini_open.mtl4-json -o mini_open.binary.metallib || true
    tool=$(xcrun -sdk iphoneos -f metal-tt)
    ls "$(dirname "$tool")" || true
    find "$(dirname "$tool")/.." -type f -print0 | xargs -0 grep -laiE "unspecialized" || true
    strings -a "$tool" | grep -iE "unspecial|mtl4" | head -60 || true
    xcrun -sdk iphoneos metal-lipo mini_ready.binary.metallib -archs || true
    ls -la
    cp ./*.metallib mini_linked.metal mini_names.txt "$out/"
}
# Every finish of the mini shaders, only to see whether they compile and how long they take
finishes() {
    cd "$work/finishes"
    time find . -name '*.metal' -print0 | xargs -0 -P 3 -I {} xcrun -sdk iphoneos metal \
        -std=metal3.2 -fmetal-math-mode=safe -fpreserve-invariance -mios-version-min=27.0 \
        -c {} -o {}.air
    echo "finishes: $(ls ./*.metal | wc -l), compiled: $(ls ./*.air | wc -l)"
    ls -la ./*.air
}
out=$(cd "$out" && pwd)
set +e
(mini)
(finishes)
exit 0
