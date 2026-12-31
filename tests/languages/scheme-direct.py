# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Check the native-call Scheme build against the shipped one (eg2-qt2r)."""
import subprocess
import sys

direct = "target/release/egscm-direct"
reference = "target/release/egscm"
# Each line prints one result. Both builds must print the same text.
source = """(import (scheme base) (scheme write))
(define (show . xs) (for-each display xs) (newline))
(define (counter) (let ((n 0)) (lambda () (set! n (+ n 1)) n)))
(define c (counter)) (c) (c)
(show "counter " (c))
(show "shadow " (let ((x 1)) (let ((x (+ x 1))) (* x 10))))
(show "named-let " (let loop ((i 0) (acc '()))
                     (if (= i 5) (reverse acc) (loop (+ i 1) (cons (* i i) acc)))))
(show "do " (do ((i 0 (+ i 1)) (s 0 (+ s i))) ((= i 10) s)))
(show "values " (call-with-values (lambda () (values 1 2 3)) list))
(show "map2 " (map + '(1 2 3) '(10 20 30)))
(show "apply " (apply + 1 2 '(3 4)))
(show "escape " (+ 1 (call/cc (lambda (k) (+ 100 (k 41))))))
(show "wind " (let ((log '()))
  (call/cc (lambda (k) (dynamic-wind (lambda () (set! log (cons 'in log)))
                                      (lambda () (k 1))
                                      (lambda () (set! log (cons 'out log))))))
  (reverse log)))
(show "guard " (guard (e (#t (list 'caught (error-object-message e)))) (error "boom" 1)))
(show "guard2 " (guard (e ((symbol? e) (list 'sym e))) (raise 'oops)))
(show "guard3 " (guard (e ((string? e) e)) (+ 1 (raise-continuable "s"))))
(show "handler " (with-exception-handler (lambda (e) 10)
                   (lambda () (+ 1 (raise-continuable 'c)))))
(show "prim-error " (guard (e (#t 'caught)) (car 5)))
(show "big " (* 99999999999 99999999999) " " (+ 4611686018427387903 1) " "
      (- -4611686018427387904 1) " " (- 0.5 1) " " (< 1 2.5) " " (= 2 2.0))
(show "letrec " (letrec ((ev? (lambda (n) (if (= n 0) #t (od? (- n 1)))))
                         (od? (lambda (n) (if (= n 0) #f (ev? (- n 1))))))
                  (ev? 1001)))
(define-values (q r) (floor/ 17 5))
(show "dv " q " " r)
(define p (make-parameter 1))
(show "param " (parameterize ((p 2)) (p)) (p))
(show "cond=> " (cond ((assv 2 '((1 . a) (2 . b))) => cdr) (else 0)))
(show "case " (case 3 ((1 2) 'low) ((3 4) 'mid) (else 'hi)))
(show "list " (list) (list 1) (list 1 2 3 4 5 6 7 8 9 10))
(show "order " (let ((log '()))
  (define (note x) (set! log (cons x log)) x)
  (list (note 1) (note 2) (note 3))
  (reverse log)))
(show "snapshot " (let ((x 1)) (list x (begin (set! x 2) x) x)))
(show "eq " (eq? 'a 'a) (eq? '() '()) (eq? "a" "b") (not 0) (not #f) (null? '()) (pair? '()))
(define (ops a b) (list (- a b) (+ a b) (< a b) (>= a b) (= a b)))
(show "mixed " (ops 1.5 2) (ops 2 1.5) (ops 100000000000000000000 1) (ops 1/2 1/3)
      (ops 4611686018427387903 -1) (ops 7 7))
(show "literal " (let ((f (lambda (a) (list (- a 1) (< a 1) (- 1 a) (> 1 a)))))
                   (list (f 2.5) (f 1/2) (f -4611686018427387904))))
(show "swap " (let loop ((a 1) (b 2) (n 5)) (if (= n 0) (list a b) (loop b a (- n 1)))))
(show "fresh " (let loop ((i 0) (acc '()))
                 (if (= i 3) (map (lambda (f) (f)) acc)
                     (loop (+ i 1) (cons (lambda () i) acc)))))
(show "cells " (let loop ((i 0) (acc '()))
                 (if (= i 3) (map (lambda (f) (f)) acc)
                     (let ((keep (lambda () i)))
                       (set! i (+ i 10))
                       (loop (- i 9) (cons keep acc))))))
(show "floats " (let loop ((i 0.0) (s 0.0)) (if (< i 1000.0) (loop (+ i 1.0) (+ s i)) s))
      (let loop ((i 1e308) (n 0)) (if (< n 3) (loop (* i 10.0) (+ n 1)) i)))
(show "inner " (let loop ((i 0) (s 0))
                 (if (= i 4) s
                     (loop (+ i 1) (+ s (let inner ((j 0) (t 0)) (if (= j i) t (inner (+ j 1) (+ t j)))))))))
(define (divs a b) (list (quotient a b) (remainder a b) (modulo a b)))
(show "divide " (divs 17 5) (divs -17 5) (divs 17 -5) (divs -17 -5) (divs 0 3)
      (divs 100000000000000000000 7) (divs 7 100000000000000000000) (divs 17.0 5)
      (divs -4611686018427387904 1) (divs -4611686018427387904 -1)
      (guard (e (#t 'zero)) (divs 1 0)))
(define (id g x) x)
(define (pass f n) (+ 1 (f f n)))
(define (pass-tail f n) (f f n))
(show "callee-argument " (pass id 6) (pass-tail id 7))
(define (ping a b n) (if (= n 0) (list a b) (pong b a (- n 1))))
(define (pong a b n) (if (= n 0) (list a b) (ping b a (- n 1))))
(show "swap-tail " (ping 1 2 5) (ping 1 2 6) (ping 'x "y" 100001))
(define (count-all . xs) (list (length xs) (list-ref xs 299)))
(show "wide " (count-all 0 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30 31 32 33 34 35 36 37 38 39 40 41 42 43 44 45 46 47 48 49 50 51 52 53 54 55 56 57 58 59 60 61 62 63 64 65 66 67 68 69 70 71 72 73 74 75 76 77 78 79 80 81 82 83 84 85 86 87 88 89 90 91 92 93 94 95 96 97 98 99 100 101 102 103 104 105 106 107 108 109 110 111 112 113 114 115 116 117 118 119 120 121 122 123 124 125 126 127 128 129 130 131 132 133 134 135 136 137 138 139 140 141 142 143 144 145 146 147 148 149 150 151 152 153 154 155 156 157 158 159 160 161 162 163 164 165 166 167 168 169 170 171 172 173 174 175 176 177 178 179 180 181 182 183 184 185 186 187 188 189 190 191 192 193 194 195 196 197 198 199 200 201 202 203 204 205 206 207 208 209 210 211 212 213 214 215 216 217 218 219 220 221 222 223 224 225 226 227 228 229 230 231 232 233 234 235 236 237 238 239 240 241 242 243 244 245 246 247 248 249 250 251 252 253 254 255 256 257 258 259 260 261 262 263 264 265 266 267 268 269 270 271 272 273 274 275 276 277 278 279 280 281 282 283 284 285 286 287 288 289 290 291 292 293 294 295 296 297 298 299) (apply + (vector->list (vector 0 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30 31 32 33 34 35 36 37 38 39 40 41 42 43 44 45 46 47 48 49 50 51 52 53 54 55 56 57 58 59 60 61 62 63 64 65 66 67 68 69 70 71 72 73 74 75 76 77 78 79 80 81 82 83 84 85 86 87 88 89 90 91 92 93 94 95 96 97 98 99 100 101 102 103 104 105 106 107 108 109 110 111 112 113 114 115 116 117 118 119 120 121 122 123 124 125 126 127 128 129 130 131 132 133 134 135 136 137 138 139 140 141 142 143 144 145 146 147 148 149 150 151 152 153 154 155 156 157 158 159 160 161 162 163 164 165 166 167 168 169 170 171 172 173 174 175 176 177 178 179 180 181 182 183 184 185 186 187 188 189 190 191 192 193 194 195 196 197 198 199 200 201 202 203 204 205 206 207 208 209 210 211 212 213 214 215 216 217 218 219 220 221 222 223 224 225 226 227 228 229 230 231 232 233 234 235 236 237 238 239 240 241 242 243 244 245 246 247 248 249 250 251 252 253 254 255 256 257 258 259 260 261 262 263 264 265 266 267 268 269 270 271 272 273 274 275 276 277 278 279 280 281 282 283 284 285 286 287 288 289 290 291 292 293 294 295 296 297 298 299))))
(define (deep n) (if (= n 0) 0 (+ 1 (deep (- n 1)))))
(show "deep " (deep 400000))
(define v (vector 1 2 3))
(define (probe thunk) (guard (e (#t 'caught)) (thunk)))
(show "vector " (vector-ref v 0) (vector-length v) (begin (vector-set! v 1 'x) v)
      (probe (lambda () (vector-ref v 3))) (probe (lambda () (vector-ref v -1)))
      (probe (lambda () (vector-ref '(1 2) 0))) (probe (lambda () (vector-set! v 9 0)))
      (probe (lambda () (vector-length "abc"))) (probe (lambda () (vector-ref v 1.0))))
(define (signs x) (list (zero? x) (positive? x) (negative? x)
                        (if (zero? x) 'z 'n) (if (not (positive? x)) 'np 'p)))
(show "signs " (signs 0) (signs 5) (signs -5) (signs 0.0) (signs -0.5) (signs 1/2)
      (signs 100000000000000000000) (probe (lambda () (zero? 'a))))
(define ring (list 1 2 3)) (set-cdr! (cddr ring) ring)
(define ring2 (list 1 2 3)) (set-cdr! (cddr ring2) ring2)
(define long (make-list 300000 'a))
(show "equal " (equal? '(1 (2 #(3 "x")) . 4) (list 1 (list 2 (vector 3 "x")) 4))
      (equal? '(1 2) '(1 3)) (equal? "a" "a") (equal? 2 2.0) (equal? ring ring2)
      (equal? long (make-list 300000 'a)) (equal? long (cons 'b (cdr long)))
      (equal? (vector 1 (vector 2)) (vector 1 (vector 3))) (equal? '() '()))
(define (kind x)
  (case x ((#\\a #\\e #\\i) 'vowel) ((1 2 3) 'small) ((a b) 'letter) ((#t ()) 'special)
          ((1.5 100000000000000000000 "s") 'other) (else 'none)))
(show "case " (map kind (list #\\a #\\z 2 4 'b 'c #t '() #f 1.5 100000000000000000000 "s")))
(show "member " (if (memv 3 '(1 2 3)) 'y 'n) (if (not (memq 'q '(a b))) 'y 'n) (memv 2 '(1 2 3))
      (if (eqv? 2 2) 'y 'n) (if (eqv? 2.0 2.0) 'y 'n) (if (eqv? 2 2.0) 'y 'n) (if (eqv? "a" "a") 'y 'n)
      (if (char=? #\\a #\\a) 'y 'n) (if (not (char=? #\\a #\\b)) 'y 'n)
      (probe (lambda () (if (char=? #\\a 1) 'y 'n))))
(define text (string-copy "aλ😀z"))
(show "string-ref " (string-ref text 0) (string-ref text 1) (string-ref text 2) (string-ref "abc" 2)
      (probe (lambda () (string-ref text 4))) (probe (lambda () (string-ref text -1)))
      (probe (lambda () (string-ref 'a 0))) (probe (lambda () (string-ref text 1.0)))
      (probe (lambda () (string-ref (vector 1 2) 0))) (string-ref (make-string 3 #\\q) 1)
      (string-ref (symbol->string 'hello) 4) (string-ref (number->string 42) 1))
(define (plus a b) (+ a b))
(show "redefine " (plus 1 2) (begin (set! plus (lambda (a b) (* a b))) (plus 3 4)))
"""
# Tail calls must run in constant stack in every tier.
loops = """(import (scheme base) (scheme write))
(define (count n acc) (if (= n 0) acc (count (- n 1) (+ acc 1))))
(write (count 3000000 0))
(define (even2? n) (if (= n 0) #t (odd2? (- n 1))))
(define (odd2? n) (if (= n 0) #f (even2? (- n 1))))
(write (even2? 3000000))
(write (let loop ((i 0) (s 0)) (if (= i 3000000) s (loop (+ i 1) (+ s i)))))
(define (through f n) (if (= n 0) 'done (f f (- n 1))))
(write (through through 3000000))
(define (wide n a b c d e f g) (if (= n 0) (+ a b c d e f g) (wide (- n 1) b c d e f g a)))
(write (wide 3000000 1 2 3 4 5 6 7))
(define (applied n acc) (if (= n 0) acc (apply applied (list (- n 1) (+ acc 1)))))
(write (applied 3000000 0))
(write (+ 1 (apply + 1 2 (list 3 4)) (wide 3 1 2 3 4 5 6 7)))
"""


