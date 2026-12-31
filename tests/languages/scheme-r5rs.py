# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Exercise the version-five library and its evaluation environments."""
from pathlib import Path
import subprocess

binary = Path(__file__).resolve().parents[2] / "target/release/egscm"
for tier in ("t1", "t2", "auto"):
    def run(source, expected):
        p = subprocess.run([binary, "--tier", tier, "-"], input=source, text=True,
                           capture_output=True, timeout=30)
        assert (p.returncode, p.stdout, p.stderr) == (0, expected, ""), p

    run("""
        (import (scheme r5rs))
        (define-syntax sum (syntax-rules () ((_ x ...) (+ x ...))))
        (write (inexact->exact (exact->inexact (sum 10 12 20))))
        (write (eval '(force (delay (caddr '(1 2 3)))) (scheme-report-environment 5)))
        (write (eval '(case 2 ((2) 'ok)) (null-environment 5)))
        (write ((eval '(lambda (f x) (f x x)) (null-environment 5)) + 21))
        (write `(1 ,(+ 1 1) ,@(list 3 4)))
        (write (let ((unquote #f)) `(unquote x)))
    """, "423ok42(1 2 3 4)(unquote x)")
    run("""
        (import (scheme base) (scheme r5rs) (scheme eval) (scheme write))
        (define report (scheme-report-environment 5))
        (define empty (null-environment 5))
        (define (hidden? expr env)
          (guard (e (else #t)) (eval expr env) #f))
        (write (eq? exact inexact->exact))
        (write (eq? inexact exact->inexact))
        (write (list (hidden? '(+ 1 2) empty)
                     (hidden? '(when #t 1) empty)
                     (hidden? '(when #t 1) report)
                     (hidden? '(vector-append #(1) #(2)) report)
                     (hidden? '(call/cc (lambda (k) 1)) report)
                     (hidden? '(exact 1) report)
                     (hidden? '(null-environment 7) report)
                     (hidden? '(scheme-report-environment 4) report)))
    """, "#t#t(#t #t #t #t #t #t #t #t)")
    print(f"{tier}: R5RS imports, aliases, syntax and environment isolation passed")
