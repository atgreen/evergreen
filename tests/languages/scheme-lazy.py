# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Exercise promise sharing, re-entry and the continuation high-water mark."""
from pathlib import Path
import subprocess

binary = Path(__file__).resolve().parents[2] / "target/release/egs"
source = """
(import (scheme base) (scheme lazy) (evergreen diagnostics))
(define (chain n) (delay-force (if (= n 0) (delay 42) (chain (- n 1)))))
(start-depth-measurement)
(force (chain 10))
(finish-depth-measurement)
(define p (chain 100000))
(start-depth-measurement)
(force p)
(finish-depth-measurement)
(collect-garbage)
(force p)
(define k #f)
(define once (delay (call/cc (lambda (escape) (set! k escape) 42))))
(force once)
(collect-garbage)
(k 0)
(k 1)
(define called 0)
(define last (delay (begin (set! called (+ called 1)) called)))
(define first (delay-force last))
(list called (force first) (force last) (force first) called)
(force (delay (delay 1)))
(force (delay-force 1))
(delay 1 2)
(force once)
"""
for tier in ("t1", "t2", "auto"):
    p = subprocess.run([binary, "--tier", tier], input=source, text=True,
                       capture_output=True, timeout=60)
    rows = p.stdout.splitlines()
    assert p.returncode == 0 and len(rows) == 11, p
    assert rows[1] == rows[3] and 0 < int(rows[1]) <= 4, p
    assert rows[:4:2] == ["42", "42"], p
    assert rows[4:] == ["42", "42", "42", "42", "(0 1 1 1 1)", "#<promise>", "42"], p
    assert p.stderr.count("<stdin>:") == 2, p
    assert "expected a promise" in p.stderr and "expected one delayed expression" in p.stderr, p
    print(f"{tier}: shared promises, call/cc and 10 vs 100000 steps at peak depth {rows[1]}")
