;;; Bridge the assigned graph to the shared x86-64 object and map writer.
(in-package #:egcl.xc)

(defstruct move-schedule entry (before (make-hash-table)) (after (make-hash-table))
  (targets (make-hash-table)) stubs)

(defun schedule-assignment (machine)
  (let* ((allocation (machine-function-assignment machine))
         (live (machine-function-liveness machine))
         (schedule (make-move-schedule))
         (splits (assignment-splits allocation)))
    (labels ((edge-moves (edge)
               ;; Preheaders with no Core operation join incoming names
               ;; before the final shuffle into the loop header.
               (loop for e = edge then (first (bb-outgoing to))
                     for to = (arc-to e)
                     append (gethash e (assignment-edges allocation))
                     while (and (null (bb-instructions to)) (bb-outgoing to))
                     do (assert (null (rest (bb-outgoing to))))))
             (after (id moves)
               (when moves
                 (setf (gethash id (move-schedule-after schedule))
                       (append (gethash id (move-schedule-after schedule)) moves)))))
      (dolist (b (cfg-blocks (machine-function-cfg machine)))
        (let* ((index (bb-index b))
               (ops (aref (machine-function-blocks machine) index))
               (last (when ops (machine-op-source (car (last ops)))))
               (id (when last (instruction-id last))))
          (dolist (op ops)
            (let* ((inst (machine-op-source op))
                   (moves (gethash (gethash op (live-plan-positions live)) splits)))
              (when moves
                (assert (not (member (instruction-op inst) '(:commit :label))))
                (setf (gethash (instruction-id inst) (move-schedule-before schedule)) moves))))
          ;; Splits after a full clobber end in homes already. All
          ;; nontrivial exit moves belong to an individual CFG edge.
          (assert (not (gethash (live-block-exit (aref (live-plan-blocks live) index)) splits)))
          (when (or ops (eq b (cfg-entry (machine-function-cfg machine))))
            (dolist (edge (bb-outgoing b))
              (let ((moves (edge-moves edge)))
                (ecase (arc-kind edge)
                  (:entry (setf (move-schedule-entry schedule) moves))
                  (:transfer (assert (null moves)))
                  ((:next :success :after-call) (after id moves))
                  ((:eq :nil :exit :jump :miss)
                   (when moves
                     (let ((stub (gensym)))
                       (setf (gethash id (move-schedule-targets schedule)) stub)
                       (push (list stub moves (instruction-immediate last))
                             (move-schedule-stubs schedule))))))))))))
    schedule))

(defun x64-assigned-register (loc)
  (case (first loc) (:reg (second loc)) (:scratch 11)))

(defun x64-assigned-slot (loc homes)
  (ecase (first loc) (:slot (second loc)) (:spill (+ homes (second loc)))))

(defun x64-rr (c opcode dst src)
  (egcl.abi::octets c (+ #x48 (if (> src 7) 4 0) (if (> dst 7) 1 0))
                    opcode (+ #xc0 (* 8 (mod src 8)) (mod dst 8))))

(defun encode-assigned-move (c homes load store dst src)
  ;; R11 may be holding the saved side of a parallel copy cycle.
  ;; Use the separately reserved RAX for a memory-to-memory copy.
  (unless (equal dst src)
    (let ((d (x64-assigned-register dst)) (s (x64-assigned-register src)))
      (cond ((and d s) (x64-rr c #x89 d s))
            (d (funcall load d (x64-assigned-slot src homes)))
            (t (unless s (funcall load 0 (x64-assigned-slot src homes)))
               (funcall store (x64-assigned-slot dst homes) (or s 0)))))))

(defun encode-assigned-operation (machine op c load store)
  (let* ((plan (machine-function-assignment machine))
         (homes (core-function-homes (cfg-core (machine-function-cfg machine))))
         (point (gethash op (live-plan-positions (machine-function-liveness machine))))
         (dst (assigned-location plan (first (machine-op-outputs op)) (+ point 2)))
         (inputs (loop for name in (machine-op-inputs op)
                       collect (assigned-location plan name point)))
         (lhs (first inputs)) (rhs (second inputs))
         (code (machine-op-opcode op)) (imm (machine-op-immediate op))
         ;; A noncommutative operation can reuse the dying RHS register
         ;; only after its value has been consumed. Use RAX in that case.
         (result (if (and (x64-assigned-register dst)
                          (or (not (equal dst rhs)) (equal lhs rhs)))
                     dst '(:reg 0)))
         (r (second result)))
    (if (eq code :literal)
        (progn
          (egcl.abi::octets c (if (> r 7) #x49 #x48) (+ #xb8 (mod r 8)))
          (egcl.abi::little c imm 8))
        (progn
          (assert (eql 0 (machine-op-tie op)))
          (encode-assigned-move c homes load store result lhs)
          (cond (imm
                 (let ((short (typep imm '(signed-byte 8))))
                   (egcl.abi::octets c (if (> r 7) #x49 #x48) (if short #x83 #x81)
                                     (+ (mod r 8) (ecase code (:add #xc0) (:sub #xe8) (:logand #xe0))))
                   (egcl.abi::little c imm (if short 1 4))))
                ((x64-assigned-register rhs)
                 (x64-rr c (ecase code (:add #x01) (:sub #x29) (:logand #x21))
                         r (second rhs)))
                (t
                 (egcl.abi::octets c (if (> r 7) #x4c #x48)
                                   (ecase code (:add #x03) (:sub #x2b) (:logand #x23))
                                   (+ #x85 (* 8 (mod r 8))))
                 (egcl.abi::little c (* -8 (1+ (x64-assigned-slot rhs homes))) 4)))))
    (encode-assigned-move c homes load store dst result)))

(defun emit-assigned-x64 (machine &key (layout (x64-entry-layout machine)))
  (assert (eq :x64 (machine-function-target machine)))
  (let* ((cfg (machine-function-cfg machine)) (core (cfg-core cfg))
         (homes (core-function-homes core))
         (plan (verify-assignment machine (machine-function-assignment machine)))
         (schedule (schedule-assignment machine))
         (ops (loop for form in (core-function-operations core)
                    for target = (gethash (first form) (move-schedule-targets schedule))
                    collect (if target (append (butlast form) (list target)) form))))
    (flet ((encode (op c load store) (encode-assigned-operation machine op c load store))
           (shuffle (phase id c load store)
             (flet ((moves (pairs)
                      (loop for (dst src) in pairs
                            do (encode-assigned-move c homes load store dst src))))
               (ecase phase
                 (:entry (moves (move-schedule-entry schedule)))
                 (:before (moves (gethash id (move-schedule-before schedule))))
                 (:after (moves (gethash id (move-schedule-after schedule))))
                 (:stubs
                  (loop for (label pairs target) in (move-schedule-stubs schedule) do
                    (egcl.abi::mark-label c label)
                    (moves pairs)
                    (egcl.abi::octets c #xe9)
                    (egcl.abi::reference c 0 target)))))))
      (egcl.abi::emit-baseline
       (cfg-definition cfg) (cfg-revision cfg) (core-function-arity core)
       (+ homes (assignment-spill-count plan)) ops
       (core-function-minimum core) (core-function-rest-p core)
       (machine-function-sites machine) #'encode layout #'shuffle))))
