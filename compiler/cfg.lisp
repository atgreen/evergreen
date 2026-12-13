;;; Control flow for the general optimizer. Source order establishes
;;; fallthrough only. No analysis relies on a label preceding its users.
(in-package #:egcl.xc)

(defstruct instruction
  id op args contract reads writes immediate depth next-depth
  uses defs live-before live-after inputs results before after tag-hint)
(defstruct (basic-block (:conc-name bb-))
  instructions incoming outgoing index idom children frontier depth parameters start end
  (use 0) (kill 0) (live-in 0) (live-out 0) (phis 0))
(defstruct (arc (:constructor arc (from to kind))) from to kind arguments samples)
(defstruct cfg core entry blocks definition revision initial)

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

(defun build-cfg (core)
  (let* ((entry (make-basic-block))
         (labels (make-hash-table))
         (seen (make-hash-table))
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
          (when (gethash id seen) (error "Repeated Core site ~D" id))
          (setf (gethash id seen) t)
          (when (or (null current) (eq control :label)) (begin))
          (push inst (bb-instructions current))
          (when (eq control :label)
            (when (gethash imm labels) (error "Duplicate label ~S" imm))
            (setf (gethash imm labels) current))
          (when (member control '(:eq :nil :exit :miss :jump))
            (push (list current imm control) jumps))
          ;; A transfer exits the current activation. T1-only local
          ;; landing instructions are declined before reaching here.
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
                ((or (not (eq effect :pure)) (member control '(:eq :nil)))
                 (setf fallthrough (if (egcl.abi::after-call-p
                                        contract (egcl.abi::core-safepoint
                                                  contract (instruction-args inst)))
                                       :after-call :next))
                 (finish)))))
      (finish)
      (loop for (from label kind) in (nreverse jumps) do
        (connect-blocks from (or (gethash label labels) (error "Unknown label ~S" label)) kind))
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
                 (unless (logbitp v (bb-kill b))
                   (setf (bb-use b) (logior (bb-use b) (ash 1 v)))))
               (write-var (v)
                 (setf (bb-kill b) (logior (bb-kill b) (ash 1 v)))))
          (dolist (inst (bb-instructions b))
            (let* ((contract (instruction-contract inst))
                   (kind (egcl.abi::core-contract-effect contract))
                   (next (egcl.abi::packet-depth-after contract (instruction-args inst) depth)))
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
                   (next (if (eq (arc-kind edge) :transfer) 0 depth)))
              (when (and (bb-depth to) (/= (bb-depth to) next))
                (error "Inconsistent packet depth at block ~D" (bb-index to)))
              (setf (bb-depth to) next)))))))
  cfg)

(defun compute-liveness (cfg)
  (let ((work (reverse (cfg-blocks cfg)))
        (pending (make-array (length (cfg-blocks cfg)) :initial-element t)))
    (loop while work for b = (pop work) do
      (setf (aref pending (bb-index b)) nil)
      (let ((out 0))
        (dolist (edge (bb-outgoing b))
          (setf out (logior out (bb-live-in (arc-to edge)))))
        (setf (bb-live-out b) out)
        (let ((in (logior (bb-use b) (logandc2 out (bb-kill b)))))
          (unless (= in (bb-live-in b))
            (setf (bb-live-in b) in)
            (loop for edge in (bb-incoming b) for from = (arc-from edge)
                  unless (aref pending (bb-index from)) do
                    (setf (aref pending (bb-index from)) t)
                    (push from work)))))))
  (dolist (b (cfg-blocks cfg))
    (let ((live (bb-live-out b)))
      (dolist (inst (reverse (bb-instructions b)))
        (setf (instruction-live-after inst) live)
        (dolist (v (instruction-defs inst)) (setf live (logandc2 live (ash 1 v))))
        (dolist (v (instruction-uses inst)) (setf live (logior live (ash 1 v))))
        (setf (instruction-live-before inst) live))
      (assert (= live (bb-live-in b)))))
  cfg)

(defun place-phis (cfg)
  ;; Propagate all definitions for a block together. A new phi is itself
  ;; a definition for the next frontier. Include only live incoming values.
  (let ((work (loop for b in (cfg-blocks cfg) when (plusp (bb-kill b))
                    collect (cons b (bb-kill b)))))
    (loop while work for (b . defs) = (pop work) do
      (dolist (join (bb-frontier b))
        (let ((added (logandc2 (logand defs (bb-live-in join)) (bb-phis join))))
          (when (plusp added)
            (setf (bb-phis join) (logior (bb-phis join) added))
            (push (cons join added) work))))))
  cfg)

(defun analyze-cfg (core)
  (place-phis (compute-liveness (compute-block-uses (compute-dominance (build-cfg core))))))
