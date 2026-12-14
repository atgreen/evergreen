;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun intervals (x)
    (list (typep x 'integer)
          (typep x '(integer 0 *))
          (typep x '(integer * (0)))
          (typep x '(integer (0)))
          (typep x '(integer * *))
          (typep x '(integer * (-4611686018427387904)))
          (typep x '(integer (4611686018427387903) *))))
  (defun endpoints ()
    (list (intervals -4611686018427387904) (intervals 0)
          (intervals 4611686018427387903) (intervals :not-an-integer))))
(defmacro host-bounds () (list 'quote (endpoints)))
(defun main () (values (host-bounds) (endpoints)))
