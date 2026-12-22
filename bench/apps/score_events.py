# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Measure allocation and speculative exits outside timed application runs."""

from collections import Counter
from contextlib import contextmanager
import io
import json
import os
import re
import subprocess
import sys
import time

import run


def warmups(name):
    # Counter and profile passes run additional requests after the first
    # timed request. Some libraries promote again during those passes.
    # VALIDATE-ROWS can still be in T1 after 64 short requests, even
    # when BOUNDED-FIELD is already in T2. Warm both engines equally.
    extra = {"compression": 230, "brightness": 30, "json": 24,
             "ppcre": 152, "babel": 64, "log": 128, "restarts": 256}
    return extra.get(name, run.warmups(name))


HOT_FUNCTIONS = {
    "floats": {"T2:BENCH-APP::DECAY"},
    "filter": {"T2:BENCH-APP::LOW-PASS"},
    "restarts": {"T2:COMMON-LISP-USER::VALIDATE-ROWS", "T2:COMMON-LISP-USER::BOUNDED-FIELD"},
    "package-search": {"T2:BENCH-APP::RUN", "T2:CL-PPCRE::REGEX-APROPOS-LIST"},
}


def summarize(log):
    events = log["events"]
    kinds = Counter(e["kind"] for e in events)
    exits = sum(e["value"] for e in events if e["kind"] == "deopts-at-return")
    if "deopts_at_return" in log:
        total = log["deopts_at_return"]
        if total < exits or not log["dropped"] and total != exits:
            raise run.Failed("deoptimization count disagrees with events")
        exits = total
    elif log["dropped"]:
        exits = None
    return {"dropped": log["dropped"], "exits": exits,
            "events": dict(kinds)}


class Session:
    def __init__(self, child, log, directory, lisp):
        self.child = child
        self.log = log
        self.directory = directory
        self.lisp = lisp

    def send(self, forms, marker=b"BENCH-READY"):
        output = io.BytesIO()
        start = time.monotonic()
        self.child.stdin.write(forms)
        self.child.stdin.flush()
        try:
            end, found = run.receive(self.child, output, [marker, b"BENCH-FAIL"],
                                     start + 300, "scoreboard")
        finally:
            self.log.write(output.getvalue())
        if found != marker:
            raise run.Failed(f"incorrect result in {self.directory}")
        return end - start, output.getvalue()

    def evaluate(self, forms=b""):
        return self.send(forms + run.READY)[1]

    def tiers(self, name=None):
        if self.lisp != "egcl":
            return set()
        path = self.directory / "jit.map"
        if name in ("babel", "compression"):
            run.hot_code(name, path)
        rows = {line for line in path.read_text().splitlines() if " T2:" in line}
        if name in run.WARM and not rows:
            raise run.Failed(f"{name} did not reach T2")
        if name in HOT_FUNCTIONS:
            missing = HOT_FUNCTIONS[name] - {row.split(None, 2)[2] for row in rows}
            if missing:
                raise run.Failed(f"{name} still warming: {sorted(missing)}")
        if name == "json" and sum(" T2:JSON::" in row for row in rows) < 44:
            raise run.Failed("CL-JSON still warming")
        if name == "ppcre" and not any(" T2:CL-PPCRE::SCAN" in row for row in rows):
            raise run.Failed("CL-PPCRE still warming")
        return rows

    def phase(self, label, forms):
        if self.lisp == "sbcl":
            return self.evaluate(forms), {}
        self.evaluate(b"(egcl-ext:events-reset)\n(egcl-ext:events-start)\n")
        output = self.evaluate(forms)
        # A separate REPL turn makes the previous invocation's aggregate visible.
        raw = self.evaluate(b"(egcl-ext:events-stop)\n"
                            b"(progn (terpri) (write-line (egcl-ext:events-json nil)) (values))\n")
        record = json.loads(next(line for line in raw.splitlines() if line.startswith(b'{"dropped":')))
        (self.directory / f"{label}.json").write_text(json.dumps(record))
        return output, summarize(record)


