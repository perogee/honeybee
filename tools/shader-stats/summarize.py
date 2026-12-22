# Copyright 2026 perogee
# Licensed under GPLv2 or any later version
# Refer to the license.txt file included.

"""Sums up one disassembled shader from applegpu's compiler_explorer.py: for each part (prolog,
shader), its instructions, the registers it touches, and any stack (spill) accesses.
Usage: summarize.py <label> <disassembly file>"""

import re
import sys

label, path = sys.argv[1], sys.argv[2]
parts = []
current = None
for line in open(path, errors="replace"):
    header = re.match(r"^(vertex|fragment|compute|dylib|contained) (.+):$", line.strip())
    if header:
        current = {"name": f"{header.group(1)} {header.group(2)}", "count": 0, "regs": set(),
                   "stack": 0, "texture": 0, "device": 0, "branches": 0}
        parts.append(current)
        continue
    m = re.match(r"^\s*[0-9a-f]+:\s+[0-9a-f]+\s+(\S+)\s*(.*)$", line)
    if not m or current is None:
        continue
    op, args = m.group(1), m.group(2)
    current["count"] += 1
    for reg in re.findall(r"\$?\br(\d+)(?:[lh]?)(?:_r(\d+))*", args):
        current["regs"].add(int(reg[0]))
    for pair in re.findall(r"\br(\d+)_r(\d+)(?:_r(\d+))?(?:_r(\d+))?", args):
        current["regs"].update(int(x) for x in pair if x)
    if "stack" in op:
        current["stack"] += 1
    if op.startswith("texture") or op.startswith("sample"):
        current["texture"] += 1
    if op.startswith("device_load"):
        current["device"] += 1
    if op.startswith("jmp") or op.startswith("if_") or op.startswith("while") or op.startswith("else"):
        current["branches"] += 1

if not parts:
    print(f"{label}: no shader found")
for p in parts:
    top = max(p["regs"]) + 1 if p["regs"] else 0
    print(f"{label} | {p['name']}: {p['count']} instructions, registers up to r{top - 1} ({top}), "
          f"stack {p['stack']}, texture {p['texture']}, device loads {p['device']}, "
          f"branches {p['branches']}")