# Continuations kept on the native stack. Every capture must succeed, at
# any nesting depth, and a generator must resume inside a recursion.
continuations = """(import (scheme base) (scheme write) (evergreen diagnostics))
(define (ctak x y z) (call/cc (lambda (k) (ctak-aux k x y z))))
(define (ctak-aux k x y z)
  (if (not (< y x))
      (k z)
      (call/cc
       (lambda (k)
         (ctak-aux k
                   (call/cc (lambda (k) (ctak-aux k (- x 1) y z)))
                   (call/cc (lambda (k) (ctak-aux k (- y 1) z x)))
                   (call/cc (lambda (k) (ctak-aux k (- z 1) x y))))))))
(write (ctak 12 6 3))
(define (walk tree yield)
  (cond ((null? tree) 'skip)
        ((pair? tree) (walk (car tree) yield) (walk (cdr tree) yield))
        (else (yield tree))))
(define (generator tree)
  (define return #f)
  (define (start)
    (walk tree (lambda (x) (call/cc (lambda (next) (set! resume (lambda () (next #f))) (return x)))))
    (return 'end))
  (define resume start)
  (lambda () (call/cc (lambda (r) (set! return r) (resume)))))
(define next (generator '((1 2) (3 (4 5)) 6)))
(write (let loop ((v (next)) (seen '())) (if (eq? v 'end) (reverse seen) (loop (next) (cons v seen)))))
(define saved #f)
(define total 0)
(set! total (+ total (call/cc (lambda (k) (set! saved k) 1))))
(collect-garbage)
(if (< total 4) (saved total))
(write total)
(write (continuation-refusals))
"""


