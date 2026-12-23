# Copyright 2026 perogee
# Licensed under GPLv2 or any later version
# Refer to the license.txt file included.

"""Makes a list to ship with the app (dist/metal_lists) from a player's game list.

  python tools/metal-lists/bundle.py <shaders/metal_lists/XXXXXXXXXXXXXXXX.list> [out dir]

Keeps the fragment configurations and the pipelines without a vertex program on the GPU: GPU
settings only. Vertex programs are made from the game's own shader code, so they never ship.
"""

import os
import struct
import sys

HEADER = struct.Struct("<4sIQQII")


def main():
    src = sys.argv[1]
    out_dir = sys.argv[2] if len(sys.argv) > 2 else os.path.join(
        os.path.dirname(os.path.abspath(__file__)), "..", "..", "dist", "metal_lists")
    data = open(src, "rb").read()
    magic, version, config_hash, _, key_size, layout_size = HEADER.unpack_from(data)
    if magic != b"HBGL":
        sys.exit("not a game list")
    out = bytearray(HEADER.pack(magic, version, config_hash, 0, key_size, layout_size))
    at, kept = HEADER.size, {"F": 0, "P": 0}
    seen = set()
    while at + 5 <= len(data):
        kind = chr(data[at])
        (size,) = struct.unpack_from("<I", data, at + 1)
        body = data[at + 5:at + 5 + size]
        if len(body) < size:
            break
        at += 5 + size
        # A pipeline's key ends with its vertex program and layout; a layout means a program on
        # the GPU.
        keep = kind == "F" or (kind == "P" and size == key_size and body[-8:] == bytes(8))
        if keep and body not in seen:
            seen.add(body)
            out += data[at - 5 - size:at]
            kept[kind] += 1
    os.makedirs(out_dir, exist_ok=True)
    dest = os.path.join(out_dir, os.path.basename(src))
    open(dest, "wb").write(out)
    print(f"{dest}: {kept['F']} fragment configurations, {kept['P']} pipelines")


if __name__ == "__main__":
    main()
