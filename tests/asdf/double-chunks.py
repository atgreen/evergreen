# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Double-vector loops must poll without boxing every intermediate result."""
from pathlib import Path
import subprocess

binary = Path(__file__).resolve().parents[2] / "target/release/egcl"
forms = """
(defun dot (a b)
  (declare (optimize speed) (type (simple-array double-float (*)) a b))
  (let ((sum 0d0)) (declare (double-float sum))
    (dotimes (i (length a)) (incf sum (* (aref a i) (aref b i)))) sum))
(defun axpy (alpha x y)
  (declare (optimize speed) (type (simple-array double-float (*)) x y) (double-float alpha))
  (dotimes (i (length x)) (setf (aref y i) (+ (* alpha (aref x i)) (aref y i)))) y)
(defun doubles (n value) (make-array n :element-type 'double-float :initial-element value))
(let* ((x (doubles 4097 1.5d0)) (y (doubles 4097 0.25d0))
       (start (egcl-prim:clock 5)) (sum (dot x y)) (mid (egcl-prim:clock 5))
       (last (aref (axpy 2d0 x y) 4096)) (end (egcl-prim:clock 5)))
  (list sum last (- mid start) (- end mid)))
;; Overflow in the second chunk. No earlier store may be repeated and
;; the failing store and all following stores must remain uncommitted.
(let ((x (doubles 513 1d0)) (y (doubles 513 1d0)))
  (setf (aref x 257) most-positive-double-float)
  (list (handler-case (axpy 2d0 x y) (floating-point-overflow () :caught))
        (count 3d0 y) (aref y 256) (aref y 257) (aref y 258)
        (handler-case (dot x x) (floating-point-overflow () :caught))))
;; Both inputs can be the destination.
(let ((x (doubles 513 2d0))) (count 8d0 (axpy 3d0 x x)))
"""
p = subprocess.run([binary, "--no-init"], input=forms, capture_output=True, text=True, timeout=120)
assert p.returncode == 0, p.stderr
lines = p.stdout.splitlines()
assert lines[:3] == ["DOT", "AXPY", "DOUBLES"], (lines, p.stderr)
dot, last, dot_bytes, axpy_bytes = lines[3].strip("()").split()
assert (dot, last) == ("1536.375d0", "3.25d0"), lines
assert int(dot_bytes) + int(axpy_bytes) < 4096, lines
assert lines[4:] == ["(:CAUGHT 257 3.0d0 1.0d0 1.0d0 :CAUGHT)", "513"], (lines, p.stderr)
print(f"DOT allocated {dot_bytes} bytes and AXPY {axpy_bytes}. Overflow and alias checks passed.")
