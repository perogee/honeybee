# Apple's offline compiler can build the GPU code for an iPhone.
x="xcrun -sdk iphoneos"
$x metal --version
ls "$(dirname "$($x -f metal)")" | tr '\n' ' '
echo; $x metal-arch --help 2>&1 | head -20
$x metal-arch 2>&1 | head -60
$x metal-tt --help 2>&1 | head -50
$x metal-source --help 2>&1 | head -12
if [ -f archive.metallib ]; then
  $x metal-source -flatbuffers=json archive.metallib -o desc 2>&1 | head -5
  find desc* | head -5
  find desc* -type f -exec head -c 2500 {} \; | head -80
fi
for s in s00 s04 s09 s11 s23 uberlit; do
  for i in 1 2 3; do
    m=$(grep -o '[_a-z0-9A-Z]* \[\[color(0)\]\]' shaders/$s.metal | head -1 | cut -d' ' -f1)
    sed "s/return out;/out.$m.x += 0.00${i}; return out;/" shaders/$s.metal > t.metal
    /usr/bin/time -p $x metal -c -std=ios-metal3.0 t.metal -o t.air 2>&1 | grep -E "real|error" | sed "s/^/$s to AIR /"
  done
done
