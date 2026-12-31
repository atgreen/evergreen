;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; Write (T1, assigned T2) pairs in runtime/examples/core_ops.rs format.
(load (second sb-ext:*posix-argv*))
(dolist (file '("core" "template" "bootstrap/world" "bootstrap/literals" "bootstrap/reader"
                "bootstrap/expand" "bootstrap/environment" "bootstrap/places" "bootstrap/cltl2"
                "front" "facts" "cfg" "pruned" "loops" "ranges" "select" "regalloc" "live"
                "assign" "assigned" "rewrites" "assigned-x64" "osr" "inline" "profiles"))
  (load (format nil "compiler/~A.lisp" file)))
(in-package #:egcl.xc)

(defun conditional-core (language value)
  ;; NIL is also the Scheme empty list. Two fresh pairs stand in for
  ;; false and the empty Clojure collection, which each need an identity.
  (let* ((input (position value '("nil" "false" "empty" "zero") :test #'equal))
         (ops (append '((:nil 0) (:cons 1 0 0) (:cons 2 0 0) (:constant 3 0))
                      (cond ((equal language "cl") `((:branch-nil ,input no)))
                            ((equal language "scheme") `((:branch-eq ,input 1 no)))
                            ((equal language "clojure")
                             `((:branch-nil ,input no) (:branch-eq ,input 1 no)))
                            (t (error "Unknown language ~A" language)))
                      '((:constant 4 1) (:return 4) (:label no) (:constant 4 0) (:return 4)))))
    (assert input)
    (make-core-function :name 'truth :arity 0 :homes 5 :operations
                        (loop for op in ops for i from 1 collect (cons i op)))))

(with-open-file (out (third sb-ext:*posix-argv*) :direction :output
                     :element-type '(unsigned-byte 8) :if-exists :supersede)
  (flet ((word (n) (dotimes (i 8) (write-byte (ldb (byte 8 (* 8 i)) n) out))))
    (let ((args (cdddr sb-ext:*posix-argv*)))
      (assert (and args (evenp (length args))))
      (word (length args))
      (loop for (language value) on args by #'cddr for id from 1 by 2
            for core = (conditional-core language value)
            for machine = (build-assigned-machine core (1+ id) 1 :target :x64)
            do (dolist (obj (list (emit-core-t1 core id 1) (emit-assigned-x64 machine)))
                 (word (length obj))
                 (write-sequence obj out)
                 (word 0))))))
