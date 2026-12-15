# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Linux perf user cycle samples between ASDF-ready and LOAD-SYSTEM return."""
import argparse
from bisect import bisect_right
from collections import Counter
import csv
import os
from pathlib import Path
import select
import subprocess
import sys
import tempfile

from phases import CHECK, ROOT, cache, request, trial


def record(binary, home, event, adaptive=False, cold=False, training=None, profile=None):
    data = home / "cycles.data"
    control, send = os.pipe()
    receive, ack = os.pipe()
    registry = ROOT / "build/babel-ports/ocicl"
    cmd = ["perf", "record", "--no-buildid", "-D", "-1", "-e", event,
           "-c", "500003", "-o", data, f"--control=fd:{control},{ack}", "--",
           "/usr/bin/env", "PATH=/nonexistent", binary]
    env = dict(PATH=os.environ["PATH"], HOME=str(home), LANG="C.UTF-8",
               CL_SOURCE_REGISTRY=f'(:source-registry (:tree "{registry}/") :ignore-inherited-configuration)')

    if training is not None:
        # Input one checks readiness, two loads Babel, three tests UTF-8.
        env["EGCL_PROFILE_WORKLOAD"] = "2"
        cmd[2:2] = ["--quiet", "-g", "--user-callchains"]
    if adaptive or cold or training is not None:
        mapping = home / "live.map"
        mapping.unlink(missing_ok=True)
        env.update(EGCL_PERF_MAP=str(mapping))
        if adaptive:
            env.update(EGCL_AUTO_T2="adaptive")
            if profile:
                env.update(EGCL_ENTRY_PROFILE=str(profile.resolve()))

    def mark(action):
        os.write(send, action + b"\n")
        if not select.select([receive], [], [], 10)[0] or not os.read(receive, 32).startswith(b"ack"):
            raise RuntimeError(action)

    with subprocess.Popen(cmd, cwd=home, env=env, pass_fds=(control, ack),
                          stdin=-1, stdout=-1, stderr=training, bufsize=0) as p:
        os.close(control)
        os.close(ack)
        try:
            request(p, "(find-package :babel)", "NIL")
            if adaptive or cold or training is not None:
                start = mapping.stat().st_size if mapping.exists() else 0
            mark(b"enable")
            request(p, "(asdf:load-system :babel)", "T")
            mark(b"disable")
            if adaptive:
                end = mapping.stat().st_size if mapping.exists() else 0
            request(p, CHECK, "T")
        finally:
            p.stdin.close()
            p.wait(timeout=30)
            os.close(send)
            os.close(receive)
    if p.returncode:
        raise RuntimeError(p.returncode)
    if training is not None:
        return mapping.read_bytes()[:start].decode(), data
    if adaptive:
        # Keep compiler samples separate. Sealed saved T2 ranges are
        # never reclaimed or recycled during the managed invocation.
        ranges = []
        for row in mapping.read_bytes()[start:end].decode().splitlines():
            addr, size, name = row.split(maxsplit=2)
            if name.startswith(("T2:", "OSR:")):
                ranges.append((int(addr, 16), int(addr, 16) + int(size, 16), name))
        counts = Counter()
        lines = subprocess.check_output(["perf", "script", "-i", data, "-F", "pid,tid,ip"], text=True)
        for line in lines.splitlines():
            if not line.strip():
                continue
            pid, tid, ip = line.replace("/", " ").split()
            pc = int(ip, 16)
            symbol = next((name for lo, hi, name in ranges if lo <= pc < hi), "other")
            counts["owner" if pid == tid else "worker", symbol] += 1
        if not counts:
            raise RuntimeError("No user samples")
        return counts
    if cold:
        # Attribute only code already resident when the request began.
        ranges = []
        for row in mapping.read_bytes()[:start].decode().splitlines():
            addr, size, name = row.split(maxsplit=2)
            lo = int(addr, 16)
            ranges.append((lo, lo + int(size, 16), name))
        ranges.sort()
        if not ranges or any(a[1] > b[0] for a, b in zip(ranges, ranges[1:])):
            raise ValueError("Missing or overlapping resident code ranges")
        starts = [r[0] for r in ranges]
    lines = subprocess.check_output(["perf", "script", "-i", data, "-F", "ip,sym,dso"], text=True)
    counts = Counter()
    for line in lines.splitlines():
        if line.strip():
            ip, rest = line.split(None, 1)
            if cold:
                pc = int(ip, 16)
                i = bisect_right(starts, pc) - 1
                if i >= 0 and pc < ranges[i][1]:
                    counts["resident", ranges[i][2]] += 1
                    continue
            symbol, dso = rest.rsplit(" (", 1)
            counts[Path(dso[:-1]).name, symbol] += 1
    if not counts:
        raise RuntimeError("No user samples")
    return counts


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("tree", type=Path)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--cold", action="store_true",
                      help="profile empty-cache builds using the release binary in TREE")
    mode.add_argument("--adaptive", action="store_true",
                        help="attribute samples to freshly installed T2 code in a profiled bundle")
    parser.add_argument("--entry-profile", type=Path)
    parser.add_argument("--event", default="cpu_core/cycles/u")
    parser.add_argument("--samples", type=int, default=5)
    args = parser.parse_args()
    if args.entry_profile and not args.adaptive:
        parser.error("--entry-profile requires --adaptive")
    tree = args.tree.resolve()
    out = csv.writer(sys.stdout, lineterminator="\n")
    out.writerow(["sample", "image", "symbol", "count"])
    if args.cold:
        for i in range(args.samples):
            with tempfile.TemporaryDirectory() as directory:
                home = Path(directory)
                counts = record(tree / "target/release/egcl", home, args.event, cold=True)
                if len(cache(home)) != 51:
                    raise ValueError("Expected 51 fresh Babel FASLs")
                for (image, symbol), n in counts.most_common():
                    out.writerow([i, image, symbol, n])
                sys.stdout.flush()
        return
    with tempfile.TemporaryDirectory() as directory:
        home = Path(directory)
        if args.adaptive:
            from promotion import trial as profiled_trial
            profiled_trial(tree / "native/target/release/egcl", home, "t1")
        else:
            trial(tree, home, "egcl", "native", False)
        files = cache(home)
        assert len(files) == 51
        for i in range(args.samples):
            counts = record(tree / "native/target/release/egcl", home, args.event, args.adaptive,
                            profile=args.entry_profile)
            assert cache(home) == files
            for (image, symbol), n in counts.most_common():
                out.writerow([i, image, symbol, n])
            sys.stdout.flush()


if __name__ == "__main__":
    main()
