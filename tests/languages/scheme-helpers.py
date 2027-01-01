# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Check direct local procedures and cases that must keep the trampoline."""
import os
import re
import subprocess

binary = os.environ.get("EGSCM", "target/release/egscm")
source = """(import (scheme base) (scheme write) (evergreen diagnostics))
(define (forward bias)
  (define (go xs) (if (null? xs) 0 (+ (offset (car xs)) (go (cdr xs)))))
  (define (offset x) (+ x bias))
  (set! bias (+ bias 1))
  (go '(1 2 3)))
(write (forward 4))
(write (forward 90071992547409910000))
(define (rebind)
  (define (step n) (+ n 1))
  (define (change) (set! step (lambda (x) (* 3 x))))
  (let ((before (step 5))) (change) (list before (step 5))))
(write (rebind))
(write (letrec ((f (lambda (a b) (+ a b))))
         (let loop ((i 3))
           (if (= i 0) 5 (f i (loop (- i 1)))))))
(define (pick x)
  (define (f v) (car v))
  (list (f x) (let ((f cdr)) (f x))))
(write (pick '(1 . 2)))
(write (guard (e (else 'caught)) (pick '())))
(define k #f)
(define seen 0)
(define (hold)
  (define (diff x y) (- x y))
  (+ 1 (diff (begin (set! seen (+ 1 seen)) 30)
             (call/cc (lambda (c) (set! k c) 1)))))
(write (hold))
(collect-garbage)
(k 2)
(k 3)
(write seen)
(define (suspend)
  (define (helper x) (call/cc (lambda (c) (set! k c) x)))
  (+ 10 (helper 7)))
(write (suspend))
(collect-garbage)
(k 8)
(define (mutual n)
  (define (a i) (if (= i 0) #t (b (- i 1))))
  (define (b i) (if (= i 0) #f (a (- i 1))))
  (a n))
(write (mutual 100001))
"""
expected = "21270215977642229730009(6 15)11(1 2)caught30292811718#f"
for tier in ("t1", "t2", "auto"):
    p = subprocess.run([binary, "--tier", tier, "-"], input=source, text=True,
                       capture_output=True, timeout=90)
    assert (p.returncode, p.stdout, p.stderr) == (0, expected, ""), p
    p = subprocess.run([binary, "--tier", tier, "bench/scheme/helpers.scm"],
                       input="100000\n", text=True, capture_output=True, timeout=90)
    match = re.fullmatch(r"\(5000150000 \d+ \d+ \((\d+) \d+ \d+\)\)\n", p.stdout)
    assert not p.returncode and not p.stderr and match and int(match[1]) < 65536, p
    print(tier, "local calls, fallback, re-entry and 100000 widths passed,", match[1], "bytes")

# Writing the result needs a continuation. An immutable NOT must
# not add one of its own. A user-defined or renamed NOT still can.
negation = """(import (scheme base) (scheme write) (evergreen diagnostics))
(define (flip x) (if (not x) 42 7))
(start-depth-measurement)
(write (flip #f)) (newline)
(write (finish-depth-measurement))
(newline)
(start-depth-measurement)
(write (not (not (not '()))))
(write (finish-depth-measurement))
(newline)
(define k #f)
(define calls 0)
(define (suspend)
  (if (not (begin (set! calls (+ 1 calls)) (call/cc (lambda (c) (set! k c) #f))))
      1
      2))
(write (suspend))
(collect-garbage)
(k '())
(k #f)
(write calls)
(newline)
(write (map flip '(#f 0 () #t)))
(write (let ((not (lambda (x) x))) (if (not #f) 1 2)))
(write (guard (e (else 'caught)) (not (car '()))))
(write (guard (e (else 'arity)) (not 1 2)))
(newline)
"""
renamed = """(import (except (scheme base) not)
                     (rename (only (scheme base) number?) (number? not))
                     (scheme write))
(write (if (not 7) 'number 'other))
"""
for tier in ("t1", "t2", "auto"):
    for code, answer in [(negation, "42\n0\n#f0\n1211\n(42 7 7 7)2caughtarity\n"),
                         (renamed, "number")]:
        p = subprocess.run([binary, "--tier", tier, "-"], input=code, text=True,
                           capture_output=True, timeout=40)
        assert (p.returncode, p.stdout, p.stderr) == (0, answer, ""), p
    print(tier, "negation, depth, multi-shot operands and rebinding passed")
