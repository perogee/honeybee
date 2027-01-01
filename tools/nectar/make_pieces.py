#!/usr/bin/env python3
# Copyright 2026 Honeybee Emulator Project
# Licensed under GPLv2 or any later version
# Refer to the license.txt file included.
"""Makes Nectar's pieces (src/core/arm/nectar/pieces) from a list of handler sequences.

Usage: make_pieces.py <sequences.txt> <count> <build directory>

Each line of the list is a weight and the opcodes of one sequence, best first. The preprocessor
expands every handler of the dispatch loop. Each becomes a function, and so does every sequence,
from the joined bodies of its handlers (see nectar_pieces_env.h). Run it again after changing
handlers or opcodes.
"""
import json, pathlib, re, shlex, subprocess, sys

root = pathlib.Path(__file__).resolve().parents[2]
source = root / "src/core/arm/nectar"
out = source / "pieces"
out.mkdir(exist_ok=True)
PARTS = 4  # Source files, to build them in parallel.

# Handlers with one memory access and no effect before it: if it's a slow one, they can leave it to
# the slow version of the handler. Others do the same at SLOW_PATH().
ONE_ACCESS = set("""
    LdrImm StrImm LdrBImm StrBImm LdrHImm StrHImm LdrLit VldrS VstrS TLdrSBImm TLdrSHImm
    TLdrLsl TLdrBLsl TLdrHLsl TLdrSBLsl TLdrSHLsl TStrLsl TStrBLsl TStrHLsl
    ThumbLdrReg ThumbStrReg ThumbLdrbReg ThumbStrbReg ThumbLdrhReg ThumbStrhReg ThumbLdrsb
    ThumbLdrsh ThumbLdrPc
""".split())


def write(name, text):
    (out / name).write_bytes(text.replace("\n", "\r\n").encode())


def expand_handlers(build):
    command = subprocess.run(["ninja", "-C", build, "-t", "commands"],
                             capture_output=True, text=True, check=True).stdout
    line = next(l for l in command.splitlines() if l.endswith('nectar_trace_exec.cpp"'))
    args = shlex.split(line.replace("\\", "/"))
    keep = [args[0]]
    skip = False
    for arg in args[1:]:
        if skip:
            skip = False
        elif arg in ("-MF", "-MT", "-o", "-include"):
            skip = True
        elif arg not in ("-c", "-MD"):
            keep.append(arg)
    text = subprocess.run(keep + ["-E", "-P", "-DNECTAR_EXPAND_HANDLERS"], capture_output=True,
                          text=True, check=True, cwd=build).stdout
    text = text[text.rindex("static const void* const dispatch_table[]"):]
    text = text[:re.search(r"\bchain\s*:(?!:)", text).start()]
    labels = list(re.finditer(r"(?<!&&)\bhandle_(\w+)\s*:(?!:)", text))
    bodies = {}
    for i, label in enumerate(labels):
        end = labels[i + 1].start() if i + 1 < len(labels) else len(text)
        bodies[label[1]] = " ".join(text[label.end():end].split())
    for i in range(len(labels) - 2, -1, -1):  # Several labels for one handler
        if not bodies[labels[i][1]]:
            bodies[labels[i][1]] = bodies[labels[i + 1][1]]
    return bodies


def drop_block(text, opening):
    """Removes every `<opening> { ... }`."""
    while (start := text.find(opening)) >= 0:
        position = text.index("{", start)
        depth = 0
        for end in range(position, len(text)):
            depth += {"{": 1, "}": -1}.get(text[end], 0)
            if depth == 0:
                break
        text = text[:start] + text[end + 1:]
    return text


def falls_through(body):
    """Whether the next instruction follows at the very end of the body, and only there."""
    return (body.count("NECTAR_NEXT") == 1 and
            re.fullmatch(r"(;|\}|\s|while \(0\))*", body.split("NECTAR_NEXT")[1]) is not None)


