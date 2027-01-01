# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Validate vector loop compilation, checked accesses and effect ordering."""
import os
import re
import subprocess

binary = os.environ.get("EGSCM", "target/release/egscm")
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
local = """(import (scheme base) (scheme write) (evergreen diagnostics))
(start-loop-measurement)
(define (tri src out)
  (let walk ((i 0) (n (vector-length src)))
    (if (or (>= i n) (and (> i 0) (< (vector-ref src i) 0)))
        out
        (let* ((x (vector-ref src i)) (square (* x x)))
          (vector-set! out i (+ x square))
          (walk (+ i 1) n)))))
(define (tally xs)
  (let visit ((i 0))
    (if (= i (vector-length xs)) 0
        (let ((v (vector-ref xs i)))
          (+ (visit (+ i 1)) v)))))
(define (skip xs)
  (let scan ((i 0))
    (or (= i (vector-length xs))
        (and (> (vector-ref xs i) 0) (scan (+ i 1))))))
(define (choose x)
  (let run ((i 20))
    (if (> i 0) (run (- i 1))
        (or (and (< x 0) x) (and (= x 0) 42) 17))))
(write (length (loop-tiers))) (newline)
(write (tri '#(1 2 3 -1 4) (make-vector 5 0)))
(write (tri '#() (make-vector 0)))
(write (tally '#(3 4 5 6 7 8 9 10)))
(write (skip (make-vector 100000 1)))
(write (skip '#(2 1 0)))
(write (map choose '(-1 0 1)))
(newline)
"""
exits = """(import (scheme base) (scheme write) (evergreen diagnostics))
(start-loop-measurement)
(define (done x) (+ 1 x))
(define (pass finish n)
  (let walk ((i n))
    (if (> i 0) (walk (- i 1)) (finish n))))
(define (rows table n)
  (let row ((r 0))
    (if (>= r n) table
        (let col ((c 0))
          (if (>= c n) (row (+ r 1))
              (let ((ix (+ (* r n) c)))
                (vector-set! table ix (+ ix r))
                (col (+ c 1))))))))
(define (pending finish)
  (let walk ((i 10))
    (if (> i 0) (+ i (walk (- i 1))) (finish 3))))
(write (length (loop-tiers)))(newline)
(write (pass done 10000))
(write (rows (make-vector 9) 3))
(write (pending done))
(define saved #f)
(write (+ 20 (pass (lambda (x) (call/cc (lambda (k) (set! saved k) x))) 22)))
(collect-garbage)
(saved 33)
(write (guard (e (else 'caught)) (pass 3 0)))
(newline)
"""
booleans = """(import (scheme base) (scheme write) (evergreen diagnostics))
(start-loop-measurement)
(define (test rows)
  (define (clear? xs i)
    (if (null? xs) #t
        (and (not (= (car xs) i)) (clear? (cdr xs) (+ i 1)))))
  (clear? rows 1))
(define (seen? rows)
  (let loop ((xs rows))
    (if (null? xs) #f (or (= (car xs) 9) (loop (cdr xs))))))
(write (length (loop-tiers))) (newline)
(write (map test '(() (2 3 4) (2 2 bad) (1 bad))))
(write (map seen? '(() (1 2 3) (1 9 bad))))
(write (test (make-list 100000 0)))
(write (guard (e (else 'caught)) (test '(bad))))
(newline)
"""
cases = [
    (booleans, "2\n(#t #t #f #f)(#f #f #t)#tcaught\n"),
    (source, expected),
    (local, "4\n#(2 6 12 0 0)#()52#t#f(-1 42 17)\n"),
    (exits, "2\n10001#(0 1 2 4 5 6 8 9 10)594253caught\n"),
]
for tier in ("t1", "t2", "auto"):
    for script, want in cases:
        p = subprocess.run([binary, "--tier", tier, "-"], input=script, text=True,
                           capture_output=True, timeout=30)
        assert (p.returncode, p.stdout, p.stderr) == (0, want, ""), p
    p = subprocess.run([binary, "--tier", tier, "bench/scheme/vectors.scm"],
                       input="100000\n", text=True, capture_output=True, timeout=30)
    assert p.returncode == 0 and not p.stderr, p
    first, value, last = p.stdout.splitlines()
    match = re.fullmatch(r"\(100000 \d+ \d+ \((\d+) \d+ \d+\)\)", value)
    assert first != "()" and match and int(match[1]) < 65536, p
    print(tier, "checked vector loops passed,", match[1], "bytes for 100000 copies")
