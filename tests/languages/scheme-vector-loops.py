# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Validate vector loop compilation, checked accesses and effect ordering."""
import re
import subprocess

binary = "target/release/egscm"
source = """(import (scheme base) (scheme write) (evergreen diagnostics))
(define (copy! dst src n)
  (do ((i 0 (+ i 1))) ((>= i n) dst)
    (vector-set! dst i (vector-ref src i))))
(define (prefix! v n)
  (let walk ((i 1))
    (if (>= i n) v
        (begin
          (vector-set! v i (+ (vector-ref v (- i 1)) (vector-ref v i)))
          (vector-set! v 0 (+ (vector-ref v 0) 1))
          (walk (+ i 1))))))
(write (prefix! (vector 1 2 3 4) 4))
(define dst (vector 0 0 0))
(write (guard (e (else 'short)) (copy! dst '#(a b) 3)))
(write dst)
(write (guard (e (else 'short)) (copy! dst '#(1 2 3 4) 4)))
(write dst)
(write (guard (e (else 'bounds)) (prefix! dst 4)))
(write dst)
(define (get xs index)
  (let loop ((i index)) (if (= i 0) (vector-ref xs i) (vector-ref xs i))))
(for-each (lambda (i) (write (guard (e (else 'invalid)) (get dst i))))
          '(-1 1/2 1.0 1000000000000000000000))
(write (guard (e (else 'wrong)) (get "abc" 0)))
(write (let ((vector-ref (lambda (v i) i)))
         (let loop ((i 2)) (if (= i 0) (vector-ref '#(bad) i) (loop (- i 1))))))
(define (nested v)
  (let walk ((i 0))
    (if (< i 6) (+ (vector-ref v i) (walk (+ i 1))) 0)))
(write (nested '#(1 2 3 4 5 6)))
(define (sum xs)
  (let loop ((i 0) (total 0))
    (if (>= i (vector-length xs)) total
        (loop (+ 1 i) (+ total (vector-ref xs i))))))
(write (sum '#(1 2 3 4 5)))
(define k #f)
(define (init a)
  (let ((v (vector 0 0)))
    (let loop ((i (call/cc (lambda (c) (set! k c) (set! v a) 0))))
      (if (= i 2) v (begin (vector-set! v i (+ 3 i)) (loop (+ 1 i)))))))
(define a (vector 7 8))
(write (init a))
(collect-garbage)
(vector-set! a 0 9)
(k 1)
"""
expected = "#(4 3 6 10)short#(a b 0)short#(1 2 3)bounds#(3 3 6)" + "invalid"*4 + "wrong02115#(3 4)#(9 4)"
for tier in ("t1", "t2", "auto"):
    p = subprocess.run([binary, "--tier", tier, "-"], input=source, text=True,
                       capture_output=True, timeout=30)
    assert (p.returncode, p.stdout, p.stderr) == (0, expected, ""), p
    p = subprocess.run([binary, "--tier", tier, "bench/scheme/vectors.scm"],
                       input="100000\n", text=True, capture_output=True, timeout=30)
    assert p.returncode == 0 and not p.stderr, p
    first, value, last = p.stdout.splitlines()
    match = re.fullmatch(r"\(100000 \d+ \d+ \((\d+) \d+ \d+\)\)", value)
    assert first != "()" and match and int(match[1]) < 65536, p
    print(tier, "checked vector loops passed,", match[1], "bytes for 100000 copies")
