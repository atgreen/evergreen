;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(defconstant small '(integer (-4) (4)))
(defun main (x)
  (let ((count 0))
    (if (funcall #'typep (progn (setf count (+ count 1)) x) small)
        (+ count 100)
        count)))

(defun boundary (lo hi)
  (if (typep lo '(integer -4611686018427387904 4611686018427387902))
      (if (typep hi '(integer -4611686018427387904 4611686018427387902))
          :wrong
          (typep hi '(signed-byte 63)))
      :wrong))

(defun byte-test (x)
  (if (typep x '(unsigned-byte 8)) :byte
      (if (typep x 'fixnum) :other :noninteger)))

(defun loop-test (n)
  (let ((count 0))
    (dotimes (i n count)
      (if (typep i '(integer 3 7)) (setf count (+ count 1)) nil))))
