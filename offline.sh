# Apple's offline compiler can build the GPU code for an iPhone: the A15 (iPhone 13 Pro) is
# applegpu_g14p, the A19 applegpu_g18p.
x="xcrun -sdk iphoneos"
man_dir="$(dirname "$($x -f metal)")/../share/man"
find "$man_dir" -type f | xargs -n1 basename | tr '\n' ' '; echo
$x metal-config --help 2>&1 | head -30
find "$(dirname "$($x -f metal)")/.." -maxdepth 4 -iname '*applegpu*' | head -40
salt() { # shader, number
  m=$(grep -o '[_a-z0-9A-Z]* \[\[color(0)\]\]' shaders/$1.metal | head -1 | cut -d' ' -f1)
  sed "s/return out;/out.$m.x += 0.00$2; return out;/" shaders/$1.metal
}
$x metal -c -std=metal3.0 shaders/vertex.metal -o vertex.air
salt s00 1 > t.metal
$x metal -c -std=metal3.0 t.metal vertex.air -o /dev/null 2>&1 | head -3
for s in s00 s02 s04 s06 s09 s11 s22 s23 uberunlit uberlit; do
  for i in 1 2; do
    salt $s $i > t.metal
    /usr/bin/time -p $x metal -c -std=metal3.0 t.metal -o t.air 2>&1 | grep -E "real|error" | sed "s/^/$s to AIR /"
    $x metallib t.air vertex.air -o t.metallib
    cat > t.mtlp-json <<J
{"libraries":{"paths":[{"label":"lib","path":"t.metallib"}]},
 "pipelines":{"render_pipelines":[{"vertex_function":"alias:lib#vs","fragment_function":"alias:lib#main0",
 "color_attachments":[{"pixel_format":"RGBA8Unorm"}],"depth_attachment_pixel_format":"Depth32Float"}]}}
J
    for gpu in applegpu_g14p applegpu_g18p; do
      /usr/bin/time -p $x metal-tt -arch $gpu t.metallib t.mtlp-json -o gpu.metallib 2>&1 | grep -vE "user|sys" | head -4 | sed "s/^/$s $gpu /"
    done
  done
done
salt s11 7 > t.metal
$x metal -c -std=metal3.0 -ftime-report t.metal -o t.air 2>&1 | head -90
for f in "$man_dir"/man5/* ; do echo "== $f"; man "$f" | col -b | head -250; done
