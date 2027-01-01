# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Exercise promise sharing, re-entry and the continuation high-water mark."""
import os
from pathlib import Path
import subprocess

binary = Path(__file__).resolve().parents[2] / os.environ.get("EGSCM", "target/release/egscm")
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
    # Calls are native, so forcing a chain keeps no continuation chain.
    assert rows[1] == rows[3] == "0", p
    assert rows[:4:2] == ["42", "42"], p
    assert rows[4:] == ["42", "42", "42", "42", "(0 1 1 1 1)", "#<promise>", "42"], p
    assert p.stderr.count("<stdin>:") == 2, p
    assert "expected a promise" in p.stderr and "expected one delayed expression" in p.stderr, p
    print(f"{tier}: shared promises, call/cc and 10 vs 100000 steps at peak depth {rows[1]}")

parameters = """
(define conversions 0)
(define p (make-parameter 9 (lambda (x) (set! conversions (+ conversions 1)) (+ 1 x))))
(define q (make-parameter 0))
(define back #f)
(collect-garbage)
(parameterize ((p 1) (q (p)))
  (call/cc (lambda (k) (set! back k)))
  (list (p) (q) conversions))
(list (p) (q))
(collect-garbage)
(parameterize ((p 20)) (back 'again))
(list (p) (q))
(back 'again)
(list (p) (q))
(guard (e (else (p))) (parameterize ((p 3)) (raise 'bad)))
(define late (delay (p)))
(parameterize ((p 41)) (force late))
(list (p) (force late))
(parameterize ((q #f)) (q))
(parameterize ((q 11)) (parameterize ((q 12)) (q)) (q))
(parameterize ((+ 1)) 42)
(parameterize ((p)) 42)
(p)
"""
for tier in ("t1", "t2", "auto"):
    p = subprocess.run([binary, "--tier", tier], input=parameters, text=True,
                       capture_output=True, timeout=30)
    assert p.returncode == 0 and p.stdout.splitlines() == [
        "(2 10 2)", "(10 0)", "(2 10 3)", "(10 0)", "(2 10 3)", "(10 0)",
        "10", "42", "(10 42)", "#f", "11", "10"], p
    assert p.stderr.count("<stdin>:") == 2, p
    assert "expected a parameter" in p.stderr and "invalid parameter binding" in p.stderr, p
    print(f"{tier}: parameter conversion, parallel scope, escape, re-entry and force passed")
