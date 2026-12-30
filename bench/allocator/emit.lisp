;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; Write binary comparison streams, one per backend: PREFIX.bin for
;;; x86-64 and PREFIX-aarch64.bin for the production AArch64 bridge.
(load "bench/allocator/setup.lisp")
(in-package #:egcl.xc)
(defun load-compiler (files)
  (dolist (file files)
    (load (format nil "~A/compiler/~A.lisp" (third sb-ext:*posix-argv*) file))))
(load-compiler '("assigned" "rewrites" "assigned-x64" "inline" "profiles" "osr"))
(load "tests/rotation.lisp")

(defun emit-comparison (target emit out)
  (let ((bank (register-bank target)))
    (loop for core in (list (single-pressure-core) (spill-chain-core)
                            (rotation-core) (integer-chain 128))
          for def from 370 do
      (dolist (n (list 0 1 2 4 (length bank)))
        (dolist (*prefer-ties* '(nil t))
          (let ((m (build-assigned-machine core def 1 :target target :guard-fixnums t
                                           :bank (subseq bank 0 n))))
            (write-sequence (funcall emit m) out)))))))

;; Save standalone text for disassembly without object metadata.
(defun save-reuse-text (suffix target emit)
  (dotimes (n 5)
    (let* ((object (funcall emit (single-reuse-machine target n)))
           (size (loop for i below 4 sum (ash (aref object (+ 44 i)) (* 8 i)))))
      (with-open-file (out (format nil "~A-~D~A.text" (fourth sb-ext:*posix-argv*) n suffix)
                           :direction :output :element-type '(unsigned-byte 8))
        (write-sequence object out :start (- (length object) size))))))

(defun write-streams (suffix target emit)
  (with-open-file (out (format nil "~A~A.bin" (fourth sb-ext:*posix-argv*) suffix)
                       :direction :output :element-type '(unsigned-byte 8))
    (emit-comparison target emit out))
  (when (equal (fifth sb-ext:*posix-argv*) "reuse")
    (save-reuse-text suffix target emit)))

(write-streams "" :x64 #'emit-assigned-x64)
;; The AArch64 templates replace the x86-64 object target, so they load
;; only after every x86-64 object is written.
(load-compiler '("template-risc" "template-arm64" "assigned-risc" "assigned-aarch64"))
(write-streams "-aarch64" :aarch64 'emit-assigned-aarch64)
