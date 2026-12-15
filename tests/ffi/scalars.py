# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Call a compiled C fixture through EGCL-FFI with scalar signatures that
exercise each target's register, stack, promotion and result rules.

For a cross target set EGCL to its binary, CC to its compiler (with any
--sysroot) and QEMU_LD_PREFIX for binfmt, as in tests/library/run.sh."""
import os
from pathlib import Path
import shlex
import subprocess
import tempfile

root = Path(__file__).resolve().parents[2]
egcl = os.environ.get("EGCL", str(root / "target/release/egcl"))
cc = shlex.split(os.environ.get("CC", "cc"))

FIXTURE = r"""
#include <stdarg.h>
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
"""

LISP = r"""
(defpackage :ffi-test (:use :cl :egcl-ffi))
(in-package :ffi-test)
(defvar *lib* (load-foreign-library (namestring (merge-pathnames "libffitest.so"))))
(defun f (name) (foreign-symbol-pointer name *lib*))
(defun c (name ret types &rest args) (foreign-call (f name) ret types args))
(defmacro check (form expected)
  `(let ((value (handler-case ,form (error (e) (list :error (type-of e))))))
     (format t "~:[FAIL~;ok~] ~A~%" (equalp value ,expected) ',form)
     (unless (equalp value ,expected) (format t "  got ~S~%" value))))
(defmacro fails (form type)
  `(check (handler-case (progn ,form :no-error) (,type () ',type)) ',type))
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
(fails (make-callback (lambda () 0) :int nil) ffi-error)
(fails (foreign-call-buffered (f "count") :int nil nil (null-pointer)) ffi-error)
(check (let ((lib (load-foreign-library (namestring (merge-pathnames "libffitest.so")))))
         (close-foreign-library lib)
         (list (egcl-ffi::foreign-library-open lib)
               (handler-case (foreign-symbol-pointer "count" lib) (ffi-error () :closed))
               ;; *LIB* still holds its own reference to the library.
               (c "count" :int nil)))
       '(nil :closed 2))
(format t "done~%")
"""

with tempfile.TemporaryDirectory() as tmp:
    work = Path(tmp)
    subprocess.run([*cc, "-shared", "-fPIC", "-O1", "-Werror", "-x", "c", "-",
                    "-o", "libffitest.so"], cwd=work, input=FIXTURE, text=True, check=True)
    (work / "test.lisp").write_text(LISP)
    env = dict(PATH="/nonexistent", HOME=str(work))
    if "QEMU_LD_PREFIX" in os.environ:
        env["QEMU_LD_PREFIX"] = os.environ["QEMU_LD_PREFIX"]
    proc = subprocess.run([egcl, "--noinform", "--no-userinit"], input='(load "test.lisp")\n',
                          text=True, cwd=work, env=env, capture_output=True, timeout=300)
    # The REPL prints LOAD's value after the test's own output.
    lines = proc.stdout.splitlines()
    failures = [line for line in lines if not line.startswith("ok ")]
    for line in failures[:-2]:
        print(line)
    assert proc.returncode == 0 and proc.stderr == "", proc
    assert failures == ["done", "T"], "failures above"
    print(f"{len(lines) - 2} EGCL-FFI scalar checks passed")
