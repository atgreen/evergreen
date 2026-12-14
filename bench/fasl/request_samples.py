# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Linux perf user cycle samples between ASDF-ready and LOAD-SYSTEM return."""
import argparse
from collections import Counter
import csv
import os
from pathlib import Path
import select
import subprocess
import sys
import tempfile

from phases import CHECK, ROOT, cache, request, trial


def record(binary, home, event):
    data = home / "cycles.data"
    control, send = os.pipe()
    receive, ack = os.pipe()
    registry = ROOT / "build/babel-ports/ocicl"
    cmd = ["perf", "record", "--no-buildid", "-D", "-1", "-e", event,
           "-c", "500003", "-o", data, f"--control=fd:{control},{ack}", "--",
           "/usr/bin/env", "PATH=/nonexistent", binary]
    env = dict(PATH=os.environ["PATH"], HOME=str(home), LANG="C.UTF-8",
               CL_SOURCE_REGISTRY=f'(:source-registry (:tree "{registry}/") :ignore-inherited-configuration)')

    def mark(action):
        os.write(send, action + b"\n")
        if not select.select([receive], [], [], 10)[0] or not os.read(receive, 32).startswith(b"ack"):
            raise RuntimeError(action)

    with subprocess.Popen(cmd, cwd=home, env=env, pass_fds=(control, ack),
                          stdin=-1, stdout=-1, bufsize=0) as p:
        os.close(control)
        os.close(ack)
        try:
            request(p, "(find-package :babel)", "NIL")
            mark(b"enable")
            request(p, "(asdf:load-system :babel)", "T")
            mark(b"disable")
            request(p, CHECK, "T")
        finally:
            p.stdin.close()
            p.wait(timeout=30)
            os.close(send)
            os.close(receive)
    if p.returncode:
        raise RuntimeError(p.returncode)
    lines = subprocess.check_output(["perf", "script", "-i", data, "-F", "ip,sym,dso"], text=True)
    counts = Counter()
    for line in lines.splitlines():
        if line.strip():
            ip, rest = line.split(None, 1)
            symbol, dso = rest.rsplit(" (", 1)
            counts[Path(dso[:-1]).name, symbol] += 1
    if not counts:
        raise RuntimeError("No user samples")
    return counts


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("tree", type=Path)
    parser.add_argument("--event", default="cpu_core/cycles/u")
    parser.add_argument("--samples", type=int, default=5)
    args = parser.parse_args()
    tree = args.tree.resolve()
    out = csv.writer(sys.stdout, lineterminator="\n")
    out.writerow(["sample", "image", "symbol", "count"])
    with tempfile.TemporaryDirectory() as directory:
        home = Path(directory)
        trial(tree, home, "egcl", "native", False)
        files = cache(home)
        assert len(files) == 51
        for i in range(args.samples):
            counts = record(tree / "native/target/release/egcl", home, args.event)
            assert cache(home) == files
            for (image, symbol), n in counts.most_common():
                out.writerow([i, image, symbol, n])
            sys.stdout.flush()


if __name__ == "__main__":
    main()
