# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Arithmetic may avoid the dispatcher only when its binding is immutable."""
import subprocess

binary = "target/release/egscm"
program = """(import (scheme base) (scheme write) (evergreen diagnostics))
(define visits 0)
(define resume #f)
(define (left) (set! visits (+ visits 1)) 7)
(write (+ (left) (call/cc (lambda (k) (set! resume k) 3))))
(collect-garbage)
(resume 4)
(resume 5)
(write visits)
(write (let ((+ -)) (+ 9 2)))
(write (+ 9223372036854775807 1))
(write (= 1/3 (/ 1 3)))
(write (< +nan.0 3))
(write (guard (condition (else 'caught)) (+ (left) 'oops)))
(write visits)
"""
cases = [
    (program, "101112179223372036854775808#t#fcaught2"),
    ("""(import (except (scheme base) +) (scheme write))
        (define + -)
        (define (f a b) (+ a b))
        (write (f 5 2))
        (set! + *)
        (write (f 5 2))""", "310"),
    ("""(import (rename (except (scheme base) +) (- +)) (scheme write))
        (write (+ 9 2))""", "7"),
]
for tier in ("t1", "t2", "auto"):
    for script, expected in cases:
        p = subprocess.run([binary, "--tier", tier, "-"], input=script, text=True,
                           capture_output=True, timeout=30)
        assert (p.returncode, p.stdout, p.stderr) == (0, expected, ""), p
    print(tier, "arithmetic, operand capture, handlers and shadowing passed")
