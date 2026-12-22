#!/bin/bash
# Copyright 2026 perogee
# Licensed under GPLv2 or any later version
# Refer to the license.txt file included.

# Compiles the Metal ubershaders for Apple GPUs ahead of time and disassembles them, to see what
# the shader compiler made of them: registers, instructions, spills. Run from the repository on a
# Mac with Xcode: tools/shader-stats/run.sh <output folder>
#   SHADER_DEFINES  comma-separated defines added to every ubershader (optional); several
#                   sets to compare are separated by semicolons, each optionally named
#                   name=DEF1,DEF2 (e.g. "base=;nolight=EXP_NO_LIGHTING")
#   SHADER_ARCHS    GPUs to compile for (default: M2 and A15)
#   SHADER_INDICES  ubershader indices to compile (default: all)
set -euo pipefail
out=$(mkdir -p "$1" && cd "$1" && pwd)
archs=${SHADER_ARCHS:-applegpu_g14g applegpu_g14p}
work=$(mktemp -d)
G=src/video_core/shader/generator

# The disassembler (applegpu, by Dougall Johnson), at a known version.
git clone -q https://github.com/dougallj/applegpu.git "$work/applegpu"
git -C "$work/applegpu" checkout -q 28dd804
make -s -C "$work/applegpu/compiler_explorer_tools" metal-archive-extractor

# The shader sources, as the app makes them.
clang++ -std=c++20 -O1 -DFMT_HEADER_ONLY -DXXH_INLINE_ALL -w -Wno-invalid-specialization \
    -Isrc -Iexternals/fmt/include -Iexternals/boost -isystem externals/nihstro/include -Iexternals/xxHash \
    tools/metal-libraries/main.cpp tools/metal-libraries/stubs.cpp \
    $G/msl_fs_uber_shader_gen.cpp $G/msl_shader_gen.cpp $G/msl_vs_shader_gen.cpp \
    $G/glsl_shader_gen.cpp $G/glsl_fs_uber_shader_gen.cpp $G/glsl_fs_shader_gen.cpp \
    $G/glsl_shader_decompiler.cpp $G/shader_gen.cpp $G/pica_fs_config.cpp \
    src/video_core/pica/shader_setup.cpp -o "$work/tool"
mkdir -p "$work/src"
"$work/tool" "$work/src"

echo "Defines: ${SHADER_DEFINES:-none}" > "$out/summary.txt"

compile() { # <name> <source>
    xcrun -sdk iphoneos metal -std=metal3.2 -fmetal-math-mode=safe -fpreserve-invariance \
        -mios-version-min=27.0 -c "$2" -o "$work/$1.air"
    xcrun -sdk iphoneos metallib "$work/$1.air" -o "$work/$1.metallib"
}
# metal-tt finds both stages in one library only: each ubershader gets a vertex stub that feeds
# its own inputs (the varyings' values don't change the fragment shader's code).
stub=$'\nvertex FragIn vs_stats() { FragIn out = {}; return out; }\n'

if [ -z "${SHADER_DEFINES:-}" ]; then
    sets=("")
else
    IFS=';' read -ra sets <<< "$SHADER_DEFINES"
fi
for set in "${sets[@]}"; do
label=""
list_text=$set
if [[ "$set" == *=* ]]; then
    label=${set%%=*}
    list_text=${set#*=}
fi
defines=""
IFS=',' read -ra list <<< "$list_text"
for define in ${list[@]+"${list[@]}"}; do
    [ -n "$define" ] && defines+="#define $define"$'\n'
done
for source in "$work"/src/uber_*.metal; do
    name=$(basename "$source" .metal)${label:+-$label}
    index=$(basename "$source" .metal); index=${index#uber_}
    if [ -n "${SHADER_INDICES:-}" ] && [[ " $SHADER_INDICES " != *" $index "* ]]; then
        continue
    fi
    { printf '%s' "$defines"; cat "$source"; printf '%s' "$stub"; } > "$work/$name.metal"
    compile "$name" "$work/$name.metal"
    cat > "$work/$name.mtlp-json" <<EOF
{"pipelines": {"render_pipelines": [{"vertex_function": "vs_stats", "fragment_function": "fs_uber",
  "color_attachments": [{"pixel_format": "RGBA8Unorm"}]}]}}
EOF
    for arch in $archs; do
        if ! xcrun -sdk iphoneos metal-tt -arch "$arch" -o "$work/$name-$arch.bin" \
                "$work/$name.mtlp-json" "$work/$name.metallib" 2> "$work/tt.log"; then
            echo "$name $arch: metal-tt failed: $(head -c 400 "$work/tt.log")" | tee -a "$out/summary.txt"
            continue
        fi
        python3 "$work/applegpu/compiler_explorer.py" "$work/$name-$arch.bin" > "$out/$name-$arch.txt" 2>&1 || true
        python3 tools/shader-stats/summarize.py "$name $arch" "$out/$name-$arch.txt" | tee -a "$out/summary.txt"
    done
done
done
