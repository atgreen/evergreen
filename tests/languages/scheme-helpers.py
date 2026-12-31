# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Check direct local procedures and cases that must keep the trampoline."""
import re
import subprocess

binary = "target/release/egscm"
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
