;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; Write binary and assembly comparison streams, one per backend.
(load "bench/allocator/setup.lisp")
(in-package #:egcl.xc)
(dolist (file '("assigned" "rewrites" "assigned-x64" "inline" "profiles" "osr" "a64" "assigned-arm64"))
  (let ((path (format nil "~A/compiler/~A.lisp" (third sb-ext:*posix-argv*) file)))
    ;; Historical baselines returned assembly directly.
    (when (or (not (member file '("template-risc" "a64") :test #'equal)) (probe-file path))
      (load path))))
(load "tests/rotation.lisp")
(defvar *a64-listing*)
(defun comparison-assembly (machine)
  (let* ((*a64-listing* t) (unit (arm64-assembly machine :installable t)))
    (if (stringp unit) unit (funcall (symbol-function 'a64-unit-listing) unit))))

(defun emit-comparison (target out)
  (let ((bank (register-bank target)))
    (loop for core in (list (single-pressure-core) (spill-chain-core)
                            (rotation-core) (integer-chain 128))
          for def from 370 do
      (dolist (n (list 0 1 2 4 (length bank)))
        (dolist (*prefer-ties* '(nil t))
          (let ((m (build-assigned-machine core def 1 :target target :guard-fixnums t
                                           :bank (subseq bank 0 n))))
            (ecase target
              (:x64 (write-sequence (emit-assigned-x64 m) out))
              (:arm64 (write-string (comparison-assembly m) out)))))))))

(let ((prefix (fourth sb-ext:*posix-argv*)))
  (with-open-file (out (concatenate 'string prefix ".s") :direction :output)
    (emit-comparison :arm64 out))
  (with-open-file (out (concatenate 'string prefix ".bin") :direction :output
                       :element-type '(unsigned-byte 8))
    (emit-comparison :x64 out)))

;; Save standalone text for disassembly without object metadata.
(when (equal (fifth sb-ext:*posix-argv*) "reuse")
  (dotimes (n 5)
    (let* ((prefix (format nil "~A-~D" (fourth sb-ext:*posix-argv*) n))
           (object (emit-assigned-x64 (single-reuse-machine :x64 n)))
           (size (loop for i below 4 sum (ash (aref object (+ 44 i)) (* 8 i)))))
      (with-open-file (out (concatenate 'string prefix ".text") :direction :output
                           :element-type '(unsigned-byte 8))
        (write-sequence object out :start (- (length object) size)))
      (with-open-file (out (concatenate 'string prefix ".s") :direction :output)
        (write-string (comparison-assembly (single-reuse-machine :arm64 n)) out)))))
