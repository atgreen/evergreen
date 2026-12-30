;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; Control flow for the general optimizer. Source order establishes
;;; fallthrough only. No analysis relies on a label preceding its users.
(in-package #:egcl.xc)

;;; Exits from T2 code to its T1 continuation emitted so far. Such an
;;; exit shrinks the frame, so a stack rest area cannot survive one.
(defvar *frame-exits* 0)

;;; An immutable live set is a nonnegative fixnum or a low word paired
;;; with a nonempty higher set. The final cdr is a fixnum.
;;; Canonical zero matters because empty recovery states differ from NIL.
(defconstant +mask-width+ 62)

(defun mask-bit (v)
  (if (< v +mask-width+) (ash 1 v)
      (cons 0 (mask-bit (- v +mask-width+)))))

(defun mask-member-p (v mask)
  (cond ((< v +mask-width+) (logbitp v (if (consp mask) (car mask) mask)))
        ((consp mask) (mask-member-p (- v +mask-width+) (cdr mask)))))

(defun mask-combine (kind a b)
  (cond ((and (integerp a) (integerp b))
         (ecase kind
           (:union (logior a b))
           (:intersection (logand a b))
           (:difference (logandc2 a b))))
        (t
         (let ((lo (mask-combine kind (if (consp a) (car a) a)
                                      (if (consp b) (car b) b)))
               (hi (mask-combine kind (if (consp a) (cdr a) 0)
                                      (if (consp b) (cdr b) 0))))
           (if (eql hi 0) lo (cons lo hi))))))

(defun mask-variables (mask)
  (let ((base 0) (vars nil))
    (loop
      (let ((bits (if (consp mask) (car mask) mask)))
        (loop until (zerop bits) do
          (push (+ base (1- (integer-length (logand bits (- bits))))) vars)
          (setf bits (logand bits (1- bits)))))
      (unless (consp mask) (return (nreverse vars)))
      (incf base +mask-width+)
      (setf mask (cdr mask)))))

(defstruct instruction
  id op args contract reads writes immediate depth next-depth
  uses defs live-before live-after inputs results before after tag-hint layout-hint)
(defstruct (basic-block (:conc-name bb-))
  instructions incoming outgoing canonical index idom children frontier depth parameters start end
  (use 0) (kill 0) (live-in 0) (live-out 0) (phis 0))
(defstruct (arc (:constructor arc (from to kind))) from to kind arguments samples)
(defstruct cfg core entry blocks definition revision initial original origins)

(defun decode-instruction (form core)
  (destructuring-bind (id op . args) form
    (check-type id (unsigned-byte 32))
    (let ((contract (egcl.abi::core-contract op)))
      (when (eq (egcl.abi::core-contract-support contract) :t1)
        (error 't2-decline :name (core-function-name core) :site id :operation op))
      (multiple-value-bind (reads dst outputs imm)
          (egcl.abi::decode-operands contract args (core-function-homes core))
        (make-instruction :id id :op op :args args :contract contract
                          :reads reads :writes (if dst (list dst) outputs)
                          :immediate imm)))))

(defun connect-blocks (from to kind)
  (let ((edge (arc from to kind)))
    (push edge (bb-outgoing from))
    (push edge (bb-incoming to))))

(defun reachable-blocks (entry)
  ;; Iterative DFS also handles generated straight-line code with many
  ;; calls without growing the compiler thread's native stack.
  (let ((work (list entry)) (seen (make-hash-table :test #'eq)) order)
    (loop while work for item = (pop work) do
      (cond ((consp item) (push (car item) order))
            ((not (gethash item seen))
             (setf (gethash item seen) t)
             (push (list item) work)
             (dolist (edge (bb-outgoing item)) (push (arc-to edge) work)))))
    (loop for b in order for i from 0 do
      (setf (bb-index b) i
            (bb-incoming b)
            (loop for edge in (nreverse (bb-incoming b))
                  when (gethash (arc-from edge) seen) collect edge)))
    order))

(defun connect-local-transfers (entry labels token-homes)
  ;; Propagate dynamic owners along normal paths. An exceptional path sees
  ;; the homes before the failed operation defines its result. The runtime
  ;; tests tags, so every intervening catch is a possible destination, but
  ;; the first armed cleanup always runs before searching farther out.
  (let ((stacks (make-hash-table)) (landings (make-hash-table)) (synthetic 0) work)
    (labels ((enqueue (b owners)
               (multiple-value-bind (prior known) (gethash b stacks)
                 (if known
                     (unless (equal prior owners) (error "Inconsistent dynamic owners at join"))
                     (progn (setf (gethash b stacks) owners) (push b work)))))
             (pseudo (op inst)
               (make-instruction :id (decf synthetic) :op op
                                 :contract (egcl.abi::make-core-contract
                                            :effect :dynamic
                                            :packet (if (eq op :deliver) :push :same))
                                 :immediate inst))
             (delivery (owner to)
               ;; Keep the actual tag, not a shared unwind stub, as the
               ;; loop header when GO is the only way to reach a tag.
               (let ((edge-block (make-basic-block
                                  :instructions (list (pseudo :deliver owner))
                                  :canonical t)))
                 (connect-blocks edge-block to :landing)
                 edge-block))
             (destinations (owners inst)
               (let* ((op (instruction-op inst))
                      ;; A freshly bound lexical key has one writer. A
                      ;; copied or overwritten key can name an older owner.
                      (key (and token-homes (member op '(:go :return-from))
                                (gethash (first (instruction-reads inst)) token-homes)))
                      (known (and (instruction-p key) (member key owners) key))
                      (indirect (or (eq op :end-cleanup)
                                    ;; A linked guard calls Lisp only on failure.
                                    ;; Its handler can leave through any active owner.
                                    (let ((roles (egcl.abi::core-contract-roles (instruction-contract inst))))
                                      (and (member :failure-slot roles)
                                           (= (length roles) (length (instruction-args inst)))))
                                    (eq :call (egcl.abi::core-safepoint
                                               (instruction-contract inst)
                                               (instruction-args inst))))))
                 (loop for owner in owners when (instruction-p owner)
                       append
                       (let ((targets (gethash owner landings)))
                         (case (instruction-op owner)
                           (:push-tags
                            (cond (indirect (loop for to in targets collect (delivery owner to)))
                                  ((and (eq op :go) (or (null known) (eq owner known)))
                                   (let ((to (nth (instruction-immediate inst) targets)))
                                     (when to (list (delivery owner to)))))))
                           (:push-block
                            (when (or indirect (and (eq op :return-from)
                                                    (or (null known) (eq owner known))))
                              targets))
                           (:push-catch
                            (when (or indirect (eq op :throw)) targets))
                           (:push-cleanup targets)))
                       until (and (instruction-p owner)
                                  (eq (instruction-op owner) :push-cleanup)))))
             (split (b inst targets)
               (let ((normal (make-basic-block :instructions (list inst)
                                               :outgoing (bb-outgoing b) :canonical t)))
                 (dolist (edge (bb-outgoing normal)) (setf (arc-from edge) normal))
                 (setf (bb-instructions b) (append (butlast (bb-instructions b))
                                                  (list (pseudo :dispatch inst)))
                       (bb-outgoing b) nil (bb-canonical b) t)
                 (connect-blocks b normal :attempt)
                 (dolist (target targets) (connect-blocks b target :unwind))
                 normal)))
      (enqueue entry nil)
      (loop while work for b = (pop work)
            for owners = (gethash b stacks)
            for inst = (car (last (bb-instructions b)))
            for op = (and inst (instruction-op inst))
            for targets = (and owners (find :transfer (bb-outgoing b) :key #'arc-kind)
                               (destinations owners inst))
            for normal = (if targets (split b inst targets) b) do
        (case op
          ((:push-catch :push-cleanup :push-block :push-tags)
           (let* ((tags (eq op :push-tags))
                  (imm (instruction-immediate inst))
                  (names (if tags imm (list imm)))
                  (outer (case op
                           (:push-cleanup (cons (list inst) owners))
                           (:push-tags (cons inst owners))
                           (otherwise owners))))
             (unless names (error "Empty TAGBODY target table"))
             (setf (gethash inst landings)
                   (loop for name in names
                         for to = (or (gethash name labels) (error "Unknown control landing"))
                         do (setf (bb-canonical to) t)
                            (enqueue to outer)
                         collect (if tags to (delivery inst to))))
             (push inst owners)))
          ((:pop-catch :pop-target :begin-cleanup)
           (let ((armed (pop owners)))
             (unless (and (instruction-p armed)
                          (member (instruction-op armed)
                                  (ecase op
                                    (:pop-catch '(:push-catch))
                                    (:pop-target '(:push-block :push-tags))
                                    (:begin-cleanup '(:push-cleanup)))))
               (error "Unmatched ~S" op))
             (when (eq op :begin-cleanup) (push (list armed) owners))))
          (:end-cleanup
           (unless (consp (pop owners)) (error "Unmatched cleanup end"))))
        (dolist (edge (bb-outgoing normal))
          (unless (eq :transfer (arc-kind edge)) (enqueue (arc-to edge) owners)))))))

(defun outgoing-depth (edge depth)
  (if (member (arc-kind edge) '(:transfer :unwind)) 0 depth))

(defun next-packet-depth (inst depth)
  ;; A GO landing restores only the saved prefix and rearms its owner.
  ;; Every other landing also gets one packet, empty during cleanup
  ;; for errors and GO until the suspended transfer resumes.
  (if (eq (instruction-op inst) :deliver)
      (let ((owner (instruction-immediate inst)))
        (+ (instruction-depth owner) (if (eq :push-tags (instruction-op owner)) 0 1)))
      (egcl.abi::packet-depth-after (instruction-contract inst) (instruction-args inst) depth)))

(defun build-cfg (core)
  (let* ((entry (make-basic-block))
         (labels (make-hash-table))
         (seen (make-hash-table))
         (token-homes (when (loop for (nil op) in (core-function-operations core)
                                  thereis (member op '(:push-block :push-tags)))
                        (make-hash-table)))
         (current nil) (previous entry) (fallthrough :entry) jumps)
    (labels ((finish ()
               (when current
                 (setf (bb-instructions current) (nreverse (bb-instructions current))
                       current nil)))
             (begin ()
               (finish)
               (setf current (make-basic-block))
               (when previous (connect-blocks previous current fallthrough))
               (setf previous current fallthrough :next)))
      (dolist (form (core-function-operations core))
        (let* ((inst (decode-instruction form core))
               (id (instruction-id inst))
               (contract (instruction-contract inst))
               (control (egcl.abi::core-contract-control contract))
               (effect (egcl.abi::core-contract-effect contract))
               (imm (instruction-immediate inst)))
          (when token-homes
            (dolist (v (instruction-writes inst))
              (setf (gethash v token-homes)
                    (if (gethash v token-homes) :multiple inst))))
          (when (gethash id seen) (error "Repeated Core site ~D" id))
          (setf (gethash id seen) t)
          (when (or (null current) (eq control :label)) (begin))
          (push inst (bb-instructions current))
          (when (eq control :label)
            (when (gethash imm labels) (error "Duplicate label ~S" imm))
            (setf (gethash imm labels) current))
          (when (member control '(:eq :nil :exit :miss :jump))
            (push (list current imm control) jumps))
          ;; Keep the escaping edge even when local tags may match.
          (when (and (not (member effect '(:pure :consume)))
                     (not (eq control :miss)))
            (connect-blocks current (make-basic-block) :transfer))
          (cond ((member control '(:return :transfer :jump))
                 (finish) (setf previous nil))
                ((eq control :miss)
                 ;; Only the successful edge defines the new home and
                 ;; effect. Keep the test in its original block.
                 (setf fallthrough :success)
                 (begin)
                 (let ((commit (copy-instruction inst)))
                   (setf (instruction-op commit) :commit
                         (instruction-reads commit) nil
                         (instruction-writes inst) nil)
                   (push commit (bb-instructions current))))
                ((or (not (eq effect :pure)) (member control '(:eq :nil :exit)))
                 (setf fallthrough (if (egcl.abi::after-call-p
                                        contract (egcl.abi::core-safepoint
                                                  contract (instruction-args inst)))
                                       :after-call :next))
                 (finish)))))
      (finish)
      (loop for (from label kind) in (nreverse jumps) do
        (connect-blocks from (or (gethash label labels) (error "Unknown label ~S" label)) kind))
      (when (loop for (nil op) in (core-function-operations core)
                  thereis (member op '(:push-catch :push-cleanup :pop-catch :begin-cleanup
                                         :end-cleanup :push-block :push-tags :pop-target)))
        (connect-local-transfers entry labels token-homes))
      (let ((blocks (reachable-blocks entry)))
        (when (and previous (bb-index previous)) (error "Reachable fallthrough at end of Core"))
        (make-cfg :core core :entry entry :blocks blocks)))))

(defun compute-dominance (cfg)
  (let ((entry (cfg-entry cfg)) (blocks (cfg-blocks cfg)))
    (dolist (b blocks)
      (setf (bb-idom b) nil (bb-children b) nil (bb-frontier b) nil))
    (setf (bb-idom entry) entry)
    (flet ((intersect (a b)
             (loop until (eq a b) do
               (if (> (bb-index a) (bb-index b))
                   (setf a (bb-idom a)) (setf b (bb-idom b))))
             a))
      (loop with changed = t while changed do
        (setf changed nil)
        (dolist (b (rest blocks))
          (let (parent)
            (loop for edge in (bb-incoming b) for pred = (arc-from edge)
                  when (bb-idom pred) do
                    (setf parent (if parent (intersect parent pred) pred)))
            (assert parent)
            (unless (eq parent (bb-idom b))
              (setf (bb-idom b) parent changed t))))))
    (setf (bb-idom entry) nil)
    (dolist (b (rest blocks))
      (push b (bb-children (bb-idom b)))
      (when (rest (bb-incoming b))
        (dolist (edge (bb-incoming b))
          (loop for runner = (arc-from edge) then (bb-idom runner)
                until (eq runner (bb-idom b)) do
                  (pushnew b (bb-frontier runner))))))
    ;; Number the tree before SSA so CFG normalization can test dominance.
    (let ((work (list entry)) (clock 0))
      (loop while work for item = (pop work) do
        (if (consp item)
            (setf (bb-end (car item)) (incf clock))
            (progn
              (setf (bb-start item) (incf clock))
              (push (list item) work)
              (dolist (child (bb-children item)) (push child work))))))
    cfg))

(defun miss-test-p (inst)
  (and (eq :miss (egcl.abi::core-contract-control (instruction-contract inst)))
       (not (eq :commit (instruction-op inst)))))

(defun compute-block-uses (cfg)
  ;; Two logical variables follow the homes. The effect orders observable
  ;; operations. The packet token represents the entire live packet stack.
  (let* ((core (cfg-core cfg))
         (effect (core-function-homes core)) (packets (1+ effect)))
    (dolist (b (cfg-blocks cfg))
      (setf (bb-depth b) nil (bb-use b) 0 (bb-kill b) 0
            (bb-live-in b) 0 (bb-live-out b) 0 (bb-phis b) 0))
    (setf (bb-depth (cfg-entry cfg)) (if (core-function-rest-p core) 1 0))
    (dolist (b (cfg-blocks cfg))
      (let ((depth (bb-depth b)))
        (assert depth)
        (flet ((read-var (v)
                 (unless (mask-member-p v (bb-kill b))
                   (setf (bb-use b) (mask-combine :union (bb-use b) (mask-bit v)))))
               (write-var (v)
                 (setf (bb-kill b) (mask-combine :union (bb-kill b) (mask-bit v)))))
          (dolist (inst (bb-instructions b))
            (let* ((contract (instruction-contract inst))
                   (kind (egcl.abi::core-contract-effect contract))
                   (next (next-packet-depth inst depth)))
              (setf (instruction-depth inst) depth (instruction-next-depth inst) next)
              (let* ((ordered (or (not (eq kind :pure))
                                  (eq :label (instruction-op inst))))
                     (advance (and (not (member kind '(:pure :consume)))
                                   (not (miss-test-p inst))))
                     (change (not (eq (egcl.abi::core-contract-packet contract) :same))))
                (setf (instruction-uses inst)
                      (append (instruction-reads inst)
                              (when ordered (list effect))
                              (when (and ordered (plusp depth)) (list packets)))
                      (instruction-defs inst)
                      (append (instruction-writes inst)
                              (when advance (list effect))
                              (when (and change (plusp next)) (list packets))))
                (mapc #'read-var (instruction-uses inst))
                (mapc #'write-var (instruction-defs inst)))
              (setf depth next)))
          (dolist (edge (bb-outgoing b))
            (let* ((to (arc-to edge))
                   (next (outgoing-depth edge depth)))
              (when (and (bb-depth to) (/= (bb-depth to) next))
                (error "Inconsistent packet depth at block ~D" (bb-index to)))
              (setf (bb-depth to) next)))))))
  cfg)

;;; The one dataflow solver. A forward problem reads a block's input
;;; along its incoming edges, a backward one along its outgoing edges.
;;; EDGE turns a neighbor's output into the fact crossing one edge and
;;; JOIN combines the facts of several. When BOUNDARY returns a second
;;; value of T, its first is the block's fixed input. Without INITIAL a
;;; neighbor not yet reached adds nothing, so a must-problem starts at
;;; top and a block no reached neighbor leads to stays :UNSEEN. Sweeps
;;; run in RPO (reversed for a backward problem) and transfer a block
;;; only when its input changed. Monotone functions over a finite
;;; lattice end at the same fixed point in any order. Returns the
;;; inputs and outputs by BB-INDEX.
(defun solve-dataflow (cfg transfer join &key backward boundary (initial :unseen)
                                              (edge (lambda (e fact) (declare (ignore e)) fact))
                                              (test #'equal))
  (let* ((blocks (if backward (reverse (cfg-blocks cfg)) (cfg-blocks cfg)))
         (n (length blocks))
         (inputs (make-array n :initial-element :unseen))
         (outputs (make-array n :initial-element :unseen))
         (dirty (make-array n :initial-element t))
         (again t))
    (labels ((input (b)
               (multiple-value-bind (fact fixed) (and boundary (funcall boundary b))
                 (when fixed (return-from input fact)))
               (let ((acc initial))
                 (dolist (e (if backward (bb-outgoing b) (bb-incoming b)) acc)
                   (let ((out (aref outputs (bb-index (if backward (arc-to e) (arc-from e))))))
                     (unless (eq out :unseen)
                       (let ((fact (funcall edge e out)))
                         (setf acc (if (eq acc :unseen) fact (funcall join acc fact))))))))))
      (loop while again do
        (setf again nil)
        (dolist (b blocks)
          (let ((i (bb-index b)))
            (when (aref dirty i)
              (setf (aref dirty i) nil)
              (let ((in (input b)) (old (aref inputs i)))
                (unless (or (eq in :unseen)
                            (and (not (eq old :unseen)) (funcall test in old)))
                  (setf (aref inputs i) in)
                  (let ((out (funcall transfer b in)) (prior (aref outputs i)))
                    (unless (and (not (eq prior :unseen)) (funcall test out prior))
                      (setf (aref outputs i) out)
                      (dolist (e (if backward (bb-incoming b) (bb-outgoing b)))
                        (setf (aref dirty (bb-index (if backward (arc-from e) (arc-to e)))) t
                              again t))))))))))
      (values inputs outputs))))

(defun compute-liveness (cfg)
  (multiple-value-bind (outs ins)
      (solve-dataflow cfg
                      (lambda (b out)
                        (mask-combine :union (bb-use b) (mask-combine :difference out (bb-kill b))))
                      (lambda (a b) (mask-combine :union a b))
                      :backward t :initial 0)
    (dolist (b (cfg-blocks cfg))
      (setf (bb-live-out b) (aref outs (bb-index b)) (bb-live-in b) (aref ins (bb-index b)))))
  (dolist (b (cfg-blocks cfg))
    (let ((live (bb-live-out b)))
      (dolist (inst (reverse (bb-instructions b)))
        (setf (instruction-live-after inst) live)
        (dolist (v (instruction-defs inst)) (setf live (mask-combine :difference live (mask-bit v))))
        (dolist (v (instruction-uses inst)) (setf live (mask-combine :union live (mask-bit v))))
        (setf (instruction-live-before inst) live))
      (assert (equal live (bb-live-in b)))))
  cfg)

;; The prebuilt T1 library uses canonical slots. A call only needs the
;; old values that survive it. A poll, including CONS, can collect before
;; consuming its inputs. Keep saved-call recovery, local landing pads,
;; stack rest arguments and unknown operations on the dense convention.
(defun saved-t1-roots (core)
  (let ((homes (core-function-homes core))
        (arity (core-function-arity core))
        (ops (core-function-operations core)))
    (unless (and (<= (+ arity 2) homes +mask-width+)
                 (not (core-function-minimum core))
                 (not (core-function-rest-p core))
                 (not (core-function-stack-rest-site core)))
      (return-from saved-t1-roots nil))
    (let ((points 0))
      (loop for (nil kind . args) in ops for contract = (egcl.abi::core-contract kind) do
        (unless (or (member kind '(:call :forward-call :return-saved :poll :cons :bind-values
                                   :save-values :read-special :symbol-cell :structure :function
                                   :svstore :char-store :schar-store :store))
                    (and (member (egcl.abi::core-contract-effect contract) '(:pure :checked :consume))
                         (not (eq (egcl.abi::core-contract-support contract) :canonical))
                         (not (egcl.abi::core-safepoint contract args))))
          (return-from saved-t1-roots nil))
        (when (egcl.abi::core-safepoint contract args) (incf points)))
      (let* ((cfg (compute-liveness (compute-block-uses (build-cfg core))))
             (roots (make-hash-table))
             (slots (1- (ash 1 homes))))
        ;; A local read before its first write depends on entry clearing.
        (loop for h from arity below homes
              when (mask-member-p h (bb-live-in (cfg-entry cfg)))
                do (return-from saved-t1-roots nil))
        (dolist (b (cfg-blocks cfg))
          (dolist (inst (bb-instructions b))
            (let ((point (egcl.abi::core-safepoint (instruction-contract inst) (instruction-args inst))))
              (when point
                (let ((live (if (eq point :poll) (instruction-live-before inst)
                                (instruction-live-after inst))))
                  (when (eq point :call)
                    (dolist (v (instruction-writes inst))
                      (setf live (mask-combine :difference live (mask-bit v)))))
                  ;; Only the low word contains physical slots. Discard
                  ;; the effect and packet variables that follow them.
                  (setf (gethash (instruction-id inst) roots)
                        (logand slots (if (consp live) (car live) live))))))))
        ;; Unreachable safepoints still require an object map.
        (and (= points (hash-table-count roots)) roots)))))

(defun place-phis (cfg)
  ;; Propagate all definitions for a block together. A new phi is itself
  ;; a definition for the next frontier. Include only live incoming values.
  (let ((work (loop for b in (cfg-blocks cfg) when (not (eql 0 (bb-kill b)))
                    collect (cons b (bb-kill b)))))
    (loop while work for (b . defs) = (pop work) do
      (dolist (join (bb-frontier b))
        (let ((added (mask-combine :difference (mask-combine :intersection defs (bb-live-in join)) (bb-phis join))))
          (when (not (eql 0 added))
            (setf (bb-phis join) (mask-combine :union (bb-phis join) added))
            (push (cons join added) work))))))
  cfg)

(defun analyze-cfg (core)
  (place-phis (compute-liveness (compute-block-uses (compute-dominance (build-cfg core))))))
