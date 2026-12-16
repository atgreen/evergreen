# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Time EQL probes with precomputed fixnum keys. Run from a pinned CPU."""
import argparse
import csv
import random
import statistics
import subprocess
import sys
import tempfile
from pathlib import Path

from alexandria import DRIVER, SBCL, request

PATTERNS = [
    ("dense", "i"),
    ("negative", "(- -1 i)"),
    ("stride", "(* 64 i)"),
    ("sparse", "(logand (* i 6364136223846793005) 4611686018427387903)"),
    ("near", "(* i 1048575)"),
    ("high", "(ash i 48)"),
]
PROBES = 65536


def measure(binary, round_id, emit):
    sbcl = str(binary) == "sbcl"
    cmd = SBCL + ["--eval", DRIVER, "--quit"] if sbcl else [binary.resolve()]
    with tempfile.TemporaryDirectory() as home, tempfile.TemporaryFile() as log:
        env = None if sbcl else dict(PATH="/nonexistent", HOME=home, EGCL_AUTO_T2="adaptive",
                                    EGCL_PERF_MAP=str(Path(home) / "jit.map"))
        with subprocess.Popen(cmd, stdin=-1, stdout=-1, stderr=log, env=env, bufsize=0) as p:
            try:
                request(p, "(defparameter *tab* nil)", "*TAB*")
                request(p, "(defparameter *keys* (make-array 8192))", "*KEYS*")
                request(p, f"""(defun run-lookups (table keys base mask)
                    (declare (optimize (speed 3) (safety 1)) (type simple-vector keys))
                    (let ((sum 0))
                      (dotimes (i {PROBES} sum)
                        (incf sum (gethash (svref keys (+ base (logand i mask))) table -1)))))""",
                        "RUN-LOOKUPS")
                for kind, expression in PATTERNS:
                    request(p, f"(dotimes (i 8192) (setf (svref *keys* i) {expression}))", "NIL")
                    for size in ([256, 1024, 4096] if kind == "high" else [4096]):
                        request(p, f"""(progn
                            (setq *tab* (make-hash-table :test 'eql :size {size}))
                            (dotimes (i {size}) (setf (gethash (svref *keys* i) *tab*) (1+ i))))""",
                                "NIL")

                        def probe(base):
                            expected = -PROBES if base else PROBES * (size + 1) // 2
                            return request(p, f"(run-lookups *tab* *keys* {base} {size-1})",
                                           str(expected))

                        if kind == "dense":
                            for _ in range(200):
                                probe(0)
                            if not sbcl:
                                names = {line.split(maxsplit=2)[2] for line in
                                         (Path(home) / "jit.map").read_text().splitlines()}
                                required = {"T2:COMMON-LISP-USER::RUN-LOOKUPS",
                                            "T2:EGCL-HASH::%GETHASH-SIMPLE"}
                                if not required <= names:
                                    raise RuntimeError(f"missing after warmup: {required - names}")
                        samples = {0: [], size: []}
                        for _ in range(7):
                            for base in ([size, 0] if round_id % 2 else [0, size]):
                                samples[base].append(probe(base))
                        emit(kind, size, statistics.median(samples[0]), statistics.median(samples[size]))
                p.stdin.close()
                if p.wait(30):
                    raise RuntimeError(p.returncode)
            finally:
                if p.poll() is None:
                    p.kill()


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("before", type=Path)
    parser.add_argument("after", type=Path)
    parser.add_argument("--rounds", type=int, default=9)
    args = parser.parse_args()
    rng = random.Random(2930)
    writer = csv.writer(sys.stdout, lineterminator="\n")
    writer.writerow(["round", "order", "binary", "pattern", "size", "hit_ms", "miss_ms"])
    cases = [("before", args.before), ("after", args.after), ("sbcl", Path("sbcl"))]
    for i in range(args.rounds):
        for index, (label, binary) in enumerate(rng.sample(cases, len(cases))):
            measure(binary, i, lambda *row: writer.writerow([i, index, label, *row]))
            sys.stdout.flush()
