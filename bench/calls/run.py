# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Linux x86-64 named call matrix with independently built T and P bodies."""
import argparse
import csv
import os
from pathlib import Path
import random
import struct
import subprocess as sp
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from pairs import ROOT, COLUMNS, timed_process

CHAINS = {k: ["TT", "TP", "PT", "PP"] for k in ("one", "many", "pressure")}
CHAINS["one"].append("SBCL")
CHAINS["forward"] = ["TTT", "TPT", "PTP", "PPP"]


REGISTER_CHAINS = {k: ["TT", "TO", "OT", "OO", "BB"] for k in ("one", "many", "pressure")}
REGISTER_CHAINS["one"].append("SBCL")
REGISTER_CHAINS["forward"] = ["TTT", "TOT", "OTO", "OOO", "BBB"]


PROFILE_CHAINS = {"one": ["TT", "WW", "SS"]}


def instrument(path, offset):
    # These probes never deopt. In the validation build only, count one
    # destination's entries in that execution-local word. Shift all PCs.
    obj = path.read_bytes()
    words = list(struct.unpack_from("<15I", obj))
    text, fixes, maps, states = words[11:]
    prefix = b"\x49\xff\x87" + struct.pack("<I", offset)  # incq disp32(%r15)
    delta = len(prefix)
    words[11] += delta
    table = struct.iter_unpack("<I", obj[60:-text])
    for _ in range(fixes):
        pos, kind, value = (next(table)[0] for _ in range(3))
        if kind not in (0, 1, 4, 11, 12, 13, 14, 15, 16, 17):
            raise ValueError("Unexpected relocation")
        words.extend([pos+delta, kind, value+delta if kind in (0, 16) else value])
    for _ in range(maps):
        words.append(next(table)[0]+delta)
    for _ in range(states):
        words.extend([next(table)[0], next(table)[0], next(table)[0]+delta])
    if list(table):
        raise ValueError("Unexpected metadata")
    data = struct.pack(f"<{len(words)}I", *words) + prefix + obj[-text:]
    path.with_name("count-"+path.name).write_bytes(data)


def run(args):
    os.chdir(ROOT)
    sp.run(["cargo", "build", "--release", "--offline", "--example", "calls"], check=True)
    os.sched_setaffinity(0, [args.cpu])
    rng = random.Random(771)
    with tempfile.TemporaryDirectory() as tmp, args.output.open("x") as out:
        d = Path(tmp)
        sp.run(["sh", "bench/calls/build.sh", d], check=True)
        if args.registers:
            sp.run(["sbcl", "--script", "../bench/calls/inspect.lisp",
                    d/"abi.lisp", str(d)+"/"], cwd="runtime", check=True)
        matrix = PROFILE_CHAINS if args.profiles else REGISTER_CHAINS if args.registers else CHAINS
        offset = next(int(s.split()[2]) for s in (d/"abi.h").read_text().splitlines()
                      if s.startswith("#define EGCL_EXEC_DEOPTS "))
        for path in d.glob("[TWS]-*" if args.profiles else "[TPBO]-*"):
            instrument(path, offset)
        writer = csv.writer(out, lineterminator="\n")
        writer.writerow(COLUMNS)
        for block in range(args.blocks):
            pairs = [(k, t) for k, chains in matrix.items() for t in chains]
            rng.shuffle(pairs)
            for order, (kernel, tier) in enumerate(pairs):
                cmd = (["sbcl", "--script", "bench/calls/control.lisp"] if tier == "SBCL" else
                       ["target/release/examples/calls", d, kernel, tier])
                row = timed_process(d, cmd, not args.no_perf, compile_ns="NA")
                writer.writerow([block, order, kernel, tier, *row])
                out.flush()
            print("verified block", block+1, flush=True)
        for binary in d.glob("*.bin"):
            asm = sp.check_output(["objdump", "-D", "-b", "binary", "-mi386:x86-64",
                                   binary.name], cwd=d)
            (ROOT/"build").mkdir(exist_ok=True)
            (ROOT/"build"/(binary.stem+".asm")).write_bytes(asm)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("output", type=Path)
    parser.add_argument("--cpu", type=int, default=0)
    parser.add_argument("--blocks", type=int, default=21)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--registers", action="store_true")
    mode.add_argument("--profiles", action="store_true")
    parser.add_argument("--no-perf", action="store_true")
    run(parser.parse_args())
