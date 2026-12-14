# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Run from the repository root with a new output path."""
import argparse
import csv
import hashlib
import os
from pathlib import Path
import random
import struct
import subprocess as sp
import tempfile

BASE = "bef32d59becd16b2772a80c547e57e1a60241f60"


def objects(path):
    buf = memoryview(path.read_bytes())
    pos = 0
    for _ in range(10000):
        size, = struct.unpack_from("<Q", buf, pos + 8)
        pos += 16
        yield buf[pos:pos+size]
        pos += size
    if pos != len(buf):
        raise ValueError("Invalid corpus length")


def sample(tmp, emitter, reference):
    corpus = tmp / "corpus"
    rss = tmp / "rss"
    cmd = ["sbcl", "--script", "bench/templates/emit.lisp", tmp / "abi.lisp", emitter, corpus]
    output = sp.check_output(["/usr/bin/time", "-f", "%M", "-o", rss, *cmd], text=True)
    runs, wall, cpu, allocated = map(int, output.split())
    if wall < 200_000_000 or min(runs, cpu, allocated) <= 0:
        raise ValueError("Invalid sample")
    if reference.exists():
        for i, (a, b) in enumerate(zip(objects(corpus), objects(reference), strict=True), 1):
            if a != b:
                raise ValueError(f"Different object at {i}")
    else:
        reference.write_bytes(corpus.read_bytes())
    data = sp.check_output(["target/release/examples/templates", corpus], text=True)
    rows = list(csv.DictReader(data.splitlines()))
    if len(rows) != 10000 or any(int(r["id"]) != i or int(r["checksum"]) != 7+27*i
                                for i, r in enumerate(rows, 1)):
        raise ValueError("Missing or incorrect native results")
    result = dict(runs=runs, wall_ns=wall, cpu_ns=cpu, allocated=allocated,
                  rss_kib=int(rss.read_text()))
    for field in ("text", "metadata", "checksum"):
        result[field] = sum(int(r[field]) for r in rows)
    for phase in ("emit", "verify", "install", "first"):
        values = sorted(int(r[phase+"_ns"]) for r in rows)
        for pct in (50, 95, 99):
            result[f"{phase}_p{pct}_ns"] = values[pct*100-1]
    return result


def run(args):
    sp.run(["cargo", "build", "--offline", "--release", "--example", "templates"], check=True)
    os.sched_setaffinity(0, [args.cpu])
    rng = random.Random(771)
    with tempfile.TemporaryDirectory() as path, args.output.open("x") as out:
        tmp = Path(path)
        sp.run(["sbcl", "--script", "abi/generate.lisp", tmp], check=True)
        old = tmp / "old.lisp"
        old.write_bytes(sp.check_output(["git", "show", BASE + ":compiler/template.lisp"]))
        for block in range(args.blocks):
            pair = [("old", old), ("direct", Path("compiler/template.lisp"))]
            rng.shuffle(pair)
            for order, (name, emitter) in enumerate(pair):
                result = sample(tmp, emitter, tmp / "reference")
                row = dict(block=block, order=order, policy=name, cpu=args.cpu,
                           sha256=hashlib.sha256(emitter.read_bytes()).hexdigest(), **result)
                if not block and not order:
                    writer = csv.DictWriter(out, fieldnames=row, lineterminator="\n")
                    writer.writeheader()
                writer.writerow(row)
                out.flush()
            print("verified pair", block+1, flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("output", type=Path)
    parser.add_argument("--blocks", type=int, default=21)
    parser.add_argument("--cpu", type=int, default=0)
    run(parser.parse_args())
