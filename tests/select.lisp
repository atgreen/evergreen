;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package #:egcl.xc)

(defun save-machine (file machine)
  (with-open-file (out (merge-pathnames file (pathname (second sb-ext:*posix-argv*)))
                       :element-type '(unsigned-byte 8) :direction :output
                       :if-exists :supersede)
    (write-sequence (emit-selected-stack machine) out)))

;; A checked mask establishes a bounded interval on the normal edge.
;; Exercise aliasing, swapped operands, negative and wide constants.
(let* ((ops '((1 :constant 1 255) (2 :logand 0 0 1)
              (3 :constant 1 65) (4 :sub 0 0 1)
              (5 :add 0 0 0) (6 :constant 1 127) (7 :logand 0 1 0)
              (8 :constant 1 -3) (9 :add 0 1 0) (10 :poll)
              (11 :constant 1 1073741824) (12 :sub 0 1 0)
              (13 :constant 1 0) (14 :add 0 0 1) (15 :return 0)))
       (core (test-core 1 2 ops))
       (x64 (build-selected-ssa core 11 1))
       (arm (build-selected-ssa core 11 1 :target :arm64))
       (off (build-selected-ssa core 11 1 :optimize nil)))
  (flet ((site (m id) (gethash id (machine-function-sites m))))
    (assert (null (site x64 2)))
    (assert (zerop (hash-table-count (machine-function-sites off))))
    (assert (= 12 (hash-table-count (machine-function-sites x64))))
    (assert (equal '(130 nil 254 -6 nil 0)
                   (loop for id in '(4 5 7 9 12 14) collect (machine-op-immediate (site x64 id)))))
    (assert (equal '(130 nil nil nil nil 0)
                   (loop for id in '(4 5 7 9 12 14) collect (machine-op-immediate (site arm id)))))
    (assert (eql 0 (machine-op-tie (site x64 4))))
    (assert (null (machine-op-tie (site arm 4))))
    (assert (equal '(1 0) (mapcar #'ssa-name-variable (machine-op-inputs (site x64 12)))))
    (assert (equal '(0) (mapcar #'ssa-name-variable (machine-op-inputs (site x64 9))))))
  (egcl.abi::save-test "SELECT-T1" 11 1 1 2 ops)
  (save-machine "SELECT-OFF" off)
  (save-machine "SELECT-ON" x64))

;; An exact fold through a poll leaves the final unknown addition intact.
(let* ((core (test-core 1 3 '((1 :constant 1 7) (2 :constant 2 7) (3 :sub 1 1 2)
                              (4 :poll) (5 :constant 2 1) (6 :add 1 1 2)
                              (7 :add 0 0 1) (8 :return 0))))
       (machine (build-selected-ssa core 11 1))
       (sites (machine-function-sites machine)))
  (assert (eq :literal (machine-op-opcode (gethash 3 sites))))
  (assert (= 0 (machine-op-immediate (gethash 3 sites))))
  (assert (eq :literal (machine-op-opcode (gethash 6 sites))))
  (assert (= 1 (machine-op-immediate (gethash 6 sites))))
  (assert (null (gethash 7 sites)))
  (save-machine "SELECT-FOLD" machine))

;; Align only an innermost natural header. A request exceeding its
;; per-loop budget leaves the original object byte-for-byte intact.
(let* ((core (test-core 2 2 '((1 :label outer) (2 :branch-nil 0 done)
                              (3 :label inner) (4 :branch-nil 1 inner)
                              (5 :poll) (6 :jump outer)
                              (7 :label done) (8 :return 0))))
       (machine (build-selected-ssa core 11 1))
       (layout (x64-loop-layout machine :origin 5)))
  (assert (= 1 (hash-table-count layout)))
  (assert (gethash 3 layout))
  (assert (equal (gethash 3 (x64-entry-layout machine 5)) '(5 64 1)))
  (assert (equalp (emit-selected-stack machine)
                  (emit-selected-stack machine :layout (x64-loop-layout machine :budget 0)))))

;; Check every residue, including aligned entries. The backedge and
;; recovery point both refer to the first real instruction after padding.
(let* ((core (test-core 2 3 '((1 :constant 2 1) (2 :label head) (3 :poll)
                              (4 :exit-ge 0 1 done) (5 :add 0 0 2) (6 :jump head)
                              (7 :label done) (8 :return 0))))
       (machine (build-selected-ssa core 11 1))
       (base (emit-selected-stack machine :layout nil)))
  (labels ((word (obj i)
             (loop for shift from 0 below 32 by 8 for j from (* i 4)
                   sum (ash (aref obj j) shift)))
           (header (obj)
             (let* ((fix-end (+ 15 (* 3 (word obj 12))))
                    (resumes (+ fix-end (word obj 13)))
                    (target (loop for i from resumes below (+ resumes (* 3 (word obj 14))) by 3
                                  when (= 2 (word obj i)) return (word obj (+ i 2)))))
               (assert (loop for i from 15 below fix-end by 3
                             thereis (and (zerop (word obj (1+ i)))
                                          (> (word obj i) target)
                                          (= target (word obj (+ i 2))))))
               target)))
    (dotimes (origin 64)
      (let ((body (emit-selected-stack machine :layout (x64-entry-layout machine origin))))
        (if (> (mod (+ origin (header base)) 64) 56)
            (assert (zerop (mod (+ origin (header body)) 64)))
            (assert (equalp base body)))))
    (dotimes (origin 16)
      (let* ((layout (x64-loop-layout machine :origin origin))
             (body (emit-selected-stack machine :layout layout))
             (expected (mod (- (+ origin (header base))) 16)))
        (assert (= expected (- (length body) (length base)) (- (header body) (header base))))
        (assert (zerop (mod (+ origin (header body)) 16)))))
    (save-machine "LOOP-PLAIN" machine)
    (with-open-file (out (merge-pathnames "LOOP-PADDED" (pathname (second sb-ext:*posix-argv*)))
                         :element-type '(unsigned-byte 8) :direction :output :if-exists :supersede)
      (write-sequence (emit-selected-stack machine :layout (x64-loop-layout machine)) out))))

;; A multiply replaces the divide in registers. A masked dividend has no
;; sign to correct, an argument might have one.
(loop for (operand proof) in '((2 :nonnegative) (0 nil))
      for core = (test-core 1 4 `((1 :constant 1 255) (2 :logand 2 0 1)
                                  (3 :divide-immediate 3 ,operand (:floor 7)) (4 :return 3)))
      for machine = (build-selected-ssa core 940 1 :target :x64)
      for op = (find 3 (reduce #'append (coerce (machine-function-blocks machine) 'list))
                     :key (lambda (op) (instruction-id (machine-op-source op)))) do
        (assert (eq :leaf (machine-op-opcode op)))
        (assert (equal '(:rax :rcx :r11 :flags) (machine-op-clobbers op)))
        (assert (eq proof (machine-op-interval-proof op))))
