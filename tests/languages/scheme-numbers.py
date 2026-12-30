# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Check exact arithmetic, inexact propagation and two-valued division."""
from pathlib import Path
import subprocess

binary = Path(__file__).resolve().parents[2] / "target/release/egscm"
program = """
(import (scheme base) (scheme write) (scheme complex) (scheme inexact))
(define (show x) (write x) (newline))
(define (pair f n d) (call-with-values (lambda () (f n d)) list))
(show (list (pair floor/ -5 2) (pair truncate/ -5 2)
            (pair floor/ 5 -2) (pair truncate/ 5 -2)
            (pair truncate/ -5.0 -2)))
(show (list (quotient -13 4) (remainder -13 4) (modulo -13 4)
            (floor-quotient 13 -4) (floor-remainder 13 -4)
            (truncate-quotient 13 -4) (truncate-remainder 13 -4)))
(show (list (gcd) (lcm) (gcd 32 -36) (lcm 32.0 -36) (lcm 0 0)
            (gcd 18446744073709551616 4611686018427387904)))
(show (list (numerator 5.5) (denominator 5.5)
            (numerator -6/4) (denominator -6/4)))
(show (list (floor -4.3) (ceiling -4.3) (truncate -4.3) (round -4.3)
            (floor -7/2) (ceiling -7/2) (truncate -7/2) (round -7/2)
            (round 5/2) (round 7/2)))
(show (list (max 5 3.9 4) (min 3 3.1) (= 1 1.0 1) (= 1 1 2)
            (exact-integer? 3) (exact-integer? 3.0)
            (odd? -3.0) (even? 6.0) (rational? 3.5)))
(show (list (rationalize (exact .3) 1/10) (rationalize -3/10 1/10)
            (rationalize 1/7 1/3) (rationalize 12/19 0)
            (rationalize 314159/100000 1/1000)
            (inexact? (rationalize .3 1/10))))
(show (list (string->number "1e-2+3e-4i") (string->number "#xA-Bi")
            (string->number "-i") (string->number "2i") (string->number "3+4ii")
            (string->number "1@") (string->number "#e+inf.0")))
(show (list (exact 0.5+0.25i) (inexact 1/2+1/4i) (exact? 2+3i)
            (exact? 2.0+3i) (inexact? +i)))
(show (list (real? -2.5+0i) (real? -2.5+0.0i) (nan? -nan.0)
            (finite? -inf.0+1.0i) (infinite? +nan.0+inf.0i)))
(show (list (sqrt -1.0-0.0i) (make-polar 1 0) (= 1@2 (make-polar 1 2))
            (< (abs (- (real-part 1@2) -0.4161468365471424)) 1e-14)
            (< (abs (- (imag-part 1@2) 0.9092974268256817)) 1e-14)))
"""
expected = """((-3 1) (-2 -1) (-3 -1) (-2 1) (2.0 -1.0))
(-3 -1 3 -4 -3 -3 1)
(0 1 4 288.0 0 4611686018427387904)
(11.0 2.0 -3 2)
(-5.0 -4.0 -4.0 -4.0 -4 -3 -3 -4 2 4)
(5.0 3.0 #t #f #t #f #t #t #t)
(1/3 -1/3 0 12/19 201/64 #t)
(0.01+3.0e-4i 10-11i 0-1i #f #f #f #f)
(1/2+1/4i 0.5+0.25i #t #f #f)
(#t #f #t #f #t)
(0.0+1.0i 1 #t #t #t)
"""
for n in (-12345678901234567890123456789, -11, 0, 11, 12345678901234567890123456789):
    for d in (-17, -2, 2, 17):
        floor_q, floor_r = divmod(n, d)
        trunc_q = abs(n) // abs(d) * (-1 if n * d < 0 else 1)
        program += f"(show (list (pair floor/ {n} {d}) (pair truncate/ {n} {d})))\n"
        expected += f"(({floor_q} {floor_r}) ({trunc_q} {n - d * trunc_q}))\n"

for tier in ("t1", "t2", "auto"):
    p = subprocess.run([binary, "--tier", tier, "-"], text=True, input=program,
                       capture_output=True, timeout=45)
    assert (p.returncode, p.stdout, p.stderr) == (0, expected, ""), p
    print(f"{tier}: integer operations, rationalize, complex and nonfinite numbers passed")

specials = """
(import (scheme base) (scheme write) (scheme inexact) (scheme complex))
(define (show x) (write x) (newline))
(show (map imag-part (list +nan.0 +inf.0 -inf.0 3.5 7 2+3i)))
(show (list (rationalize +inf.0 3) (rationalize -inf.0 1)
            (rationalize +inf.0 +inf.0) (rationalize 3 +inf.0)
            (rationalize +nan.0 1) (rationalize 3 +nan.0)))
(show (list (/ 1.0 0.0) (/ 1 -0.0) (/ -0.0) (/ 0.0 0.0)
            (- +inf.0 +inf.0) (+ -inf.0 +inf.0) (* 0.0 -inf.0)))
(show (list (guard (e (else (error-object? e))) (/ 1.0 0))
            (guard (e (else (error-object? e))) (/ 0))
            (guard (e (else (error-object? e))) (/ 1 2 0))))
(show (list (sqrt +inf.0) (sqrt -inf.0) (sqrt +nan.0)
            (floor -inf.0) (round +nan.0) (truncate +inf.0) (ceiling +nan.0)))
(show (list (max 1 +nan.0) (min +nan.0 1) (exp -inf.0) (exp +inf.0)
            (exp +nan.0) (log +inf.0) (log 0.0) (log -0.0)))
(show (list (sin +inf.0) (cos -inf.0) (tan +nan.0) (atan +nan.0)
            (atan +inf.0 -inf.0) (asin +inf.0) (acos -inf.0)))
"""
expected = """(0.0 0.0 0.0 0.0 0 3)
(+inf.0 -inf.0 +nan.0 0.0 +nan.0 +nan.0)
(+inf.0 -inf.0 -inf.0 +nan.0 +nan.0 +nan.0 +nan.0)
(#t #t #t)
(+inf.0 0.0+inf.0i +nan.0 -inf.0 +nan.0 +inf.0 +nan.0)
(+nan.0 +nan.0 0.0 +inf.0 +nan.0 +inf.0 -inf.0 -inf.0+3.141592653589793i)
(+nan.0 +nan.0 +nan.0 +nan.0 2.356194490192345 1.5707963267948966-inf.0i 3.141592653589793-inf.0i)
"""
for tier in ("t1", "t2", "auto"):
    p = subprocess.run([binary, "--tier", tier, "-"], text=True, input=specials,
                       capture_output=True, timeout=45)
    assert (p.returncode, p.stdout, p.stderr) == (0, expected, ""), p
    print(f"{tier}: inexact exceptions and exact division-by-zero errors passed")
