;; Runtime input keeps the additions live. The mask proves both safe.
(defun main (v)
  (let ((x (logand v 63)))
    (+ (+ x x) x)))
