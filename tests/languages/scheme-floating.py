# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Compare guarded Core instructions with first-class Scheme procedures."""
import os
import platform
import re
import subprocess

binary = os.environ.get("EGSCM", "target/release/egscm")
ops = "+ - * / = < <= > >=".split()
# The reference calls pass the arithmetic procedure as a value, so a
# dispatch optimization at a syntactic reference cannot affect both sides.
source = """(import (scheme base) (scheme write) (scheme inexact))
(define (invoke op a b) (op a b))
(define (same? a b)
  (if (boolean? a) (eq? a b)
      (and (eq? (exact? a) (exact? b))
           (or (and (nan? a) (nan? b))
               (and (= a b)
                    (or (not (zero? a)) (exact? a) (= (/ 1.0 a) (/ 1.0 b))))))))
(define checks 0)
(define (verify a b)
  (unless (same? a b) (error "different numeric results" a b))
  (set! checks (+ 1 checks)))
(define (check a b)
"""
for op in ops:
    source += f"  (verify (invoke {op} a b) (let loop ((x a) (y b)) ({op} x y)))\n"
pairs = [
    ("3.75", "1.5"), ("-0.0", "0.0"), ("1.0", "-0.0"), ("+inf.0", "+inf.0"),
    ("+nan.0", "2.0"), ("2.0", "+nan.0"), ("1.7976931348623157e308", "2.0"),
    ("9007199254740993", "9007199254740992.0"), ("4.0", "3/2"), ("5", "3"),
    ("4611686018427387903", "3"), ("0.5", "4.9406564584124654e-324"),
]
source += ")\n" + "".join(f"(check {a} {b})\n" for a, b in pairs)
source += """
(define effects 0)
(define (once n) (set! effects (+ 1 effects)) n)
(write (guard (e (else 'caught))
         (let loop ((a (once 2.0)) (b (once 0))) (/ a b))))
(write effects)
(write checks)
"""
# Some programs exit before the first step, right at a batch boundary
# or with a partial batch. Mixed inputs force exits from the register path.
recurrences = """(import (scheme base) (scheme write) (scheme inexact))
(define (sum n)
  (let loop ((i n) (total 0.0))
    (if (< i 0.0) total (loop (- i 1.0) (+ i total)))))
(define (swap n a b)
  (let loop ((i n) (x a) (y b))
    (if (> i 0.0) (loop (- i 1.0) y x) (- x y))))
(define (accumulate n a b)
  (let loop ((i n) (x a) (y b))
    (if (>= 0.0 i) (- x y) (loop (- i 1.0) (+ x y) (- y x)))))
(define (repeated n a b)
  (let loop ((i n) (x a) (y b))
    (if (<= 1.0 i) (loop (- i 1.0) (* x y) (/ y x)) (+ x y))))
(define (grow n)
  (let loop ((i 0.0) (x 1.0) (end n))
    (if (= i end) x (loop (+ i 1.0) (* x 2.0) end))))
(define (scale a)
  (let loop ((x a) (scale 0.5))
    (if (>= x 1.0) (loop (* x scale) scale) x)))
(write (map sum '(0.0 -1.0 1.0 255.0 256.0 257.0 511.0 700.0 4 3/2)))
(newline)
(write (map (lambda (n) (swap n 33.0 11.5)) '(0.0 1.0 255.0 256.0 257.0 258.0 511.0 5327.0 5 7/2)))
(newline)
(write (map (lambda (n) (accumulate n 2.0 1.0)) '(3.0 10.0 20.0 30.0)))
(newline)
(write (map (lambda (n) (repeated n 2.0 1.0)) '(1.0 2.0 3.0 7.0)))
(newline)
(write (map grow '(0.0 1.0 7.0 1024.0 10)))
(newline)
(write (map scale '(+nan.0 0.0 -0.0 10.0 5 3/2)))
(newline)
(write (let loop () (if (< 0.0 1.0) 7 (loop)))) (newline)
(write (let loop ((i 1.0)) (if (= i 1.0) (loop (+ i 1.0)) i))) (newline)
(write (let loop ((i 1.0)) (if (< i 2.0) (loop (+ i 1.0)) i))) (newline)
(write (let loop ((i 512.0) (x -0.0)) (if (> 1.0 i) (/ 1.0 x) (loop (- i 1.0) x)))) (newline)
(write (let loop ((i 1.0) (x 0.0)) (if (<= x 0.0) (loop (- i 1.0) (/ x x)) (nan? x)))) (newline)
"""
expected = """(0.0 0.0 1.0 32640.0 32896.0 33153.0 130816.0 245350.0 10.0 2.0)
(21.5 -21.5 -21.5 21.5 -21.5 21.5 -21.5 -21.5 -21.5 21.5)
(4.0 96.0 -1024.0 -98304.0)
(2.5 1.25 0.5 512.0)
(1.0 2.0 128.0 +inf.0 1024.0)
(+nan.0 0.0 -0.0 0.625 0.625 0.75)
7
2.0
2.0
-inf.0
#t
"""

for tier in ("t1", "t2", "auto"):
    p = subprocess.run([binary, "--tier", tier, "-"], input=source, text=True,
                       capture_output=True, timeout=60)
    assert (p.returncode, p.stdout, p.stderr) == (0, f"caught2{len(pairs) * len(ops)}", ""), p
    p = subprocess.run([binary, "--tier", tier, "-"], input=recurrences, text=True,
                       capture_output=True, timeout=60)
    assert (p.returncode, p.stdout, p.stderr) == (0, expected, ""), p
    p = subprocess.run([binary, "--tier", tier, "bench/scheme/floating.scm"],
                       input="1000000.0\n", text=True, capture_output=True, timeout=60)
    assert p.returncode == 0 and not p.stderr, p
    first, result, last = p.stdout.splitlines()
    match = re.fullmatch(r"\((\S+) \d+ \d+ \((\d+) \d+ \d+\)\)", result)
    assert match and float(match[1]) == 500000500000.0, p
    # Two 16-byte doubles per 256 steps on native Linux x64, or per
    # iteration on other targets. Leave room for instrumentation.
    batched = platform.system() == "Linux" and platform.machine() == "x86_64"
    assert int(match[2]) <= (150_000 if batched else 33_000_000), p
    print(tier, "mixed numeric checks passed,", match[2], "bytes for one million steps")

if batched:
    # Reference from a scalar C loop with -fno-fast-math in descending
    # order. The sum no longer fits exactly in a double. Reassociation
    # or a closed-form sum would produce a different answer.
    p = subprocess.run([binary, "--tier", "auto", "bench/scheme/floating.scm"],
                       input="1000000000.0\n", text=True, capture_output=True, timeout=90)
    assert p.returncode == 0 and not p.stderr, p
    first, result, last = p.stdout.splitlines()
    assert first.endswith(" 1))") and last == first[:-3] + "2))", p
    assert float(result.split()[0][1:]).hex() == "0x1.bc16d683c1f04p+58", p
    print("auto preserved descending-order rounding across promotion")
