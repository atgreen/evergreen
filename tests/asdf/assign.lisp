;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;; Verify every assigned native body, including frames wider than a fixnum mask.
;; A body whose homes and spills overflow the frame declines (T2-DECLINE
;; :FRAME-LIMIT) and keeps its T1 code instead of failing an assertion.
(macrolet ((define-oversized ()
             (let ((vars (loop for i below 1000 collect (intern (format nil "OVERSIZED-~D" i)))))
               (labels ((tree (vars)
                          (if (cdr vars)
                              (let ((half (floor (length vars) 2)))
                                (list '+ (tree (subseq vars 0 half)) (tree (subseq vars half))))
                              (car vars))))
                 `(defun oversized-frame (x)
                    (let* ,(loop for v in vars for i from 0 collect `(,v (+ x ,i)))
                      (when (zerop x) (print :zero))
                      ,(tree vars)))))))
  (define-oversized)
  (values))
(let ((n (length (aref (symbol-value 'egcl.xc::*linked-core*) 1)))
      (emit #+arm64 #'egcl.xc::emit-assigned-aarch64
            #-arm64 #'egcl.xc::emit-assigned-x64)
      (declined 0) (wide 0) (registers 0) (bytes 0))
  (loop for id from 1 to n do
    (let* ((core (egcl.xc::linked-core id 1))
           (machine (egcl.xc::build-assigned-machine core id 1))
           (plan (egcl.xc::machine-function-assignment machine))
           (object (handler-case (coerce (funcall emit machine) 'simple-vector)
                     (egcl.xc::t2-decline (c)
                       (assert (eq (slot-value c 'egcl.xc::operation) :frame-limit))
                       (incf declined)
                       nil))))
      (when object
        (assert (egcl-prim:install-code object nil))
        (when (> (egcl.xc::core-function-homes core) 62) (incf wide))
        (maphash (lambda (name pieces)
                   (declare (ignore name))
                   (dolist (piece pieces)
                     (when (eq :reg (first (egcl.xc::fragment-location piece)))
                       (incf registers))))
                 (egcl.xc::assignment-fragments plan))
        (incf bytes (length object)))))
  (let ((core (egcl.xc::loaded-core #'oversized-frame)))
    (assert (= (oversized-frame 1) 500500))
    (assert (> (egcl.xc::core-function-homes core) 1000))
    (assert (handler-case
                (progn (funcall emit (egcl.xc::build-assigned-machine core (1+ n) 1)) nil)
              (egcl.xc::t2-decline (c)
                (and (eq (slot-value c 'egcl.xc::operation) :frame-limit)
                     (> (slot-value c 'egcl.xc::site) (egcl.xc::core-function-homes core))))))
    (assert (= (oversized-frame 2) 501500)))
  (list n wide registers bytes declined))
