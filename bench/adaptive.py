"""Compare actual heat-triggered publication with preview SPEC at matched offsets."""
import argparse
import csv
import os
from pathlib import Path
import random
import subprocess as sp
import tempfile

from pairs import ROOT, COLUMNS, measure, timed_process


def run(output, blocks, cpu):
    os.chdir(ROOT)
    sp.run(["cargo", "build", "--release", "--offline", "--example", "thesis"], check=True)
    os.sched_setaffinity(0, [cpu])
    rng = random.Random(771)
    with tempfile.TemporaryDirectory() as tmp, output.open("x") as file:
        directory = Path(tmp)
        sp.run(["sbcl", "--script", "abi/generate.lisp", directory], check=True)
        out = csv.writer(file, lineterminator="\n")
        out.writerow([*COLUMNS, "offset", "site", "heat", "t1_calls", "warm_ns",
                      "publication_ns", "decision", "t2_compile_ns"])
        for block in range(blocks):
            jobs = [(k, off, tier) for k in ("ARITHMETIC", "NAMED")
                    for off in (0, 16, 32, 48) for tier in ("SPEC", "AUTO")]
            rng.shuffle(jobs)
            for order, (kernel, offset, tier) in enumerate(jobs):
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
                out.writerow([block, order, kernel, tier, *row, offset, *data])
                file.flush()
                print(block, kernel, tier, offset, row[0], row[11], flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("output", type=Path)
    parser.add_argument("--blocks", type=int, default=21)
    parser.add_argument("--cpu", type=int, default=0)
    args = parser.parse_args()
    run(args.output, args.blocks, args.cpu)
