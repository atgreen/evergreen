;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; Target selection on pruned SSA. Keep the original instruction on
;;; every operation for effects, packet state and recovery positions.
(in-package #:egcl.xc)

;; Both the hosted compiler and the resident worker require the same
;; evidence before choosing a single dominant operand pair.
(defconstant +minimum-profile-samples+ 256)

(defun dominant-profile-p (hits samples &optional (minimum +minimum-profile-samples+))
  (and (>= samples minimum) (>= (* 100 hits) (* 95 samples))))

#+egcl
(defun reduction-chunk-guard (ops rest check update read)
  ;; T means the encoder's fixnum overflow guard suffices. A narrower
  ;; assertion needs room for the largest possible chunk. Since bytes
  ;; are nonnegative this proves every intermediate result fits too.
  (if (null check) t
      (let* ((truth (find :symbol rest :key #'instruction-op))
             (start (and truth (member (instruction-id truth) ops :key #'first)))
             (args (instruction-args check))
             (low (fourth args)) (high (fifth args)))
        (when (and (integer-assertion-tail start)
                   (eql (first (second start)) (instruction-id check))
                   (eq (copy-source (first (instruction-inputs check)))
                       (first (instruction-results update)))
                   (= 1 (count :symbol rest :key #'instruction-op))
                   (= 1 (count :branch-nil rest :key #'instruction-op)))
          (cond ((and (eql low +fix-low+) (eql high +fix-high+)) t)
                ((and read (integerp low) (integerp high) (<= +fix-low+ low high +fix-high+)
                      (<= (* 255 egcl.abi::+reduction-chunk+) (- high low)))
                 (list (fourth (first start)) low (- high (* 255 egcl.abi::+reduction-chunk+)))))))))

#+egcl
(defun reduction-loop-guard (ops insts induction read update)
  (let* ((test (induction-test induction))
         (rest (member test insts))
         (check (find :fixnum-test rest :key #'instruction-op)))
    (and (eq :poll (instruction-op (second insts)))
         (loop for inst in (cddr insts) until (eq inst test)
               always (eq :copy (instruction-op inst)))
         (member update rest)
         (member (induction-update induction) rest)
         (or (null read) (member read rest))
         (loop for inst in (rest rest)
               always (or (eq inst read) (eq inst update)
                          (eq inst (induction-update induction))
                          (member (instruction-op inst) '(:label :jump :copy :constant))
                          (and check (or (eq inst check)
                                         (member (instruction-op inst) '(:symbol :branch-nil))))))
         (reduction-chunk-guard ops rest check update read))))

#+egcl
(defun reduction-seed (head iv sum)
  (let ((entry (find-if-not (lambda (edge) (eq edge (induction-latch iv)))
                            (bb-incoming head))))
    (nth (position sum (bb-parameters head)) (arc-arguments entry))))

#+egcl
(defun reduction-representation (head iv sum update input)
  ;; NIL retains the original tagged arithmetic and error order.
  (let ((origin (ssa-name-origin input)) (stride (induction-stride iv))
        (counter (induction-counter iv)) (incoming (bb-parameters head)))
    (cond
      ((and (instruction-p origin) (eq :aref (instruction-op origin)))
       (let* ((args (instruction-inputs origin)) (array (first args)))
         (when (and (= stride 1) (eq :add (instruction-op update))
                    (eq (copy-source (second args)) counter)
                    (member array incoming)
                    (not (member array (list counter sum (induction-bound iv)))))
           (values :octet-sum (ssa-name-variable array) origin))))
      ((and (eq egcl.abi::*machine-target* :x64)
            (plusp stride) (zerop (logand stride (1- stride))))
       ;; The encoder divides a tagged distance by 2*stride with one shift.
       (let ((op (instruction-op update)) (shift (integer-length stride))
             (literal (literal-step input)))
         (cond ((eq input counter) (values :integer-reduce (list op :index shift)))
               (literal (values :integer-reduce (list op :literal shift literal)))
               ;; Unknown arguments may also be a double accumulator. Keep
               ;; live transfer and floating specialization available.
               ((and (member input incoming) (literal-step (reduction-seed head iv sum)))
                (values :integer-reduce (list op :invariant shift) nil (ssa-name-variable input)))))))))

#+egcl
(defun reduction-plan (ops region)
  (let* ((head (natural-loop-header region))
         (iv (counted-induction region :guarded-real-test t)))
    (unless (and iv (member (induction-bound iv) (bb-parameters head)))
      (return-from reduction-plan nil))
    (multiple-value-bind (sum update input) (loop-reduction region iv)
      (unless sum (return-from reduction-plan nil))
      (multiple-value-bind (kind detail read term)
          (reduction-representation head iv sum update input)
        (unless kind (return-from reduction-plan nil))
        (let* ((insts (loop for b in (natural-loop-blocks region) append (bb-instructions b)))
               (label (first insts))
               (flag (first (instruction-writes (or read update))))
               (guard (and (eq :label (instruction-op label))
                           (not (mask-member-p flag (bb-live-in head)))
                           (reduction-loop-guard ops insts iv read update))))
          (when guard
            (let* ((i (ssa-name-variable (induction-counter iv)))
                   (limit (ssa-name-variable (induction-bound iv)))
                   (s (ssa-name-variable sum))
                   (outputs (list flag i s))
                   (kernel (if read
                               (list kind outputs detail i limit s)
                               (list* kind detail outputs i limit s (when term (list term))))))
              (values label flag i limit s guard kernel))))))))

#+egcl
(defun reduction-candidate-p (ops integers)
  ;; Avoid building an extra graph while compiling unrelated helpers.
  ;; A simple scalar series has exactly two arithmetic updates. A
  ;; packed sum may copy the value between the load and addition.
  (and (find :jump ops :key #'second)
       (or (find :exit-ge ops :key #'second) (find :branch-real-ge ops :key #'second))
       (if (find :aref ops :key #'second)
           (loop for (row . tail) on ops
                 thereis (and (eq :aref (second row))
                              (eq :add (second (find-if-not (lambda (op) (eq :copy (second op)))
                                                           tail)))))
           (and integers (eq egcl.abi::*machine-target* :x64)
                (= 2 (count-if (lambda (row) (member (second row) '(:add :sub))) ops))
                (= 1 (count-if (lambda (row) (member (second row) '(:exit-ge :branch-real-ge))) ops))))))

#+egcl
(defun lower-loop-reduction (core &optional (integers t))
  (let ((ops (core-function-operations core)))
    ;; T1 also calls this pass. Avoid building a graph for unrelated
    ;; helpers, and preserve the original if T2 cannot model a primitive.
    (when (reduction-candidate-p ops integers)
      (handler-case
          (dolist (region (nth-value 1 (build-loop-ssa core 1 1)))
            (multiple-value-bind (label flag i limit sum guard kernel) (reduction-plan ops region)
              (when (and label (or integers (eq (first kernel) :octet-sum)))
                (let* ((id (loop for op in ops maximize (first op)))
                       (tail (member (instruction-id label) ops :key #'first))
                       (scalar (first (instruction-args label)))
                       (chunk (gensym)) (body (copy-core-function core)))
                  (flet ((new (op &rest args) (list* (incf id) op args)))
                    ;; Preserve the original frame and every recovery ID.
                    ;; The scalar header also reconstructs any temporaries
                    ;; needed by the exit when the last chunk is exact.
                    (setf (core-function-operations body)
                          (append (ldiff ops tail)
                                  (list (new :label chunk) (new :poll))
                                  ;; FLAG is dead at the scalar header. Reuse it as
                                  ;; scratch without changing the recovery frame.
                                  (when (consp guard)
                                    (destructuring-bind (truth low high) guard
                                      (list (new :symbol flag truth)
                                            (new :fixnum-test flag sum flag low high)
                                            (new :branch-nil flag scalar))))
                                  (list (apply #'new kernel)
                                        (new :branch-nil flag scalar)
                                        (new :branch-eq i limit scalar)
                                        (new :jump chunk))
                                  tail))
                    (return body))))))
        (t2-decline () nil)))))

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

(defun primary-leaf-values (body count)
  ;; The continuation in home zero is private. Track only argument
  ;; projections and immediate values through the short return prefix.
  (let ((ret (cdar (last body))) (locals nil))
    (unless (and (eq :return (first ret)) (<= (length (rest ret)) 3)
                 (<= (length body) 3))
      (return-from primary-leaf-values nil))
    (flet ((source (home)
             (or (cdr (assoc home locals))
                 (and (<= 1 home) (< home count) (list :argument home))
                 (return-from primary-leaf-values nil))))
      (dolist (inst (butlast body))
        (let ((dst (third inst)) (arg (fourth inst)))
          (unless (and (integerp dst) (>= dst count))
            (return-from primary-leaf-values nil))
          (push (cons dst
                      (case (second inst)
                        (:copy (source arg))
                        (:nil '(:nil))
                        (:constant
                         (unless (typep arg 'fixnum) (return-from primary-leaf-values nil))
                         (list :constant arg))
                        (otherwise (return-from primary-leaf-values nil))))
                locals)))
      (cons :values (mapcar #'source (rest ret))))))

(defun primary-leaf-operation (core count)
  ;; The leading argument is the next-method continuation. Only accept
  ;; entire effect-free leaves, including the dead BLOCK exit suffix.
  (when (and (member count '(2 3)) (fixed-core-p core count)
             (null (core-function-notinline core)))
    (let* ((ops (core-function-operations core))
           (body (butlast ops 2)) (first (cdar body))
           (ret (cdr (car (last body)))) (op (cdadr body)))
      (when (and (eq :label (second (car (last ops 2))))
                 (equal (cdr (car (last ops))) '(:return-saved)))
        (if (and (= count 3) (= 3 (length body))
                 (eq :constant (first first)) (typep (third first) 'fixnum)
                 (>= (second first) count) (member (first op) '(:add :sub))
                 (equal ret (list :return (second op)))
                 (eql 2 (third op)) (eql (second first) (fourth op)))
            (list (first op) (third first))
            (primary-leaf-values body count))))))

(defconstant +helper-sample-width+ 6)

(defun helper-retry-p (observations)
  ;; Operation zero requests a compilation without unsampled guesses.
  (loop for i from 0 below (length observations) by +helper-sample-width+
        thereis (eql 0 (aref observations i))))

#+egcl
(defun word-inline-operands-p (site observations)
  ;; A target profile alone suffices for calls without a tag sampler.
  ;; For sampled calls respect the same filtered counts as arithmetic,
  ;; including a zero numerator after an integer guard failed.
  (loop for i from 0 below (length observations) by +helper-sample-width+
        when (eql (aref observations i) site)
          return (dominant-profile-p (aref observations (1+ i))
                                     (aref observations (+ i 2)) 32)
        finally (return t)))

#+egcl
(defun profiled-fixnum-pair-p (site observations)
  (loop for i from 0 below (length observations) by +helper-sample-width+
        when (eql (aref observations i) site)
          return (dominant-profile-p (aref observations (1+ i)) (aref observations (+ i 2)))))

#+egcl
(defun profiled-heap-pair-p (site observations)
  (and site
       (loop for i from 0 below (length observations) by +helper-sample-width+
             for samples = (aref observations (+ i 2))
             ;; Like mixed arithmetic this has a local fallback. A
             ;; typical first promotion precedes the 256th sample.
             thereis (and (eql (aref observations i) site)
                          (dominant-profile-p (aref observations (+ i 4)) samples 32)))))

(defun masked-index-minimum (index)
  ;; LOGAND with a nonnegative constant bounds any successful result,
  ;; even for negative or bignum inputs. The tagged size must fit imm32.
  (let ((op (ssa-name-origin (copy-source index))))
    (when (and (instruction-p op) (eq :logand (instruction-op op)))
      (loop for arg in (instruction-inputs op)
            for mask = (literal-step arg)
            when (typep mask '(integer 0 #x3ffffffe)) return (1+ mask)))))

(defvar *speculate-unsampled* t
  "Guess fixnum operands for helper + and - sites with no tag samples on
a first attempt. A failed guess is logged, and the retry guesses nowhere.")

(defun fixnum-guess-plausible-p (inst)
  ;; A constant operand that is not a fixnum (a double literal, a boxed
  ;; literal or a symbol) would miss at once. Computed values may be anything.
  (every (lambda (name)
           (let ((origin (ssa-name-origin (copy-source name))))
             (not (and (instruction-p origin)
                       (case (instruction-op origin)
                         (:constant (not (typep (instruction-immediate origin) '(signed-byte 63))))
                         ((:literal :symbol :string :character :words-double :make-complex) t))))))
         (tagged-operands (instruction-inputs inst))))

(defun apply-operand-observations (cfg observations &optional helper-array-p)
  ;; IDs refer to one unchanged Core body. The opcode determines
  ;; whether the first two hit counts represent octet and simple-vector
  ;; layouts (AREF) or fixnum and mixed single-float pairs (arithmetic).
  ;; A helper request with no row for an operation has never sampled it.
  ;; Assume fixnum there unless the request marks a retry (operation 0).
  ;; A retry follows a logged miss and uses only sampled evidence.
  (when (and helper-array-p *speculate-unsampled*)
    (let ((rows (make-hash-table)) (generic nil) (arithmetic (make-hash-table)))
      (dolist (block (cfg-blocks cfg))
        (dolist (inst (bb-instructions block))
          (when (member (instruction-op inst) '(:add :sub))
            (setf (gethash (instruction-id inst) arithmetic) t))))
      ;; A sampled + or - that already saw non-fixnum operands shows float
      ;; or bignum traffic in this body. Guess nowhere unsampled then.
      (loop for i from 0 below (length observations) by +helper-sample-width+
            for site = (aref observations i)
            do (cond ((eql 0 site) (setf generic t))
                     (t (setf (gethash site rows) t)
                        (when (and (gethash site arithmetic)
                                   (< (aref observations (1+ i)) (aref observations (+ i 2))))
                          (setf generic t)))))
      (unless generic
        (dolist (block (cfg-blocks cfg))
          (dolist (inst (bb-instructions block))
            (when (and (member (instruction-op inst) '(:add :sub))
                       (instruction-before inst)
                       (not (gethash (instruction-id inst) rows))
                       (fixnum-guess-plausible-p inst))
              (setf (instruction-tag-hint inst) '((0 0)))))))))
  (when observations
    (let ((sites (make-hash-table)))
      (loop for i from 0 below (length observations) by (if helper-array-p +helper-sample-width+ 3)
            for samples = (aref observations (+ i 2))
            for site = (aref observations i)
            do (cond ((dominant-profile-p (aref observations (1+ i)) samples)
                      (setf (gethash site sites) t))
                     ((and helper-array-p (dominant-profile-p (aref observations (+ i 3)) samples))
                      (setf (gethash site sites) :secondary))
                     ((and helper-array-p (dominant-profile-p (aref observations (+ i 4)) samples))
                      (setf (gethash site sites) :tertiary))
                     ((and helper-array-p (dominant-profile-p (aref observations (+ i 5)) samples))
                      (setf (gethash site sites) :string))
                     ((and helper-array-p (>= samples 32)
                           (>= (* 4 (aref observations (+ i 3))) samples))
                      (setf (gethash site sites) :mixed-add))))
      (dolist (block (cfg-blocks cfg))
        (dolist (inst (bb-instructions block))
          (when (and helper-array-p (member (instruction-op inst) '(:aref :store)))
            ;; Observations select a guard. A miss resumes before the access.
            (case (gethash (instruction-id inst) sites)
              ((t) (setf (instruction-layout-hint inst) egcl.abi::+octet-vector-layout+))
              (:tertiary (setf (instruction-layout-hint inst) egcl.abi::+u16-vector-layout+))
              (:string
               (when (eq (instruction-op inst) :aref)
                 (setf (instruction-layout-hint inst) egcl.abi::+string-layout+)))
              (:secondary
               (when (funcall helper-array-p block (instruction-inputs inst))
                 (setf (instruction-layout-hint inst) egcl.abi::+simple-vector-layout+)))))
          (when (member (instruction-op inst) '(:add :sub :rational-product :integer-product))
            (case (gethash (instruction-id inst) sites)
              ((t) (setf (instruction-tag-hint inst) '((0 0))))
              ((:mixed-add :secondary)
               (when (eq (instruction-op inst) :add)
                 (setf (instruction-tag-hint inst)
                       (list (list 0 egcl.abi::+single-tag+) (list egcl.abi::+single-tag+ 0)))))))))
      sites)))

(defun apply-array-observations (cfg observations)
  ;; Hint only array reads, for a target that specializes nothing else. A
  ;; guard miss resumes T1 before the access.
  (let ((*speculate-unsampled* nil))
    (declare (special *speculate-unsampled*))
    (apply-operand-observations cfg observations (constantly t)))
  (dolist (block (cfg-blocks cfg))
    (dolist (inst (bb-instructions block))
      (unless (eq (instruction-op inst) :aref)
        (setf (instruction-tag-hint inst) nil (instruction-layout-hint inst) nil)))))

(defstruct machine-op source opcode inputs outputs immediate tie clobbers (fixnum-mask 0)
  no-overflow interval-proof in-bounds)
(defstruct machine-function cfg target regions blocks sites single-runs liveness assignment entry-checks
  osr-headers fixnum-entries reused-blocks unused-store-results scalar-edges index-ranges
  ;; :YES or :NO once allocation decides whether call results are free.
  free-call-results)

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
              ((:s390x :aarch64) (typep value '(signed-byte 31)))
              ((:ppc64le :wasm64) (typep value '(signed-byte 31))))
        (ash value 1)))))

;;; What a port's T2 code can do, for selection, liveness and assignment.
;;; These run before any assigned bridge is loaded (T2-stack has none),
;;; so the set is keyed by target here rather than kept in a T2-TARGET.
;;;   :TWO-ADDRESS      ALU instructions overwrite their left input, so
;;;                     the result prefers that input's register and SUB
;;;                     cannot reuse its right input as the result
;;;   :REAL-COMPARE     :BRANCH-REAL-GE compares proven fixnums inline and
;;;                     reaches the numeric helper from a cold stub
;;;   :ENTRY-CHECKS     the entry of a plain loop body can test the tags
;;;                     of declared and loop-bound arguments once
(defparameter *target-capabilities*
  '((:x64 :two-address :real-compare :entry-checks)
    (:s390x :two-address :real-compare :entry-checks)))

(defun target-capable-p (target capability)
  (member capability (cdr (assoc target *target-capabilities*))))

(defun two-address-tie (target)
  ;; AArch64 encodes a separate destination; tying it there would only
  ;; cost a move.
  (when (target-capable-p target :two-address) 0))

;;; Properties of selected opcodes. Analyses ask MACHINE-OPCODE-P rather
;;; than keeping their own lists.
;;;   :GUARD          checks its inputs and exits to T1 on a miss
;;;   :PURE           proven arithmetic or a move: removable when unused
;;;   :INLINE-RUN     clobbers nothing that a fused inline run must keep
;;;   :NUMBERED       local value numbering may reuse an earlier result
;;;   :FIXNUM-RESULT  a successful result is a fixnum
;;;   :CHECKED-INDEX  bounds-checks its vector index
(defparameter *machine-opcodes*
  '((:copy :pure :inline-run)
    (:literal :pure :inline-run :fixnum-result)
    (:add :pure :inline-run :numbered :fixnum-result)
    (:sub :pure :inline-run :numbered :fixnum-result)
    (:logand :pure :inline-run :numbered :fixnum-result)
    (:logior :pure :numbered :fixnum-result)
    (:logxor :pure :numbered :fixnum-result)
    (:vector-read :inline-run)
    (:guard-add :guard :inline-run :numbered :fixnum-result)
    (:guard-sub :guard :inline-run :numbered :fixnum-result)
    (:guard-aref :guard :inline-run :checked-index)
    (:guard-octet-store :guard :checked-index)
    (:guard-u16-store :guard :checked-index)
    (:guard-vector-store :guard :checked-index)
    (:guard-word :guard :fixnum-result)
    (:guard-product :guard :fixnum-result)
    (:guard-field :guard)))

(defun machine-opcode-p (opcode property)
  (member property (cdr (assoc opcode *machine-opcodes*))))

(defun guarded-operation-p (op)
  (machine-opcode-p (machine-op-opcode op) :guard))

(defun array-layouts ()
  (list egcl.abi::+simple-vector-layout+ egcl.abi::+octet-vector-layout+ egcl.abi::+u16-vector-layout+ egcl.abi::+bit-vector-layout+
        egcl.abi::+latin1-string-layout+ egcl.abi::+bmp-string-layout+ egcl.abi::+string-layout+))

(defvar *allocated-tests* t "Consume allocated operands in loop tests.")
(defvar *split-polls* t "Save allocated roots only when a standalone poll calls the runtime.")
(defvar *select-data-moves* t "Enable allocated copies and constants in optimized jobs.")

(defvar *split-arithmetic* t "Preserve registers on generic fixnum hits.")
(defvar *select-leaves* t "Select noncalling operations with reserved scratch only.")

(defvar *guard-immediates* nil
  "Give a guarded + or - with a literal fixnum right operand an immediate
instead of a second input. Bound for helper compilations.")

(defun leaf-operation-p (op target)
  (or (member op '(:nil :symbol :car :cdr :branch-nil :check-end
                   :complex-real :complex-imag :double-low :double-high
                   :bits-single :single-bits :char-code :code-char :tag-test
                   :logand :ash-right))
      (and (member target '(:s390x :aarch64 :ppc64le :wasm64))
           (member op '(:require-cons :character :string :literal :fixnum-test)))
      (and (eq target :aarch64) (eq op :try-ash))
      ;; Helpers take nothing from WebAssembly locals, and only a poll or
      ;; a Lisp call can collect.
      (and (eq target :wasm64)
           (member op '(:array-size :svref :char :schar :aref :store :svstore :char-store :schar-store
                        :words-double :make-complex :vector-call :structure :key-call
                        :symbol-cell :real-compare :read-special :function)))
      (and (eq target :x64)
           (member op '(:require-cons :character :string :literal :fixnum-test
                        :array-size :svref :char :schar :try-ash :divide-immediate :bit-measure :fixnum-divide :literal-test)))))

(defun singleton-integer (fact)
  (and (integer-fact-p fact) (= (car fact) (cdr fact)) (car fact)))

(defun masked-multiplier (value mask)
  ;; All operations through the final AND preserve congruence modulo
  ;; 2^width. Include holes in the mask because carries can cross them.
  (when value
    (let* ((width (max 1 (integer-length mask)))
           (sign (ash 1 (1- width)))
           (signed (- (logand value (1- sign)) (logand value sign))))
      (when (typep signed '(signed-byte 32)) signed))))

(defun select-operation (inst target analysis &optional guard-fixnums)
  (let* ((op (instruction-op inst))
         (inputs (tagged-operands (instruction-inputs inst)))
         (outputs (tagged-operands (instruction-results inst)))
         (fold (and analysis (gethash inst (range-analysis-constants analysis))))
         (product (and (or (and (eq target :x64) (member op '(:rational-product :integer-product)))
                           (and (eq target :s390x) (eq op :rational-product)))
                       analysis *select-leaves* (gethash inst (range-analysis-inputs analysis))))
         (left-shift (and product (product-left-shift (first product) (second product))))
         (factor (and product (not left-shift) (bounded-product-factor (first product) (second product))))
         (shift (and (eq op :ash-right) (member target '(:x64 :s390x)) analysis *select-leaves*
                     (let ((rhs (second (gethash inst (range-analysis-inputs analysis)))))
                       (and (integer-fact-p rhs) (= (car rhs) (cdr rhs))
                            (<= 0 (car rhs) 62) (car rhs))))))
    (cond
      ((and (member target '(:x64 :aarch64)) (eq op :field-inline))
       (assert (instruction-before inst))
       (let* ((imm (instruction-immediate inst)) (bounds (field-write-bounds imm))
              (value (and bounds analysis (first (gethash inst (range-analysis-inputs analysis))))))
         (make-machine-op :source inst :opcode :guard-field :inputs inputs :outputs outputs
                          :interval-proof (when (integer-fact-p value)
                                            (if (<= (first bounds) (car value) (cdr value) (second bounds))
                                                :range :tag))
                          :immediate imm :clobbers '(:flags))))
      ((and (eq target :x64) (eq op :word-inline))
       (assert (instruction-before inst))
       (destructuring-bind (slot expr bounds) (instruction-immediate inst)
         (let* ((facts (and analysis (gethash inst (range-analysis-inputs analysis))))
                ;; Range inputs also include the trailing effect token.
                (proved (and (= (length inputs) (length bounds))
                             (>= (length facts) (length bounds))
                             (loop for fact in facts for pair across bounds always
                               (or (eq pair :any)
                                   (and (integer-fact-p fact)
                                        (or (null pair)
                                            (<= (first pair) (car fact) (cdr fact) (second pair)))))))))
           (make-machine-op :source inst :opcode :guard-word :inputs inputs :outputs outputs
                            :immediate (list slot expr (unless proved bounds)
                                             (mapcar #'singleton-integer facts))
                            :clobbers '(:flags)))))
      ;; A terminal register-only return has no scratch growth helper
      ;; and no continuation. The fixed shuffle consumes allocated inputs.
      ((and (eq op :return) (<= (length inputs) 3))
       (make-machine-op :source inst :opcode :template :inputs inputs))
      ;; The guard compares through the reserved scratch (R11 or R8). Only its exit
      ;; consumes the frame recipe, so live values can span the hit.
      ((and (member target '(:x64 :s390x :aarch64 :ppc64le)) (eq op :inline-guard))
       (make-machine-op :source inst :opcode :template :inputs inputs
                        :interval-proof (and analysis (eq target :x64)
                                             (gethash inst (range-analysis-inputs analysis)))
                        :clobbers (ecase target
                                    (:s390x '(:flags :r8))
                                    (:aarch64 '(:flags :x9))
                                    (:ppc64le '(:flags :r12))
                                    (:x64 '(:flags :r11)))))
      ((and analysis (member op '(:single-add :single-mul)))
       (make-machine-op :source inst :opcode :template :inputs inputs :outputs outputs
                        :clobbers '(:flags :single-scratch)))
      ((and *allocated-tests* (or analysis guard-fixnums)
            (member op '(:exit-ge :exit-lt :short-group :full-group :branch-eq)))
       (assert (and (= 2 (length inputs)) (null outputs)))
       (make-machine-op :source inst :opcode :template :inputs inputs :clobbers '(:flags)))
      ((and *select-leaves* *split-arithmetic* (eq op :aref) (eq target :x64) analysis
            ;; A profiled layout takes the speculative guard below instead.
            (not (member (instruction-layout-hint inst) (array-layouts)))
            (instruction-before inst) (= 2 (length inputs)) (= 1 (length outputs))
            (fourth (instruction-args inst)))
       ;; The layout dispatch, displacement and index checks use only RAX
       ;; and R11. A failure leaves the frame through its linked handler.
       ;; Only a double-float element calls out, to box it, from a cold
       ;; stub that saves the live registers of the Before snapshot.
       (make-machine-op :source inst :opcode :leaf :inputs inputs :outputs outputs
                        :clobbers '(:rax :r11 :flags :slow-arithmetic)))
      ((and *select-leaves* (eq op :function) (eq target :x64) (or analysis guard-fixnums)
            (null inputs) (= 1 (length outputs)))
       ;; One RIP-relative load of the linked function cell.
       (make-machine-op :source inst :opcode :leaf :outputs outputs :clobbers '(:rax)))
      ((and *select-leaves* *split-arithmetic* (eq op :read-special) (eq target :x64) analysis
            (instruction-before inst) (null inputs) (= 1 (length outputs)))
       ;; The global cache probe is inline. A bound or unbound variable
       ;; takes a cold, noncollecting control call that saves the live
       ;; registers of the Before snapshot.
       (make-machine-op :source inst :opcode :leaf :outputs outputs
                        :clobbers '(:rax :flags :slow-arithmetic)))
      ((and *select-leaves* (eq op :cons) (member target '(:x64 :wasm64)) (or analysis guard-fixnums)
            (instruction-before inst) (= 2 (length inputs)) (= 1 (length outputs)))
       ;; Inline bump allocation. RAX holds the new cell before either
       ;; operand is stored through RDX. Only exhaustion polls, from a
       ;; cold path that saves the live registers of the Before snapshot.
       (make-machine-op :source inst :opcode :leaf :inputs inputs :outputs outputs
                        :clobbers (if (eq target :wasm64) '(:slow-poll) '(:rax :flags :slow-poll :fixed 2))))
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
      ;; A signed fixnum OR or XOR stays in range. Only bypass the
      ;; exact integer helper when *both* tags are proved on this path.
      ((and analysis
            (or (gethash inst (range-analysis-safe analysis))
                (and (member target '(:x64 :s390x)) (member op '(:logior :logxor))
                     (let ((ranges (gethash inst (range-analysis-inputs analysis))))
                       (and (integer-fact-p (first ranges)) (integer-fact-p (second ranges)))))))
       (assert (and (member op '(:add :sub :logand :logior :logxor))
                    (= 2 (length inputs)) (= 1 (length outputs))))
       (let* ((ranges (gethash inst (range-analysis-inputs analysis)))
              (imm (target-immediate target op (second ranges))))
         (when (and (null imm) (member op '(:add :logand :logior :logxor)))
           (setf imm (target-immediate target op (first ranges)))
           (when imm (setf inputs (reverse inputs))))
         (make-machine-op :source inst :opcode op
                          :inputs (if imm (list (first inputs)) inputs)
                          :outputs outputs :immediate imm
                          :tie (two-address-tie target)
                          :clobbers (when (member target '(:x64 :s390x :aarch64 :ppc64le)) '(:flags)))))
      ((and (eq op :store) (eq target :x64) (instruction-before inst)
            (eql (instruction-layout-hint inst) egcl.abi::+simple-vector-layout+))
       (make-machine-op :source inst :opcode :guard-vector-store :inputs inputs :outputs outputs
                        :immediate egcl.abi::+simple-vector-layout+
                        :interval-proof (and analysis
                                             (integer-fact-p (third (gethash inst (range-analysis-inputs analysis))))
                                             :tag)
                        :clobbers '(:rax :rcx :r11 :flags)))
      ((and (eq op :store) (member target '(:x64 :aarch64)) (instruction-before inst)
            (member (instruction-layout-hint inst)
                    (list egcl.abi::+octet-vector-layout+ egcl.abi::+u16-vector-layout+)))
       ;; The profile suggests the layout, never the range of the value.
       (let ((value (and analysis (third (gethash inst (range-analysis-inputs analysis)))))
             (wide (eql (instruction-layout-hint inst) egcl.abi::+u16-vector-layout+)))
         (make-machine-op :source inst :opcode (if wide :guard-u16-store :guard-octet-store)
                          :inputs inputs :immediate (instruction-layout-hint inst)
                          :clobbers (if (and wide (eq target :x64)) '(:rax :rcx :r11 :flags) '(:flags))
                          :interval-proof (and (integer-fact-p value)
                                               (<= 0 (car value) (cdr value) (if wide 65535 255)) :range)
                          :outputs outputs)))
      ;; SVREF accepts only simple vectors, so its guard needs no samples.
      ;; A miss is an error, which T1 reports from the Before state.
      ((and (eq op :svref) (member target '(:s390x :wasm64)) *select-leaves* (instruction-before inst)
            (= 2 (length inputs)) (= 1 (length outputs)))
       (make-machine-op :source inst :opcode :guard-aref :inputs inputs :outputs outputs
                        :immediate egcl.abi::+simple-vector-layout+ :clobbers '(:flags)))
      ((and (eq op :aref) (member (instruction-layout-hint inst) (array-layouts)))
       (assert (instruction-before inst))
       (make-machine-op :source inst :opcode :guard-aref :inputs inputs :outputs outputs
                        :immediate (instruction-layout-hint inst) :clobbers '(:flags)))
      ((and (member op '(:add :sub))
            (or (and analysis (range-analysis-checked-arithmetic analysis)
                     (gethash inst (range-analysis-checked-arithmetic analysis)))
                (ecase guard-fixnums
                  ((nil) nil)
                  ((t) t)
                  (:profile (equal (instruction-tag-hint inst) '((0 0)))))))
       ;; Both original inputs must be recoverable on overflow.
       (assert (instruction-before inst))
       (let* ((usable (lambda (step) (and (integerp step) (typep (ash step 1) '(signed-byte 32))
                                          ;; AGFI subtracts, and repairs an overflow, by negation.
                                          (or (not (eq target :s390x)) (> step (- (ash 1 30)))))))
              (pair (and *guard-immediates* (member target '(:x64 :aarch64 :s390x)) (= 2 (length inputs))
                         (not (eq (first inputs) (second inputs)))))
              (right (and pair (literal-step (second inputs))))
              ;; Addition commutes: a literal left operand serves too.
              (left (and pair (eq op :add) (not (funcall usable right))
                         (literal-step (first inputs))))
              (step (if (funcall usable left) left right))
              (other (if (funcall usable left) (second inputs) (first inputs))))
         (if (funcall usable step)
             ;; A literal fixnum operand becomes an immediate. Its value is
             ;; recovered as a literal, not loaded into a register.
             (make-machine-op :source inst :opcode (if (eq op :add) :guard-add :guard-sub)
                              :inputs (list other) :immediate step
                              :outputs outputs :clobbers '(:flags))
             (make-machine-op :source inst :opcode (if (eq op :add) :guard-add :guard-sub)
                              :inputs inputs :outputs outputs :clobbers '(:flags)))))
      ;; A product by a proven power of two whose result stays a fixnum.
      (left-shift
       (make-machine-op :source inst :opcode :leaf :inputs (list (first inputs))
                        :outputs outputs :immediate left-shift
                        :clobbers (if (eq target :s390x) '(:r2 :r8 :flags) '(:rax :flags))))
      (factor
       (make-machine-op :source inst :opcode :leaf :inputs (list (first inputs))
                        :outputs outputs :immediate factor :interval-proof :multiply
                        :clobbers (if (eq target :s390x) '(:r2 :r8 :flags) '(:rax :flags))))
      ;; Check the tagged product for signed overflow.
      ;; Keep the constant available in the T1 frame recipe.
      ((and (member op '(:rational-product :integer-product)) analysis
            (or (and (range-analysis-checked-arithmetic analysis)
                     (gethash inst (range-analysis-checked-arithmetic analysis)))
                (and (member target '(:x64 :aarch64 :s390x)) *split-arithmetic* (eq guard-fixnums :profile)
                     (profiled-product-factor inst))))
       (assert (member target '(:x64 :aarch64 :s390x)))
       (make-machine-op :source inst :opcode :guard-product :inputs (list (first inputs))
                        :outputs outputs :immediate (literal-step (second inputs)) :clobbers '(:flags)))
      ((and *split-arithmetic* analysis (instruction-before inst)
            (or (member op '(:add :sub)) (and (member op '(:rational-product :integer-product)) (eq target :x64))
                (and (eq target :wasm64) (eq op :rational-product))
                (and (eq target :s390x)
                     (or (eq op :rational-product) (and (eq op :ash-right) (not shift))))))
       ;; The noncollecting numeric helper is only reachable on a tag miss.
       (make-machine-op :source inst :opcode :generic-arithmetic :inputs inputs :outputs outputs
                        :clobbers '(:slow-arithmetic :flags)))
      ;; Drop the count input only when every incoming path agrees.
      ;; Unknown dividends retain the returning integer helper.
      ((and shift (instruction-before inst) *split-arithmetic*)
       ;; The last range belongs to the effect token. Only the first
       ;; two describe the dividend and count.
       (let ((known (integer-fact-p (first (gethash inst (range-analysis-inputs analysis))))))
         (make-machine-op :source inst :opcode (if known :leaf :generic-arithmetic)
                          :inputs (list (first inputs)) :outputs outputs :immediate shift
                          :clobbers (cond ((not known) '(:slow-arithmetic :flags))
                                          ((eq target :s390x) '(:r2 :r8 :flags))
                                          (t '(:rax :flags))))))
      ((and *select-leaves* (or analysis guard-fixnums) (eq target :x64) (eq op :svstore)
            (= 3 (length inputs)))
       ;; The inline store reads the value into RDX first and uses RCX
       ;; and RSI for the write barrier. Failures leave the frame.
       (make-machine-op :source inst :opcode :leaf :inputs inputs :outputs outputs
                        :clobbers '(:rax :rcx :r11 :flags :fixed 2 6)))
      ((and *select-leaves* (or analysis guard-fixnums)
            (eq target :x64)
            (or (and (eq op :structure)
                     (member (car (instruction-immediate inst)) '(:primary-line :buffer-read :buffer-write :buffer-peek :buffer-nonspace)))
                (and (eq op :vector-call) (member (instruction-immediate inst) '(:try-assoc :try-rassoc)))))
       ;; These probes consume their operands in stages. Keep RDX,
       ;; RSI and RDI free until the result is available in RAX.
       (make-machine-op :source inst :opcode :leaf :inputs inputs :outputs outputs
                        :clobbers '(:rax :rcx :r11 :flags :fixed 2 6 7)))
      ((and *select-leaves* (or analysis guard-fixnums)
            (or (leaf-operation-p op target)
                ;; Only the scalar producer can bypass character packing.
                ;; Keep plain stores on their existing template path.
                (and analysis (eq target :x64) (eq op :schar-store)
                     (let ((producer (ssa-name-origin (third inputs))))
                       (and (instruction-p producer) (eq (instruction-op producer) :code-char))))
                (and (eq target :x64) (eq op :vector-call)
                     (eq (instruction-immediate inst) :try-octet))
                (and (eq target :x64) (eq op :structure)
                     (destructuring-bind (kind index variants &optional reader-error) (instruction-immediate inst)
                       (declare (ignore index reader-error))
                       ;; A single ordinary tagged field needs no boxing
                       ;; and the unary failure exits the frame.
                       (or (member kind '(:test :class-or-nil))
                           (and (eq kind :read) variants (not (cdr variants))
                                (null (second (first variants))))))))
            ;; A bignum operand needs the resumable template helper.
            ;; Leaf exits never rejoin, so require proven fixnum inputs.
            (or (not (member op '(:logand :ash-right)))
                (and analysis
                     (let ((ranges (gethash inst (range-analysis-inputs analysis))))
                       (and (= (length ranges) (length inputs))
                            (every #'integer-fact-p ranges))))))
       ;; Read all inputs before committing the result. Error exits never
       ;; rejoin. Scratch registers are outside the managed register bank.
       (let* ((rhs (and analysis (eq op :logand)
                        (second (gethash inst (range-analysis-inputs analysis)))))
              (mask (and rhs (= (car rhs) (cdr rhs)) (typep (car rhs) '(signed-byte 31))
                         (car rhs))))
         (make-machine-op :source inst :opcode :leaf :outputs outputs
                          :interval-proof
                          (when (and analysis (member op '(:fixnum-test :try-ash :divide-immediate :bit-measure :branch-nil)))
                            (let ((known (first (gethash inst (range-analysis-inputs analysis))))
                                  (args (instruction-args inst)))
                              (when (integer-fact-p known)
                                (case op
                                  (:branch-nil :non-nil)
                                  ((:divide-immediate :bit-measure) (unless (minusp (car known)) :nonnegative))
                                  (:fixnum-test
                                   (if (<= (fourth args) (car known) (cdr known) (fifth args))
                                       :range :tag))
                                  (:try-ash
                                   ;; The largest safe count for every value in
                                   ;; this interval. Wider shifts still probe.
                                   (when (member target '(:x64 :aarch64))
                                     (let ((limit (- 62 (integer-length (cdr known))))
                                           (count (second (gethash inst (range-analysis-inputs analysis)))))
                                       (or (bounded-shift-proof known count)
                                           (and (<= 0 (car known)) (plusp limit) limit)))))))))
                          :inputs (if mask (list (first inputs)) inputs) :immediate mask
                          :clobbers (ecase target
                                      (:s390x '(:r2 :r8 :flags))
                                      (:x64 (if (member op '(:ash-right :try-ash :divide-immediate :bit-measure :fixnum-divide :literal-test)) '(:rax :rcx :r11 :flags)
                                              '(:rax :r11 :flags)))
                                      ((:arm64 :aarch64) '(:x0 :x9 :flags))
                                      (:ppc64le '(:r3 :r12 :flags))
                                      ;; Leaves use working locals only.
                                      (:wasm64 nil)))))
      ;; s390x keeps both operands in registers, with no immediate form.
      ((and (member op '(:logand :logior :logxor)) (eq target :s390x) *select-leaves* *split-arithmetic* analysis
            (instruction-before inst))
       (make-machine-op :source inst :opcode :generic-arithmetic :inputs inputs :outputs outputs
                        :clobbers '(:slow-arithmetic :flags)))
      ((and (member op '(:logand :logior :logxor)) (eq target :x64) *select-leaves* *split-arithmetic* analysis
            (instruction-before inst))
       ;; Preserve a returning slow path unless both input tags are known.
       (let* ((ranges (gethash inst (range-analysis-inputs analysis)))
              ;; Either operand can be the mask. Both inputs have already
              ;; been evaluated and the immediate is a known integer.
              (rhs (target-immediate target op (second ranges)))
              (lhs (unless rhs (target-immediate target op (first ranges))))
              (mask (when (or rhs lhs) (ash (or rhs lhs) -1))))
         (make-machine-op :source inst :opcode :generic-arithmetic
                          :inputs (cond (rhs (list (first inputs)))
                                        (lhs (list (second inputs)))
                                        (t inputs))
                          :immediate mask :outputs outputs :clobbers '(:slow-arithmetic :flags))))
      ((and (eq target :x64) (member op '(:call :invoke :save-call :forward-call)))
       ;; A Lisp call: register arguments by parallel move (the fixed
       ;; transfer), stack arguments and INVOKE's callable from homes, the
       ;; primary result in RAX. A collecting callee may move any object,
       ;; and return maps name only stack slots, so every register dies.
       (make-machine-op :source inst :opcode :call :inputs inputs :outputs outputs
                        :clobbers '(:all)))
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
                             (machine-opcode-p (machine-op-opcode selected) :inline-run))
                   do (finish))
      (finish))
    (nreverse runs)))

(defun masked-product-p (inst facts)
  (and inst (eq (instruction-op inst) :rational-product)
       (let ((ranges (gethash inst facts)))
         (and (integer-fact-p (first ranges)) (integer-fact-p (second ranges))))))

(defun masked-join-products (block consumer facts)
  ;; Prove every arm before selecting any wrapping product. Between
  ;; each product and the join allow only a dying copy and a forward
  ;; jump. No poll, effect or alternative entry can observe a low word.
  (let ((incoming (bb-incoming block)) (body (bb-instructions block))
        (args (instruction-reads consumer)) home products)
    (unless (and (cdr incoming) (= (length body) 2)
                 (eq (instruction-op (first body)) :label))
      (return-from masked-join-products nil))
    (dolist (edge incoming)
      (let* ((arm (arc-from edge)) (ops (bb-instructions arm))
             (copy (first ops)) (before (first (bb-incoming arm)))
             (source (and before (arc-from before)))
             (product (and source (car (last (bb-instructions source))))))
        (unless (and (member (arc-kind edge) '(:next :jump))
                     (null (cdr (bb-outgoing arm)))
                     (equal (mapcar #'instruction-op ops)
                            (if (eq (arc-kind edge) :jump) '(:copy :jump) '(:copy)))
                     (null (cdr (bb-incoming arm))) before (eq (arc-kind before) :next)
                     (< (bb-index source) (bb-index arm) (bb-index block))
                     (every (lambda (e) (or (eq e before) (eq (arc-kind e) :transfer)))
                            (bb-outgoing source))
                     (masked-product-p product facts)
                     (equal (instruction-reads copy) (instruction-writes product)))
          (return-from masked-join-products nil))
        (let ((src (first (instruction-reads copy))) (dst (first (instruction-writes copy))))
          (unless (and (or (null home) (= home dst))
                       (or (= src dst) (not (mask-member-p src (instruction-live-after copy)))))
            (return-from masked-join-products nil))
          (setf home dst))
        (push product products)))
    (let ((pos (position home args)))
      (when (and pos (= 1 (count home args))
                 (or (member home (instruction-writes consumer))
                     (not (mask-member-p home (instruction-live-after consumer)))))
        (let ((other (nth (- 1 pos) (gethash consumer facts))))
          (when (integer-fact-p other)
            (values (cons consumer products) other)))))))

;; A nonnegative fixnum mask cannot distinguish an exact integer from
;; its low 63 bits. Follow only consecutive checked operations with one
;; normal successor. Every intermediate must die at the very next use.
;; The normal helper has no OSR entry or forced exit inside this region.
(defun masked-arithmetic-sites (cfg analysis &optional joins-only)
  (let ((facts (range-analysis-inputs analysis)) sites)
    (labels ((chain (block producer)
               (multiple-value-bind (path other)
                   (if (masked-product-p producer facts) (list producer)
                       (masked-join-products block producer facts))
                 (unless path (return-from chain nil))
                 (when (eq (instruction-op producer) :logand)
                   (return-from chain (when (>= (car other) 0) (values path (cdr other)))))
                 (loop
                   (let* ((out (bb-outgoing block)) (edge (find :next out :key #'arc-kind))
                          (next (and edge (arc-to edge)))
                          (inst (and next (first (bb-instructions next))))
                          (op (and inst (instruction-op inst)))
                          (home (first (instruction-writes producer))))
                     ;; Checked operations terminate their blocks. Reject
                     ;; joins and even transparent copies to keep the
                     ;; proof independent of phi and snapshot rewriting.
                     (unless (and (member op '(:add :sub :logand))
                                  ;; Proven integer operations cannot take
                                  ;; the generic numeric error transfer.
                                  (every (lambda (e) (or (eq e edge) (eq (arc-kind e) :transfer))) out)
                                  (null (rest (bb-incoming next)))
                                  (or (member home (instruction-writes inst))
                                      (not (mask-member-p home (instruction-live-after inst)))))
                       (return nil))
                     (let* ((args (instruction-reads inst))
                            (pos (position home args))
                            (other (and pos (nth (- 1 pos) (gethash inst facts)))))
                       (unless (and pos (= 1 (count home args)) (integer-fact-p other))
                         (return nil))
                       (push inst path)
                       (when (eq op :logand)
                         (when (>= (car other) 0)
                           (return-from chain (values path (cdr other))))
                         (return nil)))
                     (setf producer inst block next))))))
      (dolist (block (cfg-blocks cfg))
        (let ((last (car (last (bb-instructions block)))))
          (when (and last (or (and (not joins-only) (eq (instruction-op last) :rational-product))
                              (and (cdr (bb-incoming block))
                                   (member (instruction-op last) '(:add :sub :logand)))))
            (multiple-value-bind (path max-mask) (chain block last)
              (dolist (inst path)
                (unless sites (setf sites (make-hash-table)))
                (let* ((inputs (tagged-operands (instruction-inputs inst)))
                       (ranges (gethash inst facts))
                       (op (instruction-op inst))
                       (code (ecase op
                               (:rational-product :low-product) (:add :low-add)
                               (:sub :low-sub) (:logand :low-and)))
                       (factor nil))
                  ;; Tie a commutative consumer to the dying intermediate
                  ;; rather than overwriting a loop-invariant mask or addend.
                  (when (and (member op '(:add :logand)) (integer-fact-p (first ranges)))
                    (setf inputs (reverse inputs)))
                  (when (eq code :low-product)
                    (setf factor (masked-multiplier (singleton-integer (second ranges)) max-mask))
                    (when (and (null factor)
                               (setf factor (masked-multiplier (singleton-integer (first ranges)) max-mask)))
                      (setf inputs (reverse inputs)))
                    (when factor (setf inputs (list (first inputs)))))
                  (setf (gethash inst sites)
                        (make-machine-op :source inst :opcode code :tie 0 :clobbers '(:flags)
                                         :inputs inputs :immediate factor
                                         :outputs (tagged-operands (instruction-results inst)))))))))))
    sites))

(defun demote-barrier-loop-stores (blocks regions target analysis guard-fixnums)
  ;; An SVSTORE leaf keeps loop values in registers. If the innermost
  ;; loop around it also has a full-clobber operation, those values would
  ;; spill and reload around that barrier on every iteration, which costs
  ;; more than the template store saves. Keep the template there.
  (flet ((barrier-p (b)
           (some (lambda (op) (member :all (machine-op-clobbers op)))
                 (aref blocks (bb-index b)))))
    (loop for ops across blocks for index from 0 do
      (loop for cell on ops for op = (car cell)
            when (and (eq :leaf (machine-op-opcode op))
                      (eq :svstore (instruction-op (machine-op-source op))))
              do (let ((loop (loop with best = nil
                                   for region in regions
                                   when (and (member index (natural-loop-blocks region)
                                                     :key #'bb-index)
                                             (or (null best)
                                                 (< (length (natural-loop-blocks region))
                                                    (length (natural-loop-blocks best)))))
                                     do (setf best region)
                                   finally (return best))))
                   (when (and loop (some #'barrier-p (natural-loop-blocks loop)))
                     (setf (car cell)
                           (let ((*select-leaves* nil))
                             (select-operation (machine-op-source op) target analysis
                                               guard-fixnums)))))))))

(defun demote-stack-rest-cons (blocks site target analysis guard-fixnums)
  ;; The stack rest list's CONS chooses between stack and heap cells
  ;; and keeps its template.
  (when site
    (loop for ops across blocks do
      (loop for cell on ops for op = (car cell)
            when (and (eq :leaf (machine-op-opcode op))
                      (eql site (instruction-id (machine-op-source op))))
              do (setf (car cell)
                       (let ((*select-leaves* nil))
                         (select-operation (machine-op-source op) target analysis guard-fixnums)))))))

(defun select-machine-function (cfg regions analysis target &optional guard-fixnums low-sites)
  (check-type target (member :x64 :arm64 :s390x :aarch64 :ppc64le :wasm64))
  (let* ((sites (make-hash-table)) singles scalar-edges
         (blocks (make-array (length (cfg-blocks cfg)))))
    (dolist (block (cfg-blocks cfg))
      (setf (aref blocks (bb-index block))
            (loop for inst in (bb-instructions block)
                  for selected = (or (and low-sites (gethash inst low-sites))
                                     (select-operation inst target analysis guard-fixnums))
                  when (and analysis (eq target :x64) (eq (instruction-op inst) :code-char))
                    do (setf scalar-edges (range-analysis-edges analysis))
                  when (member :single-scratch (machine-op-clobbers selected))
                    do (unless singles (setf singles (make-hash-table)))
                       (setf (gethash (instruction-id inst) singles) selected)
                  unless (member (machine-op-opcode selected) '(:template :call :leaf :generic-arithmetic))
                    do (setf (gethash (instruction-id inst) sites) selected)
                  collect selected)))
    (demote-barrier-loop-stores blocks regions target analysis guard-fixnums)
    (demote-stack-rest-cons blocks (core-function-stack-rest-site (cfg-core cfg))
                            target analysis guard-fixnums)
    (make-machine-function :cfg cfg :regions regions :target target
                           :blocks blocks :sites sites :scalar-edges scalar-edges
                           :single-runs (and singles (single-runs (cfg-core cfg) singles sites)))))

(defun fixnum-dependencies (machine root)
  "Find entry checks sufficient for ROOT to be a fixnum on normal paths.
All incoming values of a phi must qualify, including every backedge."
  (let ((pending (list root)) (seen (make-hash-table)) checks)
    (loop while pending for name = (pop pending)
          for origin = (ssa-name-origin name)
          unless (gethash name seen) do
            (setf (gethash name seen) t)
            (cond
              ((eq origin :entry) (push (ssa-name-variable name) checks))
              ((eq origin :phi)
               (let* ((b (ssa-name-block name)) (i (position name (bb-parameters b))))
                 (dolist (edge (bb-incoming b))
                   (push (nth i (arc-arguments edge)) pending))))
              ((and (instruction-p origin) (eq :copy (instruction-op origin)))
               (push (first (instruction-inputs origin)) pending))
              ((and (instruction-p origin)
                    (let ((op (gethash (instruction-id origin) (machine-function-sites machine))))
                      (and op (eq origin (machine-op-source op))
                           (member (machine-op-opcode op)
                                   '(:literal :logand :add :sub :guard-add :guard-sub))))))
              (t (return-from fixnum-dependencies nil))))
    (values t checks)))

(defvar *hoist-loop-tests* t "Apply entry fixnum proofs to hot signed loop exits.")

(defun sampled-loop-body-p (region body sites)
  ;; A saved unit has tag samples but no branch histograms. An observed
  ;; operation dominated by the body successor is evidence of traffic,
  ;; never a proof about the comparison's operands.
  (and sites
       (loop for b in (natural-loop-blocks region)
             thereis (and (dominates-block-p (arc-to body) b)
                          (loop for inst in (bb-instructions b)
                                thereis (gethash (instruction-id inst) sites))))))

(defun hot-loop-tests (machine &optional sites)
  ;; Select by observed trips. Proofs must still cover all predecessors.
  (let ((tests (make-hash-table)))
    (when *hoist-loop-tests*
      (dolist (region (machine-function-regions machine))
        (dolist (exit (natural-loop-exits region))
          (let* ((block (arc-from exit))
                 (test (car (last (bb-instructions block))))
                 (op (and test (instruction-op test)))
                 ;; Rotation reverses the branch. Counts still describe
                 ;; the original comparison's body and exit edges.
                 (body (find :next (bb-outgoing block)
                             :key (lambda (edge) (comparison-edge op (arc-kind edge))))))
            (when (and (member op '(:exit-ge :exit-lt))
                       (eq :exit (comparison-edge op (arc-kind exit)))
                       body (or (>= (or (arc-samples body) 0) 256)
                                (sampled-loop-body-p region body sites)))
              (setf (gethash test tests) t))))))
    tests))

(defun hoist-loop-guards (machine analysis &optional sites)
  ;; Only ordinary fixed-arity entry dominates all operations here.
  ;; Copies of an entry vector retain its immutable layout and length.
  ;; Always read elements through the current (possibly relocated) owner.
  (let* ((cfg (machine-function-cfg machine)) (core (cfg-core cfg))
         (arity (core-function-arity core))
         (loops (make-hash-table)) (tests (hot-loop-tests machine sites)) vectors fixnums candidates)
    (when (or (core-function-minimum core) (core-function-rest-p core)
              (not (machine-function-regions machine)))
      (return-from hoist-loop-guards machine))
    (dolist (region (machine-function-regions machine))
      (dolist (b (natural-loop-blocks region)) (setf (gethash b loops) t)))
    (dolist (b (cfg-blocks cfg))
      (when (gethash b loops)
        (dolist (op (aref (machine-function-blocks machine) (bb-index b)))
          (case (machine-op-opcode op)
            (:guard-aref
             (let* ((owner (copy-source (first (machine-op-inputs op))))
                    (home (ssa-name-variable owner))
                    (bounds (second (gethash (machine-op-source op)
                                             (range-analysis-inputs analysis)))))
               (when (and (= (machine-op-immediate op) egcl.abi::+simple-vector-layout+)
                          (eq (ssa-name-origin owner) :entry) (< home arity)
                          bounds (<= 0 (car bounds) (cdr bounds) #x3ffffffe))
                 (let ((prior (assoc home vectors)) (size (1+ (cdr bounds))))
                   (if prior (setf (cdr prior) (max size (cdr prior)))
                       (push (cons home size) vectors)))
                 (setf (machine-op-opcode op) :vector-read))))
            (:template
             (when (and (gethash (machine-op-source op) tests)
                        (equal (machine-op-clobbers op) '(:flags)))
               (push op candidates)))
            ((:guard-add :guard-sub) (push op candidates))))))
    (dolist (op candidates)
      (loop for input in (machine-op-inputs op) for bit from 0 do
        (multiple-value-bind (proved requirements) (fixnum-dependencies machine input)
          (when (and proved (every (lambda (i) (and (< i arity) (not (assoc i vectors))))
                                   requirements))
            (dolist (i requirements) (pushnew i fixnums))
            (setf (machine-op-fixnum-mask op)
                  (logior (ash 1 bit) (machine-op-fixnum-mask op)))))))
    (setf (machine-function-entry-checks machine)
          (sort (append (mapcar #'list fixnums) vectors) #'< :key #'car))
    machine))

(defun build-selected-ssa (core definition revision &key (target egcl.abi::*machine-target*) (optimize t) guard-fixnums rotate group)
  (let ((counters (eq guard-fixnums :counters)))
    (multiple-value-bind (cfg regions analysis)
        (build-analyzed-ssa core definition revision :rotate rotate :group group
                            :guard-counters (and counters optimize (eq target :x64)))
      (select-machine-function cfg regions (and optimize analysis) target
                               (unless counters guard-fixnums)))))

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
        (egcl.abi::emit-fixnum-constant c imm)
        (progn
          (funcall load-home 0 (ssa-name-variable (first inputs)))
          (if imm
              (let ((short (typep imm '(signed-byte 8))))
                (egcl.abi::octets c #x48 (if short #x83 #x81)
                                  (ecase op (:add #xc0) (:sub #xe8) (:logand #xe0) (:logior #xc8) (:logxor #xf0)))
                (egcl.abi::little c imm (if short 1 4)))
              (progn
                (funcall load-home 2 (ssa-name-variable (second inputs)))
                (egcl.abi::octets c #x48 (ecase op (:add #x01) (:sub #x29) (:logand #x21) (:logior #x09) (:logxor #x31))
                                  #xd0)))))
    (funcall store-home (ssa-name-variable (first (machine-op-outputs selected))) 0)))

(defun x64-loop-layout (machine &key (origin 0) (boundary 16) (budget 15) (poll-budget budget))
  "Request alignment for innermost natural headers at a known entry offset."
  (assert (eq :x64 (machine-function-target machine)))
  (check-type origin (integer 0 *))
  (check-type boundary (member 1 4 8 16 32 64))
  (check-type budget (integer 0 63))
  (check-type poll-budget (integer 0 63))
  (let ((layout (make-hash-table)) (outer (make-hash-table)))
    (dolist (region (machine-function-regions machine))
      (setf (gethash (natural-loop-parent region) outer) t))
    (dolist (region (machine-function-regions machine))
      (unless (gethash region outer)
        (let* ((index (bb-index (natural-loop-header region)))
               (block (aref (machine-function-blocks machine) index))
               (header (first block))
               (source (machine-op-source header)))
          (assert (eq :label (instruction-op source)))
          (setf (gethash (instruction-id source) layout)
                (list origin boundary
                      (if (and (second block)
                               (eq :poll (instruction-op (machine-op-source (second block)))))
                          poll-budget budget))))))
    layout))

(defun x64-entry-layout (machine &optional (origin 0))
  ;; The leading poll compare is eight bytes. Give poll headers room
  ;; to keep it together. Other headers retain their one-byte budget.
  (let ((layout (x64-loop-layout machine :origin origin :boundary 64 :budget 1 :poll-budget 7))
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

(defun encode-stack-operation-risc (selected c load-home store-home)
  ;; AArch64, ppc64le and s390x share their template registers and
  ;; primitives (template-risc.lisp).
  (let ((inputs (machine-op-inputs selected)))
    (funcall store-home (ssa-name-variable (first (machine-op-outputs selected)))
             (egcl.abi::risc-stack-operation
              c (machine-op-opcode selected) load-home
              (and (first inputs) (ssa-name-variable (first inputs)))
              (and (second inputs) (ssa-name-variable (second inputs)))
              (machine-op-immediate selected)))))

(defun emit-selected-stack (machine &key (layout (when (eq :x64 (machine-function-target machine))
                                                   (x64-entry-layout machine))))
  (let* ((cfg (machine-function-cfg machine)) (core (cfg-core cfg))
         (encoder (ecase (machine-function-target machine)
                    (:x64 #'encode-stack-operation)
                    ((:aarch64 :s390x :ppc64le) #'encode-stack-operation-risc))))
    ;; Identity home assignment makes all phi shuffles and synthetic
    ;; preheaders empty. Retain original source order and resume keys.
    (egcl.abi::emit-baseline
     (cfg-definition cfg) (cfg-revision cfg)
     (core-function-arity core) (core-function-homes core)
     (core-function-operations core) (core-function-minimum core) (core-function-rest-p core)
     (machine-function-sites machine)
     (lambda (selected c load-home store-home)
       ;; Pruning retains the Core site for recovery but removes its operands.
       (unless (eq (machine-op-opcode selected) :dead)
         (funcall encoder selected c load-home store-home)))
     layout)))
