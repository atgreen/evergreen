# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Compare profiled T1, fixed and adaptive promotion on fresh Babel processes."""
import argparse
import csv
from pathlib import Path
import subprocess
import sys
import tempfile
import time

from alexandria import ROOT, request


def cpu(proc):
    # Linux schedstat measures running time, including worker restore
    # that overlaps the load. Read while both threads are still alive.
    tasks = Path(f"/proc/{proc.pid}/task")
    return {int(p.name): int((p / "schedstat").read_text().split()[0]) for p in tasks.iterdir()}


def trial(binary, home, mode):
    registry = ROOT / "build/babel-ports/ocicl"
    env = dict(HOME=str(home), PATH="/nonexistent", LANG="C.UTF-8",
               CL_SOURCE_REGISTRY=f'(:source-registry (:tree "{registry}/") :ignore-inherited-configuration)')
    if mode != "t1":
        env["EGCL_AUTO_T2"] = mode
    with tempfile.TemporaryFile() as log:
        start = time.monotonic_ns()
        with subprocess.Popen([binary], cwd=home, env=env, stdin=-1, stdout=-1,
                              stderr=log, bufsize=0) as p:
            try:
                request(p, "(find-package :babel)", "NIL")
                ready = time.monotonic_ns()
                before = cpu(p)
                load = request(p, "(asdf:load-system :babel)", "T")
                after = cpu(p)
                main = after[p.pid] - before[p.pid]
                other = sum(after.values()) - sum(before.values()) - main
                # Publication diagnostics are written synchronously.
                boundary = log.tell()
                check = request(p, """(let ((b (babel:string-to-octets "Héλ🌲" :encoding :utf-8)))
                    (and (equal (coerce b 'list) '(72 195 169 206 187 240 159 140 178))
                         (string= (babel:octets-to-string b :encoding :utf-8) "Héλ🌲")))""", "T")
                p.stdin.close()
                status = p.wait(timeout=60)
                end = time.monotonic_ns()
            except BaseException:
                p.kill()
                raise
        log.seek(0)
        during = log.read(boundary).splitlines()
        live = sum(s.startswith(b"T2\t") and b"\tlive-entry\t" in s for s in during)
        log.seek(0)
        lines = log.readlines()
        if status or not any(s.startswith(b"T1\t") for s in lines):
            raise RuntimeError("Expected a profiled bundle", status, lines[:3])
        unexpected = [s for s in lines if not s.startswith((b"T1\t", b"T2\t", b"T2-", b"OSR\t", b"OSR-declined\t"))]
        if unexpected:
            raise RuntimeError(unexpected[:3])
        counts = [sum(s.startswith(prefix) for s in lines)
                  for prefix in (b"T2\t", b"T2-declined\t", b"T2-backoff\t", b"OSR\t", b"OSR-declined\t")]
        return [round(x, 3) for x in ((ready-start)/1e6, load, check, (end-start)/1e6)] + counts + [
            round(main / 1e6, 3), round(other / 1e6, 3), live]



if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("binary", type=Path)
    parser.add_argument("--samples", type=int, default=3)
    args = parser.parse_args()
    writer = csv.writer(sys.stdout, lineterminator="\n")
    writer.writerow("phase mode ready_ms load_ms check_ms total_ms published declined backoff osr osr_declined main_ms other_ms live_by_load".split())
    modes = ["t1", "background", "adaptive"]
    with tempfile.TemporaryDirectory() as directory:
        homes = {m: Path(directory) / m for m in modes}
        for home in homes.values():
            home.mkdir()
        caches = {}
        for i in range(args.samples + 1):
            for mode in modes:
                row = trial(args.binary.resolve(), homes[mode], mode)
                cache = {f: f.stat().st_mtime_ns for f in homes[mode].rglob("*.fasl")}
                if len(cache) != 51 or cache != caches.setdefault(mode, cache):
                    raise RuntimeError("Missing or changed Babel cache", mode)
                writer.writerow(["warm" if i else "cold", mode, *row])
                sys.stdout.flush()
            modes = modes[1:] + modes[:1]
