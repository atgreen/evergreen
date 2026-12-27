# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Call Lisp from C through EGCL-FFI callbacks: register and stack
arguments, narrow and float results, nesting, collections inside a
callback, failures and attempts to leave by a transfer, and a thread C
created. Linux x86-64, AArch64, s390x and ppc64le only; see fixture.py for running it."""
import platform
import sys

from fixture import run

if sys.platform != "linux" or platform.machine() not in ("x86_64", "aarch64", "s390x", "ppc64le"):
    print("EGCL-FFI callbacks: skipped, Linux x86-64, AArch64, s390x and ppc64le only")
    raise SystemExit(0)

FIXTURE = r"""
#include <pthread.h>
#include <stddef.h>
#include <stdlib.h>

int apply_int(int (*f)(int), int x) { return f(x); }
int borrow(unsigned char *p, int (*f)(int)) {
    p[0] = 21;
    int result = f(7);
    return result + p[0] + p[1];
}
signed char apply_char(signed char (*f)(void)) { return f(); }
unsigned short apply_ushort(unsigned short (*f)(void)) { return f(); }
long long apply_wide(long long (*f)(long long)) { return f(-5000000000LL); }
float apply_float(float (*f)(float), float x) { return f(x); }
double mixed(double (*f)(int, double, float, long), int a, double b, float c, long d) {
    return f(a, b, c, d);
}

/* Ten integers and ten doubles exhaust both argument banks on AArch64. */
double many(double (*f)(long, long, long, long, long, long, long, long, long, long,
                        double, double, double, double, double, double, double, double,
                        double, double)) {
    return f(1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 0.5, 1.5, 2.5, 3.5, 4.5, 5.5, 6.5, 7.5, 8.5, 9.5);
}

/* Narrow integers and singles past the argument registers of every
   target: x86-64 passes the last short and int on the stack, s390x also
   two of the singles, each in its own doubleword. */
double narrow(double (*f)(float, float, float, float, float, float, float, float,
                          float, float, short, short, short, short, short, short,
                          int, signed char)) {
    return f(1.5f, 2.5f, 3.5f, 4.5f, 5.5f, 6.5f, 7.5f, 8.5f, 9.5f, -10.5f,
             -1, 2, -3, 4, -5, 6, -7, -8);
}

void *pass_pointer(void *(*f)(void *), void *p) { return f(p); }
void call_void(void (*f)(int), int x) { f(x); }

/* Call F repeatedly in one foreign call, summing its results. */
long repeat(long (*f)(long), long n) {
    long sum = 0;
    for (long k = 0; k < n; k++) sum += f(k);
    return sum;
}

static int (*sorter)(const void *, const void *);
void sort_ints(int *a, size_t n, int (*cmp)(const void *, const void *)) {
    qsort(a, n, sizeof *a, cmp);
}

static int (*from_thread)(int);
static int thread_result;
static void *run_thread(void *ignored) { thread_result = from_thread(7); return NULL; }
int on_thread(int (*f)(int)) {
    pthread_t t;
    from_thread = f;
    thread_result = -1;
    if (pthread_create(&t, NULL, run_thread, NULL) != 0) return -2;
    pthread_join(t, NULL);
    return thread_result;
}
"""

CHECKS = r"""
(defun cb (function ret types) (make-callback function ret types))
(defun p (callback) (callback-pointer callback))

