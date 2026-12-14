# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Run randomized, pinned fresh-process pairs for the early compiler gate."""
import argparse
import csv
import os
from pathlib import Path
import random
import re
import select
import subprocess as sp
import tempfile

ROOT = Path(__file__).resolve().parents[1]
POLICIES = {k: ("SPEC", "SBCL", "SPEED", "TYPED", "SPECIALIZED") for k in ("NAMED", "ARITHMETIC")}
POLICIES["NAMED"] += ("INLINE",)
DECLARED = {"NAMED": ("EGCL", "SBCL3", "STATIC"), "ARITHMETIC": ("EGCL", "SBCL3")}
VARIANTS = ("ORIGINAL", "COPY", "UNDO", "COPY-UNDO", "ROTATE", "COPY-ROTATE", "UNDO-ROTATE", "EGCL")
LOOPS = {"ARITHMETIC": (*VARIANTS, "SBCL3")}
ALIGNMENTS = {"ARITHMETIC": ("ALIGN1", "ALIGN4", "ALIGN8", "ALIGN16", "ALIGN32", "ALIGN64", "SBCL3")}
UNROLL = {"ARITHMETIC": ("ORIGINAL", "U1", "U2", "U4", "U8", "EACH2", "EACH4", "EACH8", "SBCL3")}
GROUPS = {"ARITHMETIC": ("ORIGINAL", "U8", "GROUP2", "GROUP4", "GROUP8", "SBCL3")}
ROTATION = {k: ("BASE", "REG", "TOP", "BOTTOM") for k in ("ARITHMETIC", "SIDE", "NAMED")}
ROTATION["NAMED"] += ("TOP-T2", "BOTTOM-T2")
GROUPING = {k: ("BASE", "REG", "TOP", "FOUR") for k in ("ARITHMETIC", "SIDE")}
TRAINED = {k: ("TOP", "FOUR", "PGO", "PGO4", "REG") for k in ("ARITHMETIC", "SIDE")}
TRAINED["ARITHMETIC"] += ("SPEED", "TYPED")
MOVES = {k: ("HOMES", "PGO4") for k in TRAINED}
ENTRY = {k: ("PGO", "ENTRY", "PGO4", "ENTRY4") for k in TRAINED}
DIRECT = {k: ("ENTRY4", "DIRECT4") for k in TRAINED}
POLLS = {k: ("DIRECT4", "TEST4", "POLL4") for k in TRAINED}
RANGES = {k: ("POLL4", "RANGE4") for k in TRAINED}
PHIS = {k: ("RANGE4", "PHI4") for k in TRAINED}
PHIS["ARITHMETIC"] += ("SPEED", "TYPED")
BOUNDS = {k: ("PHI4", "BOUNDS4") for k in TRAINED}
BOUNDS["ARITHMETIC"] += ("SPEED", "TYPED")
TIES = {k: ("BOUNDS4", "TIES4") for k in TRAINED}
MATCHED = {k: ("BOUNDS4", "MATCH4") for k in TRAINED}
STUDIES = {"matched": MATCHED, "ties": TIES, "bounds": BOUNDS, "phis": PHIS, "ranges": RANGES, "polls": POLLS, "direct": DIRECT, "entry": ENTRY, "moves": MOVES, "trained": TRAINED, "grouping": GROUPING, "rotation": ROTATION, "policies": POLICIES, "declared": DECLARED, "loops": LOOPS,
           "alignments": ALIGNMENTS, "unroll": UNROLL, "groups": GROUPS}
EVENTS = ["cycles", "instructions", "branches", "branch-misses", "L1-icache-load-misses"]
COLUMNS = ["block", "order", "kernel", "tier", "ops", "sum", "wall_ns", "cpu_ns",
           "allocated", "text", "metadata", "install_ns", "first_ns", "compile_ns", *EVENTS]


def measure(directory, kernel, tier, counters, loops=False):
    compile_ns = None
    sbcl = tier in ("SBCL3", "STATIC") or (tier in POLICIES.get(kernel, ()) and tier != "SPEC")
    if sbcl:
        cmd = ["sbcl", "--script", "bench/sbcl-pair.lisp", kernel, tier]
    else:
        flags = []
        if tier.startswith("GROUP"):
            flags = ["7", "1", tier[-1], "group"]
        elif tier.startswith("ALIGN"):
            flags = ["7", tier[5:], "1"]
        elif tier in VARIANTS and (loops or tier != "EGCL"):
            flags = [str(VARIANTS.index(tier)), "1", "1"]
        elif tier in UNROLL["ARITHMETIC"]:
            flags = ["7", "1", tier[-1], "each" if tier.startswith("EACH") else "chunk"]
        mode = "EGCL" if flags else tier
        out = sp.check_output(["sbcl", "--script", "../bench/driver.lisp",
                               directory / "abi.lisp", str(directory) + "/", kernel, mode, *flags],
                              cwd="runtime", text=True)
        label, compile_ns = out.split()
        assert label == "COMPILE"
        cmd = ["target/release/examples/thesis", directory, kernel, mode]

    row = timed_process(directory, cmd, counters, sbcl, compile_ns)
    if not sbcl and tier != mode:
        (directory / f"BENCH-{kernel}-{mode}.bin").replace(directory / f"BENCH-{kernel}-{tier}.bin")
    return row


