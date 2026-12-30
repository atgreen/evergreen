;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(defpackage :evergreen.core
  (:use :cl)
  (:export #:install #:*tier* #:parse-tier))
(in-package :evergreen.core)

(defvar *tier* :auto)

(defun parse-tier (argument)
  (cond ((string-equal argument "T1") :t1)
        ((string-equal argument "T2") :t2)
        ((string-equal argument "auto") :auto)
        (t (error "Expected --tier t1, t2 or auto"))))

(defun install (core literals)
  ;; Use the same four link pools as resident EGCL. The frontend has
  ;; already resolved every binding, so it only needs literal roots.
  (let* ((auto (eq *tier* :auto))
         (pools (vector #() #() #() literals))
         (egcl.abi::*profile-t1* (and auto :heat))
         (bytes (case *tier*
                  (:t2
                   (unless (eq egcl.abi::*machine-target* :x64)
                     (error "Forced language T2 requires x86-64"))
                   (egcl.xc::emit-assigned-x64
                    (egcl.xc::build-assigned-machine core 1 1 :target :x64)))
                  (otherwise (egcl.xc::emit-core-t1 core 1 1))))
         (input (if auto
                    (egcl.xc::live-helper-pools pools (egcl.xc::packed-core-fields core))
                    pools)))
    (egcl-prim:install-code (coerce bytes 'simple-vector) input)))
