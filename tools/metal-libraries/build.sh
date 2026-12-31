#!/bin/bash
# Copyright 2026 perogee
# Licensed under GPLv2 or any later version
# Refer to the license.txt file included.

# Compiles the shader libraries Metal needs from the start, with the options the app compiles them
# with at run time (PipelineCache::CompileOptions, or none for the plain ones), into
# <output folder>. Then finishes the pipelines draws need first for every GPU the app runs on,
# into <output folder>/finished. Run from the repository.
# usage: build.sh <output folder> [folder that keeps finished pipelines between builds]
set -euo pipefail
out=$1
kept=${2:-}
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
library() {
    set -euo pipefail
    source=$1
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
            return 0
        }
    else
        xcrun -sdk iphoneos metallib "$work/$name.air" -o "$out/$name.metallib"
    fi
    cp "$work/$name.hash" "$out/"
}
export -f library
export work out
time find "$work" -maxdepth 1 -name '*.metal' -print0 | xargs -0 -P 3 -I {} bash -c 'library "$1"' _ {}
# How the compiler writes their names (Pollen::LinkedSteps, LinkedLights)
xcrun -sdk iphoneos metal-nm "$work/frame_0.air" "$work/frame_4.air" | grep linked_ || true
ls -la "$out"
out=$(cd "$out" && pwd)

# The GPUs of what iOS 27 runs on that has Metal 4: A14 and M1 or later. Phones and the smaller
# tablets have a p, the others a g.
gpus="g13p g13g g14p g14g g15p g15g g16p g16g g17p g17g g18p g18g g19p"
first=g14p # The others are packed as patches for it.

# One GPU's: only what's made of the same libraries by the same compiler is found by the app, so
# those are kept with it.
finish() {
    cd "$libraries"
    file=applegpu_$1.metallib
    if [ ! -s "$file" ]; then
        start=$SECONDS
        xcrun -sdk iphoneos metal-tt -target air64-apple-ios27.0 -arch "applegpu_$1" \
            pipelines.mtl4-json -o "$work/$file" >"$work/$1.log" 2>&1 ||
            { echo "finishing for $1 failed:"; tail -5 "$work/$1.log"; return 0; }
        mv "$work/$file" "$file"
        echo "finished for $1 in $((SECONDS - start)) s: $(wc -c <"$file") bytes"
    fi
}
export -f finish
finished() {
    key=$( (cat "$work"/*.hash "$work/pipelines.mtl4-json"; xcrun -sdk iphoneos metal --version |
        grep "metal version") |
        shasum -a 256 | cut -c1-16)
    export libraries=${kept:-$work/kept}/$key
    if [ ! -d "$libraries" ]; then
        [ -z "$kept" ] || rm -rf "${kept:?}"/*
        mkdir -p "$libraries"
        cp "$out"/{vs_trivial,vs_interpreter,uber_*,ready_*}.metallib "$work/pipelines.mtl4-json" \
            "$libraries/"
    fi
    time (echo "$gpus" | tr ' ' '\n' | xargs -P 3 -I {} bash -c 'finish "$1"' _ {})
    cp "$libraries"/{vs_trivial,vs_interpreter,uber_*,ready_*}.metallib "$out/"
    # Most of it is the same for all of them.
    cd "$libraries" || return 1
    [ -s "applegpu_$first.metallib" ] || return 1
    mkdir -p "$out/finished"
    pack() {
        cd "$libraries"
        file=applegpu_$1
        [ -s "$file.metallib" ] || return 0
        if [ ! -s "$file.zst" ]; then
            option=--patch-from=applegpu_$first.metallib
            [ "$1" != "$first" ] || option=--long=27
            zstd -q -f -19 "$option" "$file.metallib" -o "$file.zst" || return 0
        fi
        cp "$file.zst" "$out/finished/"
    }
    export -f pack
    export first
    time (echo "$gpus" | tr ' ' '\n' | xargs -P 3 -I {} bash -c 'pack "$1"' _ {})
    echo "$key" >"$out/finished/key"
    echo "applegpu_$first" >"$out/finished/first"
    ls -la "$out/finished"
}
# The app makes them itself if this fails.
(finished) || echo "no finished pipelines"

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
    xcrun -sdk iphoneos metal-tt -target air64-apple-ios27.0 mini_open.mtl4-json \
        -o mini_open.binary.metallib || true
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
set +e
if [ -n "${MINI_TEST:-}" ]; then
    (mini)
    (finishes)
fi
exit 0
