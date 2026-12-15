# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Pass and return structures and unions by value through
EGCL-FFI:FOREIGN-CALL-BUFFERED, covering each target's aggregate rules, and
check the layouts EGCL computes against the C compiler's.
See fixture.py for running it against a cross build."""
from fixture import run

FIXTURE = r"""
#include <stdarg.h>
#include <stddef.h>
#include <stdint.h>

struct pair { int32_t a, b; };
struct mixed { double x; int64_t n; };
struct floats { float x, y, z; };
struct quad { double a, b, c, d; };
struct big { int64_t v[5]; };
struct bytes3 { uint8_t a, b, c; };
struct one { double x; };
struct nested { struct pair p; float f; char tag; };
union num { float f; uint32_t u; };
struct __attribute__((packed)) packed { char c; int32_t i; };
struct withu { char c; union num u; };

#define LAYOUT(T) sizeof(T), _Alignof(T)
static const size_t layouts[] = {
    LAYOUT(struct pair), LAYOUT(struct mixed), LAYOUT(struct floats), LAYOUT(struct quad),
    LAYOUT(struct big), LAYOUT(struct bytes3), LAYOUT(struct one), LAYOUT(struct nested),
    LAYOUT(union num), LAYOUT(struct packed), LAYOUT(struct withu),
};
size_t layout(int k) { return layouts[k]; }

struct pair make_pair(int32_t a, int32_t b) { struct pair p = {b, a}; return p; }

struct mixed combine(struct pair p, struct mixed m, struct floats f, struct quad q,
                     struct big b, struct bytes3 c, struct one o) {
    struct mixed r;
    r.x = m.x + f.x * 10 + f.y * 100 + f.z * 1000 + q.a + q.b * 2 + q.c * 3 + q.d * 4 + o.x;
    r.n = m.n + (int64_t)p.a * p.b + c.a * 10000 + c.b * 100 + c.c;
    for (int k = 0; k < 5; k++) r.n += b.v[k];
    return r;
}

struct floats scale(struct floats f, float k) {
    struct floats r = {f.x * k, f.y * k, f.z * k};
    return r;
}
struct quad reverse(struct quad q) { struct quad r = {q.d, q.c, q.b, q.a}; return r; }
struct big times(int64_t n, struct big b) {
    for (int k = 0; k < 5; k++) b.v[k] *= n;
    return b;
}
struct bytes3 flip(struct bytes3 c) { struct bytes3 r = {c.c, c.b, c.a}; return r; }
struct one twice(struct one o) { o.x *= 2; return o; }
struct nested bump(struct nested n) { n.p.a++; n.p.b--; n.f *= 2; n.tag++; return n; }
union num negate(union num n) { n.u ^= 0x80000000u; return n; }
struct packed repack(struct packed p) { p.c++; p.i *= 2; return p; }
struct withu shift(struct withu w) { w.c++; w.u.u <<= 1; return w; }

int64_t nine(struct pair a, struct pair b, struct pair c, struct pair d, struct pair e,
             struct pair f, struct pair g, struct pair h, struct pair i, double x) {
    struct pair all[] = {a, b, c, d, e, f, g, h, i};
    int64_t sum = (int64_t)x;
    for (int k = 0; k < 9; k++) sum += (k + 1) * ((int64_t)all[k].a * 1000 + all[k].b);
    return sum;
}

/* Registers are full by the time the aggregates arrive. */
double late(int a, int b, int c, int d, int e, int f, int g, int h,
            double d1, double d2, double d3, double d4, double d5, double d6, double d7,
            double d8, struct mixed m, struct floats fl, struct quad q) {
    return a + b + c + d + e + f + g + h + d1 + d2 + d3 + d4 + d5 + d6 + d7 + d8
        + m.x + m.n + fl.x + fl.y + fl.z + q.a + q.b + q.c + q.d;
}

static struct pair stored;
void store(struct pair p) { stored = p; }
int32_t stored_sum(void) { return stored.a + stored.b; }

