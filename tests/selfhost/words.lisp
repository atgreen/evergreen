(in-package #:egcl.abi)

(defun main ()
  (let* ((s (egcl.xc::%session (egcl.xc::%world)))
         (pair (cons -1 nil))
         (root (vector -4611686018427387904 4611686018427387903 0 pair pair #\λ nil)))
    (setf (cdr pair) root)
    (egcl.xc::literal-root s root)
    (loop for word across (egcl.xc::encode-literal-graph s) collect word)))
