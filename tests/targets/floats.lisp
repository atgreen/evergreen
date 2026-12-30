;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; Write the single-float fixtures that runtime/tests/templates.rs checks
;;; on x86-64, for either target, for runtime/examples/floats.rs.
;;; sbcl --script floats.lisp ABI.LISP TARGET OUTPUT-DIRECTORY/
;;; TARGET is x64, s390x or aarch64.
(defvar *root* (merge-pathnames "../../" (make-pathname :name nil :type nil
                                                        :defaults *load-truename*)))
(defvar *target* (intern (string-upcase (third sb-ext:*posix-argv*)) :keyword))
(defvar *out* (pathname (fourth sb-ext:*posix-argv*)))
(load (second sb-ext:*posix-argv*))
(dolist (file '("core" "template" "bootstrap/world" "bootstrap/literals" "bootstrap/reader"
                "bootstrap/expand" "bootstrap/environment" "bootstrap/places" "bootstrap/cltl2"
                "bootstrap/structures" "bootstrap/conditions" "bootstrap/generics"
                "bootstrap/loop" "bootstrap/control" "bootstrap/packages" "front" "interface"
                "regalloc" "facts"))
  (load (merge-pathnames (format nil "compiler/~A.lisp" file) *root*)))
(unless (eq *target* :x64)
  (load (merge-pathnames "compiler/template-risc.lisp" *root*))
  (load (merge-pathnames (ecase *target*
                           (:s390x "compiler/template-s390x.lisp")
                           (:aarch64 "compiler/template-arm64.lisp"))
                         *root*)))
(dolist (file '("cfg" "pruned" "loops" "ranges" "select" "live" "assign" "assigned" "rewrites"))
  (load (merge-pathnames (format nil "compiler/~A.lisp" file) *root*)))
(when (eq *target* :aarch64)
  (load (merge-pathnames "compiler/assigned-risc.lisp" *root*)))
(load (merge-pathnames (ecase *target*
                         (:s390x "compiler/assigned-s390x.lisp")
                         (:aarch64 "compiler/assigned-aarch64.lisp")
                         (:x64 "compiler/assigned-x64.lisp"))
                       *root*))
(load (merge-pathnames "tests/single.lisp" *root*))
(in-package #:egcl.xc)

(defun save (file bytes)
  (with-open-file (out (merge-pathnames file cl-user::*out*) :element-type '(unsigned-byte 8)
                       :direction :output :if-exists :supersede)
    (write-sequence bytes out)))

(defun save-t1 (file definition core)
  (save file (egcl.abi::emit-baseline definition 1 (core-function-arity core)
                                      (core-function-homes core)
                                      (core-function-operations core))))

(defun save-assigned (file machine)
  (save file (ecase cl-user::*target*
               (:s390x (emit-assigned-s390x machine))
               (:aarch64 (emit-assigned-aarch64 machine))
               (:x64 (emit-assigned-x64 machine)))))

(let ((target cl-user::*target*))
  (save-assigned "GENERIC" (build-assigned-machine (generic-sum-core) 923 1 :target target))
  (save-t1 "F32-TEMPLATE" 43 (single-core))
  (save-assigned "F32-ASSIGNED" (build-assigned-machine (single-core) 43 1 :target target))
  (save-t1 "F32-EXIT-T1" 365 (single-exit-core))
  (save-assigned "F32-EXIT-T2" (build-assigned-machine (single-exit-core) 365 1
                                                       :target target :guard-fixnums t))
  (save-t1 "F32-PRESSURE-T1" 366 (single-pressure-core))
  (dotimes (n 3)
    (save-assigned (format nil "F32-PRESSURE-~D" n) (single-pressure-machine target n)))
  (loop for (name id core) in `(("PROGV" 393 ,(progv-core)) ("CHARACTER" 391 ,(character-core))
                                 ("RATIONAL" 389 ,(rational-core)) ("COMPLEX" 387 ,(complex-core))
                                 ("SHIFT" 395 ,(right-shift-core)) ("PRODUCT" 397 ,(product-core))
                                 ("U16LE" 399 ,(u16le-core))
                                 ("F64-CAST" 385 ,(double-cast-core))
                                 ("F32-CAST" 383 ,(single-cast-core)))
        do (save-t1 (format nil "~A-T1" name) id core)
           (save-assigned (format nil "~A-T2" name) (build-assigned-machine core id 1 :target target)))
  (save-t1 "F32-REUSE-T1" 374 (single-reuse-core))
  (dotimes (n 5)
    (save-assigned (format nil "F32-REUSE-~D" n) (single-reuse-machine target n))))