def to_function_body(name, body, fast, after):
    """Replaces what differs between the dispatch loop and functions."""
    slow = f"FI_TAIL(TraceHandlers::S_{name})"
    if fast and name in ONE_ACCESS:
        body = re.sub(r"\([^;]*\) = memory_\.Read\d+\((?:access)?_addr\);", slow + ";", body)
        body = re.sub(r"memory_\.Write\d+\((?:access)?_addr, (?:_val|access_value)\);", slow + ";", body)
        body = re.sub(r"\bMem(Read|Write)(\d+)\(",
                      lambda m: f"FI_{m[1].upper()}_FAST(u{m[2]}, {slow}, ", body)
    else:
        body = re.sub(r"\bMem((?:Read|Write)\d+)\(", r"Call\1(", body)
    body = re.sub(r"\bNECTAR_SLOW\b", slow if fast else "", body)
    body = re.sub(r"\bNECTAR_NEXT\b", after, body)
    for old, new in (("goto* dispatch_table[static_cast<size_t>(inst->opcode)];", "FI_DISPATCH();"),
                     ("goto chain_indirect;", "FI_CHAIN_INDIRECT();"),
                     ("goto chain;", "FI_CHAIN();"), ("goto done;", "FI_DONE();")):
        body = body.replace(old, new)
    assert not re.search(r"\bgoto\b(?! step_)", body), (name, body)
    return body


def has_slow_version(name, body):
    return name in ONE_ACCESS or "NECTAR_SLOW" in body


def function(name, body):
    return (f"u64 FI_ABI TraceHandlers::{name}(FI_PARAMETERS) {{\n"
            f"[[maybe_unused]] u32 local_pc = state_.regs[15];\n{body}\n"
            "__builtin_unreachable();\n}\n")


def main():
    sequences = [l.split()[1:] for l in pathlib.Path(sys.argv[1]).read_text().splitlines()]
    sequences = sequences[:int(sys.argv[2])]
    bodies = {name: drop_block(body, "if constexpr (!Lean)").replace("if constexpr (Lean)", "")
              for name, body in expand_handlers(sys.argv[3]).items()}
    # The PC that this sets is for the next handler.
    bodies["TPcSync"] = bodies["TPcSync"].replace("NECTAR_NEXT",
                                                  "state_.regs[15] = local_pc; NECTAR_NEXT")
    # These can stop before anything has set the PC.
    for name in ("TCount", "TStale"):
        bodies[name] = "local_pc = trace->key & ~1u; " + bodies[name]

    functions = []
    for name, body in bodies.items():
        slow = has_slow_version(name, body)
        functions.append((f"H_{name}", to_function_body(name, body, slow, "FI_NEXT()")))
        if slow:
            functions.append((f"S_{name}", to_function_body(name, body, False, "FI_NEXT()")))
    for index, sequence in enumerate(sequences):
        code = []
        landing = set()  # Steps that a skip goes to
        for step, name in enumerate(sequence):
            last = step + 1 == len(sequence)
            straight = falls_through(bodies[name])
            after = ("FI_NEXT()" if last else
                     "++inst" if straight else f"{{ ++inst; goto step_{step + 1}; }}")
            body = bodies[name]
            if name.startswith("TWhen") and step + 2 < len(sequence):
                # Skipping one instruction stays in the piece.
                skip = "inst += inst->skip.count; do { ++inst; "
                assert skip in body, (name, body)
                body = body.replace(skip, "const u32 skipped = inst->skip.count; inst += skipped; "
                                    "do { ++inst; if (skipped == 1) { "
                                    f"goto step_{step + 2}; }} ")
                landing.add(step + 2)
            body = to_function_body(name, body, has_slow_version(name, bodies[name]), after)
            code.append(f"{{ {body} }} // {name}\n")
            if not last and not straight:
                code.append("__builtin_unreachable();\n")
            if not last and (not straight or step + 1 in landing):
                code.append(f"step_{step + 1}:;\n")
        functions.append((f"P_{index}", "".join(code)))

    note = "// Generated by tools/nectar/make_pieces.py\n"
    write("handlers.inc", note + "".join(
        f"static u64 FI_ABI {name}(FI_PARAMETERS);\n" for name, _ in functions))
    write("list.inc", note + "".join(
        f"PIECE({index}, {', '.join(f'O({name})' for name in sequence)})\n"
        for index, sequence in enumerate(sequences)))
    for part in range(PARTS):
        write(f"part{part}.cpp", note + '#include "core/arm/nectar/nectar_pieces_env.h"\n'
              "// clang-format off\nnamespace Core::Nectar {\n" +
              "".join(function(*f) for f in functions[part::PARTS]) +
              "} // namespace Core::Nectar\n")
    print(len(bodies), "handlers,", len(sequences), "pieces")
    print("Set the PC for the next handler:", [name for name, body in bodies.items() if re.search(
        r"local_pc\s*(=(?!=)|\+=)", body) and "NECTAR_NEXT" in body])


main()
