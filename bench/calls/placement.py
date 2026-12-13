"""Paired placement and result dependency controls for the one-result call."""
import argparse
import csv
import os
import random
import subprocess as sp
import tempfile
from pathlib import Path

from run import COLUMNS, ROOT, instrument, timed_process


def prepare(d):
    sp.run(["sh", "bench/calls/build.sh", d], check=True)
    sp.run(["sbcl", "--script", "../bench/calls/inspect.lisp",
            d/"abi.lisp", str(d)+"/"], cwd="runtime", check=True)
    for part in ("loop", "pressure", "step1"):
        (d/f"I-{part}").write_bytes((d/f"T-{part}").read_bytes())
    # Keep every PC fixed. Use RAX directly after publishing the result home.
    obj = (d/"O-loop").read_bytes()
    store = bytes.fromhex("488985f8ffffff")
    reload = bytes.fromhex("488b95f8ffffff")
    assert obj.count(store + reload) == 1
    (d/"R-loop").write_bytes(obj.replace(store + reload, store + bytes.fromhex("4889c20f1f4000")))
    offset = next(int(s.split()[2]) for s in (d/"abi.h").read_text().splitlines()
                  if s.startswith("#define EGCL_EXEC_DEOPTS "))
    for path in d.glob("[TIORH]-*"):
        instrument(path, offset)


def cases():
    for pair in ("TT", "TO", "OT", "OO"):
        yield "stock", pair
    for pair in ("TI", "IT", "II", "OI", "IO", "RT", "RO"):
        yield "0,0", pair
    for layout in ("0,0", "0,16", "16,0", "16,16", "32,48", "128,256"):
        for pair in ("TT", "TO", "OT", "OO"):
            yield layout, pair


FRONT = ["cycles", "instructions", "idq.dsb_uops", "idq.mite_uops",
         "idq_bubbles.core", "ld_blocks.store_forward", "uops_retired.slots"]


def sweep():
    for offset in (0, 1, 8, 16, 32, 48, 64):
        for pair in ("OT", "OO", "TT", "TO"):
            yield f"{offset},0", pair
    for pair in ("II", "IT", "TI", "OI", "IO", "RT", "RO"):
        yield "0,0", pair


def banks():
    for offset in (0, 1, 8, 16, 32, 48, 64):
        for pair in ("OT", "OO", "HT", "HO"):
            yield f"{offset},0", pair


def main(output, blocks, frontend, pressure, bank):
    if bank:
        frontend = pressure = True
    kernel, body = ("pressure", "pressure") if pressure else ("one", "loop")
    os.chdir(ROOT)
    sp.run(["cargo", "build", "--release", "--offline", "--example", "calls"], check=True)
    os.sched_setaffinity(0, [0])
    rng = random.Random(771)
    with tempfile.TemporaryDirectory() as tmp, output.open("x") as out:
        d = Path(tmp)
        prepare(d)
        writer = csv.writer(out, lineterminator="\n")
        events = FRONT if frontend else COLUMNS[14:]
        writer.writerow(COLUMNS[:14] + events)
        installed = {}
        matrix = banks if bank else sweep if frontend else cases
        for block in range(blocks):
            trials = [(layout, pair) for layout, pair in matrix()
                      if not pressure or "R" not in pair]
            rng.shuffle(trials)
            for i, (layout, pair) in enumerate(trials):
                os.environ.pop("EGCL_CALL_LAYOUT", None)
                if layout != "stock":
                    os.environ["EGCL_CALL_LAYOUT"] = layout
                row = timed_process(d, ["target/release/examples/calls", d, kernel, pair],
                                    True, compile_ns="NA", events=events)
                assert int(row[4]) == 0 and all(int(v) >= 0 for v in row[10:])
                if layout == "0,0":
                    for tier, part in zip(pair, (body, "step1")):
                        code = (d/f"{tier}-{part}.bin").read_bytes()
                        key = ("T" if tier == "I" else tier, part)
                        assert installed.setdefault(key, code) == code
                writer.writerow([block, i, layout, pair, *row])
                out.flush()
            print("verified block", block+1, flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("output", type=Path)
    parser.add_argument("blocks", type=int)
    parser.add_argument("--frontend", action="store_true")
    parser.add_argument("--pressure", action="store_true")
    parser.add_argument("--bank", action="store_true")
    main(**vars(parser.parse_args()))