@contextmanager
def session(directory, lisp, executable, cpu, cache, startup=False):
    directory.mkdir(parents=True)
    env = dict(os.environ, XDG_CACHE_HOME=str(cache), EGCL_PERF_MAP=str(directory / "jit.map"),
               EGCL_PERF_JITDUMP="0", TMPDIR=str(directory), TMP=str(directory), TEMP=str(directory))
    cmd = run.benchmark_command(lisp, executable)
    if startup:
        # Stop before exec so perf can attach to this thread before Lisp
        # startup. Read one byte without buffering the subsequent REPL input.
        wait = ("import os,sys; os.write(1,b'WAITING\\n'); os.read(0,1); "
                "os.execvp(sys.argv[1],sys.argv[1:])")
        cmd = [sys.executable, "-c", wait, *cmd]
    with (directory / "repl.log").open("xb") as log, subprocess.Popen(
            cmd, cwd=directory, env=env, stdin=-1, stdout=-1, stderr=-2) as p:
        try:
            os.sched_setaffinity(p.pid, {cpu})
            if startup and p.stdout.readline() != b"WAITING\n":
                raise run.Failed("startup synchronization failed")
            yield Session(p, log, directory, lisp)
        finally:
            if p.poll() is None:
                p.kill()
            p.wait()


def control(job):
    # Same phased input as tests/asdf/loop-worker.py, with a stable control first.
    job.evaluate(b"(defun phase-sites (a b) (let ((s 0) (r 0)) "
                 b"(dotimes (i (length a) (+ s r)) "
                 b"(incf s (svref a i)) (incf r (svref b i)))))\n")
    deadline = time.monotonic() + 30
    while b"2" not in job.evaluate(b"(egcl-ext:function-tier 'phase-sites)\n").splitlines():
        if time.monotonic() >= deadline:
            raise run.Failed("control did not reach T2")
        job.evaluate(b"(dotimes (i 20000) (phase-sites #(1 2) #(2 3)))\n")
        time.sleep(.02)
    for value, result, expected in (("1", b"8", 0), ("1.5", b"8.5", 8)):
        forms = (f"(let ((r nil)) (dotimes (i 16 r) "
                 f"(setq r (phase-sites #({value} 2) #(2 3)))))\n")
        output, counts = job.phase(f"control-{value}", forms.encode())
        if counts["exits"] != expected or result not in output.splitlines():
            raise run.Failed(f"unexpected control result {output!r} {counts}")


def diagnostics(job, name, deps):
    _, setup = job.phase("setup", run.prelude(job.lisp, name, deps))
    warm = []
    for i in range(0, warmups(name), 5):
        steps = min(5, warmups(name) - i)
        output, counts = job.phase(f"warm-{i}", run.GO * steps)
        if output.splitlines().count(b"BENCH-DONE") != steps:
            raise run.Failed("missing warmup result")
        warm.append(counts)
    time.sleep(.25)
    job.evaluate()
    before = job.tiers(name)
    clock = "(egcl-prim:clock 5)" if job.lisp == "egcl" else "(sb-ext:get-bytes-consed)"
    request = (f'(let ((start {clock})) (bench-app::run) '
               f'(let ((used (- {clock} start))) (terpri) (write-string "ALLOC=") '
               '(princ used) (terpri)))')
    output, measured = job.phase("measured", run.GO.replace(b"(bench-app::run)", request.encode()))
    if b"BENCH-DONE" not in output.splitlines():
        raise run.Failed("missing diagnostic result")
    allocated = int(re.search(rb"\nALLOC=(\d+)", output)[1])
    after = job.tiers(name)
    if name in run.WARM and before != after:
        raise run.Failed(f"unstable T2 code during {name} diagnostics")
    return dict(setup=setup, warmup=warm, measured=measured, allocated=allocated,
                t2=len(before), new_t2=sorted(after - before))
