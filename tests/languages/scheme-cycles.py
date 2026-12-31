# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Check graph identity, cycles and label scope in Scheme datums."""
from pathlib import Path
import subprocess

binary = Path(__file__).resolve().parents[2] / "target/release/egscm"
program = """
(define x (list 1))
(set-cdr! x x)
x
(define out (open-output-string))
(write x out)
(define copy (read (open-input-string (get-output-string out))))
(eq? copy (cdr copy))
(define y (read (open-input-string "#0=(1 . #0#)")))
(collect-garbage)
(eq? y (cdr y))
(equal? x y)
(set-car! y 2)
(equal? x y)
(define v '#0=#(a #0#))
(eq? v (vector-ref v 1))
v
(define pair '(#0=(1 2) #0#))
(eq? (car pair) (cadr pair))
pair
(write-shared pair)
(newline)
(guard (e (else (read-error? e))) (read (open-input-string "#0#")))
(guard (e (else (read-error? e))) (read (open-input-string "#7=#23=#200#")))
(guard (e (else (read-error? e))) (read (open-input-string "#0=#0#")))
(define left (make-list 100000 42))
(define right (make-list 100000 42))
(equal? left right)
(set-car! (list-tail right 99999) 0)
(equal? left right)
(equal? '#0=(a . #0#) '#1=(a a . #1#))
(equal? '#0=(a . #0#) '#1=(a b . #1#))
(equal? '#0=#(#0# 1) '#1=#(#1# 2))
(+ 40 2)
"""
for tier in ("t1", "t2", "auto"):
    p = subprocess.run([binary, "--tier", tier], text=True, input=program,
                       capture_output=True, timeout=30)
    assert (p.returncode, p.stderr, p.stdout.splitlines()) == (
        0, "", ["#0=(1 . #0#)", "#t", "#t", "#t", "#f", "#t", "#0=#(a #0#)",
                "#t", "((1 2) (1 2))", "(#0=(1 2) #0#)", "#t", "#t", "#t",
                "#t", "#f", "#t", "#f", "#f", "42"]), p
    print(f"{tier}: cyclic pairs and vectors, shared values and invalid labels passed")
