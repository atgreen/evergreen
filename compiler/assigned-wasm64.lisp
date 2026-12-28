;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; Register-assigned T2 for WebAssembly. Load after assign.lisp and
;;; template-wasm64.lisp. A register is a WebAssembly local, and the engine
;;; allocates the machine's own. The T1 templates serve most operations:
;;; they read and write homes, and this says where each home's value is.
;;;
;;; WebAssembly cannot jump from one function into another. A body thus
;;; carries a plain T1 copy of its operations. A failed guard puts every
;;; live value in its home and branches to the copy of its own operation.
;;; Both copies share the frame, so nothing else changes.
(in-package #:egcl.xc)

(defun wasm-place (location homes)
  (if (eq (first location) :spill) (list :slot (+ homes (second location))) location))

(defun read-homes (form)
  "The homes that the Core operation FORM reads, in order."
  (let ((operands (rest form)))
    (loop for role in (egcl.abi::core-contract-roles (egcl.abi::core-contract (first form)))
          if (eq role :inputs) append operands and do (setf operands nil)
          else if (eq role :src) collect (first operands)
          do (pop operands))))

(defun emit-assigned-wasm64 (machine)
  (assert (eq :wasm64 (machine-function-target machine)))
  (let* ((cfg (machine-function-cfg machine)) (core (cfg-core cfg))
         (homes (core-function-homes core))
         (plan (verify-assignment machine (machine-function-assignment machine)))
         (schedule (schedule-assignment machine))
         (positions (live-plan-positions (machine-function-liveness machine)))
         (checks (machine-function-entry-checks machine))
         (source (core-function-operations core))
         (operations (make-hash-table)) (stubs nil)
         (ops (loop for form in source
                    for target = (gethash (first form) (move-schedule-targets schedule))
                    collect (if target (retarget-branch form target) form))))
    (assert (not (cfg-origins cfg)))
    (assert (loop for (nil . length) in checks always (typep length '(or null (integer 0)))))
    (loop for block across (machine-function-blocks machine) do
      (dolist (op block) (setf (gethash (instruction-id (machine-op-source op)) operations) op)))
    (labels ((place (name point) (wasm-place (assigned-location plan name point) homes))
             (moves (c pairs)
               (loop for (to from) in pairs
                     do (egcl.abi::wasm-move c (wasm-place to homes) (wasm-place from homes))))
             (exit (id exits)
               (or (gethash id exits)
                   (setf (gethash id exits) (egcl.abi::fresh-label))))
             (leave (op exits)
               ;; The label of a failed guard before OP. The frame recipe
               ;; there says where each home's value is.
               (let ((key (resume-state-key (instruction-before (machine-op-source op))))
                     (fail (egcl.abi::fresh-label)))
                 (multiple-value-bind (recipe found) (gethash key (assignment-recipes plan))
                   (assert found)
                   (push (list fail (third key) recipe) stubs))
                 (exit (third key) exits)
                 fail))
             (encode (op c exits ignored)
               (declare (ignore ignored))
               (let ((kind (machine-op-opcode op)) (at (gethash op positions)))
                 (unless (eq kind :dead)
                   (let* ((to (place (first (machine-op-outputs op)) (+ at 2)))
                          (imm (machine-op-immediate op))
                          (inputs (loop for name in (machine-op-inputs op) collect (place name at)))
                          (a (first inputs)) (b (second inputs)))
                     (cond
                       ((eq (first to) :immediate) (assert (eq kind :literal)))
                       ((eq kind :literal) (egcl.abi::wasm-move c to (list :immediate imm)))
                       ((eq kind :copy) (egcl.abi::wasm-move c to a))
                       ((guarded-operation-p op)
                        (egcl.abi::wasm-guard c kind to a b (leave op exits)
                                              (machine-op-fixnum-mask op) imm))
                       (t
                        ;; An arithmetic immediate has its tag.
                        (egcl.abi::wasm-proven-operation
                         c (case kind (:low-add :add) (:low-sub :sub) (:low-and :logand) (t kind))
                         to a (or b (list :immediate (ash imm -1))))))))))
             (prepare (id c exits form)
               ;; Say where this operation's homes are. Return the mask of
               ;; operands known to be fixnums.
               (let* ((op (gethash id operations)) (reads nil) (writes nil) (known 0))
                 (when (and op (not (gethash id (machine-function-sites machine))))
                   (let* ((at (gethash op positions)) (imm (machine-op-immediate op))
                          (from (loop for name in (machine-op-inputs op) collect (place name at)))
                          (homes (read-homes form)))
                     (when (and (member (machine-op-opcode op) '(:leaf :generic-arithmetic)) imm)
                       (setf from (append from (list (list :immediate imm)))))
                     (assert (= (length from) (length homes)))
                     (setf reads (mapcar #'cons homes from)
                           known (or (machine-op-fixnum-mask op) 0))
                     (when (and (machine-op-outputs op) (null (rest (machine-op-outputs op)))
                                (eq :dst (first (egcl.abi::core-contract-roles
                                                 (egcl.abi::core-contract (first form))))))
                       (setf writes (list (cons (second form)
                                                (place (first (machine-op-outputs op)) (+ at 2))))))))
                 ;; The range analysis takes the other side of these for proof
                 ;; of two fixnums, but T1 also accepts a bignum limit.
                 (when (and op (member (first form) '(:exit-ge :exit-lt)) (/= known 3))
                   (setf (egcl.abi::wasm-code-miss c) (leave op exits)))
                 (setf (egcl.abi::wasm-code-reads c) reads (egcl.abi::wasm-code-writes c) writes)
                 known))
             (enter (c exits)
               (when checks
                 (let ((fail (egcl.abi::fresh-label)))
                   (push (list fail (caar ops) nil) stubs)
                   (exit (caar ops) exits)
                   (loop for (home . length) in checks
                         do (egcl.abi::wasm-entry-check c home length fail))))
               ;; The first six arguments of a fixed list still have their
               ;; parameters, which are registers 1 to 6.
               (moves c (parallel-moves
                         (loop with count = (if (core-function-minimum core) 0 (min 6 (core-function-arity core)))
                               for (to from) in (move-schedule-entry schedule)
                               collect (list to (if (and (eq (first from) :slot) (< (second from) count))
                                                    (list :reg (1+ (second from)))
                                                    from))))))
             (shuffle (phase id c exits form)
               (ecase phase
                 (:entry (enter c exits))
                 (:before
                  (moves c (gethash id (move-schedule-before schedule)))
                  (prepare id c exits form))
                 (:after
                  (setf (egcl.abi::wasm-code-reads c) nil (egcl.abi::wasm-code-writes c) nil
                        (egcl.abi::wasm-code-miss c) nil)
                  ;; The allocator counts on this leaf to fill the home too.
                  (let ((op (gethash id operations)))
                    (when (and op (home-writing-leaf-p op))
                      (egcl.abi::wasm-move c (list :slot (second form))
                                           (place (first (machine-op-outputs op))
                                                  (+ (gethash op positions) 2)))))
                  (moves c (gethash id (move-schedule-after schedule))))
                 (:save-poll (moves c (gethash id (move-schedule-poll-saves schedule))))
                 (:after-poll
                  (loop for (slot reg) in (gethash id (move-schedule-poll-saves schedule))
                        do (egcl.abi::wasm-move c reg (wasm-place slot homes))))
                 (:stubs
                  (loop for (fail id recipe) in (nreverse stubs) do
                    (egcl.abi::wasm-label c fail)
                    (when recipe
                      (moves c (parallel-moves
                                (loop for (home from) in (frame-recipe-sources recipe)
                                      collect (list (list :slot home) from)))))
                    (egcl.abi::wasm-jump c (exit id exits)))
                  (loop for (label pairs target) in (move-schedule-stubs schedule) do
                    (egcl.abi::wasm-label c label)
                    (moves c pairs)
                    (egcl.abi::wasm-jump c target))))))
      (egcl.abi::emit-baseline-wasm64
       (cfg-definition cfg) (cfg-revision cfg) (core-function-arity core)
       (+ homes (assignment-spill-count plan)) ops
       (core-function-minimum core) (core-function-rest-p core)
       (machine-function-sites machine) #'encode source #'shuffle nil))))

;; Lisp waits for this compiler, and the time grows faster than the body.
;; At this size it is a second or two.
(defconstant +wasm-t2-operations+ 1000)

#+egcl
(defun optimize-wasm64 (fn core pools)
  "Compile CORE as T2, and make later calls of FN enter that."
  ;; A body that T2 does not support stays in T1. This can also interrupt
  ;; a compilation, whose settings it must not see.
  (when (<= (length (core-function-operations core)) +wasm-t2-operations+)
    (handler-case
        (let* ((egcl.abi::*structure-error-link* nil)
               (bytes (emit-assigned-wasm64
                       (build-assigned-machine core 1 1 :guard-fixnums :helper))))
          (egcl-prim:install-code fn (egcl-prim:install-code bytes pools 0 (length bytes))))
      (error () nil))))

#+egcl
(defun promote-wasm64 (fn)
  "The runtime calls this with a function whose T1 code is hot."
  (multiple-value-bind (core pools) (loaded-core fn)
    (when core (optimize-wasm64 fn core pools))))
