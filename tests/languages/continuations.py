# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Use a saved continuation as a first-class procedure across REPL forms."""
from pathlib import Path
import subprocess

binary = Path(__file__).resolve().parents[2] / "target/release/egs"
program = """
(call/cc (lambda (escape) (+ 1 (escape 42))))
(define saved #f)
(define count 0)
(define (capture n)
  (+ (begin (set! count (+ count 1)) n)
     (call-with-current-continuation (lambda (k) (set! saved k) 2))))
(capture 40)
(collect-garbage)
(+ 5000 (saved 3))
(collect-garbage)
(apply saved '(4))
count
(define branch #f)
(if (call/cc (lambda (k) (set! branch k) #f)) 'yes 'no)
(branch #t)
(branch #f)
(define (through f) (f))
(+ 1 (through (lambda () (call/cc (lambda (k) (set! saved k) 41)))))
(saved 42)
"""
expected = ["42", "42", "43", "44", "1", "no", "yes", "no", "42", "43"]
for tier in ("t1", "t2", "auto"):
    p = subprocess.run([binary, "--tier", tier], input=program, text=True,
                       capture_output=True, timeout=60)
    assert (p.returncode, p.stderr, p.stdout.splitlines()) == (0, "", expected), p
    print(f"{tier}: escape, repeated re-entry, captured temporaries and branches passed")
