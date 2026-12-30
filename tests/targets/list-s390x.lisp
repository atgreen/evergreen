;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; Link only local BRCL relocations for a freestanding execution probe.
(load (second sb-ext:*posix-argv*))
(dolist (file '("core" "template" "template-risc" "template-s390x" "bootstrap/world" "bootstrap/literals"
                "bootstrap/reader" "bootstrap/expand" "bootstrap/environment" "bootstrap/places"
                "bootstrap/cltl2" "front" "regalloc" "facts" "cfg" "pruned"
                "loops" "ranges" "select" "live" "assign" "assigned" "rewrites" "assigned-s390x"))
  (load (format nil "../../compiler/~A.lisp" file)))
(in-package #:egcl.xc)
(load "../pressure.lisp")
(load "../single.lisp")

(defun link-local-list-body (object)
  (flet ((word (i)
           (loop for j below 4 sum (ash (aref object (+ i j)) (* 8 j)))))
    (let ((start (- (length object) (word 44))))
      (assert (and (zerop (word 52)) (< (word 48) #x80000000)))
      (loop for k below (word 48) for record from 60 by 12
            for offset = (word record) for target = (word (+ record 8))
            for delta = (- target (- offset 2)) do
              (assert (and (zerop (word (+ record 4))) (evenp delta)
                           (<= 2 offset (- (word 44) 4)) (< target (word 44))))
              (dotimes (j 4)
                (setf (aref object (+ start offset j))
                      (ldb (byte 8 (* 8 (- 3 j))) (ash delta -1)))))
      (subseq object start))))

(let ((core (make-core-function :arity 2 :homes 5 :operations (list-leaf-ops)))
      (egcl.abi::*compact-object-records* nil))
  (loop for bank in '(nil (3) (3 4 5 6 7) (10 12 3 4 5)) for i from 1
        for machine = (build-assigned-machine core i 1 :target :s390x :bank bank) do
          (assert (= 6 (hash-table-count (move-schedule-leaves (schedule-assignment machine)))))
          (with-open-file (out (format nil "~A/list~D.bin" (third sb-ext:*posix-argv*) i)
                               :direction :output :element-type '(unsigned-byte 8) :if-exists :supersede)
            (write-sequence (link-local-list-body (emit-assigned-s390x machine)) out))))

(let* ((egcl.abi::*compact-object-records* nil)
       (machine (build-assigned-machine (generic-sum-core) 923 1 :target :s390x)))
  (assert (= 2 (hash-table-count (move-schedule-numeric-saves (schedule-assignment machine)))))
  (with-open-file (out (format nil "~A/sum.bin" (third sb-ext:*posix-argv*))
                       :direction :output :element-type '(unsigned-byte 8) :if-exists :supersede)
    (write-sequence (link-local-list-body (emit-assigned-s390x machine)) out)))
