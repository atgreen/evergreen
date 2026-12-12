"""Run randomized, pinned fresh-process pairs for the early compiler gate."""
import argparse
import csv
import os
from pathlib import Path
import random
import select
import subprocess as sp
import tempfile

ROOT = Path(__file__).resolve().parents[1]
POLICIES = {k: ("SPEC", "SBCL", "SPEED", "TYPED", "SPECIALIZED") for k in ("NAMED", "ARITHMETIC")}
POLICIES["NAMED"] += ("INLINE",)
DECLARED = {"NAMED": ("EGCL", "SBCL3", "STATIC"), "ARITHMETIC": ("EGCL", "SBCL3")}
EVENTS = ["cycles", "instructions", "branches", "branch-misses", "L1-icache-load-misses"]
COLUMNS = ["block", "order", "kernel", "tier", "ops", "sum", "wall_ns", "cpu_ns",
           "allocated", "text", "metadata", "install_ns", "first_ns", "compile_ns", *EVENTS]


def measure(directory, kernel, tier, counters):
    compile_ns = None
    sbcl = tier in ("SBCL3", "STATIC") or (tier in POLICIES[kernel] and tier != "SPEC")
    if sbcl:
        cmd = ["sbcl", "--script", "bench/sbcl-pair.lisp", kernel, tier]
    else:
        out = sp.check_output(["sbcl", "--script", "../bench/driver.lisp",
                               directory / "abi.lisp", str(directory) + "/", kernel, tier],
                              cwd="runtime", text=True)
        label, compile_ns = out.split()
        assert label == "COMPILE"
        cmd = ["target/release/examples/thesis", directory, kernel, tier]

    stats = directory / "stats"
    ctl, writer = os.pipe()
    reader, ack = os.pipe()
    if counters:
        cmd = ["perf", "stat", "-x,", "-D", "-1", "--control", f"fd:{ctl},{ack}",
               "-o", stats, "-e", ",".join(e + ":u" for e in EVENTS), "--", *cmd]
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
            for event in EVENTS:
                if fields[2].split(":")[0] == event or f"/{event}/" in fields[2]:
                    values[event] = int(fields[0])
    assert int(row[2]) >= 200_000_000
    return [*row, compile_ns, *(values.get(e, "NA") for e in EVENTS)]


def run(args):
    os.chdir(ROOT)
    sp.run(["cargo", "build", "--release", "--offline", "--example", "thesis"], check=True)
    os.sched_setaffinity(0, [args.cpu])
    rng = random.Random(771)
    with tempfile.TemporaryDirectory() as tmp, args.output.open("x") as file:
        directory = Path(tmp)
        sp.run(["sbcl", "--script", "abi/generate.lisp", directory], check=True)
        output = csv.writer(file, lineterminator="\n")
        output.writerow(COLUMNS)
        for block in range(args.blocks):
            orders = [(k, t) for k in ("NAMED", "ARITHMETIC")
                      for t in ("BASE", "SSA", "SPEC", "SBCL")]
            orders.append(("NAMED","REG"))
            if args.policies or args.declared:
                groups = DECLARED if args.declared else POLICIES
                orders = [(k, t) for k, tiers in groups.items() for t in tiers]
            rng.shuffle(orders)
            for order, (kernel, tier) in enumerate(orders):
                row = measure(directory, kernel, tier, not args.no_perf)
                output.writerow([block, order, kernel, tier, *row])
                file.flush()
            print(f"verified block {block+1}/{args.blocks}", flush=True)
        for binary in directory.glob("*.bin"):
            disasm = sp.check_output(["objdump", "-D", "-b", "binary", "-mi386:x86-64",
                                      binary.name], cwd=directory, text=True)
            (ROOT / "build").mkdir(exist_ok=True)
            (ROOT / "build" / (binary.stem + ".asm")).write_text(disasm)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("output", type=Path)
    parser.add_argument("--cpu", type=int, default=0)
    parser.add_argument("--blocks", type=int, default=21)
    parser.add_argument("--no-perf", action="store_true")
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--policies", action="store_true")
    mode.add_argument("--declared", action="store_true")
    run(parser.parse_args())
