;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(load (second sb-ext:*posix-argv*))
(dolist (file '("core" "template" "bootstrap/world" "bootstrap/literals"
                "bootstrap/reader" "bootstrap/expand" "bootstrap/environment" "bootstrap/places"
                "bootstrap/cltl2" "bootstrap/structures" "bootstrap/metadata" "front"))
  (load (format nil "../../compiler/~A.lisp" file)))
(in-package #:egcl.xc)

;; Two worlds with identically spelled primitives must not share symbols.
(let* ((s (new-session))
       (w (session-world s))
       (pkg (lookup-package w "EGCL-PRIM"))
       (install (intern "INSTALL-CODE" pkg))
       (clock (intern "CLOCK" pkg))
       (operators (primitive-operators pkg)))
  (flet ((decode (name &rest args)
           (multiple-value-list (decode-primitive (cons name args) operators))))
    (assert (equal (decode install 'x 'y) '(:install-code 0 (x y))))
    (assert (equal (decode install 'x 'y 'z 'w) '(:install-code 0 (x y z w))))
    (assert (equal (decode clock 5) '(:process-env 37 (5))))
    (assert (equal (decode (intern "CLOCK" (lookup-package (make-world) "EGCL-PRIM")) 5)
                   '(nil)))
    (assert (handler-case (progn (decode install 'x 'y 'z) nil)
              (error (e) (search "2 or 4 arguments" (princ-to-string e))))))
  (let* ((form (with-input-from-string (in "(defun probe (x y) (egcl-prim::install-code x y))")
                 (read-target w in)))
         (core (lower-seed s form nil))
         (ops (core-function-operations core))
         (copy (find :copy ops :key #'second))
         (call (find :install-code ops :key #'second)))
    ;; INPUTS saves X before evaluating Y. Track that value through
    ;; its temporary without pinning a particular scratch slot.
    (assert (eql (fourth copy) 0))
    (assert (equal (cdddr call) (list 0 (third copy) 1)))
    (assert (eql (third (find :return ops :key #'second)) (third call)))))

;; A named selector and its historical numeric value lower identically.
(let ((threads egcl.abi::*thread-operations*))
  (dolist (row threads)
    (destructuring-bind (name code arities result lock &rest effects) row
      (declare (ignore result lock effects))
      (dolist (n arities)
        (let ((args (make-list n)))
          (multiple-value-bind (decoded poll) (operation-arguments (cons name args) threads)
            (assert (equal decoded (cons code args)))
            (assert (eq (not (null poll)) (not (null (member code '(6 17 25 40)))))))))))
  (assert (equal (operation-arguments '(:sleep 42) threads) '(17 42)))
  (assert (equal (operation-arguments '(:fence 0) egcl.abi::*atomic-operations*) '(3 0)))
  (dolist (bad '((:sleep) (:current nil) (:unknown)))
    (assert (handler-case (progn (operation-arguments bad threads) nil) (error () t)))))

;; Saved numeric callers must retain the historical selectors, including
;; both retired holes. Lock and poll policy come from the same rows.
(loop for code from 0
      for name in '(:current :spawn :status :name :next :take-result :yield :micros
                    :try-lock :unlock :wait-condition :wait-status :notify :spawn-fiber
                    :current-fiber :parallelism :idle :sleep :cancel-fiber :suspended
                    :register-fiber :fibers :backtrace :handle :busy :wait :events
                    :mutex-token :wake-lock :enqueue-waiter :handshake nil :interrupt
                    :record-frames nil :arity-signaller :callback-dispatcher :bindings
                    :nested :stop-carrier :start-dump :read-dump :memory :read-json
                    :retention :cancel-dump :join)
      for row = (find code egcl.abi::*thread-operations* :key #'second)
      do (assert (eq name (first row))))
(assert (equal (mapcar #'second egcl.abi::*atomic-operations*) '(0 1 2 3)))
(assert (equal (mapcar #'first egcl.abi::*atomic-operations*) '(:car :cdr :slot :fence)))
