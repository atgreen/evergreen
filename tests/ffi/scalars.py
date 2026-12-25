# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Call a compiled C fixture through EGCL-FFI with scalar signatures that
exercise each target's register, stack, promotion and result rules.
See fixture.py for running it against a cross build."""
from fixture import run

FIXTURE = r"""
#include <errno.h>
#include <stdarg.h>
#include <stddef.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

int8_t neg8(int8_t x) { return -x; }
uint8_t inc8(uint8_t x) { return x + 1; }
int16_t neg16(int16_t x) { return -x; }
uint16_t inc16(uint16_t x) { return x + 1; }
int32_t neg32(int32_t x) { return -x; }
uint32_t inc32(uint32_t x) { return x + 1; }
int64_t neg64(int64_t x) { return -x; }
uint64_t inc64(uint64_t x) { return x + 1; }
long add_long(long a, unsigned long b) { return a + (long)b; }

/* Narrow arguments must arrive extended to their C value. */
int widen(signed char a, unsigned char b, short c, unsigned short d) {
    return a * 1000000 + b * 10000 + c * 10 + d;
}

/* ELFv2 gives the second int the register after the double's position. */
double interleave(int a, double b, int c, float d, long e) {
    return a + b * 10 + c * 100 + d * 1000 + e * 10000;
}

/* Ten integers and fifteen floats overflow every target's registers. */
double many(int a, int b, int c, int d, int e, int f, int g, int h, int i, int j,
            double x0, double x1, double x2, double x3, double x4, double x5,
            double x6, double x7, double x8, double x9, double x10, double x11,
            double x12, double x13, float x14) {
    int ints[] = {a, b, c, d, e, f, g, h, i, j};
    double floats[] = {x0, x1, x2, x3, x4, x5, x6, x7, x8, x9, x10, x11, x12, x13, x14};
    double sum = 0;
    for (int k = 0; k < 10; k++) sum += (k + 1) * ints[k];
    for (int k = 0; k < 15; k++) sum += (k + 1) * 100 * floats[k];
    return sum;
}

float halve(float x) { return x / 2; }

/* A variadic tail: COUNT pairs of an int and a double. */
double pairs(int count, ...) {
    va_list ap;
    double sum = 0;
    va_start(ap, count);
    for (int k = 0; k < count; k++) {
        int n = va_arg(ap, int);
        sum += n * va_arg(ap, double);
    }
    va_end(ap);
    return sum;
}

void fill(int32_t *out, int n) { for (int k = 0; k < n; k++) out[k] = k * k; }
const char *greeting(void) { return "hello"; }
void *identity(void *p) { return p; }
static int counter;
void bump(void) { counter++; }
int count(void) { return counter; }

