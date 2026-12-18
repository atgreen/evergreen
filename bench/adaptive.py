# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Compare actual heat-triggered publication with preview SPEC at matched offsets."""
import argparse
import csv
import os
from pathlib import Path
import random
import re
import shutil
import subprocess as sp
import tempfile

from pairs import ROOT, COLUMNS, measure, timed_process


KERNELS = ("ARITHMETIC", "NAMED")
OFFSETS = (0, 16, 32, 48)
CONTROLS = ("SBCL", "SPEED", "TYPED")
INLINE_CONTROLS = ("TYPED", "INLINE")


def loop_pc(assembly, entry):
    # The preview arithmetic remainder also jumps backwards through the
    # poll. The full iteration begins at the outermost backward target.
    # Match only the ABI's EXEC_POLL word or EXEC_POLL_REQUESTED byte.
    # Retain both encodings so archived disassemblies remain verifiable.
    polls = re.findall(
        r"^\s*([\da-f]+):\s+(?:cmpq\s+\$0x0,0x50|cmpb\s+\$0x0,0x157)\(%r15\)",
        assembly, re.M)
    if len(polls) != 1:
        raise ValueError("Expected one x86 loop poll")
    poll = int(polls[0], 16)
    jumps = re.findall(r"^\s*([\da-f]+):\s+j\w+\s+0x([\da-f]+)", assembly, re.M)
    return min(int(dst, 16) for src, dst in jumps if entry <= int(dst, 16) <= poll < int(src, 16))


def disassemble(binary, entry):
    return sp.check_output(["objdump", "-D", "-b", "binary", "-mi386:x86-64",
                            "--no-show-raw-insn", f"--adjust-vma={entry}", binary.name],
                           cwd=binary.parent, text=True)


def archive(directory, dest, kernel, tier, offset):
    entry = int((directory / "entry.pc").read_text())
    if entry % 4096 != offset:
        raise ValueError("Wrong entry placement")
    binary = directory / f"BENCH-{kernel}-{tier}.bin"
    assembly = disassemble(binary, entry)
    loop = loop_pc(assembly, entry)
    if not entry <= loop < entry + binary.stat().st_size:
        raise ValueError("Loop outside installed text")
    dest.mkdir()
    (dest / "disassembly").write_text(assembly)
    shutil.copy(binary, dest)
    if tier == "AUTO":
        shutil.copy(directory / "profile.batch", dest)
    runs, exits, recoveries = map(int, (directory / "execution").read_text().split())
    return [entry, loop, runs, exits, recoveries]


def run(output, blocks, cpu, inline_study=False):
    os.chdir(ROOT)
    if not __debug__ or blocks < 1:
        raise ValueError("Enable Python assertions and request at least one block")
    sp.run(["cargo", "build", "--release", "--offline", "--example", "thesis"], check=True)
    os.sched_setaffinity(0, [cpu])
    rng = random.Random(771)
    kernels = ("NAMED",) if inline_study else KERNELS
    tiers = ("AUTO",) if inline_study else ("SPEC", "AUTO")
    controls = INLINE_CONTROLS if inline_study else CONTROLS
    jobs = [(k, off, tier) for k in kernels for off in OFFSETS for tier in tiers]
    jobs.extend((k, "", tier) for k in kernels for tier in controls)
    artifacts = output.with_suffix(".evidence")
    artifacts.mkdir()
    with tempfile.TemporaryDirectory() as tmp, output.open("x") as file:
        directory = Path(tmp)
        sp.run(["sbcl", "--script", "abi/generate.lisp", directory], check=True)
        out = csv.writer(file, lineterminator="\n")
        out.writerow([*COLUMNS, "offset", "site", "heat", "t1_calls", "warm_ns",
                      "publication_ns", "decision", "t2_compile_ns", "entry_pc",
                      "loop_pc", "timed_calls", "steady_exits", "recovery_exits"])
        for block in range(blocks):
            orderings = jobs.copy()
            rng.shuffle(orderings)
            for order, (kernel, offset, tier) in enumerate(orderings):
                os.environ["EGCL_STUDY_OFFSET"] = str(offset)
                if tier == "AUTO":
                    cmd = ["target/release/examples/thesis", directory, kernel, tier]
                    row = timed_process(directory, cmd, True, sbcl=True)
                    data = (directory / "promotion").read_text().split()
                    if data.pop(5) != "COMPILED" or data[1:3] != ["16384", "2"]:
                        raise ValueError("Missing heat-triggered publication")
                else:
                    row = measure(directory, kernel, tier, True)
                    data = [""] * 7
                native = [""] * 5
                if tier not in controls:
                    native = archive(directory, artifacts / f"{block}-{order}", kernel, tier, offset)
                out.writerow([block, order, kernel, tier, *row, offset, *data, *native])
                file.flush()
                print(block, kernel, tier, offset, row[0], row[11], flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("output", type=Path)
    parser.add_argument("--blocks", type=int, default=21)
    parser.add_argument("--cpu", type=int, default=0)
    parser.add_argument("--inline-study", action="store_true",
                        help="compare NAMED AUTO against typed SBCL with and without INLINE")
    args = parser.parse_args()
    run(args.output, args.blocks, args.cpu, args.inline_study)
