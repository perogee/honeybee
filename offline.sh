# Apple's offline compiler can build the GPU code for an iPhone.
x="xcrun -sdk iphoneos"
$x metal --version
ls "$(dirname "$($x -f metal)")" | tr '\n' ' '
echo; $x metal-arch --name 2>&1 | head -40
man "$(dirname "$($x -f metal)")/../share/man/man1/metal-tt.1" 2>/dev/null | col -b | head -60
if [ -f archive.metallib ]; then
  $x metal-source -flatbuffers=json archive.metallib -o desc 2>&1 | head -5
  find desc* | head -5
  find desc* -type f -exec head -c 2500 {} \; | head -80
fi
for s in s00 s04 s09 s11 s23 uberlit; do
  for i in 1 2 3; do
    m=$(grep -o '[_a-z0-9A-Z]* \[\[color(0)\]\]' shaders/$s.metal | head -1 | cut -d' ' -f1)
    sed "s/return out;/out.$m.x += 0.00${i}; return out;/" shaders/$s.metal > t.metal
    /usr/bin/time -p $x metal -c -std=metal3.0 t.metal -o t.air 2>&1 | grep -E "real|error" | sed "s/^/$s to AIR /"
  done
done

# GPU code for the A15 (iPhone 13 Pro) and the A19.
desc=$(find desc* -type f -name '*json*' | head -1)
for gpu in applegpu_g14p applegpu_g18p; do
  for i in 1 2 3; do
    /usr/bin/time -p $x metal-tt -arch $gpu archive.metallib "$desc" -o gpu.metallib 2>&1 | grep -vE "user|sys" | head -4 | sed "s/^/$gpu /"
  done
done