/* errno as C sets and sees it, and the C ABI's varying widths. */
int fail_with(int code) { errno = code; return -1; }
int read_errno(void) { return errno; }
int c_abi(void) {
    return sizeof(long) * 10000 + sizeof(wchar_t) * 1000 + sizeof(size_t) * 10 + ((char)-1 < 0);
}
"""

CHECKS = r"""
(check (list (c "neg8" :char '(:char) -128) (c "neg8" :char '(:char) 5)) '(-128 -5))
(check (c "inc8" :uchar '(:uchar) 255) 0)
(check (list (c "neg16" :short '(:short) 300) (c "inc16" :ushort '(:ushort) 65534)) '(-300 65535))
(check (list (c "neg32" :int '(:int) -2147483647) (c "inc32" :uint '(:uint) 4294967295)) '(2147483647 0))
(check (c "neg64" :int64 '(:int64) -9223372036854775807) 9223372036854775807)
(check (c "inc64" :uint64 '(:uint64) 18446744073709551614) 18446744073709551615)
(check (c "add_long" :long '(:long :ulong) -5 3) -2)
(check (c "widen" :int '(:char :uchar :short :ushort) -1 200 -7 65535) (+ -1000000 2000000 -70 65535))
(check (c "interleave" :double '(:int :double :int :float :long) 1 2d0 3 0.5 -1) (+ 1 20 300 500 -10000d0))
(check (apply #'c "many" :double (append (make-list 10 :initial-element :int) (make-list 14 :initial-element :double) '(:float))
              (append (loop for k from 1 to 10 collect k) (loop for k from 1 to 14 collect (float k 1d0)) '(15.0)))
       (float (+ (loop for k from 1 to 10 sum (* k k)) (loop for k from 1 to 15 sum (* k 100 k))) 1d0))
(check (c "halve" :float '(:float) 3.0) 1.5)
(check (foreign-call (f "pairs") :double '(:int :int :double :int :double) '(2 3 1.5d0 -2 0.25d0) 1) 4d0)
(check (foreign-call (f "pairs") :double '(:int :int :float) '(1 4 0.5) 1) 2d0)
(check (let ((p (foreign-alloc 16)))
         (c "fill" :void '(:pointer :int) p 4)
         (prog1 (loop for k below 4 collect (mem-ref p :int32 (* 4 k))) (foreign-free p)))
       '(0 1 4 9))
(check (let ((s (c "greeting" :pointer nil)))
         (coerce (loop for k from 0 for b = (mem-ref s :uchar k) until (zerop b) collect (code-char b)) 'string))
       "hello")
(check (let ((p (foreign-alloc 8))) (prog1 (pointer-eq p (c "identity" :pointer '(:pointer) p)) (foreign-free p))) t)
;; A pointer read back from memory keeps only its address, which still
;; names the block FOREIGN-ALLOC made. C's own blocks are not ours to free.
(check (let ((slot (foreign-alloc 8)))
         (setf (mem-ref slot :pointer) (foreign-alloc 16))
         (prog1 (foreign-free (mem-ref slot :pointer)) (foreign-free slot)))
       nil)
(fails (let ((slot (foreign-alloc 8)))
         (setf (mem-ref slot :pointer) (c "identity" :pointer '(:pointer) (c "greeting" :pointer nil)))
         (foreign-free (mem-ref slot :pointer)))
       ffi-error)
(check (progn (c "bump" :void nil) (c "bump" :void nil) (c "count" :int nil)) 2)
(check (let ((p (foreign-alloc 24)))
         (setf (mem-ref p :double) -0.5d0 (mem-ref p :float 8) 2.5 (mem-ref p :int16 12) -3
               (mem-ref p :uint64 16) 18446744073709551615)
         (prog1 (list (mem-ref p :double) (mem-ref p :float 8) (mem-ref p :int16 12)
                      (mem-ref p :uint16 12) (mem-ref p :uint64 16) (mem-ref p :int64 16))
           (foreign-free p)))
       '(-0.5d0 2.5 -3 65533 18446744073709551615 -1))
(check (let ((v (make-shareable-byte-vector 8)))
         (with-pointer-to-vector-data (p v) (c "fill" :void '(:pointer :int) p 2))
         v)
       #+big-endian #(0 0 0 0 0 0 0 1) #-big-endian #(0 0 0 0 1 0 0 0))
(check (let ((v (make-shareable-byte-vector 17)) (calls 0))
         (with-pointer-to-vector-data (p (progn (incf calls) v) :uint8)
           (setf (mem-ref p :uint8 16) 23 (aref v 1) 42)
           (egcl-ext:gc)
           (egcl-ext:gc :full t)
           (with-pointer-to-vector-data (q v :uchar)
             (list calls (typep v '(simple-array (unsigned-byte 8) (17)))
                   (mod (pointer-address p) 16) (pointer-eq p q)
                   (aref v 0) (aref v 16) (mem-ref p :uint8 1)))))
       '(1 t 0 t 0 23 42))
(check (multiple-value-list
         (with-pointer-to-vector-data (p (make-shareable-byte-vector 0))
           (values (null-pointer-p p) 2 3))) '(nil 2 3))
(fails (with-pointer-to-vector-data (p (make-shareable-byte-vector 0))
         (mem-ref p :uint8)) ffi-error)
(fails (with-pointer-to-vector-data (p (make-shareable-byte-vector 4))
         (mem-ref (inc-pointer p 1) :uint32)) ffi-error)
(fails (with-pointer-to-vector-data (p (make-shareable-byte-vector 4))
         (mem-set 1 p :uint8 -1)) ffi-error)
(fails (with-pointer-to-vector-data (p (make-shareable-byte-vector 4))
         (foreign-free p)) ffi-error)
(fails (make-shareable-byte-vector -1) type-error)
(fails (make-shareable-byte-vector array-dimension-limit) type-error)
(check (let ((v (make-shareable-byte-vector 3)) escaped)
         (catch 'done
           (with-pointer-to-vector-data (p v)
             (setf escaped (inc-pointer p 1) (mem-ref escaped :uint8) 63)
             (throw 'done nil)))
         (list (aref v 1) (handler-case (pointer-address escaped) (ffi-error () :expired))))
       '(63 :expired))
(fails (with-pointer-to-vector-data (p (vector 1 2)) (foreign-free p)) ffi-error)
(fails (pointer-address (with-pointer-to-vector-data (p (vector 1 2)) p)) ffi-error)
;; After promotion, native packed arrays can also be borrowed directly.
(check (loop for (element type initial replacement) in
             '(((signed-byte 8) :int8 0 -12)
               ((unsigned-byte 16) :uint16 0 65000)
               ((signed-byte 16) :int16 0 -32000)
               ((unsigned-byte 32) :uint32 0 4000000000)
               ((signed-byte 32) :int32 0 -2000000000)
               ((unsigned-byte 64) :uint64 0 18446744073709551615)
               ((signed-byte 64) :int64 0 -9223372036854775808)
               (single-float :float 0.0 2.5)
               (double-float :double 0d0 -2.5d0))
             for v = (make-array 2 :element-type element :initial-element initial)
             do (egcl-ext:gc) (egcl-ext:gc :full t)
             collect (with-pointer-to-vector-data (p v type)
                       (mem-set replacement p type (foreign-type-size type))
                       (and (eql initial (aref v 0)) (eql replacement (aref v 1)))))
       '(t t t t t t t t t))
;; A mismatched type or displacement needs a copy, even for stable storage.
(check (let* ((v (make-shareable-byte-vector 4))
              (view (make-array 2 :element-type '(unsigned-byte 8)
                                  :displaced-to v :displaced-index-offset 1)))
         (list (catch 'done
                 (with-pointer-to-vector-data (p view)
                   (setf (mem-ref p :uint8) 37)
                   (throw 'done (aref v 1))))
               (aref v 1)
               (with-pointer-to-vector-data (p v :uint16)
                 (setf (mem-ref p :uint16 2) 54)
                 (aref v 1))
               (aref v 1))) '(0 37 37 54))
(check (let ((v (make-array 3 :element-type '(unsigned-byte 8) :initial-element 1)))
         (handler-case
             (with-pointer-to-vector-data (p v)
               (setf (mem-ref p :uint8 2) 71)
               (error "leave"))
           (error () (aref v 2)))) 71)
(check (list (foreign-type-size :long) (foreign-type-size :pointer) (foreign-type-size :short)
             (foreign-type-alignment :double) (foreign-type-size :void))
       '(8 8 2 8 0))
(fails (c "neg8" :char '(:char) 128) type-error)
(fails (c "inc8" :uchar '(:uchar) -1) type-error)
(fails (c "neg8" :char '(:char)) ffi-error)
(fails (c "neg8" :mystery '(:char) 1) ffi-error)
(fails (foreign-call (null-pointer) :int nil nil) ffi-error)
(fails (foreign-symbol-pointer "no_such_function" *lib*) ffi-error)
(fails (let ((p (foreign-alloc 4))) (mem-ref p :int 1)) ffi-error)
(fails (let ((p (foreign-alloc 4))) (foreign-free p) (mem-ref p :int)) ffi-error)
(fails (let ((p (foreign-alloc 4))) (foreign-free p) (foreign-free p)) ffi-error)
(fails (foreign-free (inc-pointer (foreign-alloc 4) 1)) ffi-error)
(fails (mem-ref (null-pointer) :int) ffi-error)
(fails (load-foreign-library "libegcl-no-such-library.so") ffi-error)
(fails (foreign-call-buffered (f "count") :int nil nil (null-pointer)) ffi-error)
;; errno is saved as each call returns: neither allocation, a collection
;; nor another thread's calls replace it.
(check (progn (c "fail_with" :int '(:int) 34) (foreign-alloc 1) (make-list 100000) (foreign-last-error)) 34)
(check (progn (c "fail_with" :int '(:int) 2)
              (list (egcl-thread:join-thread
                     (egcl-thread:make-thread
                      (lambda () (c "fail_with" :int '(:int) 9) (foreign-last-error))))
                    (foreign-last-error)))
       '(9 2))
(check (let ((p (foreign-alloc 4)))
         (foreign-call-buffered (f "fail_with") :int '(:int)
                                (list (progn (setf (mem-ref p :int) 11) p)) p)
         (prog1 (list (mem-ref p :int) (foreign-last-error)) (foreign-free p)))
       '(-1 11))
(check (progn (setf (foreign-last-error) 77) (list (foreign-last-error) (c "read_errno" :int nil))) '(77 77))
(fails (setf (foreign-last-error) "EINTR") type-error)
(check (let ((abi (foreign-abi-info)))
         (+ (* 10000 (getf abi :long-size)) (* 1000 (getf abi :wchar-t-size))
            (* 10 (getf abi :size-t-size)) (if (getf abi :char-signed) 1 0)))
       (c "c_abi" :int nil))
(check (let ((abi (foreign-abi-info)))
         (equal (mapcar #'foreign-type-size '(:long :ulong :size-t :ssize-t :wchar-t))
                (list (getf abi :long-size) (getf abi :long-size) (getf abi :size-t-size)
                      (getf abi :size-t-size) (getf abi :wchar-t-size))))
       t)
(check (let ((lib (load-foreign-library (namestring (merge-pathnames "libffitest.so")))))
         (close-foreign-library lib)
         (list (egcl-ffi::foreign-library-open lib)
               (handler-case (foreign-symbol-pointer "count" lib) (ffi-error () :closed))
               ;; *LIB* still holds its own reference to the library.
               (c "count" :int nil)))
       '(nil :closed 2))
(defvar *extra* (load-foreign-library (namestring (merge-pathnames "libffitest.so"))))
(defvar *target* (foreign-symbol-pointer "count" *extra*))
(defvar *alias* (inc-pointer *target* 0))
(defvar *global* (foreign-symbol-pointer "abs"))
(defvar *raw* (make-pointer (pointer-address *target*)))
(check (close-foreign-library *extra*) t)
(fails (pointer-address *target*) ffi-error)
(fails (pointer-address *alias*) ffi-error)
(fails (pointer-address *global*) ffi-error)
(fails (mem-ref *alias* :int) ffi-error)
(fails (foreign-call *alias* :int nil nil) ffi-error)
(fails (foreign-call-buffered *target* :void nil nil nil) ffi-error)
(check (pointer-eq *raw* (f "count")) t)
(check (foreign-call (foreign-symbol-pointer "abs") :int '(:int) '(-12)) 12)
"""

run(FIXTURE, CHECKS, "scalar")
