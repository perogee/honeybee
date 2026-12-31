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
# Each is packed as a patch for the one that's most like it, except for the first.
base_of() {
    case $1 in
    g14p) ;;
    g16p) echo g15g ;;
    g16g | g17p) echo g16p ;;
    g18p) echo g17g ;;
    g19p) echo g18g ;;
    *) echo g14p ;;
    esac
}

# A group's for one GPU: only what's made of the same libraries by the same compiler is found by the
# app, so those are kept with it.
finish() {
    cd "$libraries/$1"
    file=applegpu_$2.metallib
    if [ ! -s "$file" ]; then
        start=$SECONDS
        xcrun -sdk iphoneos metal-tt -target air64-apple-ios27.0 -arch "applegpu_$2" \
            pipelines.mtl4-json -o "$work/$1-$file" >"$work/$1-$2.log" 2>&1 ||
            { echo "finishing $1 for $2 failed:"; tail -5 "$work/$1-$2.log"; return 0; }
        mv "$work/$1-$file" "$file"
        echo "finished $1 for $2 in $((SECONDS - start)) s: $(wc -c <"$file") bytes"
    fi
}
# Most of it is the same for all GPUs.
pack() {
    cd "$libraries/$1"
    file=applegpu_$2
    [ -s "$file.metallib" ] || return 0
    base=$(base_of "$2")
    packed=$file-from-${base:-nothing}.zst
    if [ ! -s "$packed" ]; then
        option=--long=27
        if [ -n "$base" ]; then
            [ -s "applegpu_$base.metallib" ] || return 0
            option=--patch-from=applegpu_$base.metallib
        fi
        rm -f "$file".zst "$file"-from-*.zst
        zstd -q -f -19 "$option" "$file.metallib" -o "$work/$1-$file.zst" || return 0
        mv "$work/$1-$file.zst" "$packed"
    fi
    cp "$packed" "$out/finished/$1-$file.zst"
}
export -f base_of finish pack
# Names what the given files contain, and the compiler.
name_of() {
    (cat "$@"; echo "$compiler") | shasum -a 256 | cut -c1-16
}
finished() {
    compiler=$(xcrun -sdk iphoneos metal --version | grep "metal version")
    export libraries=${kept:-$work/kept}
    mkdir -p "$libraries" "$out/finished"
    # The vertex functions are the same files for every group, whenever that was made.
    vertex=vertex-$(name_of "$work"/vs_{trivial,interpreter}.hash)
    if [ ! -d "$libraries/$vertex" ]; then
        mkdir "$libraries/$vertex"
        cp "$out"/vs_{trivial,interpreter}.metallib "$libraries/$vertex/"
    fi
    cp "$libraries/$vertex"/*.metallib "$out/"
    used=" $vertex "
    jobs=$work/jobs
    : >"$jobs"
    : >"$out/finished/groups"
    while read -r -a line; do
        group=${line[0]}
        names=("${line[@]:1}")
        sums=("${names[@]/%/.hash}")
        sums=("${sums[@]/#/$work/}")
        key=$(echo "$vertex" | name_of "${sums[@]}" "$work/$group.mtl4-json" -)
        folder=$group-$key
        if [ ! -d "$libraries/$folder" ]; then
            mkdir "$libraries/$folder"
            for name in "${names[@]}"; do
                cp "$out/$name.metallib" "$libraries/$folder/"
            done
            cp "$work/$group.mtl4-json" "$libraries/$folder/pipelines.mtl4-json"
        fi
        for name in "${names[@]}"; do
            cp "$libraries/$folder/$name.metallib" "$out/"
        done
        used="$used$folder "
        echo "$folder" >>"$out/finished/groups"
        for gpu in $gpus; do
            echo "$folder $gpu" >>"$jobs"
        done
    done <"$work/groups"
    # What no group needs anymore
    for old in "$libraries"/*; do
        [[ $used == *" $(basename "$old") "* ]] || rm -rf "$old"
    done
    time (xargs -P 3 -L 1 bash -c 'finish "$1" "$2"' _ <"$jobs")
    time (xargs -P 3 -L 1 bash -c 'pack "$1" "$2"' _ <"$jobs")
    shasum -a 256 <"$out/finished/groups" | cut -c1-16 >"$out/finished/key"
    for gpu in $gpus; do
        base=$(base_of "$gpu")
        [ -z "$base" ] || echo "applegpu_$gpu applegpu_$base"
    done >"$out/finished/bases"
    ls -la "$out/finished"
}
# The app makes them itself if this fails.
(finished) || echo "no finished pipelines"

# The libraries as one file: they have much in common. The app unpacks it (UnpackLibraries).
together() {
    python3 - "$out" "$work/libraries" <<'EOF' || return 1
import pathlib, struct, sys
folder = pathlib.Path(sys.argv[1])
names = sorted(hash.stem for hash in folder.glob("*.hash"))
files = [folder / (name + end) for name in names for end in (".hash", ".metallib")]
files = [file for file in files if file.exists()]
with open(sys.argv[2], "wb") as out:
    out.write(struct.pack("<I", len(files)))
    for file in files:
        name = file.name.encode()
        out.write(struct.pack("<II", len(name), file.stat().st_size) + name)
    for file in files:
        out.write(file.read_bytes())
EOF
    zstd -q -f -19 --long=27 "$work/libraries" -o "$out/libraries.zst" || return 1
    zstd -q -t --long=27 "$out/libraries.zst" || return 1
    shasum -a 256 <"$out/libraries.zst" | cut -c1-16 >"$out/libraries.key" || return 1
    for hash in "$out"/*.hash; do
        rm -f "$hash" "${hash%.hash}.metallib"
    done
    ls -la "$out"
}
together || rm -f "$out"/libraries.*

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
