# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Compile literal arrays of rank other than one to a FASL, then load it in
a fresh process without the source."""
from pathlib import Path
import subprocess
import tempfile

egcl = Path(__file__).resolve().parents[2] / "target/release/egcl"


def run(forms, work):
    proc = subprocess.run([egcl, "--no-userinit"], input=forms, text=True, cwd=work,
                          env=dict(PATH="/nonexistent", HOME=str(work)),
                          capture_output=True, check=True, timeout=120)
    assert proc.stderr == "", proc
    return proc.stdout.splitlines()


with tempfile.TemporaryDirectory() as tmp:
    work = Path(tmp)
    source = work / "arrays.lisp"
    source.write_text("""(defun lit2 () #2A((1 2 3) (4 5 6)))
(defun lit-nested () '(a #2A((1 #3A(((x)))) (nil "s")) b))
(defun lit-typed () #.(make-array '(2 2) :element-type 'double-float :initial-element 1.5d0))
(defun lit-bits () #.(make-array '(2 3) :element-type 'bit :initial-contents '((1 0 1) (0 1 0))))
(defun lit-chars () #.(make-array '(1 2) :element-type 'character :initial-contents '((#\\a #\\b))))
(defun lit-octets () #.(make-array '(2 1) :element-type '(unsigned-byte 8) :initial-contents '((7) (255))))
(defun lit-samples () #.(make-array '(1 2) :element-type '(signed-byte 16) :initial-contents '((-32768 32767))))
(defun lit0 () #0A"zero")
(defun lit-empty () #2A(() ()))
""")
    assert run('(progn (compile-file "arrays.lisp" :verbose nil) :compiled)\n', work) == [":COMPILED"]
    source.unlink()
    assert run("""(load "arrays.fasl")
(list (aref (lit2) 1 2) (eq (lit2) (lit2)) (lit2))
(lit-nested)
(list (array-element-type (lit-typed)) (lit-typed))
(list (array-element-type (lit-bits)) (lit-bits))
(list (array-element-type (lit-chars)) (lit-chars))
(list (array-element-type (lit-octets)) (lit-octets))
(list (array-element-type (lit-samples)) (lit-samples))
(list (array-rank (lit0)) (lit0))
(list (array-dimensions (lit-empty)) (lit-empty))
""", work) == ["T",
               "(6 T #2A((1 2 3) (4 5 6)))",
               '(A #2A((1 #3A(((X)))) (NIL "s")) B)',
               "(DOUBLE-FLOAT #2A((1.5d0 1.5d0) (1.5d0 1.5d0)))",
               "(BIT #2A((1 0 1) (0 1 0)))",
               '(CHARACTER #2A((#\\a #\\b)))',
               "((UNSIGNED-BYTE 8) #2A((7) (255)))",
               "((SIGNED-BYTE 16) #2A((-32768 32767)))",
               '(0 #0A"zero")',
               "((2 0) #2A(() ()))"]

    # The backing vector can move between reads or change when adjusted.
    (work / "bytes").write_bytes(bytes(range(256)) * 65)
    assert run("""(let* ((a (make-array '(130 128) :element-type '(unsigned-byte 8)
                                      :adjustable t :initial-element 42))
       (v (make-array 16638 :element-type '(unsigned-byte 8)
                            :displaced-to a :displaced-index-offset 1)))
  (with-open-file (s "bytes" :element-type '(unsigned-byte 8))
    (egcl-ext:gc)
    (assert (= (read-sequence v s :end 8193) 8193))
    (adjust-array a '(131 128))
    (egcl-ext:gc :full t)
    (assert (= (read-sequence v s :start 8193) 16638))
    (egcl-ext:gc :full t)
    (list (row-major-aref a 0) (row-major-aref a 8193)
          (row-major-aref a 8194) (row-major-aref a 16638)
          (row-major-aref a 16639) (read-byte s))))
""", work) == ["(42 0 1 253 42 254)"]
