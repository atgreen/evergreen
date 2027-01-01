# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""A continuation is entered again after it has returned.

The native-call build copies the frames a continuation needs and puts
them back. EGSCM names the executable to test, which can be a script
that runs a WebAssembly image under Node. The default is the native-call
build.
"""
import os
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[2]
binary = os.environ.get("EGSCM", str(root / "target/release/egscm-direct"))
tiers = os.environ.get("EGSCM_TIERS", "t1 t2 auto").split()

# Each case enters a continuation twice more after the expression that
# captured it has returned.
library = r"""(import (scheme base) (scheme write) (evergreen diagnostics))
(define (show . xs) (for-each display xs) (newline))
(define (try name thunk)
  (display name) (display ": ")
  (guard (e (#t (display "ERROR ") (display (if (error-object? e) (error-object-message e) e)) (newline)))
    (write (thunk)) (newline)))
(try "map re-entry" (lambda ()
  (let ((kk #f) (count 0))
    (let ((r (map (lambda (x) (call/cc (lambda (c) (if (= x 2) (set! kk c)) x))) '(1 2 3))))
      (set! count (+ count 1))
      (if (< count 3) (kk (* 10 count)) r)))))
(try "dynamic-wind re-entry" (lambda ()
  (let ((trace '()) (kw #f) (times 0))
    (dynamic-wind (lambda () (set! trace (cons 'in trace)))
                  (lambda () (call/cc (lambda (c) (set! kw c))) (set! trace (cons 'body trace)))
                  (lambda () (set! trace (cons 'out trace))))
    (set! times (+ times 1))
    (if (< times 3) (kw #f) (reverse trace)))))
(try "deep recursion re-entry" (lambda ()
  (let ((kd #f) (hits 0))
    (define (deep n) (if (= n 0) (call/cc (lambda (c) (set! kd c) 0)) (+ 1 (deep (- n 1)))))
    (let ((total (deep 5000)))
      (set! hits (+ hits 1))
      (if (< hits 3) (kd hits) total)))))
(try "parameterize re-entry" (lambda ()
  (let ((p (make-parameter 1)) (kp #f) (n 0) (seen '()))
    (parameterize ((p 2)) (call/cc (lambda (c) (set! kp c))) (set! seen (cons (p) seen)))
    (set! seen (cons (p) seen))
    (set! n (+ n 1))
    (if (< n 3) (kp #f) (reverse seen)))))
(try "guard body re-entry" (lambda ()
  (let ((kg #f) (n 0))
    (let ((v (guard (e (#t (list 'caught e))) (+ 1 (call/cc (lambda (c) (set! kg c) 1))))))
      (set! n (+ n 1))
      (if (< n 3) (kg (* 100 n)) v)))))
(try "handler re-entry" (lambda ()
  (let ((kh #f) (n 0))
    (let ((v (with-exception-handler
               (lambda (e) 42)
               (lambda () (+ (raise-continuable 'oops) (call/cc (lambda (c) (set! kh c) 1)))))))
      (set! n (+ n 1))
      (if (< n 3) (kh (* 100 n)) v)))))
(try "vector-map re-entry" (lambda ()
  (let ((kv #f) (n 0))
    (let ((r (vector-map (lambda (x) (call/cc (lambda (c) (if (= x 2) (set! kv c)) x))) #(1 2 3))))
      (set! n (+ n 1))
      (if (< n 3) (kv (* 10 n)) r)))))
(try "for-each/string-for-each re-entry" (lambda ()
  (let ((ks #f) (n 0) (out '()))
    (string-for-each (lambda (ch) (call/cc (lambda (c) (if (char=? ch #\b) (set! ks c)))) (set! out (cons ch out))) "abc")
    (set! n (+ n 1))
    (if (< n 3) (ks #f) (list->string (reverse out))))))
(try "call-with-values re-entry" (lambda ()
  (let ((kc #f) (n 0))
    (let ((v (call-with-values (lambda () (values 1 (call/cc (lambda (c) (set! kc c) 2)))) list)))
      (set! n (+ n 1))
      (if (< n 3) (kc (* 10 n)) v)))))
(try "sort comparator re-entry" (lambda ()
  (let ((kq #f) (n 0))
    (let ((v (apply + (map (lambda (x) (call/cc (lambda (c) (if (= x 3) (set! kq c)) x))) '(1 2 3 4)))))
      (set! n (+ n 1))
      (if (< n 3) (kq 0) v)))))
(show "refusals: " (continuation-refusals))
"""
library_answer = """map re-entry: (1 20 3)
dynamic-wind re-entry: (in body out in body out in body out)
deep recursion re-entry: 5002
parameterize re-entry: (2 1 2 1 2 1)
guard body re-entry: 201
handler re-entry: 242
vector-map re-entry: #(1 20 3)
for-each/string-for-each re-entry: "abcbcbc"
call-with-values re-entry: (1 20)
sort comparator re-entry: 7
refusals: (0 0 0 0 0 0 0 0 0)
"""
# Many entries, deep stacks with collections in between, and coroutines.
stress = r"""(import (scheme base) (scheme write) (evergreen diagnostics))
(define (show . xs) (for-each display xs) (newline))
;; a generator re-entered 200,000 times
(define (make-gen n)
  (define return #f)
  (define (gen)
    (call/cc (lambda (r)
      (set! return r)
      (let loop ((i 0))
        (when (< i n)
          (call/cc (lambda (next) (set! gen (lambda () (call/cc (lambda (r2) (set! return r2) (next #f))))) (return i)))
          (loop (+ i 1))))
      (return 'done))))
  (lambda () (gen)))
(define g (make-gen 200000))
(show "generator sum: " (let loop ((s 0)) (let ((v (g))) (if (eq? v 'done) s (loop (+ s v))))))
;; a continuation captured under 100,000 frames, re-entered 5 times, with garbage made in between
(define (deep n) (if (= n 0) (call/cc (lambda (c) c)) (let ((v (deep (- n 1)))) v)))
(show "deep: " (let ((count 0))
  (let ((k (deep 100000)))
    (set! count (+ count 1))
    (collect-garbage)
    (let junk ((i 0) (acc '())) (if (< i 20000) (junk (+ i 1) (cons (make-vector 8 i) acc))))
    (if (and (procedure? k) (< count 5)) (k k) count))))
;; two coroutines handing control back and forth through saved continuations
(define (ping-pong rounds)
  (let ((log '()) (other #f))
    (define (yield tag) (call/cc (lambda (me) (let ((o other)) (set! other me) (set! log (cons tag log)) (if o (o #f))))))
    (call/cc (lambda (done)
      (call/cc (lambda (start)
        (set! other start)
        (let loop ((i 0)) (when (< i rounds) (yield 'ping) (loop (+ i 1))))
        (done #f)))
      (let loop ((i 0)) (when (< i rounds) (yield 'pong) (loop (+ i 1))))))
    (length log)))
(show "ping-pong: " (ping-pong 20000))
(show "refusals: " (continuation-refusals))
"""
stress_answer = """generator sum: 19999900000
deep: 5
ping-pong: 40000
refusals: (0 0 0 0 0 0 0 0 0)
"""
# A later top-level form enters a continuation an earlier one captured,
# from an expression and from a definition. It finishes the earlier form.
forms = [(r"""(import (scheme base) (scheme write))
(define k #f)
(define n 0)
(display (list 'first (call/cc (lambda (c) (set! k c) 0))))
(newline)
(set! n (+ n 1))
(if (< n 3) (k n))
(display "end") (newline)
""", "(first 0)\n(first 1)end\n"),
         (r"""(import (scheme base) (scheme write))
(define kk #f) (define count 0)
(define r (+ 1 (call/cc (lambda (c) (set! kk c) 1))))
(set! count (+ count 1))
(if (< count 3) (kk (* 10 count)) (begin (display r) (newline)))
(display "end") (newline)
""", "end\n")]

with tempfile.TemporaryDirectory() as d:
    def run(tier, program, name):
        source = Path(d) / name
        source.write_text(program)
        return subprocess.run([binary, "--tier", tier, source], capture_output=True, text=True,
                              timeout=300)
    for tier in tiers:
        for program, answer, name in [(library, library_answer, "library.scm"),
                                      (stress, stress_answer, "stress.scm")]:
            p = run(tier, program, name)
            assert (p.returncode, p.stdout, p.stderr) == (0, answer, ""), p
        for index, (program, answer) in enumerate(forms):
            p = run(tier, program, f"forms{index}.scm")
            assert (p.returncode, p.stdout, p.stderr) == (0, answer, ""), p
        print(f"{tier}: re-entry through library procedures, generators, deep stacks, "
              "coroutines and later forms passed")
