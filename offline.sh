# Apple's offline compiler can build the GPU code for an iPhone: the A15 (iPhone 13 Pro) is
# applegpu_g14p, the A19 applegpu_g18p. Prints the fastest of several tries in milliseconds.
x="xcrun -sdk iphoneos"
bin="$(dirname "$($x -f metal)")"
export SDKROOT="$(xcrun -sdk iphoneos --show-sdk-path)"
man_dir="$bin/../share/man"
cat > fastest.py <<'P'
import subprocess, sys, time
best = 1e9
for i in range(5):
    t = time.time(); r = subprocess.run(sys.argv[1:], capture_output=True, text=True); best = min(best, time.time() - t)
    if r.returncode: print("failed:", r.stderr[:300].replace("\n", " ")); sys.exit()
print(round(best * 1000), end=" ")
P
salt() {
  m=$(grep -o '[_a-z0-9A-Z]* \[\[color(0)\]\]' shaders/$1.metal | head -1 | cut -d' ' -f1)
  sed "s/return out;/out.$m.x += 0.00$2; return out;/" shaders/$1.metal
}
$bin/metal -c -w -std=metal3.0 shaders/vertex.metal -o vertex.air
cat > shaders/empty.metal <<'M'
#include <metal_stdlib>
using namespace metal;
struct main0_out
{
    float4 c [[color(0)]];
};
fragment main0_out main0()
{
    main0_out out = {};
    return out;
}
M
cat > t.mtlp-json <<J
{"libraries":{"paths":[{"label":"lib","path":"t.metallib"}]},
 "pipelines":{"render_pipelines":[{"vertex_function":"alias:lib#vs","fragment_function":"alias:lib#main0",
 "color_attachments":[{"pixel_format":"RGBA8Unorm"}],"depth_attachment_pixel_format":"Depth32Float"}]}}
J
for s in empty s00 s01 s02 s04 s06 s09 s11 s22 s23 uberunlit uberlit; do
  salt $s 1 > t.metal
  printf "%-10s read " $s
  python3 fastest.py $bin/metal -c -w -std=metal3.0 t.metal -o t.air
  $bin/metallib t.air vertex.air -o t.metallib
  for gpu in applegpu_g14p applegpu_g18p; do
    printf " $gpu "
    python3 fastest.py $bin/metal-tt -arch $gpu t.metallib t.mtlp-json -o gpu.metallib
    printf "(%s bytes)" $(wc -c < gpu.metallib 2>&1 | tail -c 12)
  done
  echo
done
cat > spec.py <<'P'
# Writes a script that builds shaders from the one with switches.
import struct, sys
from json import dump
names = sys.argv[1:]
def values(n):
    d = open(f"shaders/{n}.cfg", "rb").read(); r = []
    for i in range(144):
        v = i // 4; f = v in (20, 21, 34); u = v < 6
        x = struct.unpack_from("<f" if f else "<I" if u else "<i", d, i * 4)[0]
        r.append({"id_type": "FunctionConstantIndex", "id": {"data": i},
                  "value_type": "ConstantFloat" if f else "ConstantUInt" if u else "ConstantInt", "value": {"data": x}})
    return r
dump({"libraries": {"paths": [{"label": "lib", "path": "t.metallib"}],
      "specialized_libraries": [{"label": "S" + n, "function": "alias:lib#main0", "specialized_name": "f_" + n, "constant_values": values(n)} for n in names]},
      "pipelines": {"render_pipelines": [{"vertex_function": "alias:lib#vs", "fragment_function": f"alias:S{n}#f_{n}",
      "color_attachments": [{"pixel_format": "RGBA8Unorm"}], "depth_attachment_pixel_format": "Depth32Float"} for n in names]}}, open("s.mtlp-json", "w"))
P
echo "From the shader with switches:"
for s in s00 s01 s02 s04 s06 s09 s11 s22 s23; do
  u=uberlit_const; case $s in s00|s01|s02) u=uberunlit_const;; esac
  salt $u 2 > t.metal
  $bin/metal -c -w -std=metal3.0 t.metal -o t.air
  $bin/metallib t.air vertex.air -o t.metallib
  python3 spec.py $s
  printf "%-10s" $s
  for gpu in applegpu_g14p applegpu_g18p; do
    printf " $gpu "
    python3 fastest.py $bin/metal-tt -arch $gpu t.metallib s.mtlp-json -o gpu.metallib
    printf "(%s bytes)" $(wc -c < gpu.metallib 2>&1 | tail -c 12)
  done
  echo
done
man "$man_dir/man5/metal-pipelines-script.5" | col -b | grep -n -A12 "value (required)" | grep -v "^--" | head -30
