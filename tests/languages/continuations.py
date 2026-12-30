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

wind = """
(define k #f)
(define log '())
(define (record x) (set! log (cons x log)))
(define (inner)
  (dynamic-wind (lambda () (record 'enter))
    (lambda () (call/cc (lambda (resume) (set! k resume) 10)))
    (lambda () (record 'leave))))
(dynamic-wind (lambda () (record 'outer-in))
  (lambda () (+ 1 (inner)))
  (lambda () (record 'outer-out)))
log
(set! log '())
(collect-garbage)
(k 41)
log
(set! log '())
(call/cc (lambda (out)
  (dynamic-wind (lambda () (record 'before))
    (lambda () (out 7))
    (lambda () (record 'after)))))
log
(call-with-values (lambda () (values)) list)
(call-with-values (lambda () (values 20 22)) +)
(call-with-values (lambda () (call/cc (lambda (resume) (set! k resume) (values 1 2)))) list)
(k 3 4 5)
(call-with-values
  (lambda () (dynamic-wind (lambda () #f) (lambda () (values 3 4)) (lambda () #f)))
  list)
"""
trace = "(outer-out leave enter outer-in)"
expected = ["11", trace, "42", trace, "7", "(after before)", "()", "42",
            "(1 2)", "(3 4 5)", "(3 4)"]
for tier in ("t1", "t2", "auto"):
    p = subprocess.run([binary, "--tier", tier], input=wind, text=True,
                       capture_output=True, timeout=60)
    assert (p.returncode, p.stderr, p.stdout.splitlines()) == (0, "", expected), p
    print(f"{tier}: dynamic-wind entry, escape and re-entry, multiple values passed")

# Both sibling paths are inside the same outer wind. A jump from B
# back to A must leave B and re-enter A without restarting the parent.
siblings = """
(define k #f)
(define log '())
(define (record x) (set! log (cons x log)))
(dynamic-wind (lambda () (record 'in))
 (lambda ()
   (if (dynamic-wind (lambda () (record 'a))
         (lambda () (call/cc (lambda (resume) (set! k resume) #t)))
         (lambda () (record 'end-a)))
       (dynamic-wind (lambda () (record 'b))
         (lambda () (k #f))
         (lambda () (record 'end-b)))
       42))
 (lambda () (record 'out)))
log
"""
for tier in ("t1", "t2", "auto"):
    p = subprocess.run([binary, "--tier", tier], input=siblings, text=True,
                       capture_output=True, timeout=60)
    assert (p.returncode, p.stderr, p.stdout.splitlines()) == (
        0, "", ["42", "(out end-a a end-b b end-a a in)"]), p
    print(f"{tier}: sibling jump preserves the common outer wind")
