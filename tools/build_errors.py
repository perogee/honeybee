"""Turns the errors in a build log into notes on GitHub's page for the run.

build_errors.py <log>
"""

import re
import sys

try:
    with open(sys.argv[1], encoding="utf-8", errors="replace") as log:
        lines = log.read().splitlines()
except FileNotFoundError:
    sys.exit()

start = re.compile(
    r"(fatal error|error):|CMake Error|^FAILED|^duplicate symbol|^Undefined symbols"
)
found, until = [], 0
for number, line in enumerate(lines):
    if start.search(line):
        until = number + 12
    # Compiler commands are thousands of characters long and say nothing.
    if number < until and len(line) < 600:
        found.append(line[:300])

# GitHub shows at most ten notes per step and cuts long ones off.
text = found or lines[-60:]
for part in range(0, min(len(text), 400), 40):
    note = "\n".join(text[part : part + 40])
    note = note.replace("%", "%25").replace("\r", "").replace("\n", "%0A")
    print(f"::error title=Build errors {part // 40 + 1}::{note}")
