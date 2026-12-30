# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Exercise hygienic expansion at the REPL and in a standalone program."""
from pathlib import Path
import subprocess

root = Path(__file__).resolve().parents[2]
binary = root / "target/release/egscm"
source = """
(define-syntax twice (syntax-rules () ((_ x) (+ x x))))
(let ((+ -)) (twice 21))
(let ((twice (lambda (x) (- x 1)))) (twice 43))
(define-syntax rows
  (syntax-rules () ((_ ((a ...) ...)) (list (list a ...) ...))))
(rows ((1 2) () (3)))
(define-syntax matches (syntax-rules (ok) ((_ ok) #t) ((_ _) #f)))
(matches ok)
(let ((ok 99)) (matches ok))
(define-syntax swap!
  (syntax-rules ()
    ((_ x y) (let ((tmp x)) (set! x y) (set! y tmp)))))
(let ((tmp 3) (other 4)) (swap! tmp other) (list tmp other))
(define-syntax sum-with-offset
  (syntax-rules () ((_ x) (let ((tmp 40)) (+ tmp x)))))
(collect-garbage)
(let ((tmp 2) (let 0) (+ -)) (sum-with-offset tmp))
(let ((x 'outside))
  (list (let-syntax () (define x 'inside) x)
        (letrec-syntax () (define x 'recursive) x)
        x))
(twice 1 2)
(twice 21)
"""
for tier in ("t1", "t2", "auto"):
    p = subprocess.run([binary, "--tier", tier, root / "examples/scheme/escape.scm"],
                       text=True, capture_output=True, timeout=30)
    assert (p.returncode, p.stderr, p.stdout) == (0, "", "(42 100)\n"), p
    p = subprocess.run([binary, "--tier", tier], input=source, text=True,
                       capture_output=True, timeout=30)
    assert (p.returncode, p.stdout.splitlines()) == (
        0, ["42", "42", "((1 2) () (3))", "#t", "#f", "(4 3)", "42",
            "(inside recursive outside)", "42"]), p
    assert p.stderr.count("<stdin>:") == 1 and "no matching syntax-rules" in p.stderr, p
    errors = """(import (rename (scheme base) (syntax-error reject)))
(define-syntax need-one (syntax-rules ()
  ((_ x) x)
  ((_ x ...) (reject "expected one" (x ...)))))
(if #f (need-one missing #f) 0)
(reject 123)
(let ((reject +)) (reject 40 2))
(need-one 43)
"""
    p = subprocess.run([binary, "--tier", tier], input=errors, text=True,
                       capture_output=True, timeout=30)
    assert (p.returncode, p.stdout) == (0, "42\n43\n"), p
    assert "<stdin>:5:8: expected one (missing #f)" in p.stderr, p
    assert "<stdin>:6:1: syntax-error requires a literal string" in p.stderr, p
    renamed = """
(import (rename (scheme base) (_ any) (... more)) (scheme write))
(define-syntax add (syntax-rules () ((any any x more) (+ x more))))
(write (add missing 10 12 20))
(define-syntax pick (syntax-rules () ((any any any x) x)))
(write (pick a b 43))
(define-syntax literal (syntax-rules (more) ((any x more) x) ((any . any) #f)))
(write (literal 44 more))
(write (literal 44 0))
(write (let ((any 1) (more 2))
         (let-syntax ((pair (syntax-rules () ((m any more) (list any more)))))
           (pair 20 22))))
(define-syntax explicit (syntax-rules dots () ((m x dots) (list x dots))))
(write (explicit 45 46))
(define-syntax forward (syntax-rules () ((_ . args) (total 1 . args))))
(define-syntax total (syntax-rules () ((_ x more) (+ x more))))
(write (list (forward) (forward 20 21)))
(define-syntax pair (syntax-rules () ((_ tail) (quote (1 . tail)))))
(write (pair 2))
"""
    p = subprocess.run([binary, "--tier", tier, "-"], input=renamed, text=True,
                       capture_output=True, timeout=30)
    assert (p.returncode, p.stdout, p.stderr) == (0, "424344#f(20 22)(45 46)(1 42)(1 . 2)", ""), p
    print(f"{tier}: hygienic scope, nested ellipses, continuation macro and recovery passed")
