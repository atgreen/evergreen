;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; Time the kernels for tiers.sh. Prints name, tier and milliseconds.
(defun measure (name argument)
  (let ((times nil) (want (funcall name argument)))
    (dotimes (i 8)
      (let ((start (get-internal-real-time)))
        (unless (eql want (funcall name argument)) (error "~A changed its answer" name))
        (push (/ (* 1000d0 (- (get-internal-real-time) start)) internal-time-units-per-second) times)))
    (format t "~(~A~),~D,~,1F~%" name (egcl-ext:function-tier name)
            (nth 2 (sort (subseq times 0 5) #'<)))))

(loop for (name argument) in '((fib 32) (sum-vector 2000) (list-walk 2000)
                               (count-chars 2000) (float-loop 2000000) (calls 20000000))
      do (measure name argument))
