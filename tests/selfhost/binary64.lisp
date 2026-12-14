;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package #:egcl.abi)

(defun bad-low () (egcl.xc::binary64-value -1 0))
(defun bad-high () (egcl.xc::binary64-value 0 #x100000000))
(defun bad-double () (egcl.xc::binary64-bits 0))

(defun main ()
  (let ((table (make-hash-table :test 'eql))
        (number (egcl.xc::binary64-value #x12345678 #x3ff00001)))
    (setf (gethash number table) :hit)
    (dotimes (i 4) (make-array 8192))
    (values
     (loop for pair in '((0 0) (1 0) (0 #x80000000) (0 #x7ff00000) (0 #xfff00000)
                         (#x89abcdef #x7ff00001) (#xdeadbeef #xfff80123) (#xffffffff #xffffffff))
           collect (let ((x (egcl.xc::binary64-value (first pair) (second pair))))
                     (list (typep x 'double-float) (typep x 'single-float)
                           (multiple-value-list (egcl.xc::binary64-bits x)))))
     (multiple-value-list (egcl.xc::binary64-bits number))
     (gethash (egcl.xc::binary64-value #x12345678 #x3ff00001) table)
     (eql (egcl.xc::binary64-value 0 0) (egcl.xc::binary64-value 0 #x80000000))
     (typep 42 'double-float) (typep "test" 'double-float))))
