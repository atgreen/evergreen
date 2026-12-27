;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; Loaded after kernels.lisp by run.py. Warm each kernel until automatic
;;; promotion reports tier 2 (or a deadline passes, which run.py reports),
;;; then print the median of several timed calls.
(defparameter *cases* '((fib 27 196418) (sum-vector 2000 16773120000)
                        (list-walk 2000 16773120000) (count-chars 2000 2000)
                        (float-loop 4000000 3999999000000d0) (calls 20000000 nil)))

(defun warm (name arg)
  (let ((deadline (+ (get-internal-real-time) (* 20 internal-time-units-per-second)))
        (small (max 1 (floor arg (if (eq name 'fib) 1 100)))))
    (loop until (or (eql 2 (egcl-ext:function-tier name))
                    (> (get-internal-real-time) deadline))
          do (funcall name (if (eq name 'fib) 20 small)) (sleep 0.01))))

(defun timed (name arg expected)
  (let ((start (get-internal-real-time)) (value (funcall name arg)))
    (when (and expected (not (eql value expected)))
      (error "~S returned ~S, not ~S" name value expected))
    (/ (* 1000.0 (- (get-internal-real-time) start)) internal-time-units-per-second)))

(dolist (case *cases*)
  (destructuring-bind (name arg expected) case
    ;; The first call runs T1 with promotion's own costs: sampling, loop
    ;; checkpoints and the wait for the compiler.
    (let ((first (timed name arg expected)))
      (when (string= (egcl-ext:getenv "TIERS_WARM") "1")
        (format t "~(~A~)-first,0,~,1F~%" name first)
        (warm name arg)))
    (let ((samples (sort (loop repeat 5 collect (timed name arg expected)) #'<)))
      (format t "~(~A~),~D,~,1F~%" name (or (egcl-ext:function-tier name) 0) (nth 2 samples)))))
