# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Exercise list loops, nested continuations, errors and rebinding."""
import os
import re
import subprocess

binary = os.environ.get("EGSCM", "target/release/egscm")
source = """(import (scheme base) (scheme write) (evergreen diagnostics))
(define (alternate xs)
  (cond ((null? xs) '())
        (else (cons (car xs) (alternate (cddr xs))))))
(define (back xs)
  (do ((ys xs (cdr ys)) (out '() (cons (car ys) out))) ((null? ys) out)))
(define (count xs)
  (let scan ((ys xs) (n 0)) (if (pair? ys) (scan (cdr ys) (+ 1 n)) n)))
(define calls 0)
(define (once xs) (set! calls (+ 1 calls)) xs)
(write (alternate '(1 2 3 4 5 6)))
(write (back '(a b c)))
(write (count '(a b . c)))
(write (guard (e (else 'odd)) (alternate (once '(1 2 3)))))
(write (guard (e (else 'dotted)) (back (once '(1 . 2)))))
(write calls)
(write (let ((cdr cddr))
         (let scan ((xs '(1 2 3 4))) (if (null? xs) '() (cons (car xs) (scan (cdr xs)))))))
(write (do ((ys '(a b c) (cdr ys))) ((null? ys) calls) (once ys)))
(write (let walk ((p '((1 . 2) (3 . 4))) (k 1))
         (if (= k 0)
             (cons (caar p) (cons (cadr p) (cons (cdar p) (cons (cddr p) '()))))
             (walk p (- k 1)))))
(define saved alternate)
(set! alternate (lambda (rest) (once rest)))
(collect-garbage)
(write (saved '(1 2 3 4)))
(write calls)
(set! alternate saved)
(write (length (alternate (make-list 20000 'x))))
(define jump #f)
(write (cons (car (once '(a))) (call/cc (lambda (k) (set! jump k) '(b)))))
(collect-garbage)
(jump '(c))
(jump '(d))
(write calls)
(write (guard (e (else 'caught)) (cadr (once '(1)))))
(write calls)
(write (let ((cons list) (car cdr)) (cons (car '(a b)) 'c)))
(write (list (null? #f) (pair? '()) (pair? (cons 1 2)) (null? '())))
(define (proper? xs)
  (if (not (pair? xs)) (null? xs) (proper? (cdr xs))))
(write (map proper? '(() (a b) (a . b) #f)))
(write (let loop ((x '()))
         (if (not x) #f (if (null? x) #t (loop (cdr x))))))
(write (let loop ((xs '(#f . ())))
         (if (not (not (pair? xs))) (loop (cdr xs)) 7)))
(write (let loop ((xs '(a b)))
         (if (null? xs) 8 (loop (cdr xs)))))
(write (let ((null? pair?) (pair? null?) (not null?))
         (let loop ((i 3))
           (if (= i 0) (list (null? '(a)) (pair? '()) (not #f)) (loop (- i 1))))))
(write (let loop ((i 5) (x 1) (y 2) (out '()))
         (if (= i 0) out (loop (- i 1) y x (cons x out)))))
"""
expected = "(1 3 5)(c b a)2odddotted2(1 3)5(1 (3 . 4) 2 ())(1 3 4)610000(a b)(a c)(a d)7caught8((b) c)(#f #f #t #t)"
expected += "(#t #t #f #f)#t78(#t #t #f)(1 2 1 2 1)"
for tier in ("t1", "t2", "auto"):
    p = subprocess.run([binary, "--tier", tier, "-"], input=source, text=True,
                       capture_output=True, timeout=40)
    assert (p.returncode, p.stdout, p.stderr) == (0, expected, ""), p
    p = subprocess.run([binary, "--tier", tier, "bench/scheme/pairs.scm"],
                       input="100000\n", text=True, capture_output=True, timeout=40)
    assert p.returncode == 0 and not p.stderr, p
    first, value, last = p.stdout.splitlines()
    match = re.fullmatch(r"\(100000 \d+ \d+ \((\d+) \d+ \d+\)\)", value)
    assert first.endswith(" 2))" if tier == "t2" else " 1))"), p
    if tier != "auto":
        assert first == last, p
    assert match and int(match[1]) < 2_000_000, p
    print(tier, "pair loops and fallback passed,", match[1], "bytes for 100000 items")