/* A structure in a variadic tail. */
int64_t tail(int n, ...) {
    va_list ap;
    int64_t sum = 0;
    va_start(ap, n);
    for (int k = 0; k < n; k++) {
        struct pair p = va_arg(ap, struct pair);
        sum += p.a * 10 + p.b;
    }
    va_end(ap);
    return sum;
}
"""

CHECKS = r"""
(defparameter +pair+ '(:struct :int32 :int32))
(defparameter +mixed+ '(:struct :double :int64))
(defparameter +floats+ '(:struct :float :float :float))
(defparameter +quad+ '(:struct :double :double :double :double))
(defparameter +big+ '(:struct :int64 :int64 :int64 :int64 :int64))
(defparameter +bytes3+ '(:struct :uint8 :uint8 :uint8))
(defparameter +one+ '(:struct :double))
(defparameter +nested+ '(:struct (:struct :int32 :int32) :float :char))
(defparameter +num+ '(:union :float :uint32))
(defparameter +packed+ '(:packed-struct :char :int32))
(defparameter +withu+ '(:struct :char (:union :float :uint32)))

;; Each leaf of a descriptor as its type and offset, from EGCL's layout.
(defun leaves (type)
  (loop for (offset . code) in (nth-value 2 (egcl-ffi::%layout type))
        collect (cons (ecase code
                        (17 :int8) (1 :uint8) (18 :int16) (2 :uint16) (20 :int32) (4 :uint32)
                        (24 :int64) (8 :uint64) (36 :float) (40 :double))
                      offset)))

;; Foreign storage for TYPE holding VALUES in leaf order. A union takes
;; one value, for its first member.
(defun pack (type &rest values)
  (let ((p (foreign-alloc (foreign-type-size type))))
    (loop for (leaf . offset) in (leaves type)
          for value in values
          do (mem-set value p leaf offset))
    p))

(defun unpack (type p)
  (loop for (leaf . offset) in (leaves type) collect (mem-ref p leaf offset)))

;; Call NAME through the buffered interface and return the result's leaves.
(defun b (name ret types buffers)
  (let ((out (foreign-alloc (max 1 (foreign-type-size ret)))))
    (let ((value (foreign-call-buffered (f name) ret types buffers out)))
      (if (eq ret :void)
          value
          (progn (assert (eq value out)) (unpack ret out))))))

(check (loop for type in (list +pair+ +mixed+ +floats+ +quad+ +big+ +bytes3+ +one+ +nested+ +num+ +packed+ +withu+)
             for k from 0
             collect (list (foreign-type-size type) (foreign-type-alignment type)))
       (loop for k from 0 below 11
             collect (list (c "layout" :ulong '(:int) (* 2 k)) (c "layout" :ulong '(:int) (1+ (* 2 k))))))
(check (b "make_pair" +pair+ '(:int32 :int32) (list (pack :int32 3) (pack :int32 -4))) '(-4 3))
(check (b "combine" +mixed+ (list +pair+ +mixed+ +floats+ +quad+ +big+ +bytes3+ +one+)
          (list (pack +pair+ 6 -7) (pack +mixed+ 0.5d0 (ash 1 40)) (pack +floats+ 1.0 2.0 3.0)
                (pack +quad+ 1d0 2d0 3d0 4d0) (pack +big+ 1 2 3 4 5) (pack +bytes3+ 1 2 3)
                (pack +one+ 0.25d0)))
       (list (+ 0.5d0 10 200 3000 1 4 9 16 0.25d0) (+ (ash 1 40) -42 15 10203)))
(check (b "scale" +floats+ (list +floats+ :float) (list (pack +floats+ 1.0 -2.0 0.5) (pack :float 4.0)))
       '(4.0 -8.0 2.0))
(check (b "reverse" +quad+ (list +quad+) (list (pack +quad+ 1d0 2d0 3d0 4d0))) '(4d0 3d0 2d0 1d0))
(check (b "times" +big+ (list :int64 +big+) (list (pack :int64 -3) (pack +big+ 1 2 3 4 5)))
       '(-3 -6 -9 -12 -15))
(check (b "flip" +bytes3+ (list +bytes3+) (list (pack +bytes3+ 7 8 9))) '(9 8 7))
(check (b "twice" +one+ (list +one+) (list (pack +one+ 1.25d0))) '(2.5d0))
(check (b "bump" +nested+ (list +nested+) (list (pack +nested+ 10 20 1.5 65))) '(11 19 3.0 66))
(check (b "negate" +num+ (list +num+) (list (pack +num+ 2.5))) '(-2.5 3223322624))
(check (b "repack" +packed+ (list +packed+) (list (pack +packed+ 1 -21))) '(2 -42))
(check (b "shift" +withu+ (list +withu+)
          (list (let ((p (pack +withu+ 5))) (mem-set 3 p :uint32 4) p)))
       (list 6 (mem-ref (let ((p (foreign-alloc 4))) (mem-set 6 p :uint32) p) :float) 6))
(check (b "nine" :int64 (append (make-list 9 :initial-element +pair+) '(:double))
          (append (loop for k from 1 to 9 collect (pack +pair+ k (- k))) (list (pack :double 100d0))))
       (list (+ 100 (loop for k from 1 to 9 sum (* k (- (* k 1000) k))))))
(check (b "late" :double (append (make-list 8 :initial-element :int) (make-list 8 :initial-element :double)
                                 (list +mixed+ +floats+ +quad+))
          (append (loop for k from 1 to 8 collect (pack :int k))
                  (loop for k from 1 to 8 collect (pack :double (float k 1d0)))
                  (list (pack +mixed+ 0.5d0 1000) (pack +floats+ 1.0 2.0 3.0) (pack +quad+ 1d0 2d0 3d0 4d0))))
       (list (+ 36 36 1000.5d0 6 10)))
(check (list (b "store" :void (list +pair+) (list (pack +pair+ 40 2))) (c "stored_sum" :int32 nil))
       '(nil 42))
(check (let ((out (foreign-alloc 8)))
         (foreign-call-buffered (f "tail") :int64 (list :int +pair+ +pair+)
                                (list (pack :int 2) (pack +pair+ 1 2) (pack +pair+ 3 4)) out 1)
         (mem-ref out :int64))
       46)
(fails (foreign-type-size '(:struct)) ffi-error)
(fails (foreign-type-size '(:struct :void)) ffi-error)
(fails (foreign-type-size '(:vector :int)) ffi-error)
(fails (foreign-call-buffered (f "flip") +bytes3+ (list +bytes3+) (list (foreign-alloc 2)) (foreign-alloc 3))
       ffi-error)
(fails (foreign-call-buffered (f "flip") +bytes3+ (list +bytes3+) (list (pack +bytes3+ 1 2 3)) (foreign-alloc 2))
       ffi-error)
(fails (foreign-call-buffered (f "flip") +bytes3+ (list +bytes3+) nil (foreign-alloc 3)) ffi-error)
"""

run(FIXTURE, CHECKS, "aggregate")
