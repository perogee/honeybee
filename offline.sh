# Apple's offline compiler can build the GPU code for an iPhone: the A15 (iPhone 13 Pro) is
# applegpu_g14p, the A19 applegpu_g18p. Builds all shaders at once, so that starting the compiler
# doesn't count.
bin="$(dirname "$(xcrun -sdk iphoneos -f metal)")"
export SDKROOT="$(xcrun -sdk iphoneos --show-sdk-path)"
man "$bin/../share/man/man5/metal-pipelines-script.5" | col -b | sed -n 55,66p
$bin/metal -c -w -std=metal3.0 shaders/vertex.metal -o vertex.air
cat > offline.py <<'P'
import glob, json, os, re, resource, struct, subprocess, sys, time
B = sys.argv[1]
def run(*a):
    u = resource.getrusage(resource.RUSAGE_CHILDREN); t = time.time()
    r = subprocess.run(a, capture_output=True, text=True); t = time.time() - t
    v = resource.getrusage(resource.RUSAGE_CHILDREN)
    return r, t, v.ru_utime + v.ru_stime - u.ru_utime - u.ru_stime
def best(*a):
    b = None
    for i in range(3):
        r, t, c = run(*a)
        if r.returncode: return None, r.stderr[:260]
        b = min(b, (c, t)) if b else (c, t)
    return b, None
names = [f"s{i:02}" for i in range(48)]
lights = {l.split(",")[0]: int(l.split(",")[1]) for l in open("shaders/list.csv")}
def air(src, dst, fn):
    t = open(f"shaders/{src}.metal").read()
    t = re.sub(r"\bmain0\(", fn + "(", t)
    open("t.metal", "w").write(t)
    r, _, _ = run(f"{B}/metal", "-c", "-w", "-std=metal3.0", "t.metal", "-o", dst)
    if r.returncode: print(r.stderr[:300])
def pipe(vs, fs):
    return {"vertex_function": vs, "fragment_function": fs, "color_attachments": [{"pixel_format": "RGBA8Unorm"}], "depth_attachment_pixel_format": "Depth32Float"}
def values(n):
    d = open(f"shaders/{n}.cfg", "rb").read(); r = []
    for i in range(144):
        v = i // 4; f = v in (20, 21, 34); u = v < 6
        x = struct.unpack_from("<f" if f else "<I" if u else "<i", d, i * 4)[0]
        r.append({"id_type": "FunctionConstantIndex", "id": {"data": i}, "value_type": "ConstantFloat" if f else "ConstantUInt" if u else "ConstantInt", "value": {"data": x}})
    return r
def show(what, n, script, base):
    json.dump(script, open("s.mtlp-json", "w")); out = []
    for gpu in ("applegpu_g14p", "applegpu_g18p"):
        b, err = best(f"{B}/metal-tt", "-arch", gpu, "t.metallib", "s.mtlp-json", "-o", "gpu.metallib")
        if err: print(what, "failed:", err); return None
        z = os.path.getsize("gpu.metallib")
        out.append(b[0])
        each = f"{(b[0] - base[len(out) - 1]) / n * 1000:6.1f} ms each" if base else ""
        print(f"{what:34} {gpu} cpu {b[0]:.2f} s, real {b[1]:.2f} s, {z} bytes {each}")
    sys.stdout.flush()
    return out
for n in names: air(n, n + ".air", n)
subprocess.run([f"{B}/metallib", "vertex.air"] + [n + ".air" for n in names] + ["-o", "t.metallib"])
lib = {"paths": [{"label": "lib", "path": "t.metallib"}]}
def normal(ns): return {"libraries": lib, "pipelines": {"render_pipelines": [pipe("alias:lib#vs", f"alias:lib#{n}") for n in ns]}}
lit = [n for n in names if lights[n]]; unlit = [n for n in names if not lights[n]]
base = show("one shader", 1, normal([unlit[2]]), None)
show("own shaders, unlit", len(unlit), normal(unlit), base)
show("own shaders, lit", len(lit), normal(lit), base)
# The values written into the shader, which leaves the same code as setting the switches does.
def baked(u, n):
    t = open(f"shaders/{u}.metal").read()
    for i, v in enumerate(values(n)):
        x = v["value"]["data"]; x = f"{x:.9g}" if v["value_type"] == "ConstantFloat" else str(x) + ("u" if v["value_type"] == "ConstantUInt" else "")
        if "Float" in v["value_type"] and "." not in x and "e" not in x: x += ".0"
        t = re.sub(rf"^constant (\w+) c{i}_tmp .*$", "", t, flags=re.M)
        t = re.sub(rf"^constant (\w+) c{i} = .*$", lambda m: f"constant {m[1]} c{i} = {x};", t, flags=re.M)
    open(f"shaders/b_{n}.metal", "w").write(t)
for u, ns in (("uberunlit_const", unlit), ("uberlit_const", lit)):
    for n in ns: baked(u, n); air("b_" + n, n + ".air", n)
    subprocess.run([f"{B}/metallib", "vertex.air"] + [n + ".air" for n in ns] + ["-o", "t.metallib"])
    show("from switches, " + u[4:-6], len(ns), normal(ns), base)
r, _, _ = run(f"{B}/metal", "-c", "-w", "-std=metal3.0", "-ftime-report", "shaders/s11.metal", "-o", "x.air")
for l in r.stderr.splitlines():
    if re.search(r"Total|Front|Code ?[Gg]en|Backend|Optimizer|===.*[A-Za-z]|\.\.\. ", l): print(l[:118])
P
python3 offline.py "$bin"
