# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Check the native-call Scheme build against the shipped one (eg2-qt2r)."""
import os
import pathlib
import subprocess
import tempfile
import sys

direct = "target/release/egscm"
reference = "target/release/egscm-trampoline"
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
(define (class c)
  (case c ((#\\a #\\b #\\c #\\d #\\e #\\x #\\y #\\z #\\A #\\B #\\0 #\\1 #\\2 #\\_ #\\λ) 'word)
          ((#\\space #\\newline #\\tab #\\return #\\() 'gap) (else 'other)))
(show "ranges " (map class (list #\\a #\\e #\\f #\\w #\\x #\\z #\\A #\\C #\\0 #\\3 #\\_ #\\λ #\\μ #\\space #\\( #\\)
                                    #\\` 97 'a "a" 1.5 '())))
(define table '((a . 1) (2 . two) (2.5 . float) ("s" . string) () (b . 3)))
(show "search " (assq 'b table) (assq 'z table) (assv 2 table) (assv 2.5 table) (assq 2.5 table)
      (assoc "s" table) (memq 'c '(a b c d)) (memq 'z '(a b)) (memv 2.5 '(1 2.5 3)) (memv 100000000000000000000 (list 1 100000000000000000000))
      (probe (lambda () (memq 'z '(a b . c)))) (probe (lambda () (assq 'z '((a . 1) 5))))
      (probe (lambda () (assq 'z 7))))
(define (spread r x)
  (call-with-values (lambda () (values (vector values (lambda (y) (list y y))) (if (< r 100) 0 1)))
    (lambda (v i) ((vector-ref v i) x))))
(define (swap a b) (call-with-values (lambda () (values b a)) (lambda (a b) (set! a (list a)) (cons a b))))
(show "bound values " (spread 1 'p) (spread 200 'q) (swap 1 2)
      (call-with-values (lambda () (values)) (lambda () 'none))
      (call-with-values (lambda () (values 1 2 3)) (lambda (a . more) (list a more)))
      (call-with-values (lambda () (values 1 2)) list)
      (probe (lambda () (call-with-values (lambda () (values 1 2)) (lambda (a) a))))
      (let-values (((q r) (floor/ 17 5)) ((x) (values 'one))) (list q r x))
      (vector) (vector 1) (vector 1 2 3 4 5 6 7 8) (vector 1 2 3 4 5 6 7 8 9)
      (vector-length (vector 'a (vector) "s")) (let ((v (vector 1 2))) (vector-set! v 0 v) (vector-ref (vector-ref v 0) 1)))
(define trail '())
(define (note x v) (set! trail (cons x trail)) v)
(define (logic a b c)
  (list (if (and a b c) 'all 'some) (if (or a b c) 'any 'none) (if (not (and a b)) 'nand 'both)
        (if (not (or a b)) 'nor 'either) (and a b c) (or a b c) (and) (or) (and a) (or c)
        (if (and) 'yes 'no) (if (or) 'yes 'no) (if (and (or a b) (not c)) 1 2)
        (if (or (and a b) (and b c) (not a)) 3 4) (and a (or b c) 'last) (and 1 2 (and 3 '()))))
(show "logic " (logic #t #t #t) (logic #t #f #f) (logic #f #f #f) (logic #f 0 '()) (logic 'x #f "s"))
(show "order " (if (and (note 1 #t) (note 2 #f) (note 3 #t)) 'y 'n) (if (or (note 4 #f) (note 5 7) (note 6 #f)) 'y 'n)
      (and (note 7 1) (note 8 2)) (or (note 9 #f) (note 10 #f)) (reverse trail)
      (let ((p '())) (if (and (pair? p) (= (car p) 1)) 'one 'safe))
      (let ((p '(1))) (if (and (pair? p) (= (car p) 1) (null? (cdr p))) 'one 'other))
      (if (and (call/cc (lambda (k) (k #f))) (car '())) 'bad 'escaped)
      (let loop ((i 0) (n 0)) (if (and (< i 10) (or (even? i) (= i 7) #t)) (loop (+ i 1) (+ n i)) n)))
(show "same operands " (probe (lambda () (if (char=? 1 1) 'yes 'no))) (probe (lambda () (if (char=? 'a 'a) 'yes 'no)))
      (if (char=? #\\a #\\a) 'yes 'no) (if (eqv? 1 1) 'yes 'no) (if (eqv? "a" "a") 'yes 'no)
      (let ((s "a")) (if (eqv? s s) 'yes 'no)) (if (not (char=? #\\a #\\b)) 'differ 'same)
      (probe (lambda () (if (not (char=? "x" "x")) 'differ 'same))))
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


# A program in a file is read whole, so calls to its top-level procedures
# that are defined once and never assigned skip the deferred-call check
# and loop in their own frame.
known = """(import (scheme base) (scheme write))
(define (show . xs) (for-each display xs) (newline))
(define (fib n) (if (< n 2) n (+ (fib (- n 1)) (fib (- n 2)))))
(define (tak x y z) (if (not (< y x)) z (tak (tak (- x 1) y z) (tak (- y 1) z x) (tak (- z 1) x y))))
(define (swap n a b) (if (= n 0) (list a b) (swap (- n 1) b a)))
(define (even2? n) (if (= n 0) #t (odd2? (- n 1))))
(define (odd2? n) (if (= n 0) #f (even2? (- n 1))))
(define (count n acc) (set! acc (+ acc n)) (if (= n 0) acc (count (- n 1) acc)))
(define (thunks n acc) (if (= n 0) (map (lambda (f) (f)) acc) (thunks (- n 1) (cons (lambda () n) acc))))
(define (cells n acc)
  (set! n (- n 1))
  (if (< n 0) (map (lambda (f) (f)) acc) (cells n (cons (lambda () n) acc))))
(define (shadow x) (let ((shadow (lambda (y) (* y 2)))) (shadow x)))
(define (through k x) (k x))
(define (uses n) (+ 1 (through (lambda (v) (* v 2)) n)))
(define (wide n a b c d e f g) (if (= n 0) (list a b c d e f g) (wide (- n 1) b c d e f g a)))
(define (wider n) (cons 'w (wide n 1 2 3 4 5 6 7)))
(define (spread n) (apply wide n '(1 2 3 4 5 6 7)))
(define (outer n) (car (spread n)))
(define later (lambda (n) (if (= n 0) 'bottom (later (- n 1)))))
(define (before) (after 4))
(define (after n) (* n n))
(define (variadic . xs) (length xs))
(define (deep n) (if (= n 0) 0 (+ 1 (deep (- n 1)))))
(define (escape n) (call/cc (lambda (k) (if (> n 2) (k 'out) (escape (+ n 1))))))
(define saved #f)
(define (resumed n) (+ n (call/cc (lambda (k) (set! saved k) 1))))
(define hits 0)
(define (inner n)
  (define (count-up i) (if (= i 0) 0 (+ 1 (count-up (- i 1)))))
  (define (ping i) (if (= i 0) 'ping (pong (- i 1))))
  (define (pong i) (if (= i 0) 'pong (ping (- i 1))))
  (define (many i a b c d e f g) (if (= i 0) (list a g) (many (- i 1) b c d e f g a)))
  (define (via i) (cons 'v (many i 1 2 3 4 5 6 7)))
  (define (rest-sum . xs) (apply + xs))
  (define (calls-rest i) (+ 1 (rest-sum i i)))
  (define changing (lambda (i) (* i 2)))
  (define (uses-changing i) (+ 1 (changing i)))
  (define (handed f i) (+ 1 (f i)))
  (define (tree i) (if (< i 2) 1 (+ (tree (- i 1)) (tree (- i 2)))))
  (let* ((first (uses-changing n))
         (second (begin (set! changing (lambda (i) (car (many 3 i 2 3 4 5 6 7)))) (uses-changing 0))))
    (list (count-up n) (ping n) (via n) (calls-rest n) first second
          (call-with-current-continuation (lambda (k) (handed k 5)))
          (handed count-up 3) (tree 15)
          (let loop ((i 0) (acc '())) (if (= i 3) (reverse acc) (loop (+ i 1) (cons (tree i) acc))))
          (let walk ((i 4)) (if (= i 0) '() (cons i (walk (- i 1)))))
          (apply via '(2)) (map tree '(3 4 5)))))
(show (inner 9) " " (inner 10))
(show (fib 20) " " (tak 18 12 6) " " (swap 1000001 'a 'b) " " (even2? 100001) " " (count 100 0))
(show (thunks 4 '()) " " (cells 4 '()) " " (shadow 21) " " (uses 20) " " (wide 3000002 1 2 3 4 5 6 7))
(show (wider 9) " " (spread 3) " " (outer 10) " " (later 1000000) " " (before) " " (variadic 1 2 3))
(show (deep 100000) " " (escape 0) " " (map fib '(1 2 3 4 5 6)) " " (apply tak '(8 4 2)))
(let ((v (resumed 10)))
  (set! hits (+ hits 1))
  (if (< hits 3) (saved hits))
  (show v " " hits))
"""

# A continuation that is only called while its call/cc runs copies no
# frames. One that is stored, closed over or handed to an unknown
# procedure still does, and a continuation captured inside an escaping
# one can be entered after both have returned.
escapes = """(import (scheme base) (scheme write) (evergreen diagnostics))
(define (show . xs) (for-each display xs) (newline))
(define (first-even xs) (call/cc (lambda (return) (for-each (lambda (x) (if (even? x) (return x))) xs) 'none)))
(define (down k n) (if (= n 0) (k 'bottom) (down k (- n 1))))
(define (other k n) (if (= n 0) (k 'other) (down k n)))
(define (swap a k) (if (eq? a 'go) (k 'swapped) (swap 'go k)))
(define kept #f)
(define (keeps k n) (set! kept k) (k n))
(define (returns k) k)
(define (tests k) (cond (k => (lambda (v) v)) (else 'no)))
(define inner #f)
(define count 0)
(define (walk k) (+ 1 (call/cc (lambda (c) (set! inner c) (k 10)))))
(show (first-even '(1 3 4 5)) " " (first-even '(1 3)) " " (call/cc (lambda (k) (down k 5))) " "
      (call/cc (lambda (k) (other k 0))) " " (call/cc (lambda (k) (swap 'no k))) " "
      (+ 1 (call/cc (lambda (k) (+ 100 (k 1))))) " " (call/cc (lambda (k) 'unused)))
(show (call/cc (lambda (k) (keeps k 7))) " " (procedure? (call/cc (lambda (k) (returns k)))) " "
      (procedure? (call/cc (lambda (k) (tests k)))) " " (call/cc (lambda (k) (if k (k 'truthy) 'no))) " "
      (call/cc (lambda (k) ((lambda (f) (f 'through)) k))) " " (call/cc (lambda (k) (map k '(1 2)))))
(let ((v (call/cc (lambda (k) (walk k)))))
  (set! count (+ count 1))
  (if (< count 3) (inner count))
  (show v " " count))
(define (ctak x y z) (call/cc (lambda (k) (ctak-aux k x y z))))
(define (ctak-aux k x y z)
  (if (not (< y x)) (k z)
      (call/cc (lambda (k) (ctak-aux k (call/cc (lambda (k) (ctak-aux k (- x 1) y z)))
                                       (call/cc (lambda (k) (ctak-aux k (- y 1) z x)))
                                       (call/cc (lambda (k) (ctak-aux k (- z 1) x y))))))))
(show (ctak 12 6 3) " " (continuation-refusals))
(define later #f)
(define rounds 0)
(define (grab) (call/cc (lambda (c) (set! later c) 0)))
(define (through k) (k (+ 5 (grab))))
(let ((v (+ 1000 (call/cc (lambda (k) (through k))))))
  (set! rounds (+ rounds 1))
  (if (< rounds 4) (later (* rounds 10)))
  (show v " " rounds))
(define (deep k n) (if (= n 0) (k 'deep) (+ 1 (deep k (- n 1)))))
(show (call/cc (lambda (k) (deep k 100000))) " "
      (call/cc (lambda (k) (dynamic-wind (lambda () (display "[in]")) (lambda () (down k 3)) (lambda () (display "[out]"))))))
"""

# Comparisons in a test: fixnums, doubles, mixed exact and inexact, every
# predicate against a NaN, and operands that are not numbers.
orders = """(import (scheme base) (scheme write))
(define (show . xs) (for-each (lambda (x) (write x) (display " ")) xs) (newline))
(define (tests a b) (list (if (< a b) 1 0) (if (> a b) 1 0) (if (<= a b) 1 0) (if (>= a b) 1 0) (if (= a b) 1 0)
                          (if (not (< a b)) 1 0) (if (not (>= a b)) 1 0) (if (not (= a b)) 1 0)))
(define nan (/ 0. 0.))
(define inf (/ 1. 0.))
(show (tests 1 2) (tests 2 1) (tests 2 2) (tests 1.5 2.5) (tests 2.5 1.5) (tests 2.5 2.5))
(show (tests nan 1.) (tests 1. nan) (tests nan nan) (tests nan 1) (tests 1 nan) (tests inf nan) (tests 1/2 nan))
(show (tests inf 1) (tests 1 (- inf)) (tests 1 1.0) (tests 1/2 0.5) (tests 1/3 0.5) (tests 100000000000000000000 1e20)
      (tests 100000000000000000001 1e20) (tests -0.0 0.0) (tests 4611686018427387903 4611686018427387904))
(show (if (zero? 0) 1 0) (if (zero? 0.0) 1 0) (if (zero? nan) 1 0) (if (positive? 2.5) 1 0) (if (positive? nan) 1 0)
      (if (negative? -1/2) 1 0) (if (negative? nan) 1 0) (if (positive? 0) 1 0))
(show (guard (e (#t 'error)) (if (< 1 'a) 1 0)) (guard (e (#t 'error)) (if (> "x" 1) 1 0))
      (guard (e (#t 'error)) (if (= 'a 'a) 1 0)) (guard (e (#t 'error)) (if (zero? 'a) 1 0))
      (guard (e (#t 'error)) (if (positive? "s") 1 0)))
"""

# A named LET whose name is only called in tail position runs in its
# caller's frame. Any other use of the name keeps it a procedure.
named = """(import (scheme base) (scheme write))
(define (show . xs) (for-each (lambda (x) (write x) (display " ")) xs) (newline))
(define (count-up n) (let loop ((i 0) (acc '())) (if (= i n) (reverse acc) (loop (+ i 1) (cons i acc)))))
(define (middle n) (+ 100 (let loop ((i 0) (s 0)) (if (< i n) (loop (+ i 1) (+ s i)) s)) 1000))
(define (swap n) (let loop ((k n) (a 'x) (b 'y)) (if (= k 0) (list a b) (loop (- k 1) b a))))
(define (nested n) (let outer ((i 0) (t 0)) (if (= i n) t (outer (+ i 1) (let inner ((j 0) (u t)) (if (= j i) u (inner (+ j 1) (+ u 1))))))))
(define (assigned n) (let loop ((i 0) (s 0)) (set! s (+ s i)) (if (< i n) (loop (+ i 1) s) s)))
(define (thunks n) (let loop ((i 0) (fs '())) (if (= i n) (map (lambda (f) (f)) fs) (loop (+ i 1) (cons (lambda () (* i i)) fs)))))
(define (cells n) (let loop ((i 0) (fs '())) (set! i (+ i 1)) (if (> i n) (map (lambda (f) (f)) fs) (loop i (cons (lambda () i) fs)))))
(define (conds n) (let loop ((i n) (acc '())) (cond ((= i 0) acc) ((even? i) (loop (- i 1) (cons 'e acc))) (else (loop (- i 1) (cons 'o acc))))))
(define (ands xs) (let loop ((xs xs)) (and (pair? xs) (or (eq? (car xs) 'stop) (loop (cdr xs))))))
(define (lets n) (let loop ((i 0)) (let ((j (* i 2))) (if (> j n) (list i j) (loop (+ i 1))))))
(define (begins n) (let loop ((i 0)) (if (< i n) (begin (set! begun (+ begun 1)) (loop (+ i 1))) i)))
(define begun 0)
(define (not-tail n) (let loop ((i 0)) (if (= i n) '() (cons i (loop (+ i 1))))))
(define (escapes n) (let loop ((i 0)) (if (= i n) loop (loop (+ i 1)))))
(define (passed n) (let loop ((i 0)) (if (= i n) i (apply loop (list (+ i 1))))))
(define (inside n) (let loop ((i 0) (acc '())) (if (= i n) acc (loop (+ i 1) (cons (map (lambda (x) (+ x i)) '(1 2)) acc)))))
(define (zero-vars) (let loop () (if (< begun 20) (begin (set! begun (+ begun 1)) (loop)) begun)))
(define (floats n) (let loop ((i 0) (x 0.)) (if (< i n) (loop (+ i 1) (+ x 1.5)) x)))
(define (dos n) (do ((i 0 (+ i 1)) (acc '() (cons i acc))) ((= i n) acc)))
(define (wide n) (let loop ((a 1) (b 2) (c 3) (d 4) (e 5) (f 6) (g 7) (h 8) (k n)) (if (= k 0) (list a b c d e f g h) (loop b c d e f g h a (- k 1)))))
(define saved #f)
(define (resumes) (let loop ((i 0) (acc '())) (if (= i 4) (reverse acc) (loop (+ i 1) (cons (call/cc (lambda (k) (if (= i 2) (set! saved k)) i)) acc)))))
(show (count-up 5) (middle 10) (swap 1000001) (nested 6) (assigned 10) (thunks 4) (cells 4))
(show (conds 5) (ands '(a b stop c)) (ands '(a b)) (lets 7) (begins 5) begun (not-tail 4) (procedure? (escapes 3)) (passed 5))
(show (inside 3) (zero-vars) (floats 1000000) (dos 4) (wide 3000003) (count-up 0) (let loop ((i 0)) (if (< i 3000000) (loop (+ i 1)) i)))
(define hits 0)
(let ((v (resumes)))
  (set! hits (+ hits 1))
  (if (< hits 3) (saved (* hits 100)))
  (show v hits))
(show (let loop ((i 0)) (if (< i 5) (loop (+ i 1)) 'top)) (let loop ((xs '(1 2 3)) (n 0)) (if (null? xs) n (loop (cdr xs) (+ n (car xs))))))
"""

# Division: exact and inexact, zero divisors of both kinds, NaN, and
# operands that are not numbers.
division = """(import (scheme base) (scheme write))
(define (show . xs) (for-each (lambda (x) (write x) (display " ")) xs) (newline))
(define (d a b) (/ a b))
(define nan (/ 0. 0.))
(show (d 6 3) (d 1 3) (d 7 2) (d 1.5 0.5) (d 1 2.) (d 2.5 2) (d 1/2 1/3) (d 1/2 0.25) (d 100000000000000000000 10) (d 1e308 1e-308))
(show (d 1. 0.) (d -1. 0.) (d 0. 0.) (d 1 0.) (d nan 2.) (d 2. nan) (d 0 5) (d 0. 5) (d -0.0 5.) (d 5. -0.0))
(show (guard (e (#t 'error)) (d 1 0)) (guard (e (#t 'error)) (d 1.5 0)) (guard (e (#t 'error)) (d 'a 2)) (guard (e (#t 'error)) (d 2 "x")) (guard (e (#t 'error)) (d 1/2 0)))
(define (mean v) (let loop ((i 0) (s 0.)) (if (= i (vector-length v)) (/ s (vector-length v)) (loop (+ i 1) (+ s (vector-ref v i))))))
(show (mean (vector 1. 2. 3. 4.)) (/ 8 2 2) (/ 2) (/ 0.5))
"""

# An assignment, a second definition or a macro that could assign takes
# a procedure, or the whole program, out of that analysis.
rebound = """(import (scheme base) (scheme write))
(define (f) 1)
(define (g) (+ (f) 1))
(define (h) 1)
(define (loop n) (if (= n 0) (h) (loop (- n 1))))
(define-syntax replace (syntax-rules () ((_ name value) (set! name (lambda () value)))))
(write (list (g) (loop 3)))
(set! f (lambda () 10))
(replace h 7)
(write (list (g) (loop 3)))
(define (h) 'again)
(write (loop 3))
"""

redefined = """(import (scheme base) (scheme write))
(define (h) 1)
(define (loop n) (if (= n 0) (h) (loop (- n 1))))
(write (loop 3))
(define (h) 'again)
(define (loop n) (if (= n 0) (list (h)) (loop (- n 1))))
(write (loop 3))
"""


def run(binary, tier, text, file=False):
    if not file:
        return subprocess.run([binary, "--tier", tier, "-"], input=text, text=True,
                              capture_output=True, timeout=120)
    with tempfile.TemporaryDirectory() as directory:
        path = pathlib.Path(directory) / "program.scm"
        path.write_text(text)
        return subprocess.run([binary, "--tier", tier, str(path)], text=True,
                              capture_output=True, timeout=120)



want = run(reference, "t2", source)
assert want.returncode == 0 and not want.stderr and want.stdout.count("\n") == 49, want
kept = run(reference, "t2", continuations)
assert kept.returncode == 0 and not kept.stderr, kept
assert kept.stdout.startswith("4(1 2 3 4 5 6)") and kept.stdout.endswith("(0 0 0 0 0 0 0 0 0)"), kept
programs = {name: run(reference, "t2", text) for name, text in
            (("known", known), ("rebound", rebound), ("redefined", redefined), ("escapes", escapes),
             ("orders", orders), ("named", named), ("division", division))}
for name, expected in programs.items():
    assert expected.returncode == 0 and not expected.stderr and expected.stdout, (name, expected)
failed = False
for tier in ("t1", "t2", "auto"):
    for file in (False, True):
        where = "file" if file else "stdin"
        got = run(direct, tier, source, file)
        if (got.returncode, got.stdout, got.stderr) != (0, want.stdout, ""):
            failed = True
            print(tier, where, "semantics differ:", got.returncode, got.stderr[-300:])
            for a, b in zip(want.stdout.splitlines(), got.stdout.splitlines()):
                if a != b:
                    print("  want", a, "\n  got ", b)
        got = run(direct, tier, loops, file)
        if (got.returncode, got.stdout, got.stderr) != (0, "3000000#t4499998500000done28300000039", ""):
            failed = True
            print(tier, where, "tail calls failed:", got.returncode, got.stdout[-80:], got.stderr[-300:])
        got = run(direct, tier, continuations, file)
        if (got.returncode, got.stdout, got.stderr) != (0, kept.stdout, ""):
            failed = True
            print(tier, where, "continuations failed:", got.returncode, got.stdout[-120:], got.stderr[-300:])
        for name, text in (("known", known), ("rebound", rebound), ("redefined", redefined),
                           ("escapes", escapes), ("orders", orders), ("named", named),
                           ("division", division)):
            got = run(direct, tier, text, file)
            expected = programs[name]
            if (got.returncode, got.stdout, got.stderr) != (0, expected.stdout, ""):
                failed = True
                print(tier, where, name, "procedures differ:", got.returncode, got.stderr[-300:])
                for a, b in zip(expected.stdout.splitlines(), got.stdout.splitlines()):
                    if a != b:
                        print("  want", a, "\n  got ", b)
    if not failed:
        print(tier, "49 semantic lines match and 18,000,000 tail calls ran in constant stack, nested and resumed continuations were all captured, and known, assigned and redefined procedures and escaping continuations agree, from standard input and from a file")
# A body starts in T1 and must reach T2 from its profile. A T2 body whose literals T1 never linked is refused
# without a message, and the body then stays in T1 for good.
promoted = """(import (scheme base) (scheme write) (evergreen diagnostics))
(define (fib n) (if (< n 2) n (+ (fib (- n 1)) (fib (- n 2)))))
""" + "(fib 32)\n" * 60 + "(write (procedure-tier fib))\n"
got = subprocess.run([direct, "--tier", "auto", "-"], input=promoted, text=True, capture_output=True,
                     timeout=120)
if (got.returncode, got.stdout, got.stderr) != (0, "2", ""):
    failed = True
    print("auto: fib was not promoted from T1:", got.returncode, got.stdout[-40:], got.stderr[-300:])
else:
    print("auto: fib started in T1 and was promoted to T2 from its profile")
sys.exit(failed)
