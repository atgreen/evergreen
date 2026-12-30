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
    (assert (equal (decode install 'x 'y) '(:install-code 0)))
    (assert (equal (decode install 'x 'y 'z 'w) '(:install-code 0)))
    (assert (equal (decode clock 5) '(:process-env 37)))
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