def run(binary, tier, text):
    return subprocess.run([binary, "--tier", tier, "-"], input=text, text=True,
                          capture_output=True, timeout=120)


want = run(reference, "t2", source)
assert want.returncode == 0 and not want.stderr and want.stdout.count("\n") == 43, want
kept = run(reference, "t2", continuations)
assert kept.returncode == 0 and not kept.stderr, kept
assert kept.stdout.startswith("4(1 2 3 4 5 6)") and kept.stdout.endswith("(0 0 0 0 0 0 0 0 0)"), kept
failed = False
for tier in ("t1", "t2", "auto"):
    got = run(direct, tier, source)
    if (got.returncode, got.stdout, got.stderr) != (0, want.stdout, ""):
        failed = True
        print(tier, "semantics differ:", got.returncode, got.stderr[-300:])
        for a, b in zip(want.stdout.splitlines(), got.stdout.splitlines()):
            if a != b:
                print("  want", a, "\n  got ", b)
    got = run(direct, tier, loops)
    if (got.returncode, got.stdout, got.stderr) != (0, "3000000#t4499998500000done28300000039", ""):
        failed = True
        print(tier, "tail calls failed:", got.returncode, got.stdout[-80:], got.stderr[-300:])
    got = run(direct, tier, continuations)
    if (got.returncode, got.stdout, got.stderr) != (0, kept.stdout, ""):
        failed = True
        print(tier, "continuations failed:", got.returncode, got.stdout[-120:], got.stderr[-300:])
    if not failed:
        print(tier, "43 semantic lines match and 18,000,000 tail calls ran in constant stack, and nested and resumed continuations were all captured")
sys.exit(failed)
