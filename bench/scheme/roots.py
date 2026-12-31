#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Compare code sizes with two resident compilers using identical sources."""
import argparse
import json
import os
from pathlib import Path
import subprocess
import tempfile

from dispatch import once

source = """(import (scheme base) (scheme write))
(define (go n)
  (define (small? x y) (< x y))
  (define (half x) (/ x 2))
  (let loop ((x n)) (if (small? x 2) (half x) (loop (- x 1)))))
(write (go 4))
(newline)
(write (let loop ((x 10)) (if (< x 2) #t (loop (- x 1)))))
(newline)
"""


def check(compiler, work):
    print(compiler, flush=True)
    subprocess.run([compiler, "--no-init", "--load", "bench/scheme/roots.lisp"],
                   check=True, timeout=60)
    core = work / "core.lisp"
    # The native EGC1 header stores text size as little-endian u32 at byte 44.
    marker = "    ;; The Wasm emitter"
    core.write_text(once(Path("languages/core.lisp").read_text(), marker, """
    (when (and (eq *tier* :t2)
               (some (lambda (op) (member (second op) '(:real-compare :rational-divide)))
                     (egcl.xc::core-function-operations core)))
      (format t "CODE ~D ~D~%" (egcl.xc::core-function-arity core)
              (loop for i below 4 sum (ash (aref bytes (+ 44 i)) (* 8 i)))))
""" + marker))
    build = work / "build.lisp"
    build.write_text(once(Path("languages/scheme/build.lisp").read_text(),
                          '"languages/core.lisp"', json.dumps(str(core))))
    binary = work / "egscm"
    subprocess.run([compiler, "--no-init", "--load", build], check=True, timeout=90,
                   env=dict(os.environ, EGSCM_OUTPUT=str(binary), EGCL_SAVE_LANGUAGE="1"))
    run = subprocess.run([binary, "--tier", "t2", "-"], input=source, text=True,
                         stdout=subprocess.PIPE, check=True, timeout=30)
    lines = run.stdout.splitlines()
    assert [x for x in lines if not x.startswith("CODE ")] == ["1/2", "#t"], lines
    sizes = [x.split()[1:] for x in lines if x.startswith("CODE ")]
    assert [int(arity) for arity, _ in sizes] == [2, 1, 1], sizes
    for name, (_, size) in zip(["small?", "half", "boolean loop"], sizes):
        print(name, int(size), "bytes", flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("compilers", type=Path, nargs="+")
    for compiler in parser.parse_args().compilers:
        with tempfile.TemporaryDirectory() as tmp:
            check(compiler.resolve(), Path(tmp))
