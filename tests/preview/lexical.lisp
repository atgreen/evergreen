;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(defun main (step cell again more)
  (let ((sum 0) (cleanups 0))
    (multiple-value-bind (value saved)
        (block finish
          (tagbody
           repeat
             (unwind-protect
                  (progn
                    (setf sum (+ sum step))
                    (if again
                        (progn (setf again more) (setf more nil) (go repeat))
                        (return-from finish (values sum cell))))
               (setf cleanups (+ cleanups 1)))))
      (values value saved cleanups))))
