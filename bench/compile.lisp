;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; Loaded after the cross-compiler and generated ABI definitions.
(in-package #:egcl.xc)
;; Training loads the T1 compiler alone. T2 defines these dynamic switches.
(declaim (special *prefer-ties* *group-distance-proof* *hoist-loop-tests*))

(defun benchmark-cores ()
  (let* ((s (new-session))
         (inc (target-symbol (session-world s) nil "BENCH-INC"))
         (slots (list (cons inc 0))))
    (with-open-file (in "../bench/kernels.lisp") (process-source s in))
    (with-input-from-string (in "
        (defun replacement (x delta) (- x delta))
        (defun counted (n)
          (let ((sum 0)) (loop for i below n do (setf sum (+ sum i))
                               finally (return sum))))
        (defun ordered (n) (+ n (setf n 3)))")
      (process-source s in))
    (loop for definition across (session-actions s)
          collect (lower-seed s definition slots))))

(defun save-body (path name bytes)
  (with-open-file (out (merge-pathnames name path) :direction :output
                       :element-type '(unsigned-byte 8) :if-exists :supersede)
    (write-sequence bytes out)))

(defun compile-kernels (path)
  (let ((cores (benchmark-cores)))
    (loop for core in cores for definition from 100
          for name = (symbol-name (core-function-name core))
          do (save-body path (concatenate 'string name "-BASE")
                        (egcl.abi::emit-baseline definition 1 (core-function-arity core)
                                                 (core-function-homes core)
                                                 (core-function-operations core)))
             (save-body path (concatenate 'string name "-SSA")
                        (optimize-body core definition 1))
             (save-body path (concatenate 'string name "-SPLIT")
                        (specialize core definition 1 nil :bank '(7 6)))
             (save-body path (concatenate 'string name "-SPEC")
                        (specialize core definition 1 (list (list 0 100 (first cores))))))))

(defun sentinel-exit (core)
  ;; Exit before adding -1. Timed vectors contain only octets. The
  ;; adapter also forces this exit outside the timed interval.
  (let* ((ops (core-function-operations core))
         (limit (fifth (find :exit-ge ops :key #'second)))
         (id (reduce #'max ops :key #'first))
         (slot (core-function-homes core)))
    (incf (core-function-homes core))
    (setf (core-function-operations core)
          (cons (list (incf id) :constant slot -1)
                (loop for op in ops collect op
                      when (eq :aref (second op))
                        collect (list (incf id) :branch-eq (third op) slot limit))))
    core))

(defun trained-body (path workload core id group hoist match-header)
  (let* ((*read-eval* nil)
         (batch (with-open-file (in (merge-pathnames (format nil "~A.profile" workload) path))
                  (prog1 (read in) (assert (eq :end (read in nil :end))))))
         (snapshot (merge-profile-epoch (make-profile-snapshot) (list batch)
                                        (lambda (def rev) (and (= id def) (= rev 1)))))
         (machine (build-profiled-machine core id 1 snapshot :group group :hoist hoist))
         (guards (selected-guards machine))
         (copies (if group 4 1)))
    (assert (eq group (not (null (cfg-origins (machine-function-cfg machine))))))
    (if hoist
        (progn
          (assert (equal (assoc 1 (machine-function-entry-checks machine)) '(1 . 8192)))
          (assert (= copies (loop for block across (machine-function-blocks machine)
                                  sum (count :vector-read block :key #'machine-op-opcode)))))
        (assert (= copies (count :guard-aref guards :key #'second))))
    (assert (<= copies (count :guard-add guards :key #'second)))
    (when *hoist-loop-tests*
      (assert (assoc 0 (machine-function-entry-checks machine)))
      (let* ((id (first (find :exit-ge (core-function-operations core) :key #'second)))
             (test (gethash id (move-schedule-comparisons (schedule-assignment machine)))))
        (assert (= 3 (assigned-comparison-fixnum-mask test)))))
    (when (and group *group-distance-proof*)
      (assert (= copies (count :guard-add guards :key #'second)))
      (assert (= copies (loop for block across (machine-function-blocks machine)
                              sum (count :add block :key #'machine-op-opcode)))))
    ;; Match the recorded BOUNDS4 header offsets modulo a cache line.
    (if match-header
        (let ((offset (if (equal workload "SIDE") #x106 #xf2)))
          (emit-assigned-x64 machine :layout
            (x64-loop-layout machine :origin (mod (- offset) 64) :boundary 64 :budget 63)))
        (emit-assigned-x64 machine))))

;; Ubuntu's SBCL does not export SB-UNIX:CLOCK-GETTIME. On 64-bit
;; Linux the two fields of struct timespec are native longs.
#+linux
(defun compile-monotonic-ns ()
  (sb-alien:with-alien ((ts (array sb-alien:long 2)))
    (unless (zerop (sb-alien:alien-funcall
                    (sb-alien:extern-alien "clock_gettime"
                        (function sb-alien:int sb-alien:int (* sb-alien:long)))
                    1 (sb-alien:addr (sb-alien:deref ts 0)))) ; CLOCK_MONOTONIC
      (error "clock_gettime failed"))
    (+ (* (sb-alien:deref ts 0) 1000000000) (sb-alien:deref ts 1))))

#-linux
(defun compile-monotonic-ns ()
  (multiple-value-bind (s n) (sb-unix:clock-gettime sb-unix:clock-monotonic)
    (+ (* s 1000000000) n)))

(defun compile-pair (path workload tier)
  ;; The host compiler is already loaded. Include target reading, lowering,
  ;; the required baseline bodies and any second-tier emission in this clock.
  (flet ((enabled (first-tier)
           ;; Each successive study enables one more general optimizer pass.
           (let ((order '("DIRECT4" "TEST4" "POLL4" "RANGE4" "PHI4" "BOUNDS4" "TIES4" "MATCH4")))
             (member tier (member first-tier order :test #'equal) :test #'equal)))
         (now () (compile-monotonic-ns))
         (baseline (core id)
           (emit-core-t1 core id 1)))
    (let* ((start (now)) (s (new-session)) (w (session-world s))
           (named (equal workload "NAMED"))
           (slots (list (cons (target-symbol w nil "BENCH-INC") 0)))
           (forms (with-open-file (in (if (equal tier "EGCL") "../bench/declared.lisp"
                                         "../bench/kernels.lisp"))
                    (loop repeat 3 collect (read-target w in))))
           (inc (lower-seed s (first forms) slots))
           (source (lower-seed s (if named (second forms) (third forms)) slots))
           (core (if (equal workload "SIDE") (sentinel-exit source) source))
           (id (if named 101 102))
           (auto (equal tier "AUTO"))
           (callee (let ((egcl.abi::*profile-t1* auto)) (baseline inc 100)))
           (hot-leaf (when (member tier '("TOP-T2" "BOTTOM-T2") :test #'equal)
                       (emit-assigned-x64 (build-assigned-machine inc 100 1 :guard-fixnums t))))
           (base (let ((egcl.abi::*profile-t1* (or auto (equal tier "TRAIN"))))
                   (baseline core id)))
           (object (cond ((member tier '("BASE" "TRAIN" "AUTO") :test #'equal) base)
                         ((or (enabled "DIRECT4")
                              (member tier '("PGO" "PGO4" "HOMES" "ENTRY" "ENTRY4") :test #'equal))
                          (let ((*select-data-moves* (not (equal tier "HOMES")))
                                (*direct-operands* (enabled "DIRECT4"))
                                (*allocated-tests* (enabled "TEST4"))
                                (*split-polls* (enabled "POLL4"))
                                (*group-distance-proof* (enabled "RANGE4"))
                                (*coalesce-phis* (enabled "PHI4"))
                                (*hoist-loop-tests* (enabled "BOUNDS4"))
                                (*prefer-ties* (enabled "TIES4")))
                            (trained-body path workload core id
                                          (not (member tier '("PGO" "ENTRY") :test #'equal))
                                          (or *direct-operands* (eql 0 (search "ENTRY" tier)))
                                          (equal tier "MATCH4"))))
                         ((member tier '("FOUR" "TOP" "BOTTOM" "TOP-T2" "BOTTOM-T2") :test #'equal)
                          (let* ((rotate (eql 0 (search "BOTTOM" tier)))
                                 (group (equal tier "FOUR"))
                                 (machine (build-assigned-machine core id 1 :rotate rotate
                                                                  :group group :guard-fixnums t))
                                 (cfg (machine-function-cfg machine)))
                            (assert (eq group (not (null (cfg-origins cfg)))))
                            (assert (eq (or rotate group) (not (eq core (cfg-core cfg)))))
                            (emit-assigned-x64 machine)))
                         ((equal tier "SSA") (optimize-body core id 1))
                         ((equal tier "REG") (specialize core id 1 nil))
                         ((member tier '("SPEC" "EGCL") :test #'equal)
                          (specialize core id 1 (list (list 0 100 inc))))
                         (t (error "Unknown tier ~S" tier)))))
      (format t "COMPILE ~D~%" (- (now) start))
      (save-body path "BENCH-INC-BASE" callee)
      (when hot-leaf (save-body path "BENCH-INC-HOT" hot-leaf))
      (save-body path (format nil "BENCH-~A-BASE" workload) base)
      (unless auto (save-body path (format nil "BENCH-~A-~A" workload tier) object))
      (when auto
        ;; The native owner supplies one immutable batch only if T1 gets hot.
        (write-line "BASELINE")
        (finish-output)
        (let* ((*read-eval* nil) (batch (read *standard-input* nil)) (then (now)))
          (when batch
            (flet ((resolve (def rev)
                     (and (= rev 1) (cond ((= def id) core) ((= def 100) inc)))))
              (multiple-value-bind (hot decision) (compile-hot-entry core id 1 batch #'resolve)
                (when hot (save-body path (format nil "BENCH-~A-AUTO" workload) hot))
                (format t "~A ~A ~D~%" (if hot "COMPILED" "DECLINED") decision (- (now) then)))))))
      (when named
        (with-input-from-string (in "(defun replacement (x delta) (- x delta))")
          (save-body path "REPLACEMENT-BASE"
                     (baseline (lower-seed s (read-target w in) slots) 103)))))))