def timed_process(directory, cmd, counters, sbcl=False, compile_ns=None, events=EVENTS):
    stats = directory / "stats"
    ctl, writer = os.pipe()
    reader, ack = os.pipe()
    if counters:
        cmd = ["perf", "stat", "-x,", "-D", "-1", "--control", f"fd:{ctl},{ack}",
               "-o", stats, "-e", ",".join(e + ":u" for e in events), "--", *cmd]
    with sp.Popen(cmd, stdin=sp.PIPE, stdout=sp.PIPE, text=True, pass_fds=(ctl, ack)) as p:
        os.close(ctl)
        os.close(ack)
        try:
            def signal(action):
                if counters:
                    os.write(writer, action + b"\n")
                    if not select.select([reader], [], [], 5)[0] or not os.read(reader, 64).startswith(b"ack"):
                        raise RuntimeError("perf control failed")
                print("", file=p.stdin, flush=True)

            if sbcl:
                label, compile_ns = p.stdout.readline().split()
                assert label == "COMPILE"
            assert p.stdout.readline().strip() == "READY"
            signal(b"enable")
            label, *row = p.stdout.readline().split()
            assert label == "RESULT" and len(row) == 9
            signal(b"disable")
            assert p.stdout.readline().strip() == "VERIFIED"
            assert p.wait(timeout=15) == 0
        finally:
            os.close(reader)
            os.close(writer)
            if p.poll() is None:
                p.kill()
    values = {}
    if counters:
        for fields in csv.reader(stats.read_text().splitlines()):
            if len(fields) < 5 or not fields[0].isdigit():
                continue
            for event in events:
                if fields[2].split(":")[0] == event or f"/{event}/" in fields[2]:
                    values[event] = int(fields[0])
    assert int(row[2]) >= 200_000_000
    return [*row, compile_ns, *(values.get(e, "NA") for e in events)]


def train(directory, kernel):
    sp.run(["sbcl", "--script", "../bench/driver.lisp", directory / "abi.lisp",
            str(directory) + "/", kernel, "TRAIN"], cwd="runtime", check=True,
           stdout=sp.DEVNULL)
    batch = sp.check_output(["target/release/examples/thesis", directory, kernel, "TRAIN"],
                            text=True)
    if not batch.startswith("(:egcl-profile 1 "):
        raise ValueError("Missing T1 observations")
    (directory / f"{kernel}.profile").write_text(batch)
    return batch


def check_header(kernel, asm):
    # Observe the actual latch target. Padding requests alone prove nothing.
    expected = {"ARITHMETIC": 0xf2, "SIDE": 0x106}[kernel]
    jumps = re.findall(r"^\s*([0-9a-f]+):.*\bjmp\s+0x([0-9a-f]+)$", asm, re.M)
    if not any(int(src, 16) > int(dst, 16) == expected for src, dst in jumps):
        raise ValueError(f"{kernel} has no backedge to {expected:#x}")


def run(args):
    os.chdir(ROOT)
    sp.run(["cargo", "build", "--release", "--offline", "--example", "thesis"], check=True)
    os.sched_setaffinity(0, [args.cpu])
    rng = random.Random(771)
    with tempfile.TemporaryDirectory() as tmp, args.output.open("x") as file:
        directory = Path(tmp)
        sp.run(["sbcl", "--script", "abi/generate.lisp", directory], check=True)
        if args.study in ("trained", "moves", "entry", "direct", "polls", "ranges", "phis", "bounds", "ties", "matched"):
            with args.output.with_suffix(".profiles").open("x") as profiles:
                for kernel in TRAINED:
                    profiles.write(f"({kernel} {train(directory, kernel).strip()})\n")
        output = csv.writer(file, lineterminator="\n")
        output.writerow(COLUMNS)
        for block in range(args.blocks):
            orders = [(k, t) for k in ("NAMED", "ARITHMETIC")
                      for t in ("BASE", "SSA", "SPEC", "SBCL")]
            orders.append(("NAMED","REG"))
            if args.study:
                orders = [(k, t) for k, tiers in STUDIES[args.study].items() for t in tiers]
            rng.shuffle(orders)
            for order, (kernel, tier) in enumerate(orders):
                row = measure(directory, kernel, tier, not args.no_perf, args.study == "loops")
                output.writerow([block, order, kernel, tier, *row])
                file.flush()
            print(f"verified block {block+1}/{args.blocks}", flush=True)
        for binary in directory.glob("*.bin"):
            disasm = sp.check_output(["objdump", "-D", "-b", "binary", "-mi386:x86-64",
                                      binary.name], cwd=directory, text=True)
            if args.study == "matched" and binary.stem.endswith(("-BOUNDS4", "-MATCH4")):
                check_header(binary.stem.split("-")[1], disasm)
            (ROOT / "build").mkdir(exist_ok=True)
            (ROOT / "build" / (binary.stem + ".asm")).write_text(disasm)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("output", type=Path)
    parser.add_argument("--cpu", type=int, default=0)
    parser.add_argument("--blocks", type=int, default=21)
    parser.add_argument("--no-perf", action="store_true")
    mode = parser.add_mutually_exclusive_group()
    for name in STUDIES:
        mode.add_argument("--" + name, action="store_const", dest="study", const=name)
    run(parser.parse_args())
