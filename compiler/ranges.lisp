;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; Path-sensitive fixnum proofs for T2. A missing edge is unreachable.
;;; A present edge carries one interval or NIL (unknown) per SSA argument.
(in-package #:egcl.xc)

(defstruct range-analysis
  ;; When a loop first sees a positive value and later sees zero,
  ;; widen to zero before dropping all sign information. A subsequent
  ;; negative value will still force another widening.
  (thresholds '(0)) checked-arithmetic
  (edges (make-hash-table)) (inputs (make-hash-table))
  (safe (make-hash-table)) (constants (make-hash-table)))

(defun widen-to-threshold (old incoming thresholds)
  ;; Jump to a comparison endpoint before widening to the machine
  ;; limit. Every candidate must include both inputs. The next trip
  ;; can disprove it, e.g. when a stride of two skips an odd limit.
  (let ((lo (car old)) (hi (cdr old)))
    (when (< (car incoming) lo)
      (setf lo +fix-low+)
      (dolist (bound thresholds)
        (when (<= lo bound (car incoming)) (setf lo bound))))
    (when (> (cdr incoming) hi)
      (setf hi +fix-high+)
      (dolist (bound thresholds)
        (when (<= (cdr incoming) bound hi) (setf hi bound))))
    (cons lo hi)))

(defun join-ranges (old new widen &optional thresholds)
  (assert (= (length old) (length new)))
  (mapcar (lambda (a b)
            (if (and widen thresholds a b (not (equal a b)))
                (widen-to-threshold a b thresholds)
                (merge-fact a b widen)))
          old new))

(defun block-ranges (cfg block edges &optional imports)
  (when imports
    (multiple-value-bind (parameters imported) (gethash block imports)
      (when imported (return-from block-ranges (values parameters t)))))
  (if (eq block (cfg-entry cfg))
      (values nil t)
      (let (ranges reached)
        (dolist (edge (bb-incoming block))
          (multiple-value-bind (args live) (gethash edge edges)
            (when live
              (setf ranges (if reached (join-ranges ranges args nil) args)
                    reached t))))
        (values ranges reached))))

(defun arithmetic-proof (op left right)
  ;; Generic +/- and LOGAND can succeed through the exact integer
  ;; helper, so only proven inputs give a fixnum result.
  (let ((both (and left right)))
    (when (or both (eq op :logand))
      (multiple-value-bind (range safe) (numeric-range op left right)
        (when (and both (eq op :logand)
                   (= (car left) (cdr left)) (= (car right) (cdr right)))
          (let ((value (logand (car left) (car right))))
            (setf range (cons value value))))
        ;; LOGAND of bignums can produce a bignum. Without two proven
        ;; fixnum inputs, only a nonnegative fixnum input bounds the result.
        (when (and (eq op :logand) (not both)
                   (not (or (and left (>= (car left) 0)) (and right (>= (car right) 0)))))
          (setf range nil))
        ;; A generic addition or subtraction can produce a non-fixnum
        ;; on overflow. No later operation may assume the result tag.
        (values (and safe range) (and both safe))))))

(defun key-hash-instruction-p (inst)
  ;; Only plan zero with exactly one key is a hash. Other plans
  ;; include EQL, unbounded integer operations and digit strings.
  (and (eq (instruction-op inst) :key-call)
       (eql (instruction-immediate inst) 0)
       (= (length (instruction-args inst)) 3)))

(defun product-left-shift (value factor)
  ;; ASH by a positive constant uses the checked product. Prove that
  ;; both endpoints fit before shifting either one, including MIN.
  (when (and (integer-fact-p value) (integer-fact-p factor)
             (= (car factor) (cdr factor)) (> (car factor) 1)
             (zerop (logand (car factor) (1- (car factor)))))
    (let ((bits (1- (integer-length (car factor)))))
      (when (<= (ash +fix-low+ (- bits)) (car value) (cdr value)
                (ash +fix-high+ (- bits)))
        bits))))

(defun field-write-bounds (immediate)
  (let ((desc (second immediate)))
    (when (eq (first desc) :write) (second (first (third desc))))))

(defun checked-field-bounds (immediate)
  ;; A writer checks its input. A specialized reader checks the actual
  ;; loaded value before publishing it, even when the layout is known.
  (second (first (third (second immediate)))))

(defun bounded-product-factor (value factor)
  ;; For either sign, |x| <= 2^INTEGER-LENGTH(x). Leave one bit
  ;; spare for the case where both negative endpoints are powers of
  ;; two. This also keeps the compiler's endpoint arithmetic in range.
  (when (and (integer-fact-p value) (integer-fact-p factor)
             (= (car factor) (cdr factor)) (typep (car factor) '(signed-byte 32))
             (<= (+ (max (integer-length (car value)) (integer-length (cdr value)))
                    (integer-length (car factor))) 61))
    (car factor)))

(defun profiled-product-factor (inst)
  (when (and (member (instruction-op inst) '(:rational-product :integer-product))
             (instruction-before inst) (equal (instruction-tag-hint inst) '((0 0))))
    (let ((n (literal-step (second (instruction-inputs inst)))))
      (when (typep n '(signed-byte 32)) n))))

(defun checked-product-range (value factor)
  ;; The normal edge excludes overflow. Clip the input before
  ;; multiplying so even the compiler's endpoints fit in a fixnum.
  (let ((input (if (integer-fact-p value) value (fix-range))))
    (cond ((zerop factor) (cons 0 0))
          ((plusp factor)
           (let ((lo (max (car input) (ceiling +fix-low+ factor)))
                 (hi (min (cdr input) (floor +fix-high+ factor))))
             (if (<= lo hi) (cons (* lo factor) (* hi factor)) (fix-range))))
          (t
           ;; Negating the most negative fixnum would overflow.
           (let ((lo (max (car input) (ceiling +fix-high+ factor)))
                 (hi (min (cdr input) (if (= factor -1) +fix-high+ (floor +fix-low+ factor)))))
             (if (<= lo hi) (cons (* hi factor) (* lo factor)) (fix-range)))))))

(defun bounded-shift-proof (value count)
  ;; TRY-ASH itself returns NIL outside [-62,62]. For a mixed count,
  ;; shift left by the maximum first, then back by MAX - COUNT.
  ;; The intermediate must fit and the hardware count must not wrap.
  (when (and (integer-fact-p value) (integer-fact-p count)
             (<= -62 (car count) (cdr count) 62))
    (let ((bias (max 0 (cdr count))))
      (when (<= (max (integer-length (car value)) (integer-length (cdr value)))
                (- 62 bias))
        (cond ((not (minusp (car count))) :left)
              ((<= (- bias (car count)) 63) (list :right bias)))))))

(defun instruction-range (inst inputs analysis &optional checked)
  (let ((op (instruction-op inst)) (imm (instruction-immediate inst)))
    (when analysis (setf (gethash inst (range-analysis-inputs analysis)) inputs))
    (case op
      (:constant (check-type imm (signed-byte 63)) (cons imm imm))
      (:copy (first inputs))
      (:field-inline
       (let ((bounds (checked-field-bounds imm)))
         (when bounds (fix-range (first bounds) (second bounds)))))
      (:try-ash
       (let ((value (first inputs)) (count (second inputs)))
         (when (bounded-shift-proof value count)
           (cons (ash (car value) (if (minusp (car value)) (cdr count) (car count)))
                 (ash (cdr value) (if (minusp (cdr value)) (car count) (cdr count)))))))
      (:literal-test (cons 0 2))
      (:fixnum-divide
       ;; The divisor is at least one, so no quotient grows.
       (let* ((value (if (integer-fact-p (first inputs)) (first inputs) (fix-range)))
              (divisor (if (integer-fact-p (second inputs)) (second inputs) (fix-range 1)))
              (lo (car value)) (hi (cdr value)) (top (max 0 (1- (cdr divisor)))))
         (ecase imm
           ((:truncate :floor) (cons (min lo 0) (max hi 0)))
           (:rem (cons (max (min lo 0) (- top)) (min (max hi 0) top)))
           (:mod (cons 0 (if (minusp lo) top (min hi top)))))))
      (:bit-measure
       (let ((value (if (integer-fact-p (first inputs)) (first inputs) (fix-range))))
         (cons 0 (max (integer-length (car value)) (integer-length (cdr value))))))
      (:divide-immediate
       ;; Both quotients are monotone in the dividend, and only a guarded
       ;; fixnum reaches this operation.
       (destructuring-bind (kind divisor) imm
         (let* ((value (if (integer-fact-p (first inputs)) (first inputs) (fix-range)))
                (lo (car value)) (hi (cdr value)) (top (1- divisor)))
           (ecase kind
             (:truncate (cons (truncate lo divisor) (truncate hi divisor)))
             (:floor (cons (floor lo divisor) (floor hi divisor)))
             (:rem (cons (if (minusp lo) (max lo (- top)) 0) (if (plusp hi) (min hi top) 0)))
             (:mod (cons 0 (if (minusp lo) top (min hi top))))))))
      ;; The guard exits to T1 before the original call on any miss.
      ;; Sums and products check signed overflow. For a conditional
      ;; subtraction the bounded operands already prove a fixnum.
      (:word-inline (ecase (first (second imm))
                      (:logand (cons 0 (third (second imm))))
                      ((:add :rational-product) (fix-range))
                      (:conditional-sub
                       ;; The inline plan checks one nonnegative argument.
                       ;; Below LIMIT the sum is unchanged, otherwise one
                       ;; subtraction is enough to bound the high endpoint.
                       (destructuring-bind (kind shift mask limit) (second imm)
                         (declare (ignore kind))
                         (let* ((high (second (aref (third imm) 0)))
                                (sum (+ (ash high (- shift)) mask)))
                           (cons 0 (if (< sum limit) sum (max (1- limit) (- sum limit)))))))))
      (:commit (fix-range))
      ;; A non-character takes the failure exit. Only a character
      ;; scalar reaches the normal successor, including after OSR.
      (:char-code (cons 0 #x10ffff))
      ;; Successful physical and logical size reads return tagged counts.
      ;; A fill pointer can change later, so only bound this SSA value.
      (:array-size (cons 0 +fix-high+))
      ;; The selector must emit GUARD-AREF for this layout hint.
      ;; All misses resume T1 before the read and cannot reach this use.
      (:aref (when (instruction-before inst)
               (let ((layout (instruction-layout-hint inst)))
                 (cond ((eql layout egcl.abi::+octet-vector-layout+) (cons 0 255))
                       ((eql layout egcl.abi::+u16-vector-layout+) (cons 0 65535))))))
      ;; Both the inline fixnum path and KEY_OPERATION return the
      ;; unsigned 32-bit hash plus one, including the upper endpoint.
      (:key-call (when (key-hash-instruction-p inst) (cons 1 #x100000000)))
      (:vector-call (when (egcl.abi::vector-length-mode-p imm) (cons 0 +fix-high+)))
      ((:rational-product :integer-product)
       (let* ((value (first inputs)) (factor (second inputs))
              (bits (product-left-shift value factor)))
         (if bits
             (cons (ash (car value) bits) (ash (cdr value) bits))
             (let ((n (bounded-product-factor value factor)))
               (cond (n (let ((a (* n (car value))) (b (* n (cdr value))))
                          (cons (min a b) (max a b))))
                     ((and checked (gethash inst checked))
                      (checked-product-range value (gethash inst checked))))))))
      (:ash-right
       ;; Right shift is monotone in the dividend. A larger count
       ;; increases negative results and decreases positive ones.
       (let ((value (first inputs)) (count (second inputs)))
         (when (and value count (<= 0 (car count) (cdr count) 62))
           (cons (ash (car value) (- (if (minusp (car value)) (car count) (cdr count))))
                 (ash (cdr value) (- (if (minusp (cdr value)) (cdr count) (car count))))))))
      ((:logior :logxor)
       ;; Neither operation can introduce a bit above both operands.
       ;; Negative fixnums stay in the signed domain. An unknown operand
       ;; might be a bignum, so require both tags even for a literal mask.
       (let ((a (first inputs)) (b (second inputs)))
         (when (and (integer-fact-p a) (integer-fact-p b))
           (if (or (minusp (car a)) (minusp (car b)))
               (fix-range)
               (fix-range 0 (ash +fix-high+ (- (integer-length (max (cdr a) (cdr b))) 62)))))))
      ((:add :sub :logand)
       (multiple-value-bind (range safe)
           (arithmetic-proof op (first inputs) (second inputs))
         (when (and analysis safe)
           (setf (gethash inst (range-analysis-safe analysis)) t)
           (when (= (car range) (cdr range))
             (setf (gethash inst (range-analysis-constants analysis)) (car range))))
         ;; Overflow exits to T1. Preserve the actual minimum even if
         ;; the upper sum overflows. Rounding a backedge minimum from
         ;; one down to zero would widen it to MOST-NEGATIVE-FIXNUM.
         (or range (and checked (gethash inst checked)
                        (let ((lo (and (first inputs) (second inputs) (not (eq op :logand))
                                       ;; A difference is least at the subtrahend's maximum.
                                       (range-endpoint op (caar inputs)
                                                       (if (eq op :sub) (cdadr inputs) (caadr inputs))))))
                          (cons (or lo +fix-low+) +fix-high+)))))))))

(defvar *group-distance-proof* t "Refine ranges on a proved four-iteration edge.")

(defun full-group-edge-p (block test kind)
  ;; Unsigned tagged N-I >= 8 implies I+4 <= N only after a signed
  ;; comparison establishes fixnums and I < N for these exact values.
  (when (and *group-distance-proof*
             (case (instruction-op test)
               (:short-group (eq kind :next))
               (:full-group (eq kind :exit)))
             (null (rest (bb-incoming block))))
    (let* ((edge (first (bb-incoming block)))
           (pred (and edge (car (last (bb-instructions (arc-from edge)))))))
      (and pred (eq :next (arc-kind edge)) (eq :exit-ge (instruction-op pred))
           (eq (first (instruction-inputs pred)) (first (instruction-inputs test)))
           (eq (second (instruction-inputs pred)) (second (instruction-inputs test)))))))

(defun comparison-ranges (kind left right same &optional (gap 1))
  ;; Only normal EXIT-GE edges establish both tags. Empty intersections
  ;; suppress the edge, including X < X for a single reaching name.
  (let ((a (or left (fix-range))) (b (or right (fix-range))))
    (ecase kind
      (:next
       (let ((lower (range-endpoint :add (car a) gap)))
         ;; LOWER <= B.high also proves B.high - GAP is representable.
         (when (and (not same) lower (<= lower (cdr b)))
           (values (cons (car a) (min (cdr a) (- (cdr b) gap)))
                   (cons (max (car b) lower) (cdr b))))))
      (:exit
       (when (>= (cdr a) (car b))
         (values (cons (max (car a) (car b)) (cdr a))
                 (cons (car b) (min (cdr b) (cdr a)))))))))

(defun exclude-singleton (range other)
  ;; A single interval cannot represent a hole in its interior.
  (if (and range other (= (car other) (cdr other)) (< (car range) (cdr range)))
      (cond ((= (car range) (car other)) (cons (1+ (car range)) (cdr range)))
            ((= (cdr range) (car other)) (cons (car range) (1- (cdr range))))
            (t range))
      range))

(defun equality-ranges (kind left right same)
  ;; The third result distinguishes an impossible edge from an
  ;; executable one carrying two unknown (possibly nonnumeric) words.
  (cond ((eq kind :eq)
         (if (and left right)
             (let ((lo (max (car left) (car right))) (hi (min (cdr left) (cdr right))))
               (when (<= lo hi)
                 (let ((common (cons lo hi))) (values common common t))))
             (values (or left right) (or right left) t)))
        ((or same (and left right (= (car left) (cdr left) (car right) (cdr right))))
         nil)
        (t (values (exclude-singleton left right) (exclude-singleton right left) t))))

(defun equality-loop-bound (region latch entry test counter limit)
  ;; On entry all possible starts are on one side of the invariant
  ;; limit. A unit step cannot cross it without reaching equality.
  (let* ((header (natural-loop-header region))
         (params (bb-parameters header))
         (i (position counter params))
         (n (position limit params :key #'copy-source)))
    (when (and i n (eq (ssa-name-origin counter) :phi)
               (eq (ssa-name-block counter) header)
               (dominates-block-p (ssa-name-block limit) (natural-loop-preheader region)))
      (let ((start (nth i entry)) (bound (nth n entry))
            (stride (latch-stride counter (nth i (arc-arguments latch)))))
        (when (and start bound)
          (let ((range
                  (cond ((and (eql stride 1) (<= (cdr start) (car bound))
                              (< (car start) (cdr bound)))
                         (cons (car start) (1- (cdr bound))))
                        ((and (eql stride -1) (>= (car start) (cdr bound))
                              (> (cdr start) (car bound)))
                         (cons (1+ (car bound)) (cdr start))))))
            (when range (list test counter range))))))))

(defun equality-loop-bounds (regions edges)
  ;; Use only converged preheader facts, never speculative first-trip
  ;; values. Every path back to the header must pass the same exit.
  (let (proofs)
    (dolist (region regions)
      (let* ((backs (natural-loop-backedges region)) (latch (first backs))
             (entry (gethash (first (bb-outgoing (natural-loop-preheader region))) edges)))
        (when (and entry latch (null (rest backs)))
          (dolist (edge (natural-loop-exits region))
            (when (and (eq (arc-kind edge) :eq)
                       (dominates-block-p (arc-from edge) (arc-from latch)))
              (let* ((test (car (last (bb-instructions (arc-from edge)))))
                     (args (instruction-inputs test))
                     (x (copy-source (first args))) (y (copy-source (second args)))
                     (proof (or (equality-loop-bound region latch entry test x y)
                                (equality-loop-bound region latch entry test y x))))
                (when proof (push proof proofs))))))))
    proofs))

(defun branch-fixnum-test (boundary last)
  (when (and last (eq (instruction-op last) :branch-nil))
    (let* ((result (copy-source (first (instruction-inputs last)) boundary))
           (test (ssa-name-origin result)))
      (and (or (null boundary) (eq boundary (ssa-name-block result)))
           (instruction-p test)
           (eq :fixnum-test (instruction-op test))
           (eq result (first (instruction-results test))) test))))

(defun propagate-block-ranges (block parameters emit analysis hints proofs checked imports)
  ;; Normally SSA definitions dominate their uses, even across a join.
  ;; OSR can supply independent homes for a predicate and its argument.
  ;; In that case follow only copies and tests made inside this block.
  (let ((env (make-hash-table)) (boundary (and imports block)) last)
    (flet ((fact (name) (gethash name env)))
      (loop for name in (bb-parameters block) for range in parameters
            do (setf (gethash name env) range))
      (dolist (inst (bb-instructions block))
        (setf last inst)
        (let ((result (instruction-range inst (mapcar #'fact (instruction-inputs inst)) analysis checked)))
          (when result
            (let ((dst (first (instruction-results inst))))
              (assert (eq :tagged (ssa-name-kind dst)))
              (setf (gethash dst env) result)))))
      (loop with test = (branch-fixnum-test boundary last)
            for edge in (bb-outgoing block) do
        (let ((kind (arc-kind edge)) (args (arc-arguments edge)))
          (let ((group (and last (full-group-edge-p block last kind))))
            (cond
              ;; A proved integer, including zero, is true in Lisp. The
              ;; fallback arm of a successful TRY-ASH cannot contribute
              ;; an arbitrary integer to the subsequent merge.
              ((and last (eq (instruction-op last) :branch-nil)
                    (eq kind :nil) (integer-fact-p (fact (first (instruction-inputs last)))))
               nil)
              ;; An indexed vector or string access returns
              ;; only for 0 <= index < length. Even the largest tagged
              ;; length leaves room to increment the index once.
              ((and last (member kind '(:next :after-call))
                    (member (instruction-op last) '(:svref :schar :svstore :schar-store
                                                     :aref :char :store :char-store)))
               (let* ((index (second (instruction-inputs last)))
                      (source (copy-source index boundary))
                      (prior (or (fact index) (fix-range)))
                      (lo (max 0 (car prior)))
                      (hi (min (1- +fix-high+) (cdr prior))))
                 (when (<= lo hi)
                   (funcall emit edge
                            (loop with range = (cons lo hi) for name in args
                                  collect (if (eq source (copy-source name boundary))
                                              range (fact name)))))))
              ((and last (eq (instruction-op last) :branch-eq) (member kind '(:next :eq)))
               (let ((x (first (instruction-inputs last))) (y (second (instruction-inputs last))))
                 ;; Limit both work per join and convergence steps.
                 ;; These are widening hints, never assumed loop bounds.
                 (when (and hints (eq kind :eq))
                   (dolist (input (instruction-inputs last))
                     (let ((range (fact input)))
                       (when (and range (= (car range) (cdr range))
                                  (< (length (range-analysis-thresholds hints)) 5))
                         (pushnew (car range) (range-analysis-thresholds hints))))))
                 (multiple-value-bind (a b possible)
                     (equality-ranges kind (fact x) (fact y) (eq x y))
                   (when possible
                     (let* ((proof (and (eq kind :next) (assoc last proofs)))
                            (counter (second proof)) (bound (third proof))
                            (prior (cond ((eq counter x) a) ((eq counter y) b)
                                         (counter (fact counter))))
                            (lo (and prior (max (car bound) (car prior))))
                            (hi (and prior (min (cdr bound) (cdr prior)))))
                       (when (or (not prior) (<= lo hi))
                         (funcall emit edge
                                  (loop for name in args
                                        collect (cond ((eq name counter)
                                                       (if prior (cons lo hi) bound))
                                                      ((eq name x) a) ((eq name y) b)
                                                      (t (fact name)))))))))))
              ;; Only the non-NIL edge proves the operand is in range.
              ;; Compare SSA identities because the result may overwrite
              ;; the source home. Never infer through an OSR entry.
              ((and test (member kind '(:next :nil)))
               (let* ((value (first (instruction-inputs test)))
                      (truth (second (instruction-inputs test)))
                      (origin (ssa-name-origin truth))
                      (source (copy-source value boundary))
                      (bounds (instruction-args test))
                      (prior (or (fact value) (fix-range)))
                      (lo (max (car prior) (fourth bounds)))
                      (hi (min (cdr prior) (fifth bounds))))
                 (cond ((eq kind :nil)
                        ;; A successful test returns its truth operand.
                        ;; Only discard the miss if that too is non-NIL.
                        (unless (and (fact value)
                                     (or (fact truth)
                                         ;; Core emits NIL separately. Restrict the
                                         ;; symbol to this block even under OSR.
                                         (and (eq block (ssa-name-block truth))
                                              (instruction-p origin)
                                              (eq :symbol (instruction-op origin))))
                                     (= lo (car prior)) (= hi (cdr prior)))
                          (funcall emit edge (mapcar #'fact args))))
                       ((<= lo hi)
                        (funcall emit edge
                                 (loop with range = (cons lo hi) for name in args
                                       collect (if (eq source (copy-source name boundary))
                                                   range (fact name))))))))
              ;; A generic real comparison can return after comparing
              ;; floats or bignums. Refine only two existing fixnum facts.
              ((or group (and last (member kind '(:next :exit))
                              (or (member (instruction-op last) '(:exit-ge :exit-lt))
                                  (and (eq (instruction-op last) :branch-real-ge)
                                       (integer-fact-p (fact (first (instruction-inputs last))))
                                       (integer-fact-p (fact (second (instruction-inputs last))))))))
                (let ((x (first (instruction-inputs last))) (y (second (instruction-inputs last))))
                  (let ((left (copy-source x boundary)) (right (copy-source y boundary)))
                    (multiple-value-bind (a b)
                      (comparison-ranges (if group :next (comparison-edge (instruction-op last) kind))
                                         (fact x) (fact y) (eq left right) (if group 4 1))
                      (when a
                        (funcall emit edge
                                 (loop for name in args for source = (copy-source name boundary)
                                       collect (cond ((eq source left) a) ((eq source right) b)
                                                     (t (fact name))))))))))
              (t (funcall emit edge (mapcar #'fact args))))))))))

(defun checked-counter-updates (regions)
  ;; A list walk tests its cursor, not its count. Guard the unit
  ;; increment instead of assuming the list fits in a fixnum.
  (let (checked)
    (dolist (region regions)
      (let* ((header (natural-loop-header region))
             (backs (natural-loop-backedges region))
             (entry (first (bb-outgoing (natural-loop-preheader region)))))
        (when (and backs (null (rest backs))
                   (find :nil (natural-loop-exits region) :key #'arc-kind))
          (loop for param in (bb-parameters header)
                for seed in (arc-arguments entry)
                for next in (arc-arguments (first backs))
                for start = (literal-step seed)
                when (and start (>= start 0) (eq (ssa-name-origin param) :phi)) do
            (multiple-value-bind (stride update) (latch-stride param next)
              (when (and (eql stride 1) (eq (instruction-op update) :add)
                         (instruction-before update))
                (unless checked (setf checked (make-hash-table)))
                (setf (gethash update checked) t)))))))
    checked))

(defun loop-trip-limit (region latch entry)
  ;; Count completed backedges. On every trip the same header phi
  ;; must pass the ordered test, then return incremented by one.
  (let ((head (natural-loop-header region)))
    (dolist (edge (natural-loop-exits region))
      (let* ((from (arc-from edge)) (test (car (last (bb-instructions from))))
             (next (find :next (bb-outgoing from) :key #'arc-kind)))
        (when (and (eq :exit (arc-kind edge)) next
                   (member (instruction-op test) '(:exit-ge :branch-real-ge))
                   (null (rest (bb-incoming (arc-to next))))
                   (dominates-block-p (arc-to next) (arc-from latch)))
          (let* ((args (instruction-inputs test))
                 (counter (copy-source (first args)))
                 (slot (position counter (bb-parameters head)))
                 (start (and slot (literal-step (nth slot entry))))
                 (limit (literal-step (second args))))
            (when (and (eq :phi (ssa-name-origin counter))
                       (eq head (ssa-name-block counter))
                       start limit (<= 0 start) (< start limit)
                       (<= (- limit start) 62)
                       (eql 1 (latch-stride counter (nth slot (arc-arguments latch)))))
              (return (- limit start)))))))))

(defun shifted-loop-range (param initial next trips)
  ;; Interpret only the small expression feeding the backedge. Unknown
  ;; inputs are allowed under a bounding mask. Never recurse through
  ;; another phi or rely on a guessed tag.
  (let* ((seed (literal-step initial)) (update (ssa-name-origin (copy-source next))))
    (when (and seed (instruction-p update)
               (member (instruction-op update) '(:integer-product :rational-product)))
      (let ((range (cons seed seed)) (budget 0))
        (labels ((evaluate (name)
                   (let* ((value (copy-source name)) (inst (ssa-name-origin value)))
                     (cond ((eq value param) range)
                           ;; A guarded packed read bounds each element independently.
                           ;; Never assume a stable table value or follow its index.
                           ((and (instruction-p inst) (eq (instruction-op inst) :aref)
                                 (eq value (first (instruction-results inst))))
                            (instruction-range inst nil nil))
                           ((and (instruction-p inst) (eq value (first (instruction-results inst)))
                                 (member (instruction-op inst)
                                         '(:constant :logand :logior :logxor :add :sub
                                           :integer-product :rational-product :ash-right))
                                 (plusp (decf budget)))
                            (let ((args (instruction-inputs inst)))
                              (instruction-range inst
                                                 (when (second args)
                                                   (list (evaluate (first args))
                                                         (evaluate (second args))))
                                                 nil)))))))
          (dotimes (i trips range)
            (setf budget 16)
            (let ((result (evaluate next)))
              (unless result (return nil))
              (let ((wider (merge-fact range result)))
                (when (equal wider range) (return range))
                (setf range wider)))))))))

(defun shifted-loop-bounds (regions)
  (let (proofs)
    (dolist (region regions)
      (let* ((head (natural-loop-header region))
             (backs (natural-loop-backedges region))
             (entry (arc-arguments (first (bb-outgoing (natural-loop-preheader region)))))
             (trips (and backs (null (rest backs)) (= 2 (length (bb-incoming head)))
                         (loop-trip-limit region (first backs) entry))))
        (when trips
          (loop for param in (bb-parameters head) for seed in entry
                for next in (arc-arguments (first backs))
                when (and (eq (ssa-name-kind param) :tagged)
                          (eq (ssa-name-origin param) :phi) (eq head (ssa-name-block param))) do
                  (let ((range (shifted-loop-range param seed next trips)))
                    (when range (push (cons param range) proofs)))))))
    proofs))

(defun checked-arithmetic-sites (cfg regions counters products)
  ;; Each entry commits selection to an exiting guard unless the
  ;; operation is subsequently proved safe on every incoming path.
  (let ((checked (and counters (checked-counter-updates regions))))
    (when (and products (not (cfg-origins cfg)))
      (dolist (block (cfg-blocks cfg))
        (dolist (inst (bb-instructions block))
          (let ((factor (profiled-product-factor inst)))
            (when factor
              (unless checked (setf checked (make-hash-table)))
              (setf (gethash inst checked) factor))))))
    checked))

(defun analyze-ranges (cfg &key unknown-entries regions guard-counters guard-products)
  (let* ((checked (unless unknown-entries
                    (checked-arithmetic-sites cfg regions guard-counters guard-products)))
         (analysis (make-range-analysis :checked-arithmetic checked))
         (edges (range-analysis-edges analysis))
         (imports (when unknown-entries (make-hash-table)))
         (proofs nil) (shifts nil)
         (work (list (cfg-entry cfg)))
         (pending (make-hash-table)))
    ;; A T1 import makes this block reachable even when the ordinary
    ;; predecessor is provably dead. Joining any facts with the synthetic
    ;; all-unknown edge stays unknown, including during narrowing.
    (dolist (header unknown-entries)
      (setf (gethash header imports) (make-list (length (bb-parameters header)))
            (gethash header pending) t)
      (push header work))
    (labels ((record (edge args)
               (let ((to (arc-to edge)))
                 (multiple-value-bind (old live) (gethash edge edges)
                   ;; Every cycle crosses a non-forward edge, including
                   ;; cycles without a dominating natural-loop header.
                   (let ((new (if live (join-ranges old args
                                                    (<= (bb-index to) (bb-index (arc-from edge)))
                                                    (range-analysis-thresholds analysis))
                                  args)))
                     (unless (and live (equal old new))
                       (setf (gethash edge edges) new)
                       (unless (gethash to pending)
                         (setf (gethash to pending) t)
                         (push to work)))))))
             (visit (block emit &optional results hints)
               (multiple-value-bind (params live) (block-ranges cfg block edges imports)
                 (when live
                   (when shifts
                     (setf params
                           (loop for name in (bb-parameters block) for old in params
                                 for bound = (and (eq block (ssa-name-block name))
                                                  (cdr (assoc name shifts)))
                                 collect (cond ((not bound) old)
                                               ((not old) bound)
                                               (t (let ((lo (max (car old) (car bound)))
                                                        (hi (min (cdr old) (cdr bound))))
                                                    (if (<= lo hi) (cons lo hi) old)))))))
                   (propagate-block-ranges block params emit results hints proofs checked imports))))
             (narrow (edge args)
               (multiple-value-bind (old live) (gethash edge edges)
                 (assert (and live (equal old (join-ranges old args nil))))
                 (setf (gethash edge edges) args))))
      (loop while work for b = (pop work) do
        (remhash b pending)
        (visit b #'record nil analysis))
      (unless unknown-entries
        (setf proofs (equality-loop-bounds regions edges)
              shifts (unless (cfg-origins cfg) (shifted-loop-bounds regions))))
      ;; Two descending sweeps feed bounded induction values back from
      ;; exit tests. Only publish proofs after all feedback has arrived.
      (loop repeat 2 do (dolist (b (cfg-blocks cfg)) (visit b #'narrow)))
      (dolist (b (cfg-blocks cfg))
        (visit b (lambda (edge args)
                   (multiple-value-bind (old live) (gethash edge edges)
                     (assert (and live (equal old (join-ranges old args nil))))))
               analysis)))
    analysis))

(defun build-analyzed-ssa (core definition revision &key rotate group guard-counters)
  (multiple-value-bind (cfg regions) (build-loop-ssa core definition revision)
    (when group
      (multiple-value-bind (ordered origins) (grouped-core cfg regions group rotate)
        (when origins
          (multiple-value-bind (next loops) (build-loop-ssa ordered definition revision)
            (when (check-group-recovery next cfg origins)
              (setf cfg next regions loops))))))
    (when (and (eq rotate t) (not (cfg-origins cfg)))
      (let ((ordered (rotated-core cfg regions)))
        (unless (eq core ordered)
          (multiple-value-bind (next loops) (build-loop-ssa ordered definition revision)
            (setf cfg next regions loops)))))
    (prove-simple-vector-accesses cfg)
    (values cfg regions (analyze-ranges cfg :regions regions :guard-counters guard-counters))))

;;; (MAKE-ARRAY N) lowers to a :FILL vector call, which always returns a
;;; fresh simple vector. Follow copies and phis whose every argument is
;;; such a vector, starting optimistic so loops that swap two buffers
;;; qualify, and access those through SVREF and SVSTORE. Both share the
;;; AREF and STORE contracts and signal on a bad index.
(defun prove-simple-vector-accesses (cfg)
  (let ((incoming (make-hash-table)) (status (make-hash-table)))
    (dolist (b (cfg-blocks cfg))
      ;; A name can reappear as a parameter of later blocks that only pass
      ;; it along. Read edge arguments in the phi's own block alone.
      (loop for param in (bb-parameters b) for i from 0
            when (and (eq :tagged (ssa-name-kind param)) (eq :phi (ssa-name-origin param))
                      (eq b (ssa-name-block param)))
              do (setf (gethash param incoming)
                       (loop for e in (bb-incoming b) collect (nth i (arc-arguments e))))))
    (labels ((candidate-p (name)
               (let ((origin (ssa-name-origin name)))
                 (or (gethash name incoming)
                     (and (instruction-p origin)
                          (member (instruction-op origin) '(:copy :vector-call))))))
             (vector-p (name)
               ;; Only visited names start optimistic. Anything else,
               ;; such as a value from a pruned block, is unproven.
               (gethash name status))
             (derive (name)
               (let ((origin (ssa-name-origin name)) (args (gethash name incoming)))
                 (cond (args (every #'vector-p args))
                       ((eq :vector-call (instruction-op origin))
                        (and (eq :fill (second (instruction-args origin)))
                             (eq name (first (instruction-results origin)))))
                       (t (vector-p (first (instruction-inputs origin))))))))
      (let ((names nil))
        (dolist (b (cfg-blocks cfg))
          (dolist (name (bb-parameters b)) (when (candidate-p name) (push name names)))
          (dolist (inst (bb-instructions b))
            (dolist (name (instruction-results inst)) (when (candidate-p name) (push name names)))))
        (dolist (name names) (setf (gethash name status) t))
        (loop for changed = nil do
          (dolist (name names)
            (when (and (gethash name status) (not (derive name)))
              (setf (gethash name status) nil changed t)))
          (unless changed (return))))
      ;; Core forms can be shared with inlined callees and saved Core,
      ;; so replace this function's list and forms rather than edit them.
      ;; The struct itself is the caller's, on purpose: later stages read
      ;; the proved SVREF and SVSTORE forms through it. A private copy
      ;; changes T2 output on every port (eg2-xj59.31).
      (let ((core (cfg-core cfg)) (rewrites (make-hash-table)))
        (dolist (b (cfg-blocks cfg))
          (dolist (inst (bb-instructions b))
            (let ((op (instruction-op inst)))
              (when (and (member op '(:aref :store))
                         (vector-p (first (instruction-inputs inst))))
                (setf (gethash (instruction-id inst) rewrites) inst)))))
        (when (plusp (hash-table-count rewrites))
          (setf (core-function-operations core)
                (loop for form in (core-function-operations core)
                      for inst = (gethash (first form) rewrites)
                      collect (if (and inst (eq (second form) (instruction-op inst))
                                       (equal (cddr form) (instruction-args inst)))
                                  (let ((kind (if (eq (second form) :aref) :svref :svstore)))
                                    (setf (instruction-op inst) kind
                                          (instruction-contract inst) (egcl.abi::core-contract kind))
                                    (list* (first form) kind (cddr form)))
                                  form))))))
    cfg))
