;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; Fixed-arity inline paths on the general SSA pipeline.
(in-package #:egcl.xc)

(defstruct inline-frame definition core base site packet instruction)

(defun check-inline-recipe (frames recipe)
  ;; A parent has completed the call only from the perspective of
  ;; liveness. The result home will be written by its T1 consumer.
  (let ((depth 0))
    (loop for (frame child) on frames
          for inst = (inline-frame-instruction frame)
          for forward = (and child (eq (instruction-op inst) :forward-call))
          for state = (if (and child (not forward)) (instruction-after inst) (instruction-before inst))
          ;; A forwarding parent has no continuation homes or packet.
          when forward do (assert (zerop (resume-state-depth state)))
          else do
            (incf depth (resume-state-depth state))
            (when (and child (eq (inline-frame-packet frame) :direct))
              (decf depth))
            (dolist (name (recovery-names state))
              (let ((home (ssa-name-variable name)))
                (unless (and child (member home (instruction-writes inst)))
                  (assert (assoc (+ (inline-frame-base frame) home)
                                 (frame-recipe-sources recipe)))))))
    (assert (= depth (frame-recipe-depth recipe)))))

(defun inline-frame-words (core)
  ;; Budget the complete T1 frame plus the real return PC and saved FP
  ;; of the next child. An exit may need only a prefix of this space.
  (+ 2 (* 2 (ceiling (core-function-homes core) 2))))

(defun inline-operation-p (op &optional keep-pools)
  (or (member op '(:constant :nil :copy :add :sub :logand :aref :poll
                   :label :jump :branch-nil :branch-eq :exit-ge :exit-lt
                   :read-special :write-special :call :save-call
                   :save-values :bind-values :return))
      ;; Declaration checks and their error arms refer to the owner's
      ;; truth symbol, expected type and function binding.
      (and keep-pools (member op '(:symbol :literal :fixnum-test :tag-test :numeric-failure)))))

(defun flatten-inline-path (path &optional x64 checked-leaf)
  "Each entry supplies (definition Core call-site), ending with a NIL site."
  (let ((sites (make-hash-table)) (guards (make-hash-table))
        (next 0) (words 0) ops)
    (labels ((emit (stack op &rest args)
               (setf (gethash (incf next) sites) (reverse stack))
               (push (list* next op args) ops))
             (expand (tail parents &optional consume)
               (destructuring-bind (definition core site) (first tail)
                 (let ((base words) (found nil) (binder nil) (originals (make-hash-table))
                       (labels (make-hash-table)) (join nil))
                   (assert (and (not (core-function-minimum core))
                                (not (core-function-rest-p core))
                                (<= 0 (core-function-arity core) (min 6 (core-function-homes core)))
                                (plusp (core-function-homes core))
                                (eq (not site) (null (rest tail)))))
                   ;; Check packet ownership before the parent's pending
                   ;; result could mask a child underflow.
                   (dolist (block (cfg-blocks (build-analyzed-ssa core definition 1)))
                     (dolist (inst (bb-instructions block))
                       (unless (eq (instruction-op inst) :commit)
                         (setf (gethash (instruction-id inst) originals) inst))))
                   (when (and checked-leaf (not site))
                     ;; The success path cannot read scratch homes written
                     ;; by the declaration checks that the guard replaces.
                     (let* ((body (car checked-leaf))
                            (live (instruction-live-before (gethash (caar body) originals))))
                       (loop for h from (core-function-arity core) below (core-function-homes core)
                             do (assert (not (mask-member-p h live))))
                       (setf core (copy-core-function core)
                             (core-function-operations core) body)))
                   (incf words (inline-frame-words core))
                   (assert (<= words egcl.abi::+home-limit+))
                   (flet ((home (n) (+ base n))
                          (rename (key)
                            (or (gethash key labels) (setf (gethash key labels) (gensym)))))
                     (assert (member (second (car (last (core-function-operations core))))
                                     '(:return :forward-call)))
                     (loop for ((id op . args) . remaining) on (core-function-operations core)
                           for contract = (egcl.abi::core-contract op)
                           for frame = (make-inline-frame :definition definition :core core
                                                         :instruction (gethash id originals)
                                                         :base base :site id :packet (eq op :save-call))
                           for stack = (cons frame parents)
                           when (and (inline-frame-instruction frame) (not (eql id (first binder)))) do
                       ;; A local dynamic record would have a different owner
                       ;; after recovery. Keep such callees out of this path.
                       (assert (or (inline-operation-p op (and x64 (null parents)))
                                   (and (eq op :forward-call) (eql id site) (null remaining))))
                       (multiple-value-bind (reads dst outputs immediate)
                           (egcl.abi::decode-operands contract args (core-function-homes core))
                         (let ((inputs (mapcar #'home reads)))
                           (cond
                             ((eql id site)
                              (assert (and (not found) (member op '(:call :save-call :forward-call))
                                           (not (member id (core-function-notinline core)))))
                              (setf found t)
                              (let ((child (second (second tail))))
                                (assert (= (length inputs) (core-function-arity child)))
                                (apply #'emit stack :inline-guard immediate inputs)
                                (setf (gethash next guards)
                                      (list* immediate (first (second tail))
                                             (when (null (third (second tail))) (cdr checked-leaf))))
                                ;; Rebuilt parents re-enter at the original CALL.
                                ;; A direct binder has no reserved packet there.
                                (when (eq op :save-call)
                                  (if (and x64 (eq (second (car remaining)) :bind-values))
                                      (setf binder (car remaining)
                                            (inline-frame-packet frame) :direct)
                                      (emit stack :save-values)))
                                (loop for src in inputs for dest from words
                                      do (emit stack :copy dest src))
                                (if (eq op :forward-call)
                                    (expand (rest tail) stack consume)
                                    (expand (rest tail) stack
                                        (lambda (results)
                                          ;; A miss still resumes the original child,
                                          ;; which reads every result at RETURN.
                                          (when (and (eq op :call) (rest results))
                                            (apply #'emit stack :inline-keep (rest results)))
                                          (cond (binder
                                                 ;; The selected call and its binder are
                                                 ;; adjacent. Each child return defines the
                                                 ;; parent's homes before the common join.
                                                 ;; Child and parent homes never overlap.
                                                 (let ((values-left results))
                                                   (dolist (out (cddr binder))
                                                     (if values-left
                                                         (emit stack :copy (home out) (pop values-left))
                                                         (emit stack :nil (home out))))
                                                   (when values-left
                                                     (apply #'emit stack :inline-keep values-left))))
                                                ((eq op :save-call)
                                                 (apply #'emit stack :inline-publish results))
                                                (results (emit stack :copy (home dst) (first results)))
                                                (t (emit stack :nil (home dst)))))))))
                             ((eq op :return)
                              (if consume
                                  (progn
                                    (funcall consume inputs)
                                    (when remaining
                                      (emit stack :jump (or join (setf join (gensym))))))
                                  (apply #'emit stack :return inputs)))
                             ((member op '(:label :jump :branch-nil :branch-eq :exit-ge :exit-lt))
                              (apply #'emit stack op
                                     (egcl.abi::encode-operands contract inputs nil nil
                                                                (rename immediate))))
                             (t (apply #'emit stack op
                                       (egcl.abi::encode-operands contract inputs
                                                                  (and dst (home dst))
                                                                  (mapcar #'home outputs) immediate)))))))
                     (assert (eq found (not (null site))))
                     ;; All child returns have already published their result
                     ;; in the parent's convention. Normal SSA construction
                     ;; merges the result and packet state at this join.
                     (when join (emit parents :label join)))))))
      (assert (<= 2 (length path) 16))
      (expand path nil)
      (values (make-core-function :arity (core-function-arity (second (first path)))
                                  :homes words :operations (nreverse ops))
              sites guards))))

(defun inline-exit-words (frames)
  ;; The last active frame ends at its final tagged home. Deeper
  ;; callees and the trailing alignment and linkage words are absent.
  (let ((leaf (car (last frames))))
    (+ (inline-frame-base leaf) (core-function-homes (inline-frame-core leaf)))))

(defun emit-inline-exit (c total frames)
  ;; Stage in increasing address order. No calls into Rust, allocation,
  ;; or safepoints until every T1 frame is live. Nothing below SP is read.
  (flet ((bytes (&rest octets) (apply #'egcl.abi::octets c octets))
         (word (v) (egcl.abi::little c v 4)))
    (incf *frame-exits*)
    (bytes #x49 #xff #x47 egcl.abi::+exec-deopts+)
    (bytes #x49 #x8b #xbf) (word egcl.abi::+exec-inline-data+) ; RDI
    (bytes #x48 #x8d #xb5) (word (* -8 total)) ; RSI
    (bytes #xb9) (word total) (bytes #xf3 #x48 #xa5)
    (loop for (frame child) on frames
          for base = (inline-frame-base frame)
          for core = (inline-frame-core frame)
          for homes = (core-function-homes core)
          for size = (egcl.abi::entry-frame-size homes nil) do
      (if (zerop base)
          (progn (bytes #x48 #x8d #xa5) (word (- size)))
          (progn
            (bytes #x55 #x48 #x89 #xe5)
            (egcl.abi::emit-stack-probes c size)
            (bytes #x48 #x81 #xec) (word size)
            (bytes #x49 #x8b #xb7) (word egcl.abi::+exec-inline-data+)
            (bytes #x48 #x81 #xc6) (word (* 8 (- total base homes)))
            (bytes #x48 #x8d #xbd) (word (* -8 homes))
            (bytes #xb9) (word homes) (bytes #xf3 #x48 #xa5)))
      (when child
        ;; The existing T1 CALL [RAX+5] will push its own mapped PC.
        ;; RAX names a private entry word only for this one instruction.
        (bytes #x4c #x8d #x1d) (word (+ 7 7 5 24))
        (bytes #x4d #x89 #x9f) (word egcl.abi::+exec-inline-entry+)
        (bytes #x49 #x8d #x87) (word (- egcl.abi::+exec-inline-entry+
                                       (- egcl.abi::+entry-offset+ egcl.abi::+callable-tag+))))
      (bytes #xe9)
      (egcl.abi::reference c (if child egcl.abi::+inline-call+ egcl.abi::+inline-leaf+)
                           (inline-frame-site frame))
      ;; Unreachable descriptor follows the unconditional branch.
      (word (inline-frame-definition frame)) (word 1) (word homes)
      (word (logior (core-function-arity core)
                    (cond ((not child) 0)
                          ((eq (inline-frame-packet frame) :direct) #x40000000)
                          ((inline-frame-packet frame) #x80000000)
                          (t 0))))
      (word base) (word total))))

(defun emit-assigned-for (machine &rest keys)
  "Emit an assigned machine through its target's bridge."
  (apply (ecase (machine-function-target machine)
           (:x64 'emit-assigned-x64)
           (:s390x 'emit-assigned-s390x)
           (:aarch64 'emit-assigned-aarch64)
           (:ppc64le 'emit-assigned-ppc64le))
         machine keys))

(defstruct inline-job path sites guards machine)

(defun prepare-inline-job (path target bank &optional builder)
  (assert (= (length path) (length (remove-duplicates path :key #'first))))
  ;; Only a job retaining the guard table can elide entry checks.
  ;; Consumers of flattened Core alone must still see the declaration.
  (let* ((leaf (second (car (last path))))
         (checked (when (and (eq target :x64)
                             (eq :symbol (second (car (core-function-operations leaf)))))
                    (multiple-value-bind (body checks) (integer-entry-checks leaf)
                      (and checks (cons body checks))))))
    (multiple-value-bind (core sites guards) (flatten-inline-path path (eq target :x64) checked)
      (let ((machine (if builder
                         (funcall builder core sites)
                         (build-assigned-machine core (caar path) 1 :target target
                                                 :bank bank :guard-fixnums t))))
        (assert (eq target (machine-function-target machine)))
        (make-inline-job :path path :sites sites :guards guards :machine machine)))))

(defun redundant-binding-guards (machine)
  ;; A clone checks the same slot and expected definition as its origin.
  ;; In the single-mutator window the binding cannot change along a
  ;; straight-line path of native operations whose misses leave T2.
  ;; Every label (including the scalar tail), poll, call, template or
  ;; unknown operation ends the proof. Keep each arithmetic guard.
  (let* ((cfg (machine-function-cfg machine))
         (origins (cfg-origins cfg))
         (sites (machine-function-sites machine))
         (checked nil) (redundant nil))
    (when (and origins (eq :x64 (machine-function-target machine)))
      (loop for (id kind) in (core-function-operations (cfg-core cfg))
            for origin = (gethash id origins)
            for op = (gethash id sites)
            do (cond ((and origin (eq kind :inline-guard))
                      (if (eql checked origin)
                          (push id redundant)
                          (setf checked origin)))
                     ((not (and op (member (machine-op-opcode op)
                                           '(:copy :literal :add :sub :logand :vector-read
                                             :guard-add :guard-sub :guard-aref))))
                      (setf checked nil)))))
    redundant))

(defun emit-inline-argument-checks (machine id checks c load store fail)
  ;; Clones can share the binding proof but each iteration has its own
  ;; argument ranges and recovery locations before the original CALL.
  (let* ((cfg (machine-function-cfg machine))
         (homes (core-function-homes (cfg-core cfg)))
         (op (loop for block across (machine-function-blocks machine)
                   thereis (find id block :key (lambda (op) (instruction-id (machine-op-source op))))))
         (args (cdr (instruction-args (machine-op-source op))))
         (recipes (assignment-recipes (machine-function-assignment machine)))
         (recipe (gethash (list (cfg-definition cfg) 1 id :before) recipes)))
    (loop for (arg low high) in checks
          for fact = (nth arg (machine-op-interval-proof op))
          for known = (integer-fact-p fact)
          for src = (second (assoc (nth arg args) (frame-recipe-sources recipe)))
          unless (and known (<= low (car fact) (cdr fact) high)) do
            (assert src)
            (encode-interval-branch c homes load store (list src low high (and known :tag)) fail))))

(defun emit-inline-job (job &optional helper)
  (let* ((machine (inline-job-machine job))
         (cfg (machine-function-cfg machine))
         (core (cfg-core cfg))
         (definition (cfg-definition cfg))
         (sites (inline-job-sites job))
         (guards (inline-job-guards job))
         (redundant (redundant-binding-guards machine))
         (misses nil)
         (s390x (eq :s390x (machine-function-target machine)))
         ;; Leaf paths have no collection point. Restore all live words,
         ;; then initialize the remaining T1 homes only on a miss.
         (roots (and helper (eq :x64 (machine-function-target machine))
                     (not (machine-function-entry-checks machine))
                     (not (cfg-origins cfg))
                     (every (lambda (op)
                              (member (second op) '(:inline-guard :constant :nil :copy
                                                     :add :sub :logand :return)))
                            (core-function-operations core))
                     (make-hash-table)))
         (recipes (assignment-recipes (machine-function-assignment machine))))
    ;; Each cloned site has its own allocated recipe, but still names
    ;; the original logical stack and the same guarded definition.
    (labels ((original (id)
               (or (and (cfg-origins cfg) (gethash id (cfg-origins cfg))) id))
             (record-poll (id c)
               ;; SERVICE-POLL just recorded the actual return PC. A
               ;; rotated loop can emit several polls for one Core site.
               (let ((chain (gethash (original id) sites)))
                 (when (cdr chain)
                   (let ((pc (first (egcl.abi::body-code-calls c))))
                     (assert (logbitp 31 pc))
                     (dolist (frame chain)
                       (push (list (logand #x7fffffff pc)
                                   (inline-frame-definition frame)
                                   (inline-frame-site frame))
                             (egcl.abi::body-code-inline-polls c)))))))
             (exit-at (id c load store)
               (let ((recipe (gethash (list definition 1 id :before) recipes))
                     (frames (gethash (original id) sites)))
                 (check-inline-recipe frames recipe)
                 (if s390x
                     (progn (funcall 'restore-tagged-homes-s390x c core recipe load store)
                            (funcall 'emit-inline-exit-s390x c (core-function-homes core) frames))
                     (let ((total (inline-exit-words frames)))
                       ;; Spill sources still use the full physical frame.
                       (restore-tagged-homes c core recipe load store)
                       (when roots (x64-clear-recovery-holes c total recipe))
                       ;; A persistent miss retires this exact helper.
                       ;; Child operation numbers are not caller sites.
                       (when helper (x64-helper-miss c))
                       (emit-inline-exit c total frames)))))
             (encode (kind id c load store)
               (ecase kind
                 (:entry
                  ;; Only the root exists before the first operation.
                  ;; Flattening numbers sites from one. Rotation may
                  ;; place the old latch jump first in machine order.
                  (let ((root (first (gethash 1 sites))))
                    (assert (and root (zerop (inline-frame-base root))))
                    (if s390x
                        (funcall 'emit-inline-exit-s390x c (core-function-homes core) (list root))
                        (emit-inline-exit c (core-function-homes (inline-frame-core root)) (list root)))))
                 (:guard
                  (destructuring-bind (slot expected &rest checks) (gethash (original id) guards)
                    (assert (or helper (null checks)))
                    (when (and (null checks) (member id redundant)) (return-from encode nil))
                    (let ((fail (gensym)))
                      (cond
                        (helper
                         ;; The owner pins this local import and expands
                         ;; the padded guard after checking the ticket.
                         (unless (member id redundant) (x64-guard-binding c slot fail 0))
                         (when checks
                           (emit-inline-argument-checks machine id checks c load store fail)))
                        (s390x
                            ;; LGRL R8,slot; CGRL R8,expected; BRCL 7,fail.
                            (egcl.abi::octets c #xc4 #x88) (egcl.abi::reference c 5 slot)
                            (egcl.abi::octets c #xc6 #x88) (egcl.abi::reference c 6 expected)
                            (egcl.abi::octets c #xc0 #x74) (egcl.abi::reference c 0 fail))
                        (t
                            (egcl.abi::octets c #x4c #x8b #x1d) (egcl.abi::reference c 5 slot)
                            (egcl.abi::octets c #x4c #x3b #x1d) (egcl.abi::reference c 6 expected)
                            (egcl.abi::octets c #x0f #x85) (egcl.abi::reference c 0 fail)))
                      (push (cons fail id) misses))))
                 (:exit (exit-at id c load store))
                 (:stubs
                  ;; A hit falls through. The miss edge still reads the
                  ;; allocation at the guard, before any child moves.
                  (loop for (label . site) in (nreverse misses) do
                    (egcl.abi::mark-label c label)
                    (exit-at site c load store))))))
      ;; Helper calls left on the error path can target the image
      ;; outside the near window. Reserve space for wide slot loads.
      (apply #'emit-assigned-for machine :inline-encoder #'encode
             (append (when (eq :x64 (machine-function-target machine))
                       (list :inline-poll #'record-poll))
                     (when helper (list :helper-backoff t :inline-roots roots)))))))

(defun compile-inline-path (path &key (bank (register-bank :x64)))
  (emit-inline-job (prepare-inline-job path :x64 bank)))
