;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package #:egcl.abi)

(defun main ()
  (values
   (loop for bits in '(0 1 #x80000000 #x3f800000 #x7f800000 #xff800000
                       #x7f801234 #xffc05678 #xffffffff)
         collect (let ((number (egcl.xc::binary32-value bits)))
                   (list (typep number 'single-float) (egcl.xc::binary32-bits number))))
   (typep 0 'single-float) (typep nil 'single-float)))
