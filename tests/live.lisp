;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package #:egcl.xc)

(defun live-site (machine site)
  (let ((b (at-site (machine-function-cfg machine) site)))
    (find site (aref (machine-function-blocks machine) (bb-index b))
          :key (lambda (op) (instruction-id (machine-op-source op))))))

(defun interval-parts (machine name)
  (live-interval-segments (gethash name (live-plan-by-name (machine-function-liveness machine)))))

(defun must-reject-liveness (machine)
  (assert (handler-case (progn (verify-live-plan machine (machine-function-liveness machine)) nil)
            (error () t))))

(dolist (target '(:x64 :arm64))
  (assert (register-bank target))
  (dolist (core (benchmark-cores))
    (assign-machine (build-live-machine core 10 1 :target target))
    (assign-machine (build-live-machine core 10 1 :target target :optimize nil)))

  ;; Both alternatives return. The later block's input must have a hole
  ;; across the earlier alternative, whichever one is visited first.
  (let* ((core (test-core 3 3 '((1 :branch-nil 0 b) (2 :return 1)
                                (3 :label b) (4 :return 2))))
         (machine (build-live-machine core 10 1 :target target))
         (cfg (machine-function-cfg machine))
         (later (if (> (bb-index (at-site cfg 2)) (bb-index (at-site cfg 4))) 2 4))
         (name (first (machine-op-inputs (live-site machine later))))
         (parts (interval-parts machine name)))
    (assert (loop for (a b) on parts thereis (and b (< (live-segment-end a)
                                                       (live-segment-start b))))))

  ;; The folded inputs have no machine read. Their final use is the
  ;; original pre-commit state. The output has a distinct definition.
  (let* ((core (test-core 0 2 '((1 :constant 0 6) (2 :constant 1 7)
                                (3 :add 0 0 1) (4 :return 0))))
         (machine (build-live-machine core 10 1 :target target))
         (op (live-site machine 3))
         (point (gethash op (live-plan-positions (machine-function-liveness machine))))
         (old (first (instruction-inputs (machine-op-source op))))
         (new (first (machine-op-outputs op)))
         (part (first (interval-parts machine old))))
    (assert (null (machine-op-inputs op)))
    (assert (eq :recovery (live-use-kind (first (live-segment-uses part)))))
    (assert (= (1+ point) (live-segment-end part)))
    (assert (= (+ point 2) (live-segment-start (first (interval-parts machine new)))))
    (decf (live-segment-end part))
    (must-reject-liveness machine))

  ;; Checked ADD overwrites its first operand only on the success
  ;; continuation. Recovery on the miss edge needs the old name.
  (let* ((core (test-core 2 2 '((1 :fixnum-add 0 0 1 miss) (2 :return 0)
                                (3 :label miss) (4 :return 0))))
         (machine (build-live-machine core 10 1 :target target))
         (old (first (machine-op-inputs (live-site machine 1))))
         (new (first (machine-op-inputs (live-site machine 2)))))
    (assert (not (eq old new)))
    (assert (eq old (first (machine-op-inputs (live-site machine 4)))))
    (assert (eq :commit (instruction-op (ssa-name-origin new))))
    (assert (not (find (ssa-name-block new) (interval-parts machine old)
                       :key #'live-segment-block))))

  ;; Same loop and four extra arguments as the mixed call pressure test.
  (let* ((core (test-core 6 6 '((1 :label head) (2 :exit-ge 0 1 done)
                                (3 :call 0 0 0) (4 :jump head)
                                (5 :label done) (6 :return 0 2 3 4 5))))
         (machine (build-live-machine core 10 1 :target target))
         (plan (machine-function-liveness machine))
         (region (first (machine-function-regions machine)))
         (cfg (machine-function-cfg machine))
         (call (live-site machine 3))
         (point (gethash call (live-plan-positions plan)))
         (call-block (aref (live-plan-blocks plan) (bb-index (at-site cfg 3))))
         (result (first (machine-op-outputs call))))
    (assert (member (1+ point) (live-block-barriers call-block)))
    (assert (= (+ point 2) (live-segment-start (first (interval-parts machine result)))))
    (assert (loop for use in (live-segment-uses (first (interval-parts machine result)))
                  thereis (and (eq :recovery (live-use-kind use))
                               (equal '(10 1 3 :after-call)
                                      (resume-state-key (live-use-owner use))))))
    (assert (loop for part in (interval-parts machine result)
                  thereis (find :phi (live-segment-uses part) :key #'live-use-kind)))
    (loop for name in (tagged-operands (cfg-initial cfg)) do
      (dolist (part (interval-parts machine name))
        (assert (eq (live-segment-stay-home part)
                    (and (>= (ssa-name-variable name) 2)
                         (not (null (member (live-segment-block part)
                                            (natural-loop-blocks region)))))))))
    (let ((assigned (assign-machine machine :bank (subseq (register-bank target) 0 2))))
      ;; None of the four call-live values ever needs a register or a
      ;; shuffle in this loop, even with just two allocatable registers.
      (loop for home from 2 to 5 for name = (find home (cfg-initial cfg)
                                                :key #'ssa-name-variable) do
        (assert (every (lambda (f) (equal (fragment-location f) (list :slot home)))
                       (gethash name (assignment-fragments assigned)))))
      (dolist (b (natural-loop-blocks region))
        (dolist (edge (bb-outgoing b))
          (loop for (dst src) in (gethash edge (assignment-edges assigned)) do
            (dolist (loc (list dst src))
              (assert (not (and (eq :slot (first loc)) (<= 2 (second loc) 5)))))))))
    (setf (live-block-barriers call-block) nil)
    (must-reject-liveness machine)))

(format t "Global live intervals, recovery, holes and call pressure passed.~%")
