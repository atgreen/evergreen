# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Compare guarded Core instructions with first-class Scheme procedures."""
import re
import subprocess

binary = "target/release/egscm"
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
for tier in ("t1", "t2", "auto"):
    p = subprocess.run([binary, "--tier", tier, "-"], input=source, text=True,
                       capture_output=True, timeout=60)
    assert (p.returncode, p.stdout, p.stderr) == (0, f"caught2{len(pairs) * len(ops)}", ""), p
    p = subprocess.run([binary, "--tier", tier, "bench/scheme/floating.scm"],
                       input="1000000.0\n", text=True, capture_output=True, timeout=60)
    assert p.returncode == 0 and not p.stderr, p
    first, result, last = p.stdout.splitlines()
    match = re.fullmatch(r"\((\S+) \d+ \d+ \((\d+) \d+ \d+\)\)", result)
    assert match and float(match[1]) == 500000500000.0, p
    # Two 16-byte doubles per step plus room for instrumentation.
    assert int(match[2]) <= 33_000_000, p
    print(tier, "mixed numeric checks passed,", match[2], "bytes for one million steps")
