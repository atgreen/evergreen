;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; Target selection on pruned SSA. Keep the original instruction on
;;; every operation for effects, packet state and recovery positions.
(in-package #:egcl.xc)

(defstruct machine-op source opcode inputs outputs immediate tie clobbers (fixnum-mask 0)
  no-overflow)
(defstruct machine-function cfg target regions blocks sites single-runs liveness assignment entry-checks
  osr-headers fixnum-entries)

(defun tagged-operands (names)
  (remove-if-not (lambda (name) (eq :tagged (ssa-name-kind name))) names))

(defun target-immediate (target op range)
  ;; Only arithmetic immediates are tagged here. Check the untagged
  ;; bounds first so selection can run with target-width fixnums.
  (when (and range (= (car range) (cdr range)))
    (let ((value (car range)))
      (when (ecase target
              (:x64 (typep value '(signed-byte 31)))
              (:arm64 (and (member op '(:add :sub))
                           (typep value '(unsigned-byte 11))))
              (:s390x (typep value '(signed-byte 31))))
        (ash value 1)))))

(defun guarded-operation-p (op)
  (member (machine-op-opcode op) '(:guard-add :guard-sub :guard-aref)))

(defun array-layouts ()
  (list egcl.abi::+simple-vector-layout+ egcl.abi::+octet-vector-layout+ egcl.abi::+bit-vector-layout+
        egcl.abi::+latin1-string-layout+ egcl.abi::+bmp-string-layout+ egcl.abi::+string-layout+))

(defvar *allocated-tests* t "Consume allocated operands in loop tests.")
(defvar *split-polls* t "Save allocated roots only when a standalone poll calls the runtime.")
(defvar *select-data-moves* t "Enable allocated copies and constants in optimized jobs.")

(defvar *split-arithmetic* t "Preserve registers on generic fixnum hits.")
(defvar *select-leaves* t "Select noncalling operations with reserved scratch only.")

(defun leaf-operation-p (op target)
  (or (member op '(:nil :symbol :car :cdr :branch-nil :check-end
                   :complex-real :complex-imag :double-low :double-high
                   :bits-single :single-bits :char-code :code-char :tag-test
                   :logand :ash-right))
      (and (eq target :s390x) (member op '(:require-cons :character :string :literal :fixnum-test)))
      (and (eq target :x64)
           (member op '(:require-cons :character :string :literal :fixnum-test
                        :array-size :svref)))))

(defun select-operation (inst target analysis &optional guard-fixnums)
  (let* ((op (instruction-op inst))
         (inputs (tagged-operands (instruction-inputs inst)))
         (outputs (tagged-operands (instruction-results inst)))
         (fold (and analysis (gethash inst (range-analysis-constants analysis)))))
    (cond
      ;; A terminal register-only return has no scratch growth helper
      ;; and no continuation. The fixed shuffle consumes allocated inputs.
      ((and (eq op :return) (<= (length inputs) 3))
       (make-machine-op :source inst :opcode :template :inputs inputs))
      ;; The guard compares through the reserved scratch (R11 or R8). Only its exit
      ;; consumes the frame recipe, so live values can span the hit.
      ((and (member target '(:x64 :s390x)) (eq op :inline-guard))
       (make-machine-op :source inst :opcode :template :inputs inputs
                        :clobbers (if (eq target :s390x) '(:flags :r8) '(:flags :r11))))
      ((and analysis (member op '(:single-add :single-mul)))
       (make-machine-op :source inst :opcode :template :inputs inputs :outputs outputs
                        :clobbers '(:flags :single-scratch)))
      ((and *allocated-tests* (or analysis guard-fixnums)
            (member op '(:exit-ge :exit-lt :short-group :full-group :branch-eq)))
       (assert (and (= 2 (length inputs)) (null outputs)))
       (make-machine-op :source inst :opcode :template :inputs inputs :clobbers '(:flags)))
      ((and *split-polls* (eq op :poll) (or analysis guard-fixnums))
       (assert (and (instruction-before inst) (null inputs) (null outputs)))
       (make-machine-op :source inst :opcode :template :clobbers '(:slow-poll :flags)))
      ((and analysis *select-data-moves* (eq op :copy))
       (make-machine-op :source inst :opcode :copy :inputs inputs :outputs outputs))
      ;; A :LITERAL carries its mathematical value through register
      ;; assignment and recovery. Only the final writer adds the tag.
      ((and analysis *select-data-moves* (eq op :constant))
       (make-machine-op :source inst :opcode :literal :outputs outputs
                        :immediate (instruction-immediate inst)))
      (fold
       (make-machine-op :source inst :opcode :literal :outputs outputs
                        :immediate fold))
      ((and analysis (gethash inst (range-analysis-safe analysis)))
       (assert (and (member op '(:add :sub :logand))
                    (= 2 (length inputs)) (= 1 (length outputs))))
       (let* ((ranges (gethash inst (range-analysis-inputs analysis)))
              (imm (target-immediate target op (second ranges))))
         (when (and (null imm) (member op '(:add :logand)))
           (setf imm (target-immediate target op (first ranges)))
           (when imm (setf inputs (reverse inputs))))
         (make-machine-op :source inst :opcode op
                          :inputs (if imm (list (first inputs)) inputs)
                          :outputs outputs :immediate imm
                          ;; Both are two-operand machines with a condition register.
                          :tie (when (member target '(:x64 :s390x)) 0)
                          :clobbers (when (member target '(:x64 :s390x)) '(:flags)))))
      ((and (eq op :aref) (member (instruction-layout-hint inst) (array-layouts)))
       (assert (instruction-before inst))
       (make-machine-op :source inst :opcode :guard-aref :inputs inputs :outputs outputs
                        :immediate (instruction-layout-hint inst) :clobbers '(:flags)))
      ((and (member op '(:add :sub))
            (ecase guard-fixnums
              ((nil) nil)
              ((t) t)
              (:profile (equal (instruction-tag-hint inst) '((0 0))))))
       ;; Both original inputs must be recoverable on overflow.
       (assert (instruction-before inst))
       (make-machine-op :source inst :opcode (if (eq op :add) :guard-add :guard-sub)
                        :inputs inputs :outputs outputs :clobbers '(:flags)))
      ((and *split-arithmetic* analysis (member op '(:add :sub)) (instruction-before inst))
       ;; The noncollecting numeric helper is only reachable on a tag miss.
       (make-machine-op :source inst :opcode :generic-arithmetic :inputs inputs :outputs outputs
                        :clobbers '(:slow-arithmetic :flags)))
      ((and *select-leaves* (or analysis guard-fixnums) (leaf-operation-p op target))
       ;; Read all inputs before committing the result. Error exits never
       ;; rejoin. Scratch registers are outside the managed register bank.
       (let* ((rhs (and analysis (eq op :logand)
                        (second (gethash inst (range-analysis-inputs analysis)))))
              (mask (and rhs (= (car rhs) (cdr rhs)) (typep (car rhs) '(signed-byte 31))
                         (car rhs))))
         (make-machine-op :source inst :opcode :leaf :outputs outputs
                          :inputs (if mask (list (first inputs)) inputs) :immediate mask
                          :clobbers (ecase target
                                      (:s390x '(:r2 :r8 :flags))
                                      (:x64 (if (eq op :ash-right) '(:rax :rcx :r11 :flags)
                                              '(:rax :r11 :flags)))
                                      (:arm64 '(:x0 :x9 :flags))))))
      (t
       ;; Until selected individually, template operations consume and
       ;; produce canonical homes and can destroy every managed register.
       (make-machine-op :source inst :opcode :template :inputs inputs
                        :outputs outputs
                        :clobbers (unless (member op '(:label :jump :inline-keep))
                                    '(:all)))))))

(defun single-runs (core singles sites)
  ;; Labels, transfers, polls and calls all end a run. Selected integer
  ;; operations have no vector clobbers along their normal continuation.
  (let (current runs)
    (flet ((finish () (when current (push (nreverse current) runs) (setf current nil))))
      (loop for (id) in (core-function-operations core)
            for op = (gethash id singles)
            for selected = (gethash id sites)
            when op do (push op current)
            else unless (and selected
                             (member (machine-op-opcode selected)
                                     '(:copy :literal :add :sub :logand :vector-read
                                       :guard-add :guard-sub :guard-aref)))
                   do (finish))
      (finish))
    (nreverse runs)))

(defun select-machine-function (cfg regions analysis target &optional guard-fixnums)
  (check-type target (member :x64 :arm64 :s390x))
  (let* ((sites (make-hash-table)) singles
         (blocks (make-array (length (cfg-blocks cfg)))))
    (dolist (block (cfg-blocks cfg))
      (setf (aref blocks (bb-index block))
            (loop for inst in (bb-instructions block)
                  for selected = (select-operation inst target analysis guard-fixnums)
                  when (member :single-scratch (machine-op-clobbers selected))
                    do (unless singles (setf singles (make-hash-table)))
                       (setf (gethash (instruction-id inst) singles) selected)
                  unless (member (machine-op-opcode selected) '(:template :leaf :generic-arithmetic))
                    do (setf (gethash (instruction-id inst) sites) selected)
                  collect selected)))
    (make-machine-function :cfg cfg :regions regions :target target
                           :blocks blocks :sites sites
                           :single-runs (and singles (single-runs (cfg-core cfg) singles sites)))))

(defun build-selected-ssa (core definition revision &key (target egcl.abi::*machine-target*) (optimize t) guard-fixnums rotate group)
  (multiple-value-bind (cfg regions analysis) (build-analyzed-ssa core definition revision :rotate rotate :group group)
    (select-machine-function cfg regions (and optimize analysis) target guard-fixnums)))

(defun encode-stack-operation (selected c load-home store-home)
  ;; The stack assignment uses RAX for the tied result and RDX for a
  ;; second register input. Read both operands before overwriting a home.
  (let ((op (machine-op-opcode selected))
        (inputs (machine-op-inputs selected))
        (imm (machine-op-immediate selected)))
    (when (eq op :copy)
      (funcall load-home 0 (ssa-name-variable (first inputs)))
      (funcall store-home (ssa-name-variable (first (machine-op-outputs selected))) 0)
      (return-from encode-stack-operation))
    (if (eq op :literal)
        (progn (egcl.abi::octets c #x48 #xb8)
               (egcl.abi::little-tagged-difference c imm))
        (progn
          (funcall load-home 0 (ssa-name-variable (first inputs)))
          (if imm
              (let ((short (typep imm '(signed-byte 8))))
                (egcl.abi::octets c #x48 (if short #x83 #x81)
                                  (ecase op (:add #xc0) (:sub #xe8) (:logand #xe0)))
                (egcl.abi::little c imm (if short 1 4)))
              (progn
                (funcall load-home 2 (ssa-name-variable (second inputs)))
                (egcl.abi::octets c #x48 (ecase op (:add #x01) (:sub #x29) (:logand #x21))
                                  #xd0)))))
    (funcall store-home (ssa-name-variable (first (machine-op-outputs selected))) 0)))

(defun x64-loop-layout (machine &key (origin 0) (boundary 16) (budget 15))
  "Request alignment for innermost natural headers at a known entry offset."
  (assert (eq :x64 (machine-function-target machine)))
  (check-type origin (integer 0 *))
  (check-type boundary (member 1 4 8 16 32 64))
  (check-type budget (integer 0 63))
  (let ((layout (make-hash-table)) (outer (make-hash-table)))
    (dolist (region (machine-function-regions machine))
      (setf (gethash (natural-loop-parent region) outer) t))
    (dolist (region (machine-function-regions machine))
      (unless (gethash region outer)
        (let* ((index (bb-index (natural-loop-header region)))
               (header (first (aref (machine-function-blocks machine) index)))
               (source (machine-op-source header)))
          (assert (eq :label (instruction-op source)))
          (setf (gethash (instruction-id source) layout) (list origin boundary budget)))))
    layout))

(defun x64-entry-layout (machine &optional (origin 0))
  ;; A single NOP can keep a multi-byte header instruction together.
  (let ((layout (x64-loop-layout machine :origin origin :boundary 64 :budget 1))
        (cfg (machine-function-cfg machine)))
    ;; Rotated full groups have a separate hot target after the initial
    ;; jump. Padding there is skipped on entry and on every backedge.
    (when (cfg-origins cfg)
      (dolist (block (cfg-blocks cfg))
        (let ((test (car (last (bb-instructions block)))))
          (when (and test (eq (instruction-op test) :full-group))
            (let* ((edge (find :exit (bb-outgoing block) :key #'arc-kind))
                   (body (first (bb-instructions (arc-to edge)))))
              (assert (eq :label (instruction-op body)))
              (setf (gethash (instruction-id body) layout) (list origin 16 15)))))))
    layout))

(defun emit-selected-stack (machine &key (layout (x64-entry-layout machine)))
  (assert (eq :x64 (machine-function-target machine)))
  (let* ((cfg (machine-function-cfg machine)) (core (cfg-core cfg)))
    ;; Identity home assignment makes all phi shuffles and synthetic
    ;; preheaders empty. Retain original source order and resume keys.
    (egcl.abi::emit-baseline
     (cfg-definition cfg) (cfg-revision cfg)
     (core-function-arity core) (core-function-homes core)
     (core-function-operations core) (core-function-minimum core) (core-function-rest-p core)
     (machine-function-sites machine) #'encode-stack-operation layout)))

#+egcl
(defun compile-linked-t2 (definition revision)
  ;; The restored unit owns the pools referenced by this object.
  (let ((core (linked-core definition revision)))
    (when core
      (coerce (emit-selected-stack (build-selected-ssa core definition revision))
              'simple-vector))))
