;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(load (second sb-ext:*posix-argv*))
(load "compiler/core.lisp")
(load "compiler/template.lisp")
(in-package #:egcl.abi)

(defun save (name id arity homes operations)
  (loop for (*profile-t1* prefix) in '((nil "T") (:heat "W") (t "S"))
        for file = (concatenate 'string prefix (subseq name 1))
        do (with-open-file (out (merge-pathnames file (pathname (third sb-ext:*posix-argv*)))
                            :direction :output :if-exists :supersede
                            :element-type '(unsigned-byte 8))
             (write-sequence (emit-baseline id 1 arity homes operations) out))))

;; X reaches LIMIT only by consuming every returned primary.
(save "T-loop" 1 2 2
      '((1 :label head) (2 :exit-ge 0 1 done) (3 :call 0 0 0)
        (4 :jump head) (5 :label done) (6 :return 0)))
(save "T-pressure" 4 6 6
      '((1 :label head) (2 :exit-ge 0 1 done) (3 :call 0 0 0)
        (4 :jump head) (5 :label done) (6 :return 0 2 3 4 5)))
(save "T-link" 2 1 1 '((1 :call 0 1 0) (2 :return 0)))
(dolist (count '(1 8))
  (save (format nil "T-step~D" count) (+ 2 count) 1
        (if (fourth sb-ext:*posix-argv*) (parse-integer (fourth sb-ext:*posix-argv*)) 2)
        `((1 :constant 1 1) (2 :fixnum-add 0 0 1 slow)
          (3 :return 0 ,@(make-list (1- count) :initial-element 1))
          (4 :label slow) (5 :numeric-failure))))
