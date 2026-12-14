# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Compare uninstrumented ASDF images with one cold cache per policy and round."""
import csv
import os
from pathlib import Path
import random
import subprocess
import sys
import tempfile
import time

from phases import CHECK, ROOT, cache, request
from prebuild import unit


def audit(lab):
    schema, t1 = unit(lab / "t1/egcl-asdf")
    full, all_t2 = unit(lab / "all/egcl-asdf")
    mixed, hot = unit(lab / "hot/egcl-asdf")
    assert schema == full == mixed
    mask = (lab / "mask").read_text()
    assert len(mask) == len(t1) and set(mask) == {"0", "1"}
    assert hot == [all_t2[i] if bit == "1" else t1[i] for i, bit in enumerate(mask)]
    sites = [line.split("\t") for line in (lab / "heat.tsv").read_text().splitlines()]
    for mode in ("t1", "all", "hot"):
        # MAKE-ACTION-STATUS is reached on a real ASDF load. Its saved
        # function must retain the old definition after rebinding.
        with tempfile.TemporaryDirectory() as home:
            result = subprocess.run([lab / mode / "egcl-asdf"], cwd=home,
                                    env=dict(PATH="/nonexistent", HOME=home),
                                    text=True, timeout=30, capture_output=True,
                                    input="""(defparameter *saved-action* #'asdf/plan::make-action-status)
(defparameter *before* (funcall *saved-action* :bits 0 :stamp nil))
(defun asdf/plan::make-action-status (&rest args) (declare (ignore args)) :replacement)
(list (eq *before* (funcall *saved-action* :bits 0 :stamp nil)) (asdf/plan::make-action-status))
""", check=True)
            assert not result.stderr and result.stdout.splitlines()[-1] == "(T :REPLACEMENT)", result
    for policy, bodies in (("all", all_t2), ("hot", hot)):
        changed = {i for i, body in enumerate(bodies) if body != t1[i]}
        asdf = [i for i in changed if (schema[3][i][0][0] or b"").startswith((b"ASDF/", b"UIOP/"))]
        print(policy, len(changed), "different objects including", len(asdf), "ASDF/UIOP", file=sys.stderr)
        assert changed
        for kind in ("entry", "backedge"):
            counts = [(int(slot)-1, int(n)) for _, slot, _, _, k, n, _ in sites if k == kind]
            total = sum(n for _, n in counts)
            covered = sum(n for i, n in counts if i in changed)
            print(policy, kind, covered, "of", total, "in changed objects", file=sys.stderr)


def trial(binary, home):
    registry = ROOT / "build/babel-ports/ocicl"
    env = dict(PATH="/nonexistent", HOME=str(home), LANG="C.UTF-8",
               CL_SOURCE_REGISTRY=f'(:source-registry (:tree "{registry}/") :ignore-inherited-configuration)')
    start = time.perf_counter_ns()
    with subprocess.Popen([binary], cwd=home, env=env, stdin=-1, stdout=-1, stderr=-1, bufsize=0) as p:
        try:
            clock = (~p.pid << 3) | 2
            request(p, "(find-package :babel)", "NIL")
            ready = (time.perf_counter_ns() - start) / 1e6
            before = time.clock_gettime_ns(clock)
            elapsed = request(p, "(asdf:load-system :babel)", "T")
            cpu = (time.clock_gettime_ns(clock) - before) / 1e6
            check = request(p, CHECK, "T")
            p.stdin.close()
            if p.wait(timeout=30) or p.stderr.read():
                raise RuntimeError(f"unexpected exit or diagnostics from {binary}")
        except BaseException:
            p.kill()
            raise
    return [round(x, 3) for x in (ready, elapsed, cpu, check)]


def main():
    lab = Path(sys.argv[1]).resolve() / "build"
    audit(lab)
    modes = ["t1", "all", "hot"]
    rng = random.Random(2026)
    out = csv.writer(sys.stdout, lineterminator="\n")
    out.writerow("phase sample mode ready_ms asdf_ms asdf_cpu_ms check_ms bytes".split())
    with tempfile.TemporaryDirectory() as tmp:
        caches = {}
        for phase, count in (("clean", 3), ("cached", 21)):
            for i in range(count):
                for mode in rng.sample(modes, len(modes)):
                    home = Path(tmp) / mode / str(i if phase == "clean" else 2)
                    home.mkdir(parents=True, exist_ok=True)
                    elapsed = trial(lab / mode / "egcl-asdf", home)
                    files = cache(home)
                    assert len(files) == 51 and (phase == "clean" or caches[mode] == files)
                    caches[mode] = files
                    out.writerow([phase, i, mode, *elapsed, sum(size for size, _ in files.values())])
                    sys.stdout.flush()


if __name__ == "__main__":
    main()
