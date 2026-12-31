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
# Simultaneous argument moves, overflow and later bignum input, fractions,
# initializers, error handling, and loops that must retain individual cells.
loops = """(import (scheme base) (scheme write) (evergreen diagnostics))
(define seen 0)
(define (once x) (set! seen (+ seen 1)) x)
(define (swap n)
  (let rotate ((i (once n)) (a 1) (b 2))
    (if (< i 1) (- a b) (rotate (- i 1) b a))))
(write (swap 100001))
(write seen)
(write (let sum ((n 4) (x 4611686018427387901))
         (if (<= n 0) x (sum (- n 1) (+ x n)))))
(write (let sum ((n 9/2) (x 0))
         (if (< n 0) x (sum (- n 1) (+ x n)))))
(write (let ((loop 10)) (let loop ((n loop)) (if (= n 0) n (loop (- n 1))))))
(write (guard (e (else 'ok))
         (let fail ((n (once 3))) (if (< n 1) (/ 1 n) (fail (- n 1))))))
(write seen)
(write (let ((- +)) (let loop ((x 0)) (if (> x 4) x (loop (- x 1))))))
(write (let loop ((i 3) (f #f))
         (if (= i 0) (f) (loop (- i 1) (lambda () i)))))
(write (let loop ((i 3)) (if (= i 0) i (begin (set! i (- i 1)) (loop i)))))
(write (let loop ((i 10) (a 0)) (if (< i 0) a (loop (- i 1) (+ a i)))))
(write (let loop ((i +nan.0)) (if (>= i 1) 0 1)))
"""

recursive = """(import (scheme base) (scheme write))
(define (run n)
  (define (sum i acc) (if (> i 0) (sum (- i 1) (+ i acc)) acc))
  (sum n 0))
(define (rebind)
  (define (step x) (if (= x 0) 0 (step (- x 1))))
  (define (replace) (set! step (lambda (x) (+ x 10))))
  (let ((old step)) (replace) (old 2)))
(write (list (run 1000000) (rebind)))
"""
# Nested self calls save the earlier operands. Crossing the initial
# stack capacity must work, and the number of calls alone must not
# determine allocation. Test the saved alias before and after redefinition.
branching = """(import (scheme base) (scheme write) (evergreen diagnostics))
(define (branch n)
  (if (< n 2) n (+ (branch (- n 1)) (branch (- n 2)))))
(define (depth n)
  (if (<= n 0) 1 (+ 1 (depth (- n 1)))))
(define (tri x y z)
  (if (< x 1) (- y z)
      (tri (- x 1) (tri 0 z y) (tri 0 y z))))
(define (scale n x)
  (if (< n 1) x (+ x (scale (- n 1) x))))
(define (local n)
  (define (go x) (if (= x 0) 1 (+ (go (- x 1)) x)))
  (go n))
(define (side n)
  (if (< n 1) 0 (begin (set! count (+ 1 count)) (+ 1 (side (- n 1))))))
(define count 0)
(let* ((before (memory-counts)) (answer (branch 20)) (after (memory-counts)))
  (write (list answer (< (- (car after) (car before)) 65536))))
(write (list (depth 100000) (tri 3 4 1) (local 123) (scale 4 1/2)
             (scale 4 4611686018427387903) (side 6) count))
(write (guard (ex (else 'caught)) (scale 100 'bad)))
(write (let loop ((n 8)) (if (not (> n 0)) 1 (* n (loop (- n 1))))))
(write (let ((not (lambda (ignored) #t)))
         (let loop ((n 2)) (if (not (> n 0)) n (+ 1 (loop (- n 1)))))))
(define old branch)
(set! branch (lambda (n) (set! count (+ 1 count)) (+ 10 n)))
(collect-garbage)
(write (list (old 3) count))
(set! branch old)
(write (branch 8))
"""
cases = [
    (branching, "(6765 #t)(100001 -24 7627 5/2 23058430092136939515 6 6)caught403202(23 8)21"),
    (recursive, "(500000500000 11)"),
    (loops, "11" "4611686018427387911" "25/2" "0ok2510" "551"),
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
