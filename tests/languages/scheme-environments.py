# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Check the boundary between eval, imported bindings and the active REPL."""
from pathlib import Path
import subprocess

binary = Path(__file__).resolve().parents[2] / "target/release/egscm"
program = """
(define x 42)
(define base (environment '(scheme base)))
(eval 'x (interaction-environment))
(guard (e (else 'hidden)) (eval 'x base))
(guard (e (else 'hidden)) (eval '(sin 0) base))
(guard (e (else 'hidden)) (eval '(if #t 1 2) (environment)))
(eval '(add 20 22) (environment '(rename (only (scheme base) +) (+ add))))
(eval '(p:if #f 0 (p:+ 40 2)) (environment '(prefix (scheme base) p:)))
(eval '(let ((x 21)) (+ x x)) base)
(define f (eval '(let ((k 40)) (lambda (x) (+ k x))) base))
(collect-garbage)
(f 2)
(define saved #f)
(+ 40 (eval '(call/cc (lambda (k) (set! saved k) 2)) (interaction-environment)))
(collect-garbage)
(saved 3)
(saved 4)
(guard (e (else 'hidden)) (eval '(+ 1 2) (environment '(except (scheme base) +))))
(guard (e (else 'immutable)) (eval '(set! + -) base))
(guard (e (else 'immutable)) (eval '(define x 0) base))
(eval '(let ((a 1)) (set! a 42) a) base)
(eval '(define computed (+ x 1)) (interaction-environment))
computed
(environment '(only (scheme base) missing))
(eval '#0=#(#0#) base)
(guard (e (else 'caught)) (eval '(error "bad") base))
(eval '(+ 40 2) base)
"""
for tier in ("t1", "t2", "auto"):
    p = subprocess.run([binary, "--tier", tier], input=program, text=True,
                       capture_output=True, timeout=60)
    assert (p.returncode, p.stdout.splitlines()) == (0, [
        "42", "hidden", "hidden", "hidden", "42", "42", "42", "42", "42", "43", "44",
        "hidden", "immutable", "immutable", "42", "43", "caught", "42"]), p
    assert p.stderr.count("<stdin>:") == 2, p
    assert "missing library export" in p.stderr and "cyclic vector" in p.stderr, p
    print(f"{tier}: eval isolation, import sets, closure, exception and call/cc passed")