(check (let* ((v (make-shareable-byte-vector 2))
              (callback (cb (lambda (x)
                              (egcl-ext:gc :full t)
                              (setf (aref v 1) x)
                              (aref v 0)) :int '(:int))))
         (unwind-protect
              (with-pointer-to-vector-data (data v)
                (c "borrow" :int '(:pointer :pointer) data (p callback)))
           (free-callback callback)))
       49)
;; The lease alone must keep the temporary vector alive while C is suspended.
(check (let ((callback (cb (lambda (x) (egcl-ext:gc :full t) x) :int '(:int))))
         (unwind-protect
              (with-pointer-to-vector-data (data (make-shareable-byte-vector 2))
                (c "borrow" :int '(:pointer :pointer) data (p callback)))
           (free-callback callback)))
       28)
(defvar *inc* (cb (lambda (x) (+ x 1)) :int '(:int)))
(check (c "apply_int" :int '(:pointer :int) (p *inc*) 41) 42)
(check (foreign-call (p *inc*) :int '(:int) '(-1)) 0)
(check (foreign-callback-p *inc*) t)
(check (c "apply_char" :char '(:pointer) (p (cb (lambda () -3) :char '()))) -3)
(check (c "apply_ushort" :ushort '(:pointer) (p (cb (lambda () 65535) :ushort '()))) 65535)
(check (c "apply_wide" :int64 '(:pointer) (p (cb (lambda (x) (* 2 x)) :int64 '(:int64)))) -10000000000)
(check (c "apply_float" :float '(:pointer :float) (p (cb (lambda (x) (* x 2)) :float '(:float))) 1.25) 2.5)
(check (c "mixed" :double '(:pointer :int :double :float :long)
          (p (cb (lambda (a b c d) (+ a (* 10 b) (* 100 c) (* 1000 d))) :double '(:int :double :float :long)))
          1 2d0 3.0 4)
       4321d0)
(check (c "many" :double '(:pointer)
          (p (cb (lambda (&rest xs) (loop for x in xs for k from 1 sum (* k x)))
                 :double '(:long :long :long :long :long :long :long :long :long :long
                           :double :double :double :double :double :double :double :double
                           :double :double))))
       (+ (loop for k from 1 to 10 sum (* k k)) (loop for k from 11 to 20 sum (* k (- k 10.5d0)))))
(check (c "narrow" :double '(:pointer)
          (p (cb (lambda (&rest xs) (float (loop for x in xs for k from 1 sum (* k x)) 1d0))
                 :double '(:float :float :float :float :float :float :float :float :float :float
                           :short :short :short :short :short :short :int :char))))
       (float (+ (loop for x in '(1.5 2.5 3.5 4.5 5.5 6.5 7.5 8.5 9.5 -10.5) for k from 1 sum (* k x))
                 (loop for x in '(-1 2 -3 4 -5 6 -7 -8) for k from 11 sum (* k x)))
              1d0))
(check (pointer-address (c "pass_pointer" :pointer '(:pointer :pointer)
                           (p (cb (lambda (q) (inc-pointer q 16)) :pointer '(:pointer)))
                           (make-pointer 4096)))
       4112)
(defvar *seen* nil)
(c "call_void" :void '(:pointer :int) (p (cb (lambda (x) (push x *seen*)) :void '(:int))) 9)
(check *seen* '(9))

;; Nested: the callback makes a foreign call that calls back again.
(defvar *outer* (cb (lambda (x) (* 10 (c "apply_int" :int '(:pointer :int) (p *inc*) x))) :int '(:int)))
(check (c "apply_int" :int '(:pointer :int) (p *outer*) 4) 50)

;; The suspended Lisp code is at a foreign call return PC. No second
;; interrupt can be delivered while the callback inspects the stack.
(defun enter-callback (callback)
  (1+ (foreign-call (p callback) :int '(:int) '(40))))
(let ((callback (cb (lambda (n)
                      (let ((frames (egcl-ext:compute-backtrace 0 20)))
                        (egcl-ext:gc :full t)
                        (if (find 'enter-callback frames :key #'egcl-ext:frame-name)
                            (1+ n) 0)))
                    :int '(:int))))
  (unwind-protect (check (enter-callback callback) 42)
    (free-callback callback)))

;; Collections inside callbacks move objects the suspended frames hold.
(defun churn (k) (let ((junk (loop repeat 2000 collect (make-string 8)))) (egcl-ext:gc :full (zerop (mod k 10))) (length junk) k))
(check (let* ((before (list 1 2 (make-string 3 :initial-element #\a) (vector 4 5)))
              (sum (c "repeat" :long '(:pointer :long) (p (cb #'churn :long '(:long))) 30)))
         (list sum before))
       (list 435 (list 1 2 "aaa" #(4 5))))

;; qsort with a Lisp comparator.
(check (let* ((data '(5 3 9 1 7 2 8)) (n (length data)) (a (foreign-alloc (* 4 n))))
         (loop for x in data for k from 0 do (mem-set x a :int (* 4 k)))
         (c "sort_ints" :void '(:pointer :size-t :pointer) a n
            (p (cb (lambda (x y) (- (mem-ref x :int) (mem-ref y :int))) :int '(:pointer :pointer))))
         (prog1 (loop for k below n collect (mem-ref a :int (* 4 k))) (foreign-free a)))
       '(1 2 3 5 7 8 9))

;; Failures return zero to C, then signal in the calling Lisp code.
(defvar *bad* (cb (lambda (x) (error "bad ~D" x)) :int '(:int)))
(fails (c "apply_int" :int '(:pointer :int) (p *bad*) 3) ffi-error)
(check (callback-error *bad*) "bad 3")
(check (callback-error *bad*) nil)
(check (handler-case (c "apply_int" :int '(:pointer :int) (p *bad*) 4)
         (ffi-error (e) (search "bad 4" (princ-to-string e))))
       27)
(check (c "apply_int" :int '(:pointer :int) (p *inc*) 1) 2)
(check (catch 'out
         (handler-case (c "apply_int" :int '(:pointer :int) (p (cb (lambda (x) (throw 'out x)) :int '(:int))) 5)
           (ffi-error () :contained)))
       :contained)
(check (block outer
         (handler-case (c "apply_int" :int '(:pointer :int) (p (cb (lambda (x) (return-from outer x)) :int '(:int))) 6)
           (ffi-error () :contained)))
       :contained)
(check (c "apply_int" :int '(:pointer :int) (p (cb (lambda (x) (handler-case (error "inner") (error () (* x 3)))) :int '(:int))) 5) 15)
;; A handled failure in a nested call does not fail the outer one.
(check (c "apply_int" :int '(:pointer :int)
          (p (cb (lambda (x) (handler-case (c "apply_int" :int '(:pointer :int) (p *bad*) x) (ffi-error () (- x))))
                 :int '(:int)))
          8)
       -8)
(check (progn (callback-error *bad*) nil) nil)

;; Reenter the loader while C is running. No mutex is held over C.
(check (c "apply_int" :int '(:pointer :int)
          (p (cb (lambda (x) (handler-case (close-foreign-library *lib*) (ffi-error () x)))
                 :int '(:int))) 18) 18)
(defun race-free (callback)
  (handler-case (progn (free-callback callback) 1) (ffi-error () 0)))
(defvar *shared* (cb #'identity :int '(:int)))
(defvar *saved-entry* (inc-pointer (p *shared*) 0))
(check (reduce #'+ (mapcar #'egcl-thread:join-thread
                           (loop repeat 4 collect
                             (egcl-thread:make-thread (lambda () (race-free *shared*)))))) 1)
(fails (pointer-address *saved-entry*) ffi-error)
(fails (callback-error *shared*) ffi-error)
(defun churn ()
  (loop repeat 40 for obj = (make-callback #'identity :int '(:int))
        always (and (pointerp (callback-pointer obj)) (null (callback-error obj))
                    (null (free-callback obj)))))
(check (mapcar #'egcl-thread:join-thread
               (loop repeat 4 collect (egcl-thread:make-thread #'churn))) '(t t t t))
;; A thread C created cannot enter Lisp: zero result and recorded text.
(defvar *threaded* (cb (lambda (x) (* x x)) :int '(:int)))
(check (c "on_thread" :int '(:pointer) (p *threaded*)) 0)
(check (stringp (callback-error *threaded*)) t)

(check (progn (free-callback *threaded*) (callback-pointer *threaded*)) (list :error 'ffi-error (format nil "~S has been freed" *threaded*)))
(fails (cb (lambda () 0) '(:struct :int) '()) ffi-error)
(fails (cb (lambda (x) x) :int '(:void)) ffi-error)
"""

run(FIXTURE, CHECKS, "callback")
