;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; Bridge the assigned graph to the shared x86-64 object and map writer.
(in-package #:egcl.xc)

(defun x64-shift-right-immediate (c amount reg)
  ;; Arithmetic shift of a tagged fixnum. Clear the bit shifted into
  ;; the low tag position, including for negative dividends.
  (assert (<= 0 amount 62))
  (unless (zerop amount)
    (let ((rex (if (> reg 7) #x49 #x48)) (low (mod reg 8)))
      (egcl.abi::octets c rex #xc1 (+ #xf8 low) amount rex #x83 (+ #xe0 low) #xfe))))

(defun x64-assigned-register (loc)
  (case (first loc) (:reg (second loc)) (:scratch 11)))

(defun x64-assigned-slot (loc homes)
  (ecase (first loc) (:slot (second loc)) (:spill (+ homes (second loc)))))

(defun x64-rr (c opcode dst src)
  (egcl.abi::octets c (+ #x48 (if (> src 7) 4 0) (if (> dst 7) 1 0))
                    opcode (+ #xc0 (* 8 (mod src 8)) (mod dst 8))))

(defun x64-load-fixnum (c r value)
  ;; Test the untagged range before doubling. A full tagged word may
  ;; exceed the host fixnum range. All three MOV forms preserve flags.
  (let ((low (mod r 8)))
    (cond ((<= 0 value #x7fffffff)
           ;; Writing a 32-bit register clears its high half.
           (when (> r 7) (egcl.abi::octets c #x41))
           (egcl.abi::octets c (+ #xb8 low))
           (egcl.abi::little c (+ value value) 4))
          ((<= (- #x40000000) value -1)
           ;; REX.W + C7 /0 sign-extends the immediate.
           (egcl.abi::octets c (if (> r 7) #x49 #x48) #xc7 (+ #xc0 low))
           (egcl.abi::little c (+ value value) 4))
          (t
           (egcl.abi::octets c (if (> r 7) #x49 #x48) (+ #xb8 low))
           (egcl.abi::little-tagged-difference c value)))))

(defun encode-assigned-move (c homes load store dst src)
  ;; R11 may be holding the saved side of a parallel copy cycle.
  ;; Use the separately reserved RAX for a memory-to-memory copy.
  (when (eq (first dst) :check)
    ;; Debugging aid for elided edge stores: trap unless the slot
    ;; already holds the source value.
    (let ((s (x64-assigned-register src))
          (slot (x64-assigned-slot (second dst) homes)))
      (unless s (encode-assigned-move c homes load store '(:reg 0) src) (setf s 0))
      (egcl.abi::octets c #x41 #xbb) (egcl.abi::little c (third dst) 4)
      (egcl.abi::octets c (if (< s 8) #x48 #x4c) #x39 (+ #x85 (* 8 (mod s 8))))
      (egcl.abi::little c (- (* 8 (1+ slot))) 4)
      (egcl.abi::octets c #x74 #x02 #x0f #x0b))
    (return-from encode-assigned-move nil))
  (unless (equal dst src)
    (let ((d (x64-assigned-register dst)) (s (x64-assigned-register src)))
      (cond ((eq (first src) :immediate)
             (x64-load-fixnum c (or d 0) (second src))
             (unless d (funcall store (x64-assigned-slot dst homes) 0)))
            ((and d s) (x64-rr c #x89 d s))
            (d (funcall load d (x64-assigned-slot src homes)))
            (t (unless s (funcall load 0 (x64-assigned-slot src homes)))
               (funcall store (x64-assigned-slot dst homes) (or s 0)))))))

(defun encode-assigned-single (machine choice c homes load store bad-number)
  (multiple-value-bind (inputs dst) (single-locations machine choice)
    (let* ((op (instruction-op (machine-op-source (single-placement-op choice))))
           (output (single-placement-result choice))
           (r (or output 0)))
      (labels ((emit (&rest bytes) (apply #'egcl.abi::octets c bytes))
               (sse (prefix opcode reg rm)
                 (when prefix (emit prefix))
                 (when (or (> reg 7) (> rm 7))
                   (emit (+ #x40 (if (> reg 7) 4 0) (if (> rm 7) 1 0))))
                 (emit #x0f opcode (+ #xc0 (* 8 (mod reg 8)) (mod rm 8))))
               (input (i)
                 (let ((reg (nth i (single-placement-inputs choice))))
                   (when (logbitp i (single-placement-loads choice))
                     (encode-assigned-move c homes load store '(:reg 0) (nth i inputs))
                     (emit #x83 #xf8 egcl.abi::+single-tag+ #x0f #x85)
                     (egcl.abi::reference c 0 bad-number)
                     (emit #x48 #xc1 #xe8 32)
                     (sse #x66 #x6e reg 0))
                   reg)))
        (let ((a (input 0)) (b (input 1)))
          ;; Both operations commute after computed NaNs are canonicalized.
          (when (= r b) (rotatef a b))
          (unless (= r a) (sse nil #x28 r a))
          (sse #xf3 (ecase op (:single-add #x58) (:single-mul #x59)) r b)
          (sse nil #x2e r r)
          (sse #x66 #x7e r 0)
          ;; Only further ADD/MUL operations consume the raw register.
          ;; Canonicalize each tagged result, including recovery copies.
          (emit #x41 #xbb)
          (egcl.abi::little c #x7fc00000 4)
          (emit #x41 #x0f #x4a #xc3) ; CMOVP eax,r11d
          (emit #x48 #xc1 #xe0 32 #x0c egcl.abi::+single-tag+)
          (encode-assigned-move c homes load store dst '(:reg 0))
          t)))))

(defun x64-vector-operand (c opcode owner index result &optional address)
  ;; The tagged subscript addresses 16-bit lanes directly and needs
  ;; a scale of four for tagged slots. Use disp8 even with R13.
  (assert (/= 4 index))
  (let* ((packed (member opcode '(:u16-read :u16-write)))
         (rex (+ (if packed #x40 #x48) (if (> result 7) 4 0)
                 (if (> index 7) 2 0) (if (> owner 7) 1 0))))
    (case opcode
      (:u16-read (egcl.abi::octets c rex #x0f #xb7))
      (:u16-write (egcl.abi::octets c #x66 rex #x89))
      (otherwise (egcl.abi::octets c rex opcode)))
    (egcl.abi::octets c (+ #x44 (* 8 (mod result 8)))
                      (+ (cond (address (ash (car address) 6)) (packed 0) (t #x80))
                         (* 8 (mod index 8)) (mod owner 8))
                      (ldb (byte 8 0) (+ (- 16 egcl.abi::+heap-tag+) (or (cdr address) 0))))))

(defun x64-test-pointer-tag (c reg tag)
  ;; Subtract the expected tag in R11D. TEST needs only the low
  ;; nibble and the failure path still needs the original object.
  (let ((base (mod reg 8)))
    (egcl.abi::octets-3 c (if (> reg 7) #x45 #x44) #x8d (+ #x58 base))
    (when (= base 4) (egcl.abi::octets c #x24)) ; SIB for R12
    (egcl.abi::octets-5 c (- 256 tag) #x41 #xf6 #xc3 egcl.abi::+tag-mask+)))

(defun x64-test-fixnum (c reg)
  ;; A REX prefix selects SIL/DIL instead of the legacy high bytes.
  (if (zerop reg) (egcl.abi::octets c #xa8 1)
      (egcl.abi::octets c (if (> reg 7) #x41 #x40) #xf6 (+ #xc0 (mod reg 8)) 1)))

(defun x64-vector-forwards (machine schedule ops)
  ;; The checked entry has already established the layout. An unchecked
  ;; read cannot exit between loading the base and reading the element.
  ;; Require adjacency in both the emitted stream and the live plan.
  (let* ((sites (machine-function-sites machine))
         (live (machine-function-liveness machine))
         (positions (live-plan-positions live))
         (plan (machine-function-assignment machine))
         (pairs (make-hash-table)))
    (loop for (from to) on ops
          when (and (eq (second from) :copy) (eq (second to) :svref)
                    (not (gethash (first from) (move-schedule-after schedule)))
                    (not (gethash (first to) (move-schedule-before schedule)))) do
      (let ((copy (gethash (first from) sites)) (read (gethash (first to) sites)))
        (when (and copy read (eq (machine-op-opcode copy) :copy)
                   (eq (machine-op-opcode read) :vector-read))
          (let* ((temp (first (machine-op-outputs copy)))
                 (parts (live-interval-segments (gethash temp (live-plan-by-name live))))
                 (start (gethash copy positions)) (at (gethash read positions))
                 (src (assigned-location plan (first (machine-op-inputs copy)) start)))
            (when (and (x64-assigned-register src)
                       (= at (+ start 3))
                       (eq temp (first (machine-op-inputs read)))
                       (not (eq temp (second (machine-op-inputs read))))
                       (null (rest parts)) (= (live-segment-end (first parts)) (1+ at)))
              (setf (gethash copy pairs) :omit (gethash read pairs) src))))))
    pairs))

(defun x64-arithmetic-immediate (c code r imm)
  ;; IMM is the tagged operand. Both encodings sign-extend to 64 bits.
  (assert (typep imm '(signed-byte 32)))
  (let ((short (typep imm '(signed-byte 8))))
    (egcl.abi::octets c (if (> r 7) #x49 #x48) (if short #x83 #x81)
                      (+ (mod r 8) (ecase code (:add #xc0) (:sub #xe8) (:cmp #xf8)
                                              (:logand #xe0) (:logior #xc8) (:logxor #xf0))))
    (egcl.abi::little c imm (if short 1 4))))

(defun x64-multiply-immediate (c dst src value)
  ;; The register already holds 2*x. An untagged multiplier leaves
  ;; exactly one factor of two in the product, even after wraparound.
  (let ((short (typep value '(signed-byte 8))))
    (egcl.abi::octets c (+ #x48 (if (> dst 7) 4 0) (if (> src 7) 1 0))
                      (if short #x6b #x69) (+ #xc0 (* 8 (mod dst 8)) (mod src 8)))
    (egcl.abi::little c value (if short 1 4))))

(defun x64-guarded-vector-store (c owner index src fixnum move)
  ;; After all guards, compute the slot address in RCX.
  ;; No poll or call can intervene. The barrier uses only RCX, RAX and R11, all
  ;; reserved registers, so even RSI and RDX can stay live throughout.
  (let ((skip (gensym)) (reg (or (x64-assigned-register src) 11)))
    (flet ((jump (cc label)
             (egcl.abi::octets c cc)
             (egcl.abi::reference-short c label))
           (log-base ()
             (egcl.abi::octets c #x49 #x8b #x87)
             (egcl.abi::little c egcl.abi::+exec-satb+ 4)))
      (x64-vector-operand c #x8d owner index 1)
      (egcl.abi::octets c #xf6 #x01 egcl.abi::+fixnum-mask+) ; test byte [rcx],1
      (jump #x74 skip)
      ;; Log displaced pointers even when the new value is immediate.
      ;; A zero cursor disables logging and a full log forces exact GC.
      (log-base)
      (egcl.abi::octets c #x4c #x8b #x18 #x4d #x85 #xdb) ; r11 = cursor
      (jump #x74 skip)
      (egcl.abi::octets c #x49 #x81 #xfb)
      (egcl.abi::little c egcl.abi::+satb-limit+ 4)
      (jump #x73 skip)
      (egcl.abi::octets c #x4e #x8d #x1c #xd8 ; lea r11,[rax+r11*8]
                        #x48 #x8b #x01 #x49 #x89 #x03)
      (log-base)
      (egcl.abi::octets c #x48 #xff 0)
      (egcl.abi::mark-label c skip)
      (funcall move (list :reg reg) src)
      (unless fixnum
        (let ((write (gensym)))
          (x64-test-fixnum c reg)
          (jump #x74 write)
          ;; Mark the slot's card before publishing a pointer. R11 can
          ;; be borrowed here even if we loaded a spilled value into it.
          (egcl.abi::octets c #x89 #xc8 #xc1 #xe8 egcl.abi::+slot-card-shift+ #x25)
          (egcl.abi::little c egcl.abi::+slot-card-mask+ 4)
          (egcl.abi::octets c #x4d #x8b #x9f)
          (egcl.abi::little c egcl.abi::+exec-slot-cards+ 4)
          (egcl.abi::octets c #x41 #xc6 #x04 #x03 1) ; mov byte [r11+rax],1
          (when (= reg 11) (funcall move '(:reg 11) src))
          (egcl.abi::mark-label c write)))
      (egcl.abi::octets c (if (> reg 7) #x4c #x48) #x89 (+ 1 (* 8 (mod reg 8))))
      (list :reg reg))))

(defun encode-assigned-operation (machine op c load store &optional forward loop-read address)
  (let* ((plan (machine-function-assignment machine))
         (homes (core-function-homes (cfg-core (machine-function-cfg machine))))
         (point (gethash op (live-plan-positions (machine-function-liveness machine))))
         (dst (and (machine-op-outputs op)
                   (assigned-location plan (first (machine-op-outputs op)) (+ point 2))))
         (inputs (loop for name in (machine-op-inputs op)
                       collect (assigned-location plan name point)))
         (lhs (or forward (first inputs))) (rhs (second inputs))
         (code (case (machine-op-opcode op)
                 (:low-add :add) (:low-sub :sub) (:low-and :logand)
                 (otherwise (machine-op-opcode op))))
         (imm (machine-op-immediate op))
         ;; A noncommutative operation can reuse the dying RHS register
         ;; only after its value has been consumed. Use RAX in that case.
         (result (if (and (x64-assigned-register dst)
                          (or (not (equal dst rhs)) (equal lhs rhs)))
                     dst '(:reg 0)))
         (r (second result)))
    (when (eq (first dst) :immediate)
      (assert (and (eq code :literal) (= imm (second dst))))
      (return-from encode-assigned-operation))
    (when (or (eq code :octet-read)
              (and loop-read (eql imm egcl.abi::+octet-vector-layout+)))
      ;; R11 holds the untagged subscript. Read through the live owner
      ;; after each poll, never through a cached interior pointer.
      (let ((owner (or (x64-assigned-register lhs) 0))
            (out (or (x64-assigned-register dst) 0)))
        (encode-assigned-move c homes load store (list :reg owner) lhs)
        (encode-assigned-move c homes load store '(:reg 11) rhs)
        (egcl.abi::octets c #x49 #xd1 #xeb
                          (+ #x42 (if (> owner 7) 1 0) (if (> out 7) 4 0))
                          #x0f #xb6 (+ #x44 (* 8 (mod out 8)))
                          (+ #x18 (mod owner 8)) (- 16 egcl.abi::+heap-tag+))
        (x64-rr c #x01 out out)
        (return-from encode-assigned-operation
          (encode-assigned-move c homes load store dst (list :reg out)))))
    (when (or loop-read (member code '(:vector-read :vector-write :u16-read :u16-write)))
      (let ((owner (or (and *direct-operands* (x64-assigned-register lhs)) 0))
            (index (or (and *direct-operands* (x64-assigned-register rhs)) 11))
            (out (or (and *direct-operands* (x64-assigned-register dst)) 0)))
        (encode-assigned-move c homes load store (list :reg owner) lhs)
        (encode-assigned-move c homes load store (list :reg index) rhs)
        (when (eq code :vector-write)
          (flet ((move (to from) (encode-assigned-move c homes load store to from)))
            (let ((stored (x64-guarded-vector-store c owner index (third inputs)
                                                    (eq :tag (machine-op-interval-proof op)) #'move)))
              (return-from encode-assigned-operation (when dst (move dst stored))))))
        (when (eq code :u16-write)
          (let ((src (third inputs)))
            (encode-assigned-move c homes load store '(:reg 1) src)
            (egcl.abi::octets c #x48 #xd1 #xe9)
            (x64-vector-operand c :u16-write owner index 1)
            (return-from encode-assigned-operation
              (when dst (encode-assigned-move c homes load store dst src)))))
        (if (or (eq code :u16-read)
                (and loop-read (eql imm egcl.abi::+u16-vector-layout+)))
            (progn (x64-vector-operand c :u16-read owner index out address)
                   (x64-rr c #x01 out out))
            (x64-vector-operand c #x8b owner index out))
        (return-from encode-assigned-operation
          (encode-assigned-move c homes load store dst (list :reg out)))))
    (when (or (eq code :copy) (eq address :copy))
      (return-from encode-assigned-operation (encode-assigned-move c homes load store dst lhs)))
    (if (eq code :literal)
        (x64-load-fixnum c r imm)
        (progn
          (assert (eql 0 (machine-op-tie op)))
          (encode-assigned-move c homes load store result lhs)
          (cond ((and (eq code :low-product) imm)
                 (x64-multiply-immediate c r r imm))
                ((eq code :low-product)
                 ;; Keep the product tagged. Preserve an aliased RHS
                 ;; before shifting the destination in place.
                 (let ((b (if (equal result rhs) 11 (or (x64-assigned-register rhs) 11))))
                   (when (= b 11)
                     (encode-assigned-move c homes load store '(:reg 11) rhs))
                   (egcl.abi::octets c (if (> r 7) #x49 #x48) #xd1 (+ #xf8 (mod r 8))
                                     (+ #x48 (if (> r 7) 4 0) (if (> b 7) 1 0))
                                     #x0f #xaf (+ #xc0 (* 8 (mod r 8)) (mod b 8)))))
                (imm (x64-arithmetic-immediate c code r imm))
                ((x64-assigned-register rhs)
                 (x64-rr c (ecase code (:add #x01) (:sub #x29) (:logand #x21) (:logior #x09) (:logxor #x31))
                         r (second rhs)))
                (t
                 (egcl.abi::emit-home-operand
                  c (ecase code (:add #x03) (:sub #x2b) (:logand #x23) (:logior #x0b) (:logxor #x33))
                  r (x64-assigned-slot rhs homes) (+ homes (assignment-spill-count plan)))))))
    (encode-assigned-move c homes load store dst result)))

(defun resize-assigned-frame (c homes minimum &optional results)
  ;; OSR and recovery both move the raw count before any spill or
  ;; safepoint can touch its former address. Keep RAX intact for raw results.
  (when minimum (egcl.abi::octets c #x48 #x8b (if results #x34 #x04) #x24))
  (egcl.abi::emit-rsp-below-fp c (egcl.abi::entry-frame-size homes minimum))
  (when minimum (egcl.abi::octets c #x48 #x89 (if results #x34 #x04) #x24)))

(defun emit-frame-exit (c homes minimum id phase &optional results)
  (incf *frame-exits*)
  (resize-assigned-frame c homes minimum results)
  ;; Preserve the exact tagged extent even when alignment hides a word.
  (egcl.abi::octets c #x49 #xff #x47 egcl.abi::+exec-deopts+
                      #x4d #x8d #x5f egcl.abi::+exec-deopts+ (if results #xbe #xb8))
  (egcl.abi::little c homes 4)
  (egcl.abi::octets c #xe9)
  (egcl.abi::reference c (ecase phase
                            (:before egcl.abi::+exit-before+)
                            (:after-call egcl.abi::+exit-after-call+)
                            (:after-poll egcl.abi::+exit-after-poll+)) id))

(defun restore-tagged-homes (c core recipe load store)
  (let ((homes (core-function-homes core)))
    (loop for (dst src) in
          (parallel-moves (loop for (home loc) in (frame-recipe-sources recipe)
                                collect (list (list :slot home) loc)))
          do (encode-assigned-move c homes load store dst src))))

(defun emit-recipe-exit (c core recipe id phase load store)
  (restore-tagged-homes c core recipe load store)
  (emit-frame-exit c (core-function-homes core) (core-function-minimum core) id phase))

(defun x64-array-assumption (op)
  (let ((layout (machine-op-immediate op)))
    (cond ((eql layout egcl.abi::+simple-vector-layout+) :vector)
          ((eql layout egcl.abi::+u16-vector-layout+) :u16s)
          ((eql layout egcl.abi::+string-layout+) :string))))

(defun entry-vector-layout-p (machine op kind)
  ;; A phi can carry a replacement vector, even in the same home.
  ;; Only copies of the exact checked SSA argument inherit its layout.
  (let* ((owner (copy-source (first (machine-op-inputs op))))
         (check (assoc (ssa-name-variable owner) (machine-function-entry-checks machine))))
    (and (eq :entry (ssa-name-origin owner)) (consp (cdr check)) (eq (second check) kind))))

(defvar *prefix-covered-site* nil
  "The guarded operation a frameless prefix already tried, or NIL.")

(defun x64-field-operand (c opcode reg base offset)
  ;; Use the same displacement for the old tag check and the store,
  ;; including inherited slots beyond the first sixteen fields.
  (assert (typep offset '(signed-byte 32)))
  (let ((short (typep offset '(signed-byte 8))))
    (egcl.abi::octets c (+ (if (= opcode #xf6) #x40 #x48)
                           (if (> reg 7) 4 0) (if (> base 7) 1 0))
                      opcode (+ (if short #x40 #x80) (* 8 (mod reg 8)) (mod base 8)))
    (when (= (mod base 8) 4) (egcl.abi::octets c #x24))
    (egcl.abi::little c offset (if short 1 4))))

(defun encode-guarded-operation (machine op c load store &optional forward reader-layouts reader-sizes)
  (let* ((plan (machine-function-assignment machine))
         (core (cfg-core (machine-function-cfg machine)))
         (key (resume-state-key (instruction-before (machine-op-source op))))
         (recipe (gethash key (assignment-recipes plan)))
         (at (frame-recipe-point recipe))
         (dst (when (machine-op-outputs op)
                (assigned-location plan (first (machine-op-outputs op)) (+ at 2))))
         (result '(:reg 0)) (fail (gensym)) repair)
    ;; Reached only after the frameless prefix missed with these same
    ;; inputs, so this operation misses too. Go straight to its exit; it is
    ;; the last operation emitted, so its resume record precedes the exit.
    (when (eql (instruction-id (machine-op-source op)) *prefix-covered-site*)
      ;; The framed arity check already branched to this exit (see
      ;; *COVERED-MISS-LABEL*). Emit nothing here.
      (return-from encode-guarded-operation
        (let ((stub (literal-resume-stub core op (list egcl.abi::*covered-miss-label* nil (third key) recipe))))
          (setf egcl.abi::*covered-exit-id* (if (fifth stub) (car (fifth stub)) (third key)))
          stub)))
    (flet ((move (dst src)
             (encode-assigned-move c (core-function-homes core) load store dst src))
           (branch (cc target)
             (egcl.abi::octets c #x0f cc)
             (egcl.abi::reference c 0 target)))
      (when (eq (machine-op-opcode op) :guard-field)
        (destructuring-bind (slot (kind index ((layout bounds)))) (machine-op-immediate op)
          (let* ((args (machine-op-inputs op)) (writer (eq kind :write))
                 (owner (if writer (second args) (first args)))
                 (src (assigned-location plan owner at))
                 (base (or (x64-assigned-register src) 11))
                 (offset (- (* 8 (1+ index)) egcl.abi::+instance-tag+))
                 (entry (and reader-layouts
                             (x64-reader-home (machine-function-cfg machine) owner
                                              (or (core-function-minimum core) (core-function-arity core)))))
                 (shared (eql layout (cdr (assoc entry reader-layouts)))))
            (x64-guard-binding c slot fail 0)
            (unless shared
              (move '(:reg 11) src)
              (egcl.abi::octets c #x41 #x8d #x43 (- 256 egcl.abi::+instance-tag+)
                                #xa8 egcl.abi::+tag-mask+)
              (branch #x85 fail)
              (egcl.abi::octets c #x41 #x81 #x7b (- 256 egcl.abi::+instance-tag+))
              (egcl.abi::little c layout 4)
              (branch #x85 fail))
            (if writer
                (let* ((value (assigned-location plan (first args) at))
                       (reg (or (x64-assigned-register value) 0))
                       (proof (or (machine-op-interval-proof op)
                                  (when (= 1 (machine-op-fixnum-mask op))
                                    (if (and (= (first bounds) +fix-low+) (= (second bounds) +fix-high+))
                                        :range :tag)))))
                  (unless (eq proof :range)
                    (encode-interval-branch c (core-function-homes core) load store
                                            (list value (first bounds) (second bounds) proof) fail))
                  ;; No raw suffix or outgoing pointer. All misses must
                  ;; precede the store so T1 can run the original setter.
                  (let* ((size (and shared (cdr (assoc entry reader-sizes))))
                         (covered (and size (<= (+ 2 index) size)))
                         (dest (if covered base 11)))
                    (move (list :reg dest) src)
                    (unless covered
                      (egcl.abi::octets c #x41 #x81 #x7b (- 260 egcl.abi::+instance-tag+))
                      (egcl.abi::little c (+ 2 index) 4)
                      (branch #x8c fail))
                    (x64-field-operand c #xf6 0 dest offset)
                    (egcl.abi::octets c egcl.abi::+fixnum-mask+)
                    (branch #x85 fail)
                    (move (list :reg reg) value)
                    (x64-field-operand c #x89 reg dest offset))
                  (when dst (move dst (list :reg reg))))
                (when (or dst bounds)
                  ;; On a range miss T1 repeats the read. Keep the old
                  ;; destination and receiver intact until the check passes.
                  (let ((out (if bounds 0 (or (x64-assigned-register dst) 0))))
                    (move (list :reg base) src)
                    (x64-field-operand c #x8b out base offset)
                    (when bounds
                      (assert (and (zerop (first bounds)) (<= 0 (second bounds) +fix-high+)))
                      (encode-interval-branch c (core-function-homes core) load store
                                              (cons '(:reg 0) bounds) fail))
                    (when dst (move dst (list :reg out))))))
            (return-from encode-guarded-operation (list fail nil (third key) recipe)))))
      (when (eq (machine-op-opcode op) :guard-vector-store)
        (destructuring-bind (owner index value) (machine-op-inputs op)
          (move '(:reg 0) (assigned-location plan owner at))
          (unless (entry-vector-layout-p machine op :vector)
            (egcl.abi::check-rax-tag c egcl.abi::+heap-tag+ fail)
            (egcl.abi::octets c #x83 #x78 (- 256 egcl.abi::+heap-tag+)
                              egcl.abi::+simple-vector-layout+)
            (branch #x85 fail))
          (egcl.abi::check-array-index
           c (lambda () (move '(:reg 11) (assigned-location plan index at))) fail
           (logbitp 1 (machine-op-fixnum-mask op)))
          (let ((stored (x64-guarded-vector-store c 0 11 (assigned-location plan value at)
                                                  (eq :tag (machine-op-interval-proof op)) #'move)))
            (when dst (move dst stored)))
          (return-from encode-guarded-operation (list fail nil (third key) recipe))))
      (when (member (machine-op-opcode op) '(:guard-octet-store :guard-u16-store))
        ;; Keep all three inputs intact until the last check. T1 retries
        ;; the complete store on a miss, including displaced arrays.
        (destructuring-bind (owner index value) (machine-op-inputs op)
          (let ((src (assigned-location plan value at))
                (wide (eq (machine-op-opcode op) :guard-u16-store)))
            (unless (eq :range (machine-op-interval-proof op))
              (move '(:reg 0) src)
              (egcl.abi::emit-fixnum-guard c 0 (if wide 65535 255) fail))
            (move '(:reg 0) (assigned-location plan owner at))
            (unless (entry-vector-layout-p machine op (if wide :u16s :octets))
              (egcl.abi::check-rax-tag c egcl.abi::+heap-tag+ fail)
              (egcl.abi::octets c #x83 #x78 (- 256 egcl.abi::+heap-tag+)
                                (machine-op-immediate op))
              (branch #x85 fail))
            (egcl.abi::check-array-index
             c (lambda () (move '(:reg 11) (assigned-location plan index at))) fail
             (logbitp 1 (machine-op-fixnum-mask op)))
            ;; A 16-bit lane uses the tagged subscript directly.
            (unless wide (egcl.abi::octets c #x49 #xd1 #xeb))
            (egcl.abi::octets c #x4a #x8d #x44 #x18 (- 16 egcl.abi::+heap-tag+))
            (move '(:reg 11) src)
            (egcl.abi::octets c #x49 #xd1 #xeb)
            (if wide (egcl.abi::octets c #x66 #x44 #x89 #x18)
                (egcl.abi::octets c #x44 #x88 #x18))
            (when dst (move dst src))
            (return-from encode-guarded-operation (list fail nil (third key) recipe)))))
      (when (eq (machine-op-opcode op) :guard-product)
        (let* ((src (assigned-location plan (first (machine-op-inputs op)) at))
               (reg (or (x64-assigned-register src) 0)))
          (move (list :reg reg) src)
          (unless (logbitp 0 (machine-op-fixnum-mask op))
            (x64-test-fixnum c reg)
            (branch #x85 fail))
          (let ((factor (machine-op-immediate op)))
            (multiple-value-bind (out undo)
                (guard-result-register :x64 :guard-product dst src (list :immediate factor) recipe)
              (cond ((and (= factor 2) (eq undo :left))
                     ;; ADD retains the discarded high bit in CF. JO
                     ;; leaves it intact for RCR on the overflow edge.
                     (x64-rr c #x01 out out)
                     (setf repair (list (gensym) :halve out nil)))
                    (t
                     ;; Other products can lose multiple bits. Keep
                     ;; the original input intact for T1 on overflow.
                     (when undo (setf out 0))
                     (x64-multiply-immediate c out reg factor)))
              (branch #x80 (if repair (first repair) fail))
              (move dst (list :reg out))
              (return-from encode-guarded-operation (list fail repair (third key) recipe))))))
      (when (eq (machine-op-opcode op) :guard-word)
        (destructuring-bind (slot expr bounds constants) (machine-op-immediate op)
          (let* ((locations (map 'vector (lambda (name) (assigned-location plan name at))
                                 (machine-op-inputs op)))
                 (args (map 'vector #'x64-assigned-register locations)))
            (assert (or (null bounds) (= (length args) (length bounds))))
            (x64-guard-binding c slot fail 0)
            (x64-integer-expression c expr bounds args #'branch fail
                                   (lambda (i) (move '(:reg 11) (aref locations i)))
                                   constants)
            (move dst result)
            (return-from encode-guarded-operation (list fail nil (third key) recipe)))))
      (destructuring-bind (left &optional right) (machine-op-inputs op)
        (let* ((kind (machine-op-opcode op))
               (imm (and (member kind '(:guard-add :guard-sub)) (null right)
                         (machine-op-immediate op)))
               (lhs (assigned-location plan left at))
               (rhs (if imm (list :immediate imm) (assigned-location plan right at))))
          (if (eq kind :guard-aref)
              (let ((layout (machine-op-immediate op)))
                (move '(:reg 0) lhs)
                (unless (or (and (= layout egcl.abi::+octet-vector-layout+)
                                 (entry-vector-layout-p machine op :octets))
                            (and (= layout egcl.abi::+u16-vector-layout+)
                                 (entry-vector-layout-p machine op :u16s))
                            (and (= layout egcl.abi::+simple-vector-layout+)
                                 (entry-vector-layout-p machine op :vector)))
                  (egcl.abi::check-rax-tag c egcl.abi::+heap-tag+ fail)
                  (egcl.abi::octets c #x83 #x78 (ldb (byte 8 0) (- egcl.abi::+heap-tag+)) layout)
                  (branch #x85 fail))
                (egcl.abi::check-array-index c (lambda () (move '(:reg 11) rhs)) fail
                                             (logbitp 1 (machine-op-fixnum-mask op)))
                (egcl.abi::emit-array-payload c layout)
                (egcl.abi::emit-array-tag c layout))
              (multiple-value-bind (out undo) (guard-result-register :x64 kind dst lhs rhs recipe)
                (let ((a (or (and *direct-operands* (x64-assigned-register lhs)) 0))
                      ;; A literal right operand is an immediate (see SELECT).
                      (b (if imm rhs (or (and *direct-operands* (x64-assigned-register rhs)) 11))))
                  (setf result (list :reg out))
                  (move (list :reg a) lhs)
                  (unless imm (move (list :reg b) rhs))
                  (unless (logbitp 0 (machine-op-fixnum-mask op))
                    (x64-test-fixnum c a)
                    (branch #x85 fail))
                  (unless (or imm (logbitp 1 (machine-op-fixnum-mask op)))
                    (x64-test-fixnum c b)
                    (branch #x85 fail))
                  ;; ADD can commute when the right input dies into DST.
                  (when (eq undo :right) (assert (not imm)) (rotatef a b))
                  (move result (list :reg a))
                  (x64-add-sub c (if (eq kind :guard-add) :add :sub) out b)
                  (unless (machine-op-no-overflow op)
                    (when undo
                      (setf repair (list (gensym) (if (eq kind :guard-add) :sub :add) out b)))
                    (branch #x80 (if repair (first repair) fail))))))))
      (if forward
          (assert (and (equal dst (list :slot forward)) (equal result '(:reg 0))))
          (move dst result))
      ;; No exit when overflow is impossible and every input is a known fixnum.
      (unless (and (machine-op-no-overflow op)
                   (= (machine-op-fixnum-mask op)
                      (1- (ash 1 (length (machine-op-inputs op))))))
        (list fail repair (third key) recipe)))))

(defun x64-clear-recovery-holes (c homes recipe)
  ;; The recipe has already consumed all register and spill sources.
  ;; MOVUPS clears adjacent holes, MOVLPS clears a single tagged word.
  ;; Homes descend from RBP, so address the last word in each run.
  (let ((sources (frame-recipe-sources recipe)) (zeroed nil))
    (loop for i from 0 below homes unless (assoc i sources) do
      (unless zeroed
        (egcl.abi::octets c #x0f #x57 #xc0) ; XORPS XMM0,XMM0
        (setf zeroed t))
      (let* ((pair (and (< (1+ i) homes) (not (assoc (1+ i) sources))))
             (opcode (if pair #x11 #x13)))
        (when pair (incf i))
        (if (< i 16)
            (egcl.abi::octets c #x0f opcode #x45 (- 256 (* 8 (1+ i))))
            (progn
              (egcl.abi::octets c #x0f opcode #x85)
              (egcl.abi::little c (* -8 (1+ i)) 4)))))))

(defun x64-mixed-add (c a b done)
  ;; Called from the generic tag-miss stub. The inputs remain intact
  ;; for every fallback, including a signaling NaN. XMM0/1 are reserved.
  (let ((left-single (gensym)) (convert (gensym)) (slow (gensym)))
    (labels ((emit (&rest bytes) (apply #'egcl.abi::octets c bytes))
             (branch (cc target)
               (if cc (emit #x0f cc) (emit #xe9))
               (egcl.abi::reference c 0 target))
             (pair (single integer)
               ;; Check the full low word, not just the pointer tag.
               (when (> single 7) (emit #x41))
               (emit #x83 (+ #xf8 (mod single 8)) egcl.abi::+single-tag+)
               (branch #x85 slow)
               (emit #x50 #x66 (if (> single 7) #x49 #x48)
                     #x0f #x6e (+ #xc8 (mod single 8))) ; PUSH RAX, MOVQ XMM1,single
               (unless (zerop integer) (x64-rr c #x89 0 integer))))
      (x64-test-fixnum c a)
      (branch #x85 left-single)
      (pair b a)
      (branch nil convert)
      (egcl.abi::mark-label c left-single)
      (x64-test-fixnum c b)
      (branch #x85 slow)
      (pair a b)
      (egcl.abi::mark-label c convert)
      ;; EGCL_ENTER installs masked nearest-even SSE. Even the largest
      ;; fixnum is smaller than half an ULP at FLT_MAX. Leave nonfinite
      ;; operands to the trap-aware helper with both inputs intact.
      (emit #x48 #xd1 #xf8                         ; SAR RAX,1
            #x66 #x0f #x73 #xd1 32                ; PSRLQ XMM1,32
            #xf3 #x48 #x0f #x2a #xc0              ; CVTSI2SS XMM0,RAX
            #x66 #x0f #x7e #xc8                   ; MOVD EAX,XMM1
            #x01 #xc0                             ; ADD EAX,EAX drops sign
            #x3d 0 0 0 #xff #x58)                 ; CMP EAX,0xff000000 / POP RAX
      (branch #x83 slow)                          ; JAE for Inf or NaN
      (emit #xf3 #x0f #x58 #xc1)                  ; ADDSS XMM0,XMM1
      (emit #x66 #x0f #x7e #xc0 #x48 #xc1 #xe0 32 #x0c egcl.abi::+single-tag+)
      (unless (zerop a) (x64-rr c #x89 a 0))
      (branch nil done)
      (egcl.abi::mark-label c slow))))

(defun x64-helper-miss (c &optional site assumption)
  ;; Noncollecting compiler service. All tagged operands are back in
  ;; T1 homes. A PC in this code body identifies the exact version even
  ;; after redefinition: the shared logger passes its return address.
  ;; Zero denotes an unsampled miss. A Core ID must still match a
  ;; sampled operation in the exact T1 owner to qualify for retry.
  ;; RCX carries the assumption above the unchanged 32-bit Core ID.
  (cond ((member assumption '(:double :vector :structure :u16s :string))
         (egcl.abi::octets c #x48 #xb9)
         (egcl.abi::little c site 4)
         (egcl.abi::little c (ecase assumption (:double 1) (:vector 2) (:structure 3) (:u16s 4) (:string 5)) 4))
        (site (egcl.abi::octets c #xb9) (egcl.abi::little c site 4))
        (t (egcl.abi::octets c #x31 #xc9)))
  (egcl.abi::octets c #x41 #xff #x57 egcl.abi::+exec-miss-stub+)) ; CALL [R15+disp8]

(defvar *literal-resumes* t
  "Let a guard whose literal comes from the preceding CONSTANT resume T1
before that constant, which then reloads the literal itself.")

(defun literal-resume-stub (core op stub)
  ;; Only for the covered exit. An exit reached by a tag or overflow
  ;; branch must resume the operation whose record precedes the branch.
  ;; STUB is (fail repair id recipe). An immediate + or - guard whose
  ;; literal is produced by the Core operation just before it can resume
  ;; T1 at that CONSTANT instead: the state is the same except that the
  ;; literal's home is not yet written, and T1 writes it. The exit then
  ;; skips materializing the literal. ID still names the guard, for the
  ;; miss log. The fifth element is (resume-id . recipe without the
  ;; literal), used only by the ordinary exit; clones and inline exits
  ;; join exits that resume at the guard and keep the full recipe.
  (let* ((inst (machine-op-source op))
         (literal (and *literal-resumes* (machine-op-immediate op)
                       (null (rest (machine-op-inputs op)))
                       (find-if (lambda (name)
                                  (let ((origin (ssa-name-origin name)))
                                    (and (instruction-p origin)
                                         (eq :constant (instruction-op origin)))))
                                (tagged-operands (instruction-inputs inst)))))
         (constant (and literal (ssa-name-origin literal)))
         (ids (mapcar #'first (core-function-operations core)))
         (at (and constant (position (instruction-id constant) ids))))
    (if (and at (eql (nth (1+ at) ids) (instruction-id inst)))
        (destructuring-bind (fail repair id recipe) stub
          (let ((home (ssa-name-variable literal))
                (copy (copy-frame-recipe recipe)))
            (setf (frame-recipe-sources copy)
                  (remove home (frame-recipe-sources recipe) :key #'first))
            (list fail repair id recipe (cons (instruction-id constant) copy))))
        stub)))

(defun emit-guard-exit (stub cfg c load store inline-encoder exits return-roots
                        &optional helper-backoff assumption)
  (destructuring-bind (fail repair id recipe &optional resume) stub
    ;; Only overflow can have destroyed a live input. Tag misses
    ;; arrive with both originals intact and must skip this repair.
    (when repair
      (destructuring-bind (label kind out other) repair
        (egcl.abi::mark-label c label)
        (if (eq kind :halve)
            (egcl.abi::octets c (if (> out 7) #x49 #x48) #xd1 (+ #xd8 (mod out 8)))
            (x64-add-sub c kind out other))))
    (egcl.abi::mark-label c fail)
    (let* ((core (cfg-core cfg)) (origins (cfg-origins cfg))
           (source (and origins (gethash id origins))))
      (cond (inline-encoder (funcall inline-encoder :exit id c load store))
            (source
             ;; Clones share the original exit after restoring their homes.
             (restore-tagged-homes c core recipe load store)
             (egcl.abi::octets c #xe9)
             (egcl.abi::reference c 0 (gethash source exits)))
            (t
             ;; A shared exit label must resume at the guard itself.
             (let* ((shared (gethash id exits))
                    (recipe (if (and resume (not shared)) (cdr resume) recipe)))
               (restore-tagged-homes c core recipe load store)
               ;; The T1 walker scans every home. Fill holes only after
               ;; restoring all sources (including spills and registers).
               (when return-roots
                 (x64-clear-recovery-holes c (core-function-homes core) recipe))
               (when shared (egcl.abi::mark-label c shared))
               (when helper-backoff (x64-helper-miss c id assumption))
               (emit-frame-exit c (core-function-homes core) (core-function-minimum core)
                                (if (and resume (not shared)) (car resume) id) :before)))))))

(defun emit-return-barrier (c core recipe id phase load store &optional results)
  ;; A successful poll or managed call may have invalidated this body.
  ;; Test only after GC has rewritten homes or results have committed.
  (let ((valid (gensym)))
    (egcl.abi::octets c #x4c #x8b #x1d)
    (egcl.abi::reference c egcl.abi::+return-barrier+ id)
    (egcl.abi::octets c #x4d #x85 #xdb #x0f #x84)
    (egcl.abi::reference c 0 valid)
    (if results
        (emit-frame-exit c (core-function-homes core) (core-function-minimum core) id phase t)
        (emit-recipe-exit c core recipe id phase load store))
    (egcl.abi::mark-label c valid)))

(defun x64-entry-checks (c core checks load id inline-encoder helper-backoff)
  ;; The first :before PC owns this exit. All arguments still occupy
  ;; their canonical homes and the body has performed no effects.
  (let ((fail (gensym)) (pass (gensym))
        ;; Existing guards use (home . minimum) or (home). The sampled
        ;; array guard carries (home kind minimum original-site).
        (sampled (and (consp (cdar checks)) (first checks))))
    (when sampled
      (assert (member (second sampled) '(:octets :u16s :vector)))
      ;; Give every sampled layout a distinct miss site so only
      ;; that assumption is suppressed on the next compilation.
      (when (rest checks)
        (x64-entry-checks c core (rest checks) load id inline-encoder helper-backoff)
        (setf checks (list sampled))))
    (flet ((reject (cc)
             (egcl.abi::octets c #x0f cc)
             (egcl.abi::reference c 0 fail)))
      (loop for (home . bound) in checks
            for length = (if sampled (third sampled) bound) do
        (funcall load 0 home)
        (if length
            (progn
              (egcl.abi::check-rax-tag c egcl.abi::+heap-tag+ fail)
              (egcl.abi::octets c #x83 #x78 (ldb (byte 8 0) (- egcl.abi::+heap-tag+))
                                (case (second sampled)
                                  (:octets egcl.abi::+octet-vector-layout+)
                                  (:u16s egcl.abi::+u16-vector-layout+)
                                  (otherwise egcl.abi::+simple-vector-layout+)))
              (reject #x85)
              (when (plusp length)
                (egcl.abi::octets c #x48 #x81 #x78 (- 8 egcl.abi::+heap-tag+))
                (egcl.abi::little c (ash length 1) 4)
                (reject #x82)))
            (progn (egcl.abi::octets c #xa8 1) (reject #x85)))))
    (egcl.abi::octets c #xe9)
    (egcl.abi::reference c 0 pass)
    (egcl.abi::mark-label c fail)
    (if inline-encoder
        (funcall inline-encoder :entry id c load nil)
        (progn
          (when helper-backoff (x64-helper-miss c (fourth sampled) (second sampled)))
          (emit-frame-exit c (core-function-homes core) nil id :before)))
    (egcl.abi::mark-label c pass)))

(defun x64-reader-entry (c layouts load fail minimum sizes)
  ;; Only RAX and R11 are scratch before the argument shuffle. The
  ;; loader recognizes this pair of branches to the same cold exit.
  (loop for (home . layout) in layouts
        ;; Ranged entry writes zero for an omitted argument. Its incoming
        ;; register may contain arbitrary bits, so guard the saved home.
        for reg = (or (and (or (null minimum) (< home minimum))
                           (nth home (argument-registers :x64))) 0) do
    (when (zerop reg) (funcall load 0 home))
    (egcl.abi::octets c (if (> reg 7) #x45 #x44) #x8d (+ #x58 (mod reg 8))
                      (- 256 egcl.abi::+instance-tag+) #x41 #xf6 #xc3
                      egcl.abi::+tag-mask+ #x0f #x85)
    (egcl.abi::reference c 0 fail)
    (when (> reg 7) (egcl.abi::octets c #x41))
    (egcl.abi::octets c #x81 (+ #x78 (mod reg 8)) (- 256 egcl.abi::+instance-tag+))
    (egcl.abi::little c layout 4)
    (egcl.abi::octets c #x0f #x85)
    (egcl.abi::reference c 0 fail)
    ;; Signed comparison rejects mixed instances with a raw suffix.
    ;; The size, like the exact DEFSTRUCT layout, survives a poll.
    (let ((words (cdr (assoc home sizes))))
      (when words
        (when (> reg 7) (egcl.abi::octets c #x41))
        (egcl.abi::octets c (if (< words 128) #x83 #x81) (+ #x78 (mod reg 8))
                          (- 260 egcl.abi::+instance-tag+))
        (egcl.abi::little c words (if (< words 128) 1 4))
        (egcl.abi::octets c #x0f #x8c)
        (egcl.abi::reference c 0 fail)))))

(defun x64-immediate-branches (machine schedule)
  ;; A character or small fixnum embeds its entire tagged representation
  ;; in a sign-extended imm32. Keep the literal when a shuffle or either
  ;; successor needs it. No safepoint lies between these two operations.
  (let (pairs)
    (dolist (block (cfg-blocks (machine-function-cfg machine)))
      (loop for (literal branch) on (bb-instructions block)
            when (and branch (member (instruction-op literal) '(:constant :character))
                      (eq (instruction-op branch) :branch-eq)) do
        (let* ((from (instruction-id literal)) (to (instruction-id branch))
               (op (gethash from (machine-function-sites machine)))
               (test (gethash to (move-schedule-comparisons schedule)))
               (home (first (instruction-args literal)))
               (args (instruction-args branch))
               (value (instruction-immediate literal))
               (imm (case (instruction-op literal)
                      (:character
                       (when (gethash from (move-schedule-leaves schedule))
                         (logior (ash value 4) egcl.abi::+character-tag+)))
                      (:constant
                       (when (and op (eq (machine-op-opcode op) :literal))
                         (ash value 1))))))
          (when (and test (typep imm '(signed-byte 32))
                     (/= (first args) (second args))
                     (or (= home (first args)) (= home (second args)))
                     (not (mask-member-p home (instruction-live-after branch)))
                     (null (gethash from (move-schedule-after schedule)))
                     (null (gethash to (move-schedule-before schedule))))
            (unless pairs (setf pairs (make-hash-table)))
            (setf (gethash from pairs) :omit
                  (gethash to pairs) (cons imm (if (= home (first args))
                                                   (assigned-comparison-right test)
                                                   (assigned-comparison-left test))))))))
    pairs))

(defun x64-overflow-producer (test block leaves)
  ;; With both operands proved, generic +/- takes its slow path only
  ;; on signed overflow. Its exact integer result then exceeds FIXNUM.
  ;; A narrower interval can still fail after an ordinary machine hit.
  (when (and (eq (instruction-op test) :fixnum-test)
             (= (fourth (instruction-args test)) +fix-low+)
             (= (fifth (instruction-args test)) +fix-high+))
    (let* ((value (copy-source (first (instruction-inputs test))))
           (op (ssa-name-origin value))
           (edges (bb-incoming block)))
      ;; Checked arithmetic ends its block. Do not bypass another
      ;; predecessor, e.g. a join that supplies a different value.
      (when (and (instruction-p op) (member (instruction-op op) '(:add :sub))
                 edges (null (cdr edges)) (eq (arc-kind (car edges)) :next)
                 (eq (ssa-name-block value) (arc-from (car edges))))
        (let ((leaf (gethash (instruction-id op) leaves)))
          (when (and leaf (= (assigned-leaf-fixnum-mask leaf) 3)
                     (not (assigned-leaf-mixed-add leaf)))
            (instruction-id op)))))))

(defun x64-scalar-entry (block code schedule ranges)
  ;; A merge may include arbitrary integers. Redirect only direct jumps
  ;; whose own incoming argument is entirely inside a scalar interval.
  ;; Leave every edge shuffle, import and ordinary resume PC alone.
  (let* ((label (first (bb-instructions block)))
         (pos (position (first (instruction-inputs code)) (bb-parameters block)))
         (targets (move-schedule-targets schedule)) entry)
    (when (and pos (eq (instruction-op label) :label)
               (eq code (second (bb-instructions block)))
               (not (gethash (instruction-id label) (move-schedule-after schedule)))
               (not (gethash (instruction-id code) (move-schedule-before schedule))))
      (dolist (edge (bb-incoming block))
        (when (eq (arc-kind edge) :jump)
          (let* ((jump (car (last (bb-instructions (arc-from edge)))))
                 (id (instruction-id jump))
                 (target (gethash id targets))
                 (stub (and target (assoc target (move-schedule-stubs schedule))))
                 (interval (nth pos (gethash edge ranges))))
            (when (and (eq (instruction-op jump) :jump)
                       (or (not target) stub) interval
                       (or (<= 0 (car interval) (cdr interval) #xd7ff)
                           (<= #xe000 (car interval) (cdr interval) #x10ffff)))
              (unless entry (setf entry (gensym)))
              (if stub (setf (third stub) entry) (setf (gethash id targets) entry)))))))
    entry))

(defun x64-character-codes (cfg schedule)
  ;; Adjacent checked operations are in separate blocks. Use the
  ;; fixnum representation across their normal edge only when no
  ;; other consumer needs the intermediate character.
  (let ((leaves (move-schedule-leaves schedule)) codes)
    (dolist (block (cfg-blocks cfg))
      (let* ((read (car (last (bb-instructions block))))
             (edge (and read (member (instruction-op read) '(:char :schar))
                        (find :next (bb-outgoing block) :key #'arc-kind)))
             (next (and edge (arc-to edge)))
             (code (and next (not (rest (bb-incoming next))) (first (bb-instructions next)))))
        (when (and code (eq (instruction-op code) :char-code))
          (let ((home (first (instruction-args read)))
                (from (instruction-id read)) (to (instruction-id code)))
            (when (and (= home (second (instruction-args code)))
                       (not (mask-member-p home (instruction-live-after code)))
                       (gethash from leaves) (gethash to leaves))
              (unless codes (setf codes (make-hash-table)))
              (setf (gethash from codes) t (gethash to codes) t))))))
    codes))

(defun x64-scalar-stores (machine schedule)
  ;; Keep the ordinary CODE-CHAR and SETF entry PCs for recovery. A direct
  ;; write may skip both only when neither Lisp result escapes the pair.
  (let ((leaves (move-schedule-leaves schedule))
        (ranges (machine-function-scalar-edges machine)) pairs)
    (when ranges
      (dolist (block (cfg-blocks (machine-function-cfg machine)))
        ;; A checked operation ends its block. Follow only the normal
        ;; fallthrough into a single-predecessor store.
        (let* ((code (car (last (bb-instructions block))))
               (edge (and code (eq (instruction-op code) :code-char)
                          (find-if (lambda (e) (member (arc-kind e) '(:next :after-call)))
                                   (bb-outgoing block))))
               (next (and edge (arc-to edge)))
               (write (and next (not (rest (bb-incoming next))) (first (bb-instructions next)))))
          (when (and write (eq (instruction-op write) :schar-store))
            (let* ((from (instruction-id code)) (to (instruction-id write))
                   (args (instruction-args write)) (value (fourth args))
                   (leaf (gethash from leaves)) (sink (gethash to leaves))
                   (inputs (and sink (assigned-leaf-inputs sink)))
                   (moves (append (gethash from (move-schedule-after schedule))
                                  (gethash to (move-schedule-before schedule)))))
              (when (and leaf sink (not (assigned-leaf-output sink))
                         (= value (first (instruction-args code)))
                         (not (member value (list (second args) (third args))))
                         (not (mask-member-p value (instruction-live-after write)))
                         ;; Defer independent shuffles until the store commits.
                         ;; Neither address input may need a preceding move.
                         (not (loop for (dst src) in moves
                                    thereis (or (member dst (list (first inputs) (second inputs))
                                                        :test #'equal)
                                                (equal src (assigned-leaf-output leaf))))))
                (unless pairs (setf pairs (make-hash-table)))
                (let ((done (gensym))
                      (entry (and ranges (x64-scalar-entry block code schedule ranges))))
                  (setf (gethash from pairs) (list (first (assigned-leaf-inputs leaf))
                                                   (first inputs) (second inputs) done entry moves)
                        (gethash to pairs) done))))))))
    pairs))

(defun emit-x64-scalar-store (c homes load store pair)
  ;; Rotate the fixnum tag to the sign bit. One unsigned comparison
  ;; rejects non-fixnums, negative codes and the entire surrogate range
  ;; and above. On any miss replay both original operations unchanged.
  (destructuring-bind (source owner index done entry moves) pair
    (let ((slow (gensym)))
      (encode-assigned-move c homes load store '(:reg 0) source)
      (egcl.abi::octets c #x48 #xd1 #xc8 #x48 #x3d #x00 #xd8 #x00 #x00 #x0f #x83)
      (egcl.abi::reference c 0 slow)
      (when entry (egcl.abi::mark-label c entry))
      (encode-assigned-move c homes load store '(:reg 0) owner)
      (egcl.abi::check-rax-tag c egcl.abi::+heap-tag+ slow)
      (egcl.abi::check-writable-string c slow)
      (egcl.abi::check-array-index c (lambda () (encode-assigned-move c homes load store '(:reg 11) index)) slow)
      ;; No safepoint or branch while RAX holds the interior pointer.
      (egcl.abi::octets c #x4a #x8d #x44 #x58 (- 16 egcl.abi::+heap-tag+))
      (encode-assigned-move c homes load store '(:reg 11) source)
      (egcl.abi::octets c #x41 #xd1 #xeb #x44 #x89 #x18)
      (loop for (dst src) in moves do (encode-assigned-move c homes load store dst src))
      (egcl.abi::octets c #xe9)
      (egcl.abi::reference c 0 done)
      (egcl.abi::mark-label c slow))))

(defun x64-predicate-branches (cfg schedule)
  ;; Delay an assigned predicate to the adjacent branch. A structure
  ;; operation ends its Core block, so check the unique fallthrough as
  ;; well. The input location must survive unchanged and the predicate
  ;; result must die on both successors, including recovery uses.
  (let ((leaves (move-schedule-leaves schedule)) pairs)
    (dolist (block (cfg-blocks cfg))
      (loop for tail on (bb-instructions block)
            for prior = nil then test
            for test = (car tail) for op = (instruction-op test)
            for layout = (when (and (eq op :structure)
                                    (eq :test (first (instruction-immediate test))))
                           (let ((variants (third (instruction-immediate test))))
                             (and (null (cdr variants)) (caar variants))))
            for branch = (if layout
                             (let* ((edge (find :next (bb-outgoing block) :key #'arc-kind))
                                    (next (and edge (arc-to edge))))
                               (and next (null (rest (bb-incoming next)))
                                    (first (bb-instructions next))))
                             (second tail))
            when (and branch (eq (instruction-op branch) :branch-nil)
                      (or layout (member op '(:fixnum-test :tag-test)))) do
        (let* ((args (instruction-args test)) (result (first args))
               (value (if layout (third args) (second args)))
               (truth (if layout (fourth args) (third args)))
               ;; Core emits :NIL separately. A symbol denotes non-NIL.
               (literal (and prior (eq (instruction-op prior) :symbol)
                             (= (first (instruction-args prior)) truth)))
               (from (instruction-id test)) (to (instruction-id branch))
               (leaf (gethash from leaves)))
          (when (and leaf (gethash to leaves) (or literal (eq op :fixnum-test))
                     (= result (first (instruction-args branch)))
                     (not (mask-member-p result (instruction-live-after branch)))
                     (null (gethash from (move-schedule-after schedule)))
                     (null (gethash to (move-schedule-before schedule))))
            (unless pairs (setf pairs (make-hash-table)))
            (setf (gethash from pairs) :omit
                  (gethash to pairs)
                  (cons (first (assigned-leaf-inputs leaf))
                        (cond (layout (list :structure layout))
                              ((eq :tag (assigned-leaf-interval-proof leaf))
                               (list (fourth args) (fifth args) :tag))
                              (t (cdddr args)))))
            (when (and (= value truth) (eq :range (assigned-leaf-interval-proof leaf)))
              (setf (gethash to pairs) :omit))
            ;; The truth symbol is now unused. Only drop its load if it
            ;; feeds this test alone and no intervening move reads it.
            (when (and literal (/= value truth)
                       (not (mask-member-p truth (instruction-live-after test)))
                       (gethash (instruction-id prior) leaves)
                       (null (gethash (instruction-id prior) (move-schedule-after schedule)))
                       (null (gethash from (move-schedule-before schedule))))
              (setf (gethash (instruction-id prior) pairs) :omit)
              ;; This branch consumes only the compiler's truth symbol.
              ;; A contained interval makes the miss edge impossible.
              (if (eq :range (assigned-leaf-interval-proof leaf))
                  (setf (gethash to pairs) :omit)
                  (let ((site (x64-overflow-producer test block leaves)))
                    (when site
                      (setf (gethash to pairs) (list :overflow site (gethash to pairs)))))))))))
    pairs))

(defun x64-biased-address (c dst base delta)
  ;; LEA into RAX (interval check) or RDI (call argument).
  (let ((short (typep delta '(signed-byte 8))) (rm (mod base 8)))
    (egcl.abi::octets c (if (> base 7) #x49 #x48) #x8d
                      (+ (if short #x40 #x80) (* 8 dst) rm))
    (when (= rm 4) (egcl.abi::octets c #x24))
    (egcl.abi::little c delta (if short 1 4))))

(defun encode-interval-branch (c homes load store guard miss)
  (destructuring-bind (source low high &optional proof) guard
    (let* ((full (and (= low -4611686018427387904) (= high 4611686018427387903)))
           (unsigned (zerop low))
           (mask (egcl.abi::x64-interval-mask low high))
           ;; General intervals subtract LOW destructively in scratch RAX.
           (reg (or (and (or full unsigned mask) (eq (first source) :reg)
                         (x64-assigned-register source)) 0)))
      (encode-assigned-move c homes load store (list :reg reg) source)
      (cond ((and mask unsigned (not (zerop reg)))
             ;; No bias is needed. Test the tagged word in place.
             (egcl.abi::octets c (if (> reg 7) #x49 #x48) #xf7 (+ #xc0 (mod reg 8)))
             (egcl.abi::little c mask 4)
             (egcl.abi::octets c #x0f #x85)
             (egcl.abi::reference c 0 miss))
            (mask
             (unless unsigned (x64-biased-address c 0 reg (* -2 low)))
             (egcl.abi::emit-interval-mask c mask miss))
            ((or full unsigned)
             ;; A proven fixnum may still fall outside a narrower
             ;; declaration. Keep the unsigned range comparison below.
             (unless (eq proof :tag)
               (x64-test-fixnum c reg)
               (egcl.abi::octets c #x0f #x85)
               (egcl.abi::reference c 0 miss))
             (when unsigned
               ;; A wide bound still benefits from a proven tag. R11
               ;; holds the limit when it cannot be sign-extended.
               (cond ((= high +fix-high+)
                      ;; Once the tag is known, the sign bit alone
                      ;; distinguishes nonnegative fixnums.
                      (x64-rr c #x85 reg reg))
                     ((typep high '(unsigned-byte 30))
                      (egcl.abi::octets c (if (> reg 7) #x49 #x48)
                                        (if (< high 64) #x83 #x81) (+ #xf8 (mod reg 8)))
                      (egcl.abi::little c (* 2 high) (if (< high 64) 1 4)))
                     (t (x64-load-fixnum c 11 high)
                        (x64-rr c #x39 reg 11)))
               ;; TEST clears OF, so the ordinary signed JL tests SF.
               (egcl.abi::octets c #x0f (if (= high +fix-high+) #x8c #x87))
               (egcl.abi::reference c 0 miss)))
            (t (egcl.abi::emit-fixnum-guard c low high miss))))))

(defun private-index-literal-p (prior read schedule)
  ;; In the same block the literal must die at this read, without
  ;; an intervening split or another use as the vector itself.
  (when (and prior (eq (machine-op-opcode prior) :literal))
    (let* ((literal (machine-op-source prior)) (inst (machine-op-source read))
           (index (second (machine-op-inputs read))))
      (and (eq :constant (instruction-op literal))
           (eq index (first (machine-op-outputs prior)))
           (not (eq index (first (machine-op-inputs read))))
           (not (mask-member-p (ssa-name-variable index) (instruction-live-after inst)))
           (not (gethash (instruction-id literal) (move-schedule-after schedule)))
           (not (gethash (instruction-id inst) (move-schedule-before schedule)))))))

(defun x64-vector-displacement (index)
  (+ (- 16 egcl.abi::+heap-tag+) (* 8 index)))

(defun x64-store-plan (machine op index copies schedule proofs)
  ;; SETF commonly ends with three private copies into the template
  ;; homes. Consume their sources directly if nothing intervenes.
  (let* ((inst (machine-op-source op))
         (args (machine-op-inputs op))
         (plan (machine-function-assignment machine))
         (positions (live-plan-positions (machine-function-liveness machine)))
         (before (move-schedule-before schedule))
         (after (move-schedule-after schedule))
         (sources nil))
    (when (and (every (lambda (copy) (and copy (eq :copy (machine-op-opcode copy)))) copies)
               (not (gethash (instruction-id inst) before))
               (loop for copy in copies
                     for id = (instruction-id (machine-op-source copy))
                     for dst = (first (machine-op-outputs copy))
                     for src = (first (machine-op-inputs copy))
                     always (and (member dst args) (not (member src args))
                                 (not (mask-member-p (ssa-name-variable dst)
                                                     (instruction-live-after inst)))
                                 (not (gethash id after)) (not (gethash id before)))))
      (dolist (copy copies)
        (setf (gethash (instruction-id (machine-op-source copy)) proofs) :omit)
        (push (cons (first (machine-op-outputs copy))
                    (assigned-location plan (first (machine-op-inputs copy))
                                       (gethash copy positions))) sources)))
    (flet ((source (arg)
             (or (cdr (assoc arg sources)) (list :slot (ssa-name-variable arg)))))
      (list index (source (first args)) (source (third args))))))

(defun x64-joined-vector-high (blocks block owner)
  ;; Walk a small predecessor tree only when domination did not suffice.
  ;; A shared budget bounds work even in a chain of diamonds. Refuse
  ;; backedges and transfers: a failing read is never a witness.
  (let ((budget 16))
    (labels ((incoming (b name)
               (let ((position (and (eq (ssa-name-block name) b)
                                    (position name (bb-parameters b)))))
                 (when (and (bb-incoming b)
                            (or position (not (eq (ssa-name-block name) b))))
                   (loop for edge in (bb-incoming b)
                         for from = (arc-from edge)
                         for high = (and (plusp budget)
                                         (< (bb-index from) (bb-index b))
                                         (member (arc-kind edge) '(:jump :next :eq :nil :exit))
                                         (witness from (if position
                                                           (copy-source (nth position (arc-arguments edge)))
                                                           name)))
                         unless high do (return nil)
                         minimize high))))
             (witness (b name)
               (decf budget)
               (dolist (op (aref blocks (bb-index b)))
                 (when (and (svref-leaf-p op)
                            (eq name (copy-source (first (machine-op-inputs op)))))
                   (return-from witness
                     (max -1 (or (literal-step (second (machine-op-inputs op))) -1)))))
               (incoming b name)))
      (incoming block owner))))

(defun primary-line-hit-p (block owner)
  ;; EMIT-PRIMARY-LINE returns NIL or a checked four-element simple
  ;; vector. Only the fallthrough of a test on this SSA value proves
  ;; the latter. A join or a different test must keep the normal checks.
  (let ((probe (ssa-name-origin owner)) (edge (first (bb-incoming block))))
    (and (instruction-p probe) (eq :structure (instruction-op probe))
         (eq :primary-line (car (instruction-immediate probe)))
         edge (null (rest (bb-incoming block))) (eq :next (arc-kind edge))
         (let ((test (car (last (bb-instructions (arc-from edge))))))
           (and test (eq :branch-nil (instruction-op test))
                (eq owner (copy-source (first (instruction-inputs test)))))))))

(defun x64-tested-layout-p (block owner layout)
  ;; Resolve a join only if every incoming value passed the exact
  ;; predicate. Never infer a layout from an untaken test or a subtype
  ;; union. Bound the search and stop at transfers and backedges.
  (let ((budget 16))
    (labels ((hit (from name)
               (let ((branch (car (last (bb-instructions from)))))
                 (when (and branch (eq :branch-nil (instruction-op branch)))
                   (let ((test (ssa-name-origin (copy-source (first (instruction-inputs branch))))))
                     (and (instruction-p test) (eq :structure (instruction-op test))
                          (eq :test (first (instruction-immediate test)))
                          (let ((variants (third (instruction-immediate test))))
                            (and (eql layout (caar variants)) (null (cdr variants))))
                          (eq name (copy-source (first (instruction-inputs test)))))))))
             (incoming (b name)
               (let ((position (and (eq (ssa-name-block name) b)
                                    (position name (bb-parameters b)))))
                 (and (bb-incoming b)
                      (or position (not (eq (ssa-name-block name) b)))
                      (loop for edge in (bb-incoming b)
                            for from = (arc-from edge)
                            for source = (if position (copy-source (nth position (arc-arguments edge))) name)
                            always (and (plusp (decf budget))
                                        (< (bb-index from) (bb-index b))
                                        (member (arc-kind edge) '(:jump :next))
                                        (or (and (eq :next (arc-kind edge)) (hit from source))
                                            (incoming from source))))))))
      (incoming block owner))))

(defun x64-access-proofs (machine schedule)
  ;; A successful SVREF proves a fixed simple-vector layout and a
  ;; minimum length for this SSA value. A failed check never rejoins.
  ;; Keep only facts from blocks that dominate the current access.
  (let ((blocks (machine-function-blocks machine)) proofs known lists records)
    (dolist (block (cfg-blocks (machine-function-cfg machine)))
      (let (oldest previous prior)
        (dolist (op (aref blocks (bb-index block)))
          ;; A successful leaf read proves the exact immutable layout
          ;; for this SSA value. Reload the field, which may have changed.
          (when (and (eq (machine-op-opcode op) :leaf)
                     (eq (instruction-op (machine-op-source op)) :structure)
                     (eq (car (instruction-immediate (machine-op-source op))) :read))
            (unless records (setf records (make-hash-table :test #'eq)))
            (let* ((inst (machine-op-source op))
                   (layout (caar (third (instruction-immediate inst))))
                   (owner (copy-source (first (machine-op-inputs op))))
                   (check (gethash owner records)))
              (let ((known (and check (eql layout (car check)) (dominates-block-p (cdr check) block))))
                (when (or known (x64-tested-layout-p block owner layout))
                  (unless proofs (setf proofs (make-hash-table)))
                  (setf (gethash (instruction-id inst) proofs) :record))
                (unless known (setf (gethash owner records) (cons layout block))))))
          ;; CAR and CDR accept NIL. Reuse only the tag check, never
          ;; the field value or REQUIRE-CONS's separate NIL exclusion.
          (when (and (eq (machine-op-opcode op) :leaf)
                     (member (instruction-op (machine-op-source op)) '(:car :cdr :require-cons)))
            (unless lists (setf lists (make-hash-table :test #'eq)))
            (let* ((owner (copy-source (first (machine-op-inputs op))))
                   ;; One witness per owner bounds work on wide branches.
                   ;; An unrelated block can only force another check.
                   (check (gethash owner lists)))
              (if (and check (dominates-block-p check block))
                  (progn
                    (unless proofs (setf proofs (make-hash-table)))
                    (setf (gethash (instruction-id (machine-op-source op)) proofs) :list))
                  (setf (gethash owner lists) block))))
          ;; An SVSTORE leaf reads its operands where they are, so it takes
          ;; only layout and bounds facts. A store plan would omit the
          ;; copies it reads.
          (when (or (svref-leaf-p op) (svstore-leaf-p op)
                    (and known (eq :svstore (instruction-op (machine-op-source op)))
                         (not (eq :leaf (machine-op-opcode op)))))
            (unless known (setf known (make-hash-table :test #'eq)))
            (let* ((owner (copy-source (first (machine-op-inputs op))))
                   (index (literal-step (second (machine-op-inputs op))))
                   (path (gethash owner known)))
              (loop while (and path (not (dominates-block-p (caar path) block)))
                    do (pop path))
              (when (and (not path) (primary-line-hit-p block owner))
                (push (cons block 3) path))
              (when (and (not path) (svref-leaf-p op) (cdr (bb-incoming block)))
                (let ((high (x64-joined-vector-high blocks block owner)))
                  (when high (push (cons block high) path))))
              (let* ((high (if path (cdar path) -1))
                     (bounded (and index (<= 0 index high)))
                     (direct (and bounded (typep (x64-vector-displacement index) '(signed-byte 32))))
                     (leaf-store (svstore-leaf-p op))
                     (read (or (svref-leaf-p op) leaf-store)))
                ;; A store needs the full proof. Partial facts can still
                ;; remove a read's layout or bounds checks independently.
                (when (and path (or read direct))
                  (unless proofs (setf proofs (make-hash-table)))
                  (setf (gethash (instruction-id (machine-op-source op)) proofs)
                        (cond ((not read)
                               (x64-store-plan machine op index (list oldest previous prior)
                                               schedule proofs))
                              ((not bounded) :layout)
                              ((not direct) :bounds)
                              (leaf-store index)
                              (t
                               (when (private-index-literal-p prior op schedule)
                                 (setf (gethash (instruction-id (machine-op-source prior)) proofs) :omit))
                               index))))
                (when (and read (or (null path) (and index (> index high))))
                  (push (cons block (max high (or index -1))) path))
                (setf (gethash owner known) path))))
          (setf oldest previous previous prior prior op))))
    proofs))

(defun svstore-leaf-p (op)
  (and (eq (machine-op-opcode op) :leaf)
       (eq (instruction-op (machine-op-source op)) :svstore)))

(defun encode-x64-leaf (leaf context c homes load store wide-store access-proof)
  (destructuring-bind (op args bad-list bad-arity bad-number step) context
    (let* ((inputs (assigned-leaf-inputs leaf)) (dst (assigned-leaf-output leaf))
           (src (first inputs)) (r (or (x64-assigned-register dst) 0)))
      (labels ((emit (&rest bytes) (apply #'egcl.abi::octets c bytes))
               (input (reg source)
                 (encode-assigned-move c homes load store (list :reg reg) source))
               (finish (reg)
                 (encode-assigned-move c homes load store dst (list :reg reg)))
               (branch (cc target)
                 (emit #x0f cc) (egcl.abi::reference c 0 target))
               (load-field (base displacement)
                 (let ((short (typep displacement '(signed-byte 8))))
                   (assert (typep displacement '(signed-byte 32)))
                   (emit (+ #x48 (if (> r 7) 4 0) (if (> base 7) 1 0))
                         #x8b (+ (if short #x40 #x80) (* 8 (mod r 8)) (mod base 8)))
                   (when (= (mod base 8) 4) (emit #x24))
                   (egcl.abi::little c displacement (if short 1 4))))
               (compare-nil (reg)
                 (emit (if (> reg 7) #x4d #x49) #x3b (+ #x47 (* 8 (mod reg 8)))
                       egcl.abi::+exec-nil+)))
        (case op
          ((:symbol :string :literal)
           ;; The loader checks for a wide RAX store after the relocation.
           (emit (if (> r 7) #x4c #x48) #x8b (+ 5 (* 8 (mod r 8))))
           (egcl.abi::reference c (ecase op (:symbol 2) (:string 9) (:literal 10)) (second args))
           (encode-assigned-move c homes load wide-store dst (list :reg r)))
          (:nil
           (emit (if (> r 7) #x4d #x49) #x8b (+ #x47 (* 8 (mod r 8))) egcl.abi::+exec-nil+)
           (finish r))
          ((:branch-nil :check-end)
           (unless (and (not step) (eq :non-nil (assigned-leaf-interval-proof leaf)))
             (let ((a (or (x64-assigned-register src) 0)))
               (input a src)
               (compare-nil a)
               (cond ((eq op :check-end) (branch #x85 bad-arity))
                     (step (egcl.abi::emit-loop-backedge c #x85 step))
                     (t (branch #x84 (second args)))))))
          ((:car :cdr :require-cons)
           (let ((a (or (x64-assigned-register src) 0)))
             (input a src)
             (unless (eq access-proof :list)
               (x64-test-pointer-tag c a egcl.abi::+list-tag+)
               (branch #x85 (egcl.abi::unary-failure-label c a (third args) bad-list)))
             (if (eq op :require-cons)
                 (progn (compare-nil a) (branch #x84 bad-arity))
                 (when dst
                   (load-field a (- (if (eq op :car) egcl.abi::+car-offset+
                                        egcl.abi::+cdr-offset+) egcl.abi::+list-tag+))
                   (finish r)))))
          (:divide-immediate
           ;; Every source register survives, so a tied or shared input
           ;; needs no copy. A spilled one goes through the saved RDX.
           (destructuring-bind (kind divisor) (third args)
             (let ((a (x64-assigned-register src))
                   (nonnegative (eq :nonnegative (assigned-leaf-interval-proof leaf))))
               (if (and a (/= a 11))
                   (egcl.abi::emit-divide-immediate c kind divisor r a nonnegative)
                   (progn
                     (emit #x52)            ; push rdx
                     (input 2 src)
                     (egcl.abi::emit-divide-immediate c kind divisor 0 2 nonnegative)
                     (emit #x5a)            ; pop rdx
                     (setf r 0)))
               (finish r))))
          (:try-ash
           (input 0 src)
           (input 1 (second inputs))
           (let ((proof (assigned-leaf-interval-proof leaf)))
             (cond ((eq :left proof) (emit #x48 #xd1 #xf9 #x48 #xd3 #xe0))
                   ((consp proof)
                    (assert (eq (first proof) :right))
                    ;; ASH(x,n) = ASH(ASH(x,bias),n-bias). The first
                    ;; shift is exact. Only the final SAR needs retagging.
                    (emit #x48 #xf7 #xd9) ; neg rcx
                    (unless (zerop (second proof))
                      (emit #x48 #xc1 #xe0 (second proof)
                            #x48 #x83 #xc1 (* 2 (second proof))))
                    (emit #x48 #xd1 #xf9 #x48 #xd3 #xf8 #x48 #x83 #xe0 #xfe))
                   (t (egcl.abi::emit-try-ash c (assigned-leaf-fixnum-mask leaf) proof))))
           (finish 0))
          (:vector-call
           (when (member (second args) '(:try-assoc :try-rassoc))
             (egcl.abi::emit-alist-probe c (second args) (lambda (reg index)
                                                           (input reg (nth index inputs))))
             (return-from encode-x64-leaf (finish 0)))
           (assert (eq (second args) :try-octet))
           (input 0 src)
           (egcl.abi::emit-octet-probe c (lambda () (input 11 (second inputs)))
                                        (logbitp 1 (assigned-leaf-fixnum-mask leaf)))
           (finish 0))
          (:svref
           (when (integerp access-proof)
             (unless dst (return-from encode-x64-leaf nil))
             (let ((base (or (x64-assigned-register src) 0)))
               (input base src)
               (load-field base (x64-vector-displacement access-proof))
               (return-from encode-x64-leaf (finish r))))
           ;; Failure paths take RAX and R11. Once both checks succeed,
           ;; load directly into the assigned destination, even on a tie.
           (let* ((slot (fourth args))
                  (bounded (or (assigned-leaf-in-bounds leaf) (eq access-proof :bounds)))
                  (labels (and slot (not (and access-proof bounded))
                               (egcl.abi::svref-failure-labels c slot)))
                  (failure (or (second labels) bad-list)))
             (input 0 src)
             (unless access-proof
               (egcl.abi::check-rax-tag c egcl.abi::+heap-tag+ failure)
               (emit #x83 #x78 (ldb (byte 8 0) (- egcl.abi::+heap-tag+))
                     egcl.abi::+simple-vector-layout+)
               (branch #x85 failure))
             (let ((index (and bounded (x64-assigned-register (second inputs)))))
               (unless index
                 (input 11 (second inputs))
                 (unless bounded
                   (egcl.abi::check-array-index c (lambda ()) (or (third labels) bad-list)
                                                 (logbitp 1 (assigned-leaf-fixnum-mask leaf)))))
               (when dst (x64-vector-operand c #x8b 0 (or index 11) r)))
             (unless dst (return-from encode-x64-leaf nil))
             (finish r)))
          (:svstore
           ;; The value goes to RDX first, so either failure can pass the
           ;; owner, index and value to the error helper like T1 does.
           ;; RCX and RSI are free for the write barrier.
           (let* ((slot (fifth args))
                  (labels (and slot (egcl.abi::svref-failure-labels c slot t)))
                  (failure (or (second labels) bad-list)))
             (input 2 (third inputs))
             (input 0 src)
             ;; A proven literal index addresses its slot directly.
             (when (integerp access-proof)
               (egcl.abi::emit-tagged-store c (x64-vector-displacement access-proof) nil)
               (when dst (finish 2))
               (return-from encode-x64-leaf nil))
             ;; A dominating SVREF or SVSTORE of this owner proved its layout,
             ;; and for :BOUNDS also this index.
             (unless access-proof
               (egcl.abi::check-rax-tag c egcl.abi::+heap-tag+ failure)
               (emit #x83 #x78 (ldb (byte 8 0) (- egcl.abi::+heap-tag+))
                     egcl.abi::+simple-vector-layout+)
               (branch #x85 failure))
             (input 11 (second inputs))
             (unless (eq access-proof :bounds)
               (egcl.abi::check-array-index c (lambda ()) (or (third labels) bad-list)
                                             (logbitp 1 (assigned-leaf-fixnum-mask leaf))))
             (egcl.abi::emit-tagged-store c (- 16 egcl.abi::+heap-tag+) t)
             (when dst (finish 2))))
          (otherwise
           ;; There is no error edge requiring the original receiver in
           ;; RAX once the exact layout has already been checked.
           (when (and (eq op :structure) (eq access-proof :record))
             (let ((a (or (x64-assigned-register src) 0)))
               (input a src)
               (load-field a (- (* 8 (1+ (second (second args)))) egcl.abi::+instance-tag+))
               (return-from encode-x64-leaf (finish r))))
           (when (and (eq op :structure) (member (car (second args)) '(:buffer-read :buffer-write :buffer-peek :buffer-nonspace)))
             (egcl.abi::emit-buffer-character c (second args) (lambda (reg index)
                                                                (input reg (nth index inputs))))
             (return-from encode-x64-leaf (finish 0)))
           (when (and (eq op :structure) (eq (car (second args)) :primary-line))
             (assert (= 3 (length inputs)))
             (egcl.abi::emit-primary-line c (lambda (reg index)
                                              (input reg (nth index inputs))))
             (return-from encode-x64-leaf (finish 0)))
           (when (and (eq op :structure) (eq (car (second args)) :class-or-nil))
             ;; Keep the receiver intact until the layout matches. An
             ;; unrelated structure can have a class in the same slot.
             (let* ((a (or (x64-assigned-register src) 0)) (base (mod a 8))
                    (miss (gensym)) (hit (gensym)) (done (gensym)))
               (input a src)
               (x64-test-pointer-tag c a egcl.abi::+instance-tag+)
               (branch #x85 miss)
               (when (> a 7) (emit #x41))
               (emit #x81 (+ #x78 base))
               (when (= base 4) (emit #x24))
               (emit (- 256 egcl.abi::+instance-tag+))
               (egcl.abi::little c (caar (third (second args))) 4)
               (branch #x84 hit)
               (egcl.abi::mark-label c miss)
               (load-field 15 egcl.abi::+exec-nil+)
               (emit #xe9) (egcl.abi::reference c 0 done)
               (egcl.abi::mark-label c hit)
               (load-field a (- 8 egcl.abi::+instance-tag+))
               (egcl.abi::mark-label c done)
               (return-from encode-x64-leaf (finish r))))
           ;; A proven immediate shift or product has no failure edge and only
           ;; one input. Write its assigned register directly.
           (when (and (member op '(:ash-right :rational-product :integer-product))
                      (eq (first (second inputs)) :immediate))
             (let ((amount (second (second inputs))) (a (x64-assigned-register src)))
               (cond ((eq :multiply (assigned-leaf-interval-proof leaf))
                      (unless a (input 0 src))
                      (x64-multiply-immediate c r (or a 0) amount))
                     ((eq op :ash-right)
                      (input r src)
                      (x64-shift-right-immediate c amount r))
                     ((and (= amount 1) a (/= a r))
                      ;; LEA dst,[src+src] keeps a live source intact.
                      (let ((base (mod a 8)))
                        (emit (+ #x48 (if (> r 7) 4 0) (if (> a 7) 3 0))
                              #x8d (+ (if (= base 5) #x44 #x04) (* 8 (mod r 8)))
                              (* 9 base))
                        (when (= base 5) (emit 0))))
                     (t (input r src)
                        (if (= amount 1)
                            (x64-rr c #x01 r r)
                            (emit (if (> r 7) #x49 #x48) #xc1 (+ #xe0 (mod r 8)) amount)))))
             (return-from encode-x64-leaf (finish r)))
           (when src (input 0 src))
           (ecase op
             (:structure
              (destructuring-bind (kind index variants &optional reader-error) (second args)
                (flet ((compare-layout (id)
                         (emit #x81 #x78 (ldb (byte 8 0) (- egcl.abi::+instance-tag+)))
                         (egcl.abi::little c id 4)))
                  (ecase kind
                    (:test
                     (let ((miss (gensym)) (hit (gensym)) (done (gensym)))
                       (egcl.abi::check-rax-tag c egcl.abi::+instance-tag+ miss)
                       (dolist (row variants)
                         (compare-layout (first row))
                         (branch #x84 hit))
                       (egcl.abi::mark-label c miss)
                       (emit #x49 #x8b #x47 egcl.abi::+exec-nil+ #xe9)
                       (egcl.abi::reference c 0 done)
                       (egcl.abi::mark-label c hit)
                       (input 0 (second inputs))
                       (egcl.abi::mark-label c done)))
                    (:read
                     ;; Both failures need the original object in RAX.
                     (let* ((id (caar variants))
                            (slot (or reader-error
                                      (and egcl.abi::*structure-error-link*
                                           (funcall egcl.abi::*structure-error-link* id nil))))
                            (miss (egcl.abi::unary-failure-label c 0 slot bad-list)))
                       (egcl.abi::check-rax-tag c egcl.abi::+instance-tag+ miss)
                       (compare-layout id)
                       (branch #x85 miss)
                       (emit #x48 #x8b #x80)
                       (egcl.abi::little c (- (* 8 (1+ index)) egcl.abi::+instance-tag+) 4)))))))
             (:character (egcl.abi::emit-character c (second args)))
             (:tag-test (egcl.abi::emit-tag-test c (fourth args) (lambda () (input 0 (second inputs)))))
             (:fixnum-test (egcl.abi::emit-fixnum-test c (fourth args) (fifth args)
                                                       (lambda () (input 0 (second inputs)))))
             ((:char-code :code-char)
              (let ((miss (egcl.abi::unary-failure-label c 0 (third args) bad-list)))
                (if (eq op :char-code)
                    (egcl.abi::emit-char-code c miss)
                    (egcl.abi::emit-code-char c miss))))
             ((:single-bits :bits-single) (egcl.abi::emit-single-cast c op bad-list))
             (:array-size
              (egcl.abi::emit-vector-access c op (lambda ()) bad-list))
             ((:logand :ash-right)
              (emit #xa8 1) (branch #x85 bad-number)
              (when (eq (first (second inputs)) :immediate)
                (assert (eq op :logand))
                (emit #x48 #x25)
                (egcl.abi::little c (* 2 (second (second inputs))) 4)
                (return-from encode-x64-leaf (finish 0)))
              (input 11 (second inputs))
              (emit #x41 #xf6 #xc3 1) (branch #x85 bad-number)
              (if (eq op :logand) (emit #x4c #x21 #xd8)
                  (progn (emit #x49 #x83 #xfb 124) (branch #x87 bad-number)
                         (emit #x4c #x89 #xd9 #x48 #xd1 #xe9 #x48 #xd3 #xf8 #x48 #x83 #xe0 #xfe))))
             ((:double-low :double-high :complex-real :complex-imag)
              (let ((double (member op '(:double-low :double-high))))
                (egcl.abi::check-rax-tag c egcl.abi::+heap-tag+ bad-list)
                (emit #x83 #x78 (ldb (byte 8 0) (- egcl.abi::+heap-tag+))
                      (if double egcl.abi::+double-layout+ egcl.abi::+complex-layout+))
                (branch #x85 bad-list)
                (unless double (emit #x48))
                (emit #x8b #x40 (- (case op (:double-high 12) (:complex-imag 16) (t 8))
                                   egcl.abi::+heap-tag+))
                (when double (emit #x48 #xd1 #xe0)))))
           (finish 0)))))))

(defun x64-dead-entry-literal-p (cfg schedule literal test)
  ;; Both successors, including later recovery points, must be done
  ;; with the home. No scheduled copy may read the omitted definition.
  (let* ((entry (arc-to (first (bb-outgoing (cfg-entry cfg)))))
         (insts (bb-instructions entry))
         (cmp (second insts)))
    (and (eq (second test) :branch-real-ge)
         cmp (= (instruction-id (first insts)) (first literal))
         (= (instruction-id cmp) (first test))
         (not (mask-member-p (third literal) (instruction-live-after cmp)))
         (null (gethash (first literal) (move-schedule-after schedule)))
         (null (gethash (first test) (move-schedule-before schedule))))))

(defun integer-assertion-tail (ops)
  ;; Match one complete ASSERT-INTERVAL, including its private error
  ;; arm. Callers must check the tested home and both scratch writes.
  (when (nth 8 ops)
    (destructuring-bind (truth test branch jump miss type call failure done &rest rest) ops
      (when (and (eq (second truth) :symbol)
                 (eq (second test) :fixnum-test) (eq (second branch) :branch-nil)
                 (eq (second jump) :jump) (eq (second miss) :label)
                 (member (second type) '(:symbol :literal)) (eq (second call) :call)
                 (eq (second failure) :numeric-failure) (eq (second done) :label)
                 (eql (third truth) (fifth test)) (eql (third test) (third branch))
                 (eq (fourth branch) (third miss)) (eq (third jump) (third done))
                 (not (eq (third miss) (third done)))
                 (equal (cddddr call) (list (fourth test) (third type))))
        rest))))

(defun integer-entry-checks (core)
  ;; On a failed guard the original callee must run all checks in
  ;; source order, including constructing the expected type.
  (let ((ops (core-function-operations core)) (arity (core-function-arity core)) checks)
    (loop while (eq (second (car ops)) :symbol) do
      (let* ((rest (integer-assertion-tail ops)) (test (second ops)) (arg (fourth test)))
        (unless (and rest (< arg arity) (>= (third (car ops)) arity) (>= (third test) arity))
          (return-from integer-entry-checks nil))
        (push (list arg (sixth test) (seventh test)) checks)
        (setf ops rest)))
    (values ops (nreverse checks))))

(defun x64-inline-leaf-cost (core)
  ;; Error arms stay in the original callee. Estimate the instructions
  ;; in ENCODE-INTERVAL-BRANCH before exploiting caller range proofs.
  (multiple-value-bind (body checks) (integer-entry-checks core)
    (assert (and body checks))
    (+ (length body)
       (loop for (nil low high) in checks
             sum (cond ((and (= low +fix-low+) (= high +fix-high+)) 2)
                       ((or (egcl.abi::x64-interval-mask low high)
                            (and (zerop low) (typep high '(unsigned-byte 30)))) 4)
                       ;; Tag test, bias, unsigned comparison and branches.
                       (t 7))))))

(defun adjusted-integer-expression (core)
  ;; A terminal comparison may return a bounded sum, or that sum
  ;; reduced by a constant. Interpret copies and reused homes in order.
  ;; Both the right shift and low mask are bounded by 31 bits, so their
  ;; sum fits a fixnum. The unsigned comparison also proves the
  ;; subtraction cannot underflow on the path that returns it.
  (multiple-value-bind (ops checks) (integer-entry-checks core)
    (unless (and (= (core-function-arity core) 1) (= (length checks) 1)
                 (eql 0 (second (first checks))) (typep (third (first checks)) '(unsigned-byte 31)))
      (return-from adjusted-integer-expression nil))
    (let ((values (make-array (core-function-homes core) :initial-element nil)))
      (labels ((reject () (return-from adjusted-integer-expression nil))
               (read-home (i) (or (aref values i) (reject)))
               (take (kind)
                 (unless (and ops (eq (second (car ops)) kind)) (reject))
                 (pop ops))
               (result ()
                 (let ((ret (take :return)))
                   (unless (= (length ret) 3) (reject))
                   (read-home (third ret)))))
        (setf (aref values 0) :arg)
        (loop until (eq (second (car ops)) :branch-real-ge) do
          (let* ((op (pop ops)) (dst (third op)) (x (fourth op)) (y (fifth op)))
            (unless (and op (member (second op) '(:constant :copy :ash-right :logand :add))) (reject))
            (setf (aref values dst)
                  (case (second op)
                    (:constant (unless (typep x '(unsigned-byte 30)) (reject)) x)
                    (:copy (read-home x))
                    (:ash-right
                     (unless (and (eq (read-home x) :arg) (typep (read-home y) '(integer 0 62)))
                       (reject))
                     (list :ash-right (read-home y)))
                    (:logand
                     (let ((a (read-home x)) (b (read-home y)))
                       (when (integerp a) (rotatef a b))
                       (unless (and (eq a :arg) (integerp b)) (reject))
                       (list :logand b)))
                    (:add
                     (let ((a (read-home x)) (b (read-home y)))
                       (unless (and (consp a) (consp b)) (reject))
                       (when (eq (first a) :logand) (rotatef a b))
                       (unless (and (eq (first a) :ash-right) (eq (first b) :logand)) (reject))
                       (list :add (second a) (second b))))))))
        (let* ((cmp (take :branch-real-ge)) (sum (read-home (third cmp)))
               (limit (read-home (fourth cmp))))
          (unless (and (consp sum) (eq (first sum) :add) (typep limit '(integer 1 #x3fffffff))
                       (eq (result) sum) (eq (fifth cmp) (third (take :label)))) (reject))
          (let ((literal (take :constant)) (sub (take :sub)))
            (setf (aref values (third literal)) (fourth literal))
            (unless (and (eq (read-home (fourth sub)) sum) (eql (read-home (fifth sub)) limit))
              (reject))
            (setf (aref values (third sub)) :diff)
            (unless (eq (result) :diff) (reject)))
          (values (list :conditional-sub (second sum) (third sum) limit)
                  (vector (cdr (first checks)))))))))


;; A terminal nonnegative mask observes only low bits. Track the
;; current value of each reused Core home and accept a single arithmetic
;; chain over arguments and literals. No raw intermediate ever reaches a
;; Lisp home, poll, call, exit or second result.
;; At a guarded call we can also try a single unmasked product.
;; Overflow or a non-fixnum restarts the original call in T1.
(defun integer-return-expression (core &optional inline-p)
  (let* ((ops (core-function-operations core)) (arity (core-function-arity core))
         (masked (find :logand ops :key #'second)))
    (unless (and (<= 1 arity 6)
                 (or masked (and inline-p
                                 (or (find :rational-product ops :key #'second)
                                     (and (= arity 2) (find :add ops :key #'second)))))
                 (<= (length ops) 80))
      (return-from integer-return-expression nil))
    (when (and inline-p masked (= arity 1) (find :branch-real-ge ops :key #'second))
      (return-from integer-return-expression (adjusted-integer-expression core)))
    (let ((values (make-array (core-function-homes core) :initial-element nil))
          (bounds (make-array arity :initial-element nil)) result flag written)
      (labels ((reject () (return-from integer-return-expression nil))
               (read-value (h)
                 (when (eql h flag) (reject))
                 (or (aref values h) (reject)))
               (take (kind)
                 (unless (eq (second (car ops)) kind) (reject))
                 (pop ops))
               (arm (end)
                 ;; Each edge has a private set of temporaries. Only its
                 ;; last copy may reach the shared continuation.
                 (let ((local (copy-seq values)) dst)
                   (loop until (eq (second (first ops)) end) do
                     (let ((op (pop ops)))
                       (unless (and op (member (second op) '(:copy :rational-product))
                                    (>= (third op) arity)) (reject))
                       (let ((a (aref local (fourth op))))
                         (unless (and a (not (eql flag (fourth op)))) (reject))
                         (push (third op) written)
                         (setf dst (third op)
                               (aref local dst)
                               (if (eq (second op) :copy) a
                                   (let ((b (aref local (fifth op))))
                                     (unless (and (consp a) (eq (first a) :arg)
                                                  (consp b) (eq (first b) :arg)
                                                  (not (eql flag (fifth op)))) (reject))
                                     (list :rational-product a b)))))))
                   (unless (and dst (consp (aref local dst))
                                (eq :rational-product (first (aref local dst)))) (reject))
                   (list dst (aref local dst)))))
        (dotimes (i arity) (setf (aref values i) (list :arg i)))
        (multiple-value-bind (body checks) (integer-entry-checks core)
          (unless body (reject))
          (setf ops body)
          (dolist (check checks)
            (when (aref bounds (car check)) (reject))
            (setf (aref bounds (car check)) (cdr check))))
        ;; Only inspect instructions through the first return. A
        ;; resident DEFUN can have an unreachable BLOCK landing.
        (unless (or masked
                    (and (= 1 (+ (count :rational-product ops :key #'second)
                                 (count :add ops :key #'second)))
                         (loop for (nil op) in ops until (eq op :return)
                               always (member op '(:copy :constant :rational-product :add)))))
          (reject))
        (when (and inline-p masked (find :branch-nil ops :key #'second))
          (loop while (eq :constant (second (first ops))) do
            (let ((op (pop ops)))
              (unless (>= (third op) arity) (reject))
              (setf (aref values (third op)) (fourth op))))
          (let ((branch (take :branch-nil)))
            (setf flag (third branch))
            (unless (< flag arity) (reject))
            (unless (aref bounds flag) (setf (aref bounds flag) :any))
            (let* ((yes (arm :jump)) (jump (take :jump)))
              (unless (eq (fourth branch) (third (take :label))) (reject))
              (let ((no (arm :label)))
                (unless (and (eq (third jump) (third (take :label)))
                             (= (first yes) (first no))) (reject))
                (dolist (h written) (setf (aref values h) nil))
                (setf (aref values (first yes)) (list :choice flag (second yes) (second no)))))))
        (loop until (eq (second (car ops)) :return) do
          (let ((op (pop ops)))
            (unless (and op (member (second op) '(:constant :copy :add :sub :rational-product :logand))
                         (>= (third op) arity))
              (reject))
            (setf (aref values (third op))
                  (case (second op)
                    (:constant (fourth op))
                    (:copy (read-value (fourth op)))
                    (t (let ((a (read-value (fourth op))) (b (read-value (fifth op))))
                         (when (and (or (integerp a)
                                        (and (consp b) (not (eq (first b) :arg))))
                                    (member (second op) '(:logand :add :rational-product)))
                           (rotatef a b))
                         (unless (or (integerp b) (eq (first b) :arg)) (reject))
                         (list (second op) a b)))))))
        (let ((ret (take :return)))
          (unless (= (length ret) 3) (reject))
          (setf result (read-value (third ret))))
        (unless masked
          (unless (or (and (consp result) (eq (first result) :rational-product))
                      (and (= arity 2)
                           (or (equal result '(:add (:arg 0) (:arg 1)))
                               (equal result '(:add (:arg 1) (:arg 0))))))
            (reject))
          (return-from integer-return-expression (values result bounds)))
        (unless (and (consp result) (eq (first result) :logand)
                     (typep (third result) '(unsigned-byte 62))
                     (consp (second result))
                     (member (first (second result)) '(:add :sub :rational-product :choice)))
          (reject))
        (values result bounds)))))

(defun x64-integer-expression (c expression bounds args branch miss &optional spill constants)
  ;; Inputs stay intact for the original call. RAX accumulates the value
  ;; and R11 holds either a spilled input or the last literal.
  (let ((arity (length bounds)) cached)
    (labels ((argument (i)
               (or (aref args i)
                   (progn
                     (setf cached nil)
                     (funcall spill i)
                     11)))
             (load-term (term dst)
               (if (integerp term)
                   (unless (and (= dst 11) (eql cached term))
                     (x64-load-fixnum c dst term)
                     (when (= dst 11) (setf cached term)))
                   (let ((r (argument (second term))))
                     (unless (= r dst) (x64-rr c #x89 dst r)))))
             (multiplier (term)
               (let ((value (cond ((integerp term) term)
                                  ((eq (first term) :arg) (nth (second term) constants)))))
                 (if (eq (first expression) :logand)
                     (masked-multiplier value (third expression))
                     (and (typep value '(signed-byte 32)) value))))
             (compute (term)
               (when (and (consp term) (eq (first term) :choice))
                 ;; A Lisp predicate is true for every value except NIL.
                 ;; R11 may hold a different spill or literal on each edge.
                 (let ((r (argument (second term))) (other (gensym)) (join (gensym)))
                   (egcl.abi::octets c (if (> r 7) #x4d #x49) #x3b
                                     (+ #x47 (* 8 (mod r 8))) egcl.abi::+exec-nil+)
                   (funcall branch #x84 other)
                   (compute (third term))
                   (egcl.abi::octets c #xe9)
                   (egcl.abi::reference c 0 join)
                   (egcl.abi::mark-label c other)
                   (setf cached nil)
                   (compute (fourth term))
                   (egcl.abi::mark-label c join)
                   (setf cached nil))
                 (return-from compute nil))
               (if (or (integerp term) (eq (first term) :arg))
                   (load-term term 0)
                   (let* ((lhs (second term)) (rhs (third term))
                          (product (eq (first term) :rational-product))
                          (factor (and product (multiplier rhs)))
                          (r (if (integerp rhs) 11 (or (aref args (second rhs)) 11))))
                     (when (and product (null factor) (multiplier lhs))
                       (setf factor (multiplier lhs) lhs rhs))
                     (when factor
                       (let ((src (if (and (consp lhs) (eq (first lhs) :arg))
                                      (argument (second lhs))
                                      (progn (compute lhs) 0))))
                         (return-from compute (x64-multiply-immediate c 0 src factor))))
                     (compute lhs)
                     (when (= r 11) (load-term rhs 11))
                     (case (first term)
                       (:rational-product
                        ;; Remove one tag factor before multiplying.
                        ;; SAR preserves the low bits of negative inputs.
                        (egcl.abi::octets c #x48 #xd1 #xf8
                                          (if (> r 7) #x49 #x48) #x0f #xaf
                                          (+ #xc0 (mod r 8))))
                       (t (x64-rr c (ecase (first term)
                                      (:add #x01) (:sub #x29) (:logand #x21))
                                  0 r)))))))
      ;; OR combines tag and unsigned range violations for
      ;; equal (unsigned-byte N) domains. Other intervals
      ;; need independent comparisons.
      ;; NIL bounds mean all arguments were proven at the call site.
      (let ((limit (and bounds (consp (aref bounds 0)) (second (aref bounds 0)))))
        (if (and limit (eql 0 (first (aref bounds 0)))
                 (zerop (logand limit (1+ limit)))
                 (loop for pair across bounds always (equal pair (aref bounds 0))))
            (progn
              (x64-rr c #x89 0 (argument 0))
              (loop for i from 1 below arity do (x64-rr c #x09 0 (argument i)))
              (x64-test-fixnum c 0)
              (funcall branch #x85 miss)
              (load-term limit 11)
              (x64-rr c #x39 11 0)
              (funcall branch #x82 miss))
            (dotimes (i arity)
              (let ((pair (aref bounds i)))
                (unless (eq pair :any)
                  (x64-rr c #x89 0 (argument i))
                  (egcl.abi::emit-fixnum-guard c (or (first pair) +fix-low+)
                                              (or (second pair) +fix-high+) miss))))))
      (if (eq (first expression) :conditional-sub)
          (destructuring-bind (kind shift mask limit) expression
            (declare (ignore kind))
            (let ((r (argument 0)))
              (x64-rr c #x89 0 r)
              (unless (= r 11) (x64-rr c #x89 11 r)))
            (x64-shift-right-immediate c shift 0)
            (x64-arithmetic-immediate c :logand 11 (* 2 mask))
            (x64-rr c #x01 0 11)
            ;; If subtraction borrows, return the unadjusted sum.
            (x64-rr c #x89 11 0)
            (x64-arithmetic-immediate c :sub 0 (* 2 limit))
            (egcl.abi::octets c #x49 #x0f #x42 #xc3))
          (compute expression))
      ;; ADD and both IMUL forms leave a tagged result in RAX. Check
      ;; OF before moving it over any argument in the recovery recipe.
      (when (member (first expression) '(:add :rational-product))
        (funcall branch #x80 miss)))))

(defun bounded-octet-scan (core sites)
  ;; Prove one full iteration symbolically. All three exits must return
  ;; the current count. The only loop-carried changes are unit advances
  ;; of both indices and the count, optionally masked at the boundary.
  (unless (and (= 4 (core-function-arity core)) (null (core-function-minimum core))
               (not (core-function-rest-p core)))
    (return-from bounded-octet-scan nil))
  (multiple-value-bind (body checks) (integer-entry-checks core)
    (let* ((init (first body)) (head (second body)) (poll (third body))
           (a (fourth body)) (b (fifth body))
           (vec (fourth a)) (x (fifth a)) (y (fifth b)) (n (third init))
           (mask (third (first checks))) (tail (nthcdr 5 body))
           (env (make-array (core-function-homes core) :initial-element nil))
           (fuel 128) end limit stopped)
      (labels ((require-scan (ok) (unless ok (return-from bounded-octet-scan nil)))
               (octet-read-p (row)
                 ;; Require the same layout evidence as scalar AREF.
                 (let ((op (and (eq (second row) :aref) (gethash (first row) sites))))
                   (and op (member (machine-op-opcode op) '(:octet-read :guard-aref))
                        (eql (machine-op-immediate op) egcl.abi::+octet-vector-layout+))))
               (value (i) (or (aref env i) (return-from bounded-octet-scan nil)))
               (target (label)
                 (or (member label body :key (lambda (op) (and (eq (second op) :label) (third op))))
                     (return-from bounded-octet-scan nil)))
               ;; Bound traversal even for an unrelated cyclic graph.
               (next (pc)
                 (require-scan (plusp (decf fuel)))
                 (case (second (car pc))
                   (:jump (next (target (third (car pc)))))
                   (:label (if (eq pc (cdr body)) pc (next (cdr pc))))
                   (t pc)))
               (exit-p (pc)
                 (let ((op (first (next pc))))
                   (and (eq (second op) :return) (= (length op) 3) (eq (value (third op)) :count))))
               (unit-step (key i)
                 (let ((v (value i)))
                   (require-scan (and (consp v) (eq (car v) key)
                                      (or (null (cdr v))
                                          (>= (cdr v) (if (eq key :count) limit mask))))))))
        (require-scan (and (eq (second init) :constant) (eql (fourth init) 0) (>= n 4)
                           (eq (second head) :label) (eq (second poll) :poll)
                           (octet-read-p a) (octet-read-p b) (eql vec (fourth b))
                           (= (length checks) 3) (typep mask '(unsigned-byte 29))
                           (zerop (logand mask (1+ mask)))
                           (every (lambda (i) (typep i '(integer 0 3))) (list x y vec))
                           (/= x y vec) (not (assoc vec checks))
                           (assoc x checks) (assoc y checks)
                           (every (lambda (item) (equal (cdr item) (list 0 mask))) checks)))
        (setf end (- 6 x y vec))
        (require-scan (assoc end checks))
        (setf (aref env vec) :vector (aref env x) :x (aref env y) :y
              (aref env end) :end (aref env n) :count)
        (require-scan (and (>= (third a) 4) (>= (third b) 4)))
        (setf (aref env (third a)) :left (aref env (third b)) :right)
        ;; Follow the continue edge of each comparison. The opposite
        ;; edge may contain jumps and labels but no work before RETURN.
        (let ((bytes nil))
          (loop
            (setf tail (next tail))
            (when (eq tail (cdr body)) (return))
            (let* ((op (pop tail)) (dst (third op)) (p (fourth op)) (q (fifth op)))
              (case (second op)
                (:copy (setf (aref env dst) (value p)))
                (:constant (require-scan (typep p '(unsigned-byte 30))) (setf (aref env dst) p))
                (:symbol (setf (aref env dst) :symbol))
                (:fixnum-test
                 ;; Follow only tests implied by the range checks at entry
                 ;; or the computation of a masked increment.
                 (let ((v (value p)) (test (pop tail)))
                   (require-scan
                    (and (eq (value q) :symbol)
                         (eq (second test) :branch-nil) (eql (third test) dst)
                         (<= (sixth op) 0)
                         (>= (seventh op)
                             (cond ((integerp v) v) ((member v '(:left :right)) 255)
                                   ((member v '(:x :y :end)) mask)
                                   ((eq v :count) 512) ((consp v) (or (cdr v) (1+ mask)))
                                   (t (return-from bounded-octet-scan nil)))))))
                 (setf (aref env dst) nil))
                (:branch-eq
                 (let ((l (value dst)) (r (value p)) (yes (target q)))
                   (cond ((and (not bytes) (eq l :left) (eq r :right) (exit-p tail))
                          (setf bytes t tail yes))
                         ((and (not limit) (eq l :count) (typep r '(integer 16 512)) (exit-p yes))
                          (setf limit r))
                         ((and (not stopped) (eq l :x) (eq r :end) (exit-p yes))
                          (setf stopped t))
                         (t (return-from bounded-octet-scan nil)))))
                (:add
                 (require-scan (and (member (value p) '(:x :y :count)) (eql (value q) 1)))
                 (setf (aref env dst) (cons (value p) nil)))
                (:logand
                 (let ((l (value p)) (r (value q)))
                   (when (integerp l) (rotatef l r))
                   (require-scan (and (consp l) (null (cdr l)) (integerp r)
                                      (zerop (logand r (1+ r)))))
                   (setf (aref env dst) (cons (car l) r))))
                (t (return-from bounded-octet-scan nil)))))
          (require-scan (and bytes limit stopped (<= (* 16 (ceiling limit 16)) mask) (eq (value vec) :vector)
                             (eq (value end) :end)))
          (unit-step :x x) (unit-step :y y) (unit-step :count n)
          (list vec x y end mask limit))))))

(defun x64-octet-scan (machine)
  (let ((scan (bounded-octet-scan (cfg-core (machine-function-cfg machine))
                                  (machine-function-sites machine))))
    (when scan
      (cons nil
            (lambda (c args branch epilogue)
              (destructuring-bind (vec x y end mask limit) scan
                (let ((miss (gensym)) (step (gensym)) (found (gensym)) (done (gensym)))
                  (flet ((emit (&rest bytes) (apply #'egcl.abi::octets c bytes))
                         (arg (reg i) (x64-rr c #x89 reg (aref args i))))
                    ;; Execute at most 512 byte comparisons between polls.
                    ;; Preserve all incoming arguments through the last guard.
                    (emit #x41 #x80 #xbf) (egcl.abi::little c egcl.abi::+exec-poll-requested+ 4)
                    (emit 0) (funcall branch #x85 miss)
                    (arg 0 vec)
                    (egcl.abi::check-rax-tag c egcl.abi::+heap-tag+ miss)
                    (emit #x83 #x78 (- 256 egcl.abi::+heap-tag+) egcl.abi::+octet-vector-layout+)
                    (funcall branch #x85 miss)
                    (emit #x48 #x81 #x78 (- 8 egcl.abi::+heap-tag+))
                    (egcl.abi::little c (* 2 (1+ mask)) 4)
                    (funcall branch #x82 miss)
                    (arg 0 end)
                    (egcl.abi::emit-fixnum-branch c 0 mask miss)
                    (dolist (i (list x y))
                      (arg 0 i)
                      ;; Include the scalar read at LIMIT even if it is
                      ;; exactly one past the last complete SIMD chunk.
                      (egcl.abi::emit-fixnum-guard c 0 (- mask (* 16 (ceiling limit 16))) miss))
                    ;; R9D bounds the prefix by distance to END and LIMIT.
                    ;; A sentinel behind X cannot be reached without wrap.
                    (arg 9 end) (arg 10 x) (arg 11 y) (arg 0 vec)
                    (emit #x45 #x29 #xd1 #x41 #xd1 #xe9 #xb9)
                    (egcl.abi::little c limit 4)
                    (emit #x41 #x39 #xc9 #x44 #x0f #x47 #xc9)
                    (emit #x49 #xd1 #xea #x49 #xd1 #xeb
                          #x4e #x8d #x54 #x10 (- 16 egcl.abi::+heap-tag+)
                          #x4e #x8d #x5c #x18 (- 16 egcl.abi::+heap-tag+) #x31 #xc0)
                    (egcl.abi::mark-label c step)
                    (emit #xf3 #x41 #x0f #x6f #x04 #x02     ; MOVDQU [R10+RAX]
                          #xf3 #x41 #x0f #x6f #x0c #x03     ; MOVDQU [R11+RAX]
                          #x66 #x0f #x74 #xc1               ; PCMPEQB
                          #x66 #x0f #xd7 #xd0               ; PMOVMSKB EDX,XMM0
                          #x81 #xf2 #xff #xff 0 0)
                    (funcall branch #x85 found)
                    (emit #x83 #xc0 16 #x44 #x39 #xc8) (funcall branch #x82 step)
                    (emit #x44 #x89 #xc8 #xe9) (egcl.abi::reference c 0 done)
                    (egcl.abi::mark-label c found)
                    (emit #x0f #xbc #xd2 #x01 #xd0 #x44 #x39 #xc8 #x41 #x0f #x47 #xc1)
                    (egcl.abi::mark-label c done)
                    (emit #x01 #xc0 #xb9 1 0 0 0)
                    (funcall epilogue #xf8)
                    (egcl.abi::mark-label c miss)
                    nil))))))))

(defun x64-masked-return (core)
  (multiple-value-bind (expression bounds) (integer-return-expression core)
    (when expression
      (cons nil
            (lambda (c args branch epilogue)
              (let ((miss (gensym)))
                (x64-integer-expression c expression bounds args branch miss)
                (unless (= (length bounds) 1) (egcl.abi::octets c #xb9 1 0 0 0))
                (funcall epilogue #xf8)
                (egcl.abi::mark-label c miss)
                nil))))))

(defun x64-early-return-ops (ops arity core)
  ;; The unary fast path checks the tag before returning. That proves
  ;; exactly a full fixnum declaration.
  (if (and (= arity 1) (eq :symbol (second (first ops))))
      (multiple-value-bind (body checks) (integer-entry-checks core)
        (if (equal checks '((0 -4611686018427387904 4611686018427387903))) body ops))
      ops))

(defun x64-early-compare-p (ops arity)
  ;; A literal comparison whose arm returns an argument. The frameless
  ;; prefix tests it before the frame exists.
  (let ((literal (first ops)) (test (second ops)) (ret (third ops)))
    (and (eq (second literal) :constant)
         (typep (fourth literal) '(signed-byte 7))
         (>= (third literal) arity)
         (member (second test) '(:exit-ge :exit-lt :branch-real-ge))
         (= (fourth test) (third literal))
         (< (third test) (min arity 6))
         (eq (second ret) :return) (= (length ret) 3)
         (< (third ret) (min arity 6)))))

(defun x64-entry-test-id (core)
  ;; The comparison a frameless prefix may enter with its literal
  ;; deferred. It keeps its template so that entry state stays valid.
  (let* ((arity (core-function-arity core))
         (ops (x64-early-return-ops (core-function-operations core) arity core)))
    (when (x64-early-compare-p ops arity)
      (first (second ops)))))

(defun x64-early-return (ops arity cfg schedule)
  ;; Split a side-effect-free return arm before spilling incoming arguments.
  ;; On a tag miss use the original checked branch with its full frame.
  ;; A miss runs the original checks, including the linked error call,
  ;; in the ordinary framed body.
  (setf ops (x64-early-return-ops ops arity (cfg-core cfg)))
  (let ((literal (first ops)) (test (second ops)) (ret (third ops)))
    ;; A pure unary offset needs no frame on a fixnum hit. Preserve
    ;; the input and count so all misses can restart at normal entry.
    (when (and egcl.abi::*frameless-returns* (= arity 1) (null (cdddr ops))
               (eq (second literal) :constant) (plusp (third literal))
               (typep (fourth literal) '(signed-byte 31))
               (member (second test) '(:add :sub))
               (or (and (eql (fourth test) 0) (eql (fifth test) (third literal)))
                   (and (eq (second test) :add) (eql (fourth test) (third literal))
                        (eql (fifth test) 0)))
               (equal (rest ret) (list :return (third test))))
      (let* ((tagged (* 2 (fourth literal)))
             (short (typep tagged '(signed-byte 8))))
        (return-from x64-early-return
          (values
           (cons (if short 23 25)
                 (lambda (c args branch epilogue)
                   (x64-test-fixnum c (aref args 0))
                   (funcall branch #x85 nil)
                   (x64-rr c #x89 0 (aref args 0))
                   ;; ADD/SUB RAX,imm8 when the tagged literal fits.
                   (if short
                       (egcl.abi::octets c #x48 #x83 (if (eq (second test) :add) #xc0 #xe8)
                                         (ldb (byte 8 0) tagged))
                       (progn (egcl.abi::octets c #x48 (if (eq (second test) :add) #x05 #x2d))
                              (egcl.abi::little c tagged 4)))
                   (funcall branch #x80 nil)
                   (funcall epilogue #xf8)
                   nil))
          (first test)))))
    (when (x64-early-compare-p ops arity)
      (cons (if (= arity 1) 23 28)
            (lambda (c args branch epilogue)
              (let ((a (aref args (third test))) (normal (gensym)))
                (x64-test-fixnum c a)
                (funcall branch #x85 normal)
                (egcl.abi::octets c (if (> a 7) #x49 #x48) #x83 (+ #xf8 (mod a 8))
                                  (logand 255 (* 2 (fourth literal))))
                (funcall branch (if (eq (second test) :exit-lt) #x8c #x8d) normal)
                (x64-rr c #x89 0 (aref args (third ret)))
                (unless (= arity 1) (egcl.abi::octets c #xb9 1 0 0 0))
                (funcall epilogue #xf8)
                (egcl.abi::mark-label c normal)
                (cons (first test)
                      (when (x64-dead-entry-literal-p cfg schedule literal test)
                        (fourth literal)))))))))

(defvar *argument-offsets* t)

(defun x64-argument-offsets (machine schedule ops candidates)
  ;; Forwarding already excludes intervening register writes. Form RDI
  ;; at the fixed prefix, after the producer's register-to-home stores.
  (let ((offsets (make-hash-table))
        (sites (machine-function-sites machine))
        (plan (machine-function-assignment machine))
        (live (machine-function-liveness machine)))
    (loop for (literal producer call) on ops
          for id = (first producer)
          when (and (eq (second literal) :constant) (typep (fourth literal) '(signed-byte 32))
                    (member (second producer) '(:add :sub)) (eq (second call) :call)
                    (gethash id candidates) (gethash id sites)) do
      (let* ((op (gethash id sites)) (lit (gethash (first literal) sites))
             ;; The guard may take the literal as an immediate instead.
             (immediate (and (null (rest (machine-op-inputs op)))
                             (eql (machine-op-immediate op) (fourth literal))))
             (inst (machine-op-source op))
             (args (machine-op-inputs op))
             (at (gethash op (live-plan-positions live)))
             (base (x64-assigned-register (assigned-location plan (first args) at)))
             (value (fourth literal)) (home (third literal))
             (delta (* (if (eq (second producer) :sub) -2 2) value)))
        (when (and base (typep delta '(signed-byte 32))
                   (machine-op-no-overflow op)
                   (or immediate
                       (and lit (logbitp 1 (machine-op-fixnum-mask op))
                            (eq (machine-op-opcode lit) :literal)
                            (eq (second args) (first (machine-op-outputs lit)))
                            (not (eq (first args) (second args)))))
                   (not (mask-member-p home (instruction-live-after inst)))
                   (null (gethash (first literal) (move-schedule-after schedule)))
                   (null (gethash id (move-schedule-before schedule))))
          (when lit (setf (gethash (first literal) offsets) :omit))
          (setf (gethash id offsets) (list base home value)
                (gethash (first call) offsets) (list base delta)))))
    offsets))

(defun x64-offset-guard (machine op c offset)
  ;; No literal was materialized. Recreate it only on the tag miss.
  (unless (logbitp 0 (machine-op-fixnum-mask op))
    (destructuring-bind (base home value) offset
      (let* ((key (resume-state-key (instruction-before (machine-op-source op))))
             (plan (machine-function-assignment machine))
             (recipe (copy-frame-recipe (gethash key (assignment-recipes plan))))
             (fail (gensym)))
        (assert (assoc home (frame-recipe-sources recipe)))
        (setf (frame-recipe-sources recipe)
              (cons (list home (list :immediate value))
                    (remove home (frame-recipe-sources recipe) :key #'first)))
        (x64-test-fixnum c base)
        (egcl.abi::octets c #x0f #x85)
        (egcl.abi::reference c 0 fail)
        (list fail nil (third key) recipe)))))

(defun x64-offset-argument (c offset)
  (destructuring-bind (base delta) offset
    (x64-biased-address c 7 base delta)))

(defun x64-call-forwards (machine schedule ops self-sites candidates)
  ;; Record arithmetic producers that can be folded into argument setup.
  ;; Only the slot case also needs forwarding from RAX and a new recipe.
  (let* ((plan (machine-function-assignment machine))
         (sites (machine-function-sites machine))
         (live (machine-function-liveness machine))
         (calls (make-hash-table)) (forwards (make-hash-table)))
    (loop for block across (machine-function-blocks machine) do
      (dolist (op block)
        (let ((inst (machine-op-source op)))
          (when (eq (instruction-op inst) :call)
            (setf (gethash (instruction-id inst) calls) op)))))
    (loop for (producer call) on ops
          for id = (first producer) for next = (first call)
          when (and (eq (second call) :call) (member next self-sites)
                    (= (length call) 5) (member (second producer) '(:add :sub))
                    (gethash id sites) (gethash next calls)) do
            (let* ((op (gethash id sites)) (consumer (gethash next calls))
                   (home (fifth call)) (slot (list :slot home))
                   (value (first (machine-op-outputs op)))
                   (point (gethash op (live-plan-positions live)))
                   (result (and (member (machine-op-opcode op) '(:guard-add :guard-sub))
                                (assigned-location plan value (+ point 2))))
                   (fixed (gethash next (assignment-fixed plan))))
              (when (and result
                         (eq value (first (machine-op-inputs consumer)))
                         (not (mask-member-p home (instruction-live-after (machine-op-source consumer))))
                         (null (gethash next (move-schedule-before schedule)))
                         fixed (equal (fixed-transfer-prefix fixed)
                                      (unless (equal result '(:reg 7)) (list (list '(:reg 7) result)))))
                (let ((after (gethash id (move-schedule-after schedule))))
                  (cond ((and (equal result slot)
                              (every (lambda (move)
                                       (and (member (caar move) '(:slot :spill))
                                            (not (equal slot (first move)))
                                            (eq (caadr move) :reg)))
                                     after))
                         (setf (gethash id forwards) home (gethash next forwards) home
                               (gethash id candidates) t))
                        ;; A register argument needs no skipped home store.
                        ;; Its call recovery already reads the staged RDI.
                        ((and (eq (first result) :reg) (null after))
                         (setf (gethash id candidates) t)))))))
    forwards))

;;; A register argument that dies at its call is recorded in the register
;;; it had before the call. After the fixed prefix, argument I is in
;;; argument register I. Recover it from there, or return NIL when some
;;; other register holds a recovery value.
(defun x64-staged-call-recipe (recipe arguments)
  (when recipe
    (let ((registers (argument-registers :x64)))
      (make-frame-recipe
       :point (frame-recipe-point recipe) :depth (frame-recipe-depth recipe)
       :sources (loop for (home location) in (frame-recipe-sources recipe)
                      for i = (position home arguments)
                      collect (cond ((not (eq :reg (first location))) (list home location))
                                    ((and i (< i (length registers)))
                                     (list home (list :reg (nth i registers))))
                                    (t (return-from x64-staged-call-recipe nil))))))))

(defun x64-argument-register-p (location)
  (and (eq :reg (first location)) (member (second location) (argument-registers :x64))))

(defun x64-self-dispatch (c slot miss transfer prefix)
  ;; Compare the currently loaded callable's entry with this body's
  ;; start. Even a promotion in place can change that entry. Neither
  ;; address spans a safepoint. RAX still carries the actual callable.
  (egcl.abi::octets c #x48 #x8b #x05)
  (egcl.abi::reference c egcl.abi::+self-slot+ slot)
  (egcl.abi::octets c #x4c #x8d #x1d)
  (egcl.abi::little c (- (+ (egcl.abi::pc c) 4)) 4)
  (egcl.abi::octets c #x4c #x3b #x58 (- egcl.abi::+entry-offset+ egcl.abi::+callable-tag+)
                    #x0f #x85)
  (egcl.abi::reference c 0 miss)
  (egcl.abi::octets c #xe8)
  ;; ECX already holds the verified fixed arity. Skip only the six
  ;; bytes of CMP/JNE at an otherwise ordinary register-only entry.
  (egcl.abi::little c (- (if prefix 6 0) (+ (egcl.abi::pc c) 4)) 4)
  (push (egcl.abi::pc c) (egcl.abi::body-code-calls c))
  (egcl.abi::octets c #x0f #x82)
  (egcl.abi::reference c 0 transfer)
  t)

(defun x64-register-entry (schedule arity &optional ranged)
  ;; Fuse the incoming stores and the verified entry shuffle only for
  ;; independent loads from argument homes. Retain every other store.
  (let ((moves (move-schedule-entry schedule))
        (registers (argument-registers :x64)))
    ;; Optional entries normalize omitted registers and tag RCX before
    ;; the shuffle. Its last input is the tagged argument count.
    (when (and moves (<= arity (if ranged 7 6))
               (every (lambda (move)
                        (and (eq (caar move) :reg) (eq (caadr move) :slot)
                             (< (cadadr move) arity))) moves)
               (= (length moves) (length (remove-duplicates moves :key #'second :test #'equal))))
      (let ((pairs
              (loop for i below arity
                    for reg = (if (and ranged (= i (1- arity)))
                                  egcl.abi::+x64-count+ (nth i registers))
                    for slot = (list :slot i)
                    for load = (find slot moves :key #'second :test #'equal)
                    collect (list (if load (first load) slot) (list :reg reg)))))
        ;; Incoming registers can form cycles with allocated destinations.
        (setf (move-schedule-entry schedule) (parallel-moves pairs))
        t))))

(defun x64-call-prefix (prefix stores)
  ;; Don't change the verified shuffle unless every intervening move
  ;; is a simple store. Re-schedule for register cycles and fan-out.
  (when (and stores
             (every (lambda (move) (and (eq :slot (caar move))
                                        (member (caadr move) '(:reg :immediate)))) stores)
             (every (lambda (move) (and (eq :reg (caar move)) (eq :slot (caadr move)))) prefix))
    (values (parallel-moves
             (loop for (dst home) in prefix
                   for store = (find home stores :key #'first :test #'equal :from-end t)
                   collect (list dst (if store (second store) home))))
            t)))

(defun x64-call-prefixes (machine schedule ops roots self-sites)
  ;; Walk backwards from ordinary calls. Only adjacent slot stores
  ;; qualify. Stop at every label, branch, poll or other instruction.
  (let ((plan (machine-function-assignment machine))
        (positions (live-plan-positions (machine-function-liveness machine)))
        (prefixes (make-hash-table)))
    (loop for ((id kind) . prior) on (reverse ops)
          when (and (eq kind :call) (not (member id self-sites))) do
      (let ((fixed (gethash id (assignment-fixed plan)))
            (stores (gethash id (move-schedule-before schedule)))
            (mask (gethash id roots)) (producers nil))
        (when (and mask fixed (null (fixed-transfer-tail fixed)))
          ;; The callee owns dying inputs at the collection point.
          ;; Only omit a private store when its slot is not a root.
          (loop for (site source) in prior repeat 6
                for op = (gethash site (machine-function-sites machine))
                while (and op (member source '(:copy :constant))
                           (member (machine-op-opcode op) '(:copy :literal)))
                do (let* ((at (gethash op positions))
                          (dst (assigned-location plan (first (machine-op-outputs op)) (+ at 2)))
                          (src (if (eq source :constant) (list :immediate (machine-op-immediate op))
                                   (assigned-location plan (first (machine-op-inputs op)) at))))
                     (unless (and (eq (first dst) :slot) (not (logbitp (second dst) mask))
                                  (find dst (fixed-transfer-prefix fixed) :key #'second :test #'equal)
                                  (member (first src) '(:reg :immediate))) (return))
                     (push site producers)
                     (setf stores (append (gethash site (move-schedule-before schedule))
                                          (list (list dst src))
                                          (gethash site (move-schedule-after schedule))
                                          stores))))
          (when producers
            (multiple-value-bind (moves valid) (x64-call-prefix (fixed-transfer-prefix fixed) stores)
              (when valid
                (setf (gethash id prefixes) moves)
                (dolist (site producers) (setf (gethash site prefixes) :omit))))))))
    prefixes))

(defvar *register-call-results* t)

(defun x64-result-registers (plan schedule)
  ;; At a normal call edge the verified assignment starts with the
  ;; result in its canonical home. Fuse that store with a unique load
  ;; when the whole edge is independent stack-to-register copies.
  ;; A free result assigned to a register goes there directly.
  (let ((registers (make-hash-table)) (after (move-schedule-after schedule)))
    (maphash
     (lambda (id fixed)
       (let* ((result (fixed-transfer-result fixed))
              (slot (first result)) (moves (gethash id after))
              (load (find slot moves :key #'second :test #'equal)))
         (when (and (eq (first slot) :reg) (equal (second result) '(:reg 0)))
           (setf (gethash id registers) (second slot)))
         (when (and load (eq (first slot) :slot) (equal (second result) '(:reg 0))
                    (= 1 (count slot moves :key #'second :test #'equal))
                    (every (lambda (move) (and (eq (caar move) :reg)
                                               (member (caadr move) '(:slot :spill))))
                           moves)
                    (= 1 (count (first load) moves :key #'first :test #'equal)))
           (setf (gethash id registers) (second (first load))
                 (gethash id after) (remove load moves)))))
     (assignment-fixed plan))
    registers))

;;; The fixed prefix only loads the receiver into RDI: from its home,
;;; from the register it was left in, or not at all when already there.
(defun x64-receiver-prefix-p (prefix home)
  (or (null prefix)
      (and (null (rest prefix))
           (equal '(:reg 7) (first (first prefix)))
           (let ((src (second (first prefix))))
             (or (equal src (list :slot home)) (eq :reg (first src)))))))

(defun x64-reader-transfers (machine ops schedule readers roots results prefixes)
  ;; A copy into a call-crossing stack slot, immediately followed by a
  ;; guarded reader, can go straight to its post-call register on a hit.
  ;; The miss still needs the original store and a GC-updated reload.
  (let ((plan (machine-function-assignment machine))
        (positions (live-plan-positions (machine-function-liveness machine)))
        (after (move-schedule-after schedule))
        (transfers (make-hash-table)))
    (loop for (copy call) on ops
          for site = (first copy) for id = (first call)
          when (and (eq (second copy) :copy) (eq (second call) :call)
                    (= (length call) 5) (eql (fourth call) (first (gethash id readers)))
                    (gethash id results) (not (nth-value 1 (gethash id prefixes)))
                    (x64-receiver-prefix-p (fixed-transfer-prefix (gethash id (assignment-fixed plan)))
                                           (fifth call))
                    (null (gethash site after))
                    (null (gethash id (move-schedule-before schedule)))) do
      (let* ((op (gethash site (machine-function-sites machine)))
             (home (third copy))
             ;; The copy crosses the call in its home or a spill slot.
             (slot (and op (eq (machine-op-opcode op) :copy)
                        (assigned-location plan (first (machine-op-outputs op))
                                           (+ (gethash op positions) 2))))
             (loads (gethash id after))
             (reload (find slot loads :key #'second :test #'equal))
             (reg (second (first reload))))
        ;; The fixed prefix reads only the receiver. The guard uses
        ;; RDI, RAX and R11. The result and remaining edge moves must
        ;; not overwrite the forwarded register.
        (when (and op (eq (machine-op-opcode op) :copy)
                   (member (first slot) '(:slot :spill))
                   (not (member home (list (third call) (fifth call))))
                   (logbitp (x64-assigned-slot slot (core-function-homes
                                                     (cfg-core (machine-function-cfg machine))))
                            (gethash id roots 0))
                   reload (eq (caar reload) :reg) (not (member reg '(0 7 11)))
                   ;; The prefix still reads its register source after the copy.
                   (not (equal (first reload)
                               (second (first (fixed-transfer-prefix (gethash id (assignment-fixed plan)))))))
                   (/= reg (gethash id results))
                   (= 1 (count (first reload) loads :key #'first :test #'equal))
                   (= 1 (count slot loads :key #'second :test #'equal)))
          (let* ((at (gethash op positions))
                 (src (assigned-location plan (first (machine-op-inputs op)) at))
                 (dst (assigned-location plan (first (machine-op-outputs op)) (+ at 2))))
            (when (and (eq (first src) :reg) (equal dst slot))
              (setf (gethash site transfers) (list (first reload) src)
                    (gethash id transfers) reload
                    (gethash id after) (remove reload loads)))))))
    transfers))

(defvar *sparse-return-roots* t)

(defun x64-return-roots (machine ops total forwards)
  ;; At an all-register clobber VERIFY-ASSIGNMENT keeps precisely the
  ;; stack locations of segments spanning the barrier. A call input
  ;; dying at the barrier is already owned by the callee.
  (let* ((cfg (machine-function-cfg machine))
         (arity (core-function-arity (cfg-core cfg)))
         (live (machine-function-liveness machine))
         (roots (make-hash-table)))
    ;; Each map uses physical stack slots at the exact collection point.
    (when (and *sparse-return-roots* (< arity total)
               (every (lambda (name) (< (ssa-name-variable name) arity))
                      (tagged-operands (cfg-initial cfg)))
               (every (lambda (form)
                        ;; Pure and checked operations have no collecting
                        ;; continuation. Terminal type errors transfer their
                        ;; inputs to Lisp. Keep local landing pads dense.
                        (let* ((kind (second form))
                               (contract (egcl.abi::core-contract kind)))
                          (or (and (member (egcl.abi::core-contract-effect contract)
                                           '(:pure :checked :consume))
                                   (not (eq (egcl.abi::core-contract-support contract) :canonical))
                                   (null (egcl.abi::core-safepoint contract (cddr form))))
                              (and (eq kind :key-call) (eql (fourth form) 0)
                                   (= (length form) 5))
                              (member kind
                                      ;; Reading a special can transfer but never
                                      ;; collects or establishes a landing pad.
                                      '(:read-special :vector-call :function :structure :symbol-cell
                                        :store :svstore :char-store :schar-store
                                        :branch-real-ge :call :save-call :invoke
                                        :return-saved :poll :cons :save-values
                                        :bind-values :forward-call :field-inline
                                        ;; The entry saves the environment. Multiplication
                                        ;; and terminal THROW use noncollecting helpers.
                                        :environment :rational-product :integer-product :throw)))))
                      ops))
      (loop for block across (machine-function-blocks machine) for index from 0 do
        (dolist (op block)
          (let* ((inst (machine-op-source op)) (kind (instruction-op inst))
                 (id (instruction-id inst)) (mask 0))
            (flet ((mark (slot)
                     (when (>= slot 64) (return-from x64-return-roots nil))
                     (setf mask (logior mask (ash 1 slot)))))
              (case kind
                (:forward-call
                 ;; The callee owns its arguments. Only the epilogue follows.
                 (setf (gethash id roots) 0))
                ((:call :save-call :invoke)
                 (assert (member :all (machine-op-clobbers op)))
                 ;; Each live value is in its home or a spill slot, as
                 ;; VERIFY-ASSIGNMENT checks.
                 (let ((point (1+ (gethash op (live-plan-positions live))))
                       (plan (machine-function-assignment machine))
                       (homes (core-function-homes (cfg-core cfg))))
                   (loop for (name . segment) in
                         (live-block-segments (aref (live-plan-blocks live) index))
                         when (< (live-segment-start segment) point (live-segment-end segment))
                           do (let ((slot (x64-assigned-slot (assigned-location plan name point)
                                                             homes)))
                                (assert (not (eql slot (and forwards (gethash id forwards)))))
                                (mark slot))))
                 (setf (gethash id roots) mask))
                ((:poll :cons)
                 ;; SAVE-POLL writes register values to their own homes.
                 ;; Spilled values stay in the allocator's spill area.
                 (let* ((plan (machine-function-assignment machine))
                        (key (resume-state-key (instruction-before inst)))
                        (recipe (gethash key (assignment-recipes plan)))
                        (homes (core-function-homes (cfg-core cfg))))
                   ;; CONS polls before consuming either operand. Its
                   ;; full clobber has already materialized the snapshot.
                   (unless (and recipe
                                (or (member :slow-poll (machine-op-clobbers op))
                                    (and (member :all (machine-op-clobbers op))
                                         (not (find :reg (frame-recipe-sources recipe)
                                                    :key #'caadr)))))
                     (return-from x64-return-roots nil))
                   (loop for (home src) in (frame-recipe-sources recipe)
                         do (mark (if (eq :reg (first src)) home (x64-assigned-slot src homes)))))
                 (setf (gethash id roots) mask)))))))
      ;; Core may retain unreachable calls that have no SSA block.
      ;; The object directory still needs an entry for each emitted PC.
      ;; A leaf with no polls or calls needs no roots on its hot path.
      ;; The empty table still requests dense T1 homes on guard exits.
      (when (= (hash-table-count roots)
               (count-if (lambda (form)
                           (member (second form) '(:call :save-call :invoke :forward-call :poll :cons)))
                         ops))
        roots))))

;; These fast paths require the Linux SIGFPE recovery record. The
;; Windows compiler keeps the ordinary checked arithmetic operations.
(defun x64-enter-fp-region (c slow)
  ;; All live Lisp operands are still in homes. Reserve R10 for the
  ;; thread-local recovery record until the common exit. No calls or
  ;; safepoints between the MXCSR load and restore.
  (let ((start (gensym)))
    (egcl.abi::octets c #x4c #x89 #xff #x41 #xff #x97)
    (egcl.abi::little c egcl.abi::+exec-fp-region+ 4)
    (egcl.abi::octets c #x49 #x89 #xc2 #x4c #x8d #x1d)
    (egcl.abi::reference c 0 slow)
    (egcl.abi::octets c #x4d #x89 #x5a 8 #x4c #x8d #x1d)
    (egcl.abi::reference c 0 start)
    (egcl.abi::octets c #x4d #x89 #x1a #x41 #x0f #xae #x5a 20 #x41 #x0f #xae #x52 16)
    (egcl.abi::mark-label c start)))

(defun x64-leave-fp-region (c)
  (egcl.abi::octets c #x41 #x0f #xae #x52 20 #x49 #xc7 #x02 0 0 0 0))

(defun x64-double-registers (steps results)
  ;; Only the initial step may be a choice. Both arms write the same
  ;; register. A later step can consume it in place if neither the
  ;; suffix nor final materialization needs it. At most seven steps.
  (let ((registers (make-array (length steps))))
    (loop for tail on steps for step = (first tail) for id from 0
          for lhs = (second step) do
      (setf (aref registers id)
            (if (and (integerp lhs) (not (eq (first step) :choice))
                     (not (member lhs results))
                     (not (loop for use in (cdr tail) thereis (member lhs (cdr use)))))
                (aref registers lhs) id)))
    registers))

(defun x64-double-run (c operands load store)
  ;; XMM0..6 hold live intermediate results. XMM7 is the RHS
  ;; scratch register. No raw value is live across a call or a poll.
  (destructuring-bind ((steps results &optional slot recovery) (flag &rest words) &rest inputs) operands
    (let ((slow (gensym)) (done (gensym)) (changed (gensym)) (publish (gensym))
          (registers (x64-double-registers steps results)) checked)
      (labels ((emit (&rest bytes) (apply #'egcl.abi::octets c bytes))
               (miss () (emit #x0f #x85) (egcl.abi::reference c 0 slow))
               (input (value reg)
                 (cond ((integerp value)
                        (unless (= (aref registers value) reg)
                          (emit #x66 #x0f #x28 (+ #xc0 (* 8 reg) (aref registers value)))))
                       (t
                        (let ((h (second value)))
                          (assert (member h inputs))
                          (funcall load 0 h)
                          (unless (member h checked)
                            (egcl.abi::check-rax-tag c egcl.abi::+heap-tag+ slow)
                            (emit #x83 #x78 (- 256 egcl.abi::+heap-tag+) egcl.abi::+double-layout+)
                            (miss)
                            (push h checked))
                          (emit #xf2 #x0f #x10 (+ #x40 (* 8 reg)) (- 8 egcl.abi::+heap-tag+))))))
               (bits (reg) (emit #x66 #x48 #x0f #x7e (+ #xc0 (* reg 8)))))
        (assert (and (<= 1 (length steps) 7) (= (length words) (* 2 (length results)))))
        (when slot (x64-guard-binding c slot changed 0))
        (x64-enter-fp-region c slow)
        (emit #x41 #x83 #x7a 28 0 #x0f #x84)
        (egcl.abi::reference c 0 slow)
        (let (scratch)
          (labels ((prepare (step reg)
                     (let ((rhs (third step)))
                       (input (second step) reg)
                       (unless (or (integerp rhs) (equal rhs scratch))
                         (input rhs 7)
                         (setf scratch rhs))))
                   (arithmetic (step reg)
                     (let ((rhs (third step)))
                       (emit #xf2 #x0f (ecase (first step)
                                         (:add #x58) (:sub #x5c)
                                         (:rational-product #x59) (:rational-divide #x5e))
                             (+ #xc0 (* 8 reg) (if (integerp rhs) (aref registers rhs) 7))))))
            (loop for step in steps for reg across registers do
              (if (eq (first step) :choice)
                  (destructuring-bind (tag flag yes no) step
                    (declare (ignore tag))
                    (let ((other (gensym)) (join (gensym)) (before checked)
                          (shared (equal (cdr yes) (cdr no))))
                      ;; Common inputs are needed whichever arm is taken.
                      (when shared (prepare yes reg))
                      (funcall load 0 flag)
                      (emit #x49 #x3b #x47 egcl.abi::+exec-nil+ #x0f #x84)
                      (egcl.abi::reference c 0 other)
                      (unless shared (prepare yes reg))
                      (arithmetic yes reg)
                      (emit #xe9)
                      (egcl.abi::reference c 0 join)
                      (egcl.abi::mark-label c other)
                      (unless shared
                        (let ((left checked) (rhs scratch))
                          (setf checked before scratch nil)
                          (prepare no reg)
                          ;; Keep only facts true on both paths.
                          (setf checked (intersection left checked))
                          (unless (equal rhs scratch) (setf scratch nil))))
                      (arithmetic no reg)
                      (egcl.abi::mark-label c join)))
                  (progn (prepare step reg) (arithmetic step reg))))))
        (dolist (id results)
          (bits (aref registers id))
          (emit #x89 #xc2 #x48 #xd1 #xe2 #x48 #xc1 #xe8 32 #x48 #xd1 #xe0)
          (funcall store (pop words) 2)
          (funcall store (pop words) 0))
        (emit #x31 #xc0 #xe9)
        (egcl.abi::reference c 0 done)
        (egcl.abi::mark-label c slow)
        (if recovery
            ;; This is the first operation. Inputs are still in canonical
            ;; homes and no result has been boxed. Restore MXCSR before
            ;; notifying the worker, including on a hardware FP trap.
            (destructuring-bind (homes entry site) recovery
              (assert (null slot))
              (x64-leave-fp-region c)
              (x64-helper-miss c site :double)
              (emit-frame-exit c homes nil entry :before))
            (progn
              (when slot
                (x64-leave-fp-region c)
                (egcl.abi::mark-label c changed))
              (emit #x31 #xc0)
              (dolist (home (cdr (second operands))) (funcall store home 0))
              (emit #x49 #x8b #x47 egcl.abi::+exec-nil+)
              (when slot (emit #xe9) (egcl.abi::reference c 0 publish))))
        (egcl.abi::mark-label c done)
        (x64-leave-fp-region c)
        (when slot (egcl.abi::mark-label c publish))
        (funcall store flag 0)))))

(defun emit-double-reduction (c operands load store)
  ;; Bounded chunk between polls. RDI/RSI are guarded vector bases,
  ;; RDX the tagged index, RCX the tagged limit, XMM0 the running sum.
  (destructuring-bind (kind (flag out-i out-lo out-hi) a i limit lo hi &optional b bias) operands
    (let ((scalar (consp kind)) (slow (gensym)) (step (gensym)) (done (gensym)) (save (gensym)))
      (flet ((emit (&rest bytes) (apply #'egcl.abi::octets c bytes))
             (branch (cc label)
               (egcl.abi::octets c #x0f cc)
               (egcl.abi::reference c 0 label)))
        (x64-enter-fp-region c slow)
        (funcall load 0 hi)
        (funcall load 2 lo)
        (emit #x48 #xc1 #xe0 31 #x48 #xd1 #xea #x48 #x09 #xd0 #x66 #x48 #x0f #x6e #xc0)
        (funcall load 2 i)
        (emit #x41 #x83 #x7a 28 0)
        (branch #x84 slow)
        (funcall load 1 limit)
        (if scalar
            (let ((ready (gensym)))
              ;; The initial index is zero. Only a nonempty fixnum loop
              ;; with two doubles may replace the original accumulator.
              (x64-test-fixnum c 1)
              (branch #x85 slow)
              (emit #x48 #x83 #xf9 2) ; CMP RCX, tagged one
              (branch #x8c slow)
              (emit #x48 #x85 #xd2)
              (branch #x85 ready)
              (funcall load 0 a)
              (egcl.abi::check-rax-tag c egcl.abi::+heap-tag+ slow)
              (emit #x83 #x78 (- 256 egcl.abi::+heap-tag+) egcl.abi::+double-layout+)
              (branch #x85 slow)
              (emit #xf2 #x0f #x10 #x40 (- 8 egcl.abi::+heap-tag+))
              (egcl.abi::mark-label c ready)
              ;; A repeated operand lives in XMM0 even after a poll.
              (unless (eq (third kind) :both)
                (funcall load 0 b)
                (egcl.abi::check-rax-tag c egcl.abi::+heap-tag+ slow)
                (emit #x83 #x78 (- 256 egcl.abi::+heap-tag+) egcl.abi::+double-layout+)
                (branch #x85 slow)
                (emit #xf2 #x0f #x10 #x48 (- 8 egcl.abi::+heap-tag+)))
              (when bias
                (funcall load 0 bias)
                (egcl.abi::check-rax-tag c egcl.abi::+heap-tag+ slow)
                (emit #x83 #x78 (- 256 egcl.abi::+heap-tag+) egcl.abi::+double-layout+)
                (branch #x85 slow)
                (emit #xf2 #x0f #x10 #x50 (- 8 egcl.abi::+heap-tag+))))
            (progn
              (dolist (source (if b (list a b) (list a)))
                (funcall load 0 source)
                (egcl.abi::check-rax-tag c egcl.abi::+heap-tag+ slow)
                (emit #x83 #x78 (- 256 egcl.abi::+heap-tag+) egcl.abi::+double-vector-layout+)
                (branch #x85 slow)
                (emit #x48 #x39 #x48 (- 8 egcl.abi::+heap-tag+))
                (branch #x82 slow))
              (funcall load 7 a)
              (when b (funcall load 6 b))))
        ;; A fault preserves both the old sum and the failing index.
        ;; RCX = min(limit, tagged index + 256 elements).
        (emit #x48 #x8d #x82 0 2 0 0 #x48 #x39 #xc1 #x48 #x0f #x47 #xc8)
        (emit #x48 #x39 #xca)
        (branch #x83 done)
        (egcl.abi::mark-label c step)
        ;; Check every lookup. A replacement resumes the original loop
        ;; with exactly the completed prefix in XMM0 and RDX.
        (when (and scalar (fourth kind))
          (x64-guard-binding c (fourth kind) slow (fifth kind)))
        (if scalar
            (let ((opcode (ecase (second kind)
                            (:add #x58) (:sub #x5c)
                            (:rational-product #x59) (:rational-divide #x5e))))
              ;; Commit only after both operations succeed. On a trap the
              ;; original loop replays this iteration from XMM0 and RDX.
              ;; Separate instructions preserve rounding of the intermediate.
              ;; An adjustment without a separate input reads the old
              ;; accumulator in XMM0, including on the first trip after a poll.
              (cond ((sixth kind)
                     (emit #x66 #x0f #x28 (if (eq (third kind) :right) #xd9 #xd8)
                           #xf2 #x0f opcode (if (eq (third kind) :left) #xd9 #xd8)
                           #xf2 #x0f (ecase (sixth kind)
                                          (:add #x58) (:sub #x5c)
                                          (:rational-product #x59) (:rational-divide #x5e))
                           (if bias #xda #xd8)
                           #x66 #x0f #x28 #xc3))
                    ((eq (third kind) :right)
                     (emit #x66 #x0f #x28 #xd1     ; MOVAPD XMM2, XMM1
                           #xf2 #x0f opcode #xd0   ; XMM2 op XMM0
                           #x66 #x0f #x28 #xc2))   ; MOVAPD XMM0, XMM2
                    (t (emit #xf2 #x0f opcode (if (eq (third kind) :both) #xc0 #xc1)))))
            (let ((opcode (ecase kind (:add #x58) (:sub #x5c)))
                  (offset (- 16 egcl.abi::+heap-tag+)))
              (if b
                  (emit #xf2 #x0f #x10 #x4c #x97 offset
                        #xf2 #x0f #x59 #x4c #x96 offset
                        #xf2 #x0f opcode #xc1)
                  (emit #xf2 #x0f opcode #x44 #x97 offset))))
        (emit #x48 #x83 #xc2 2 #x48 #x39 #xca)
        (branch #x82 step)
        (egcl.abi::mark-label c done)
        (emit #x31 #xc0 #xe9)
        (egcl.abi::reference c 0 save)
        (egcl.abi::mark-label c slow)
        (emit #x49 #x8b #x47 egcl.abi::+exec-nil+)
        (egcl.abi::mark-label c save)
        (x64-leave-fp-region c)
        (funcall store flag 0)
        (funcall store out-i 2)
        (emit #x66 #x48 #x0f #x7e #xc0 #x89 #xc2 #x48 #xd1 #xe2 #x48 #xc1 #xe8 32 #x48 #xd1 #xe0)
        (funcall store out-lo 2)
        (funcall store out-hi 0)))))

(defun emit-double-map (c operands load store)
  ;; All arrays have the same subscript. Plain vectors are either
  ;; disjoint or identical, so load both lanes before writing either.
  ;; A list OP is (KIND ORDER) for OUT[I] = (S * A[I]) KIND B[I] with
  ;; S broadcast in XMM2. ORDER :LEFT means S is the first factor.
  (destructuring-bind (op (flag next) out a b i limit &optional scale) operands
    (let ((slow (gensym)) (step (gensym)) (save (gensym))
          (kind (if (consp op) (first op) op))
          (data (- 16 egcl.abi::+heap-tag+)))
      (flet ((emit (&rest bytes) (apply #'egcl.abi::octets c bytes))
             (branch (cc label)
               (egcl.abi::octets c #x0f cc)
               (egcl.abi::reference c 0 label)))
        (x64-enter-fp-region c slow)
        (funcall load 2 i)
        (emit #x41 #x83 #x7a 28 0)
        (branch #x84 slow)
        (funcall load 1 limit)
        (x64-test-fixnum c 1)
        (branch #x85 slow)
        (dolist (home (remove-duplicates (list out a b)))
          (funcall load 0 home)
          (egcl.abi::check-rax-tag c egcl.abi::+heap-tag+ slow)
          (emit #x83 #x78 (- 256 egcl.abi::+heap-tag+) egcl.abi::+double-vector-layout+)
          (branch #x85 slow)
          (emit #x48 #x39 #x48 (- 8 egcl.abi::+heap-tag+))
          (branch #x82 slow))
        ;; The tagged index starts at zero and advances by four. Limit
        ;; each chunk to 128 pairs and leave an odd tail to scalar Lisp.
        (emit #x48 #x8d #x82 0 2 0 0 #x48 #x39 #xc1 #x48 #x0f #x47 #xc8
              #x48 #x83 #xe1 #xfc #x48 #x39 #xca)
        (branch #x83 slow)
        (when scale
          (funcall load 0 scale)
          (egcl.abi::check-rax-tag c egcl.abi::+heap-tag+ slow)
          (emit #x83 #x78 (- 256 egcl.abi::+heap-tag+) egcl.abi::+double-layout+)
          (branch #x85 slow)
          (emit #xf2 #x0f #x10 #x50 (- 8 egcl.abi::+heap-tag+) ; MOVSD XMM2, [S]
                #x66 #x0f #x14 #xd2))                         ; UNPCKLPD XMM2, XMM2
        (funcall load 7 a)
        (funcall load 6 b)
        (funcall load 0 out)
        (egcl.abi::mark-label c step)
        ;; On a fault RDX still points at the first uncommitted lane.
        ;; Replay both in order, including any successful first store.
        ;; MULPD rounds the product before the separate ADDPD or SUBPD.
        (cond ((null scale)
               (emit #x66 #x0f #x10 #x44 #x97 data))  ; MOVUPD XMM0, [A + i * 4]
              ((eq (second op) :left)
               (emit #x66 #x0f #x28 #xc2               ; MOVAPD XMM0, XMM2
                     #x66 #x0f #x10 #x4c #x97 data     ; MOVUPD XMM1, [A + i * 4]
                     #x66 #x0f #x59 #xc1))             ; MULPD XMM0, XMM1
              (t
               (assert (eq (second op) :right))
               (emit #x66 #x0f #x10 #x44 #x97 data     ; MOVUPD XMM0, [A + i * 4]
                     #x66 #x0f #x59 #xc2)))            ; MULPD XMM0, XMM2
        (emit #x66 #x0f #x10 #x4c #x96 data   ; MOVUPD XMM1, [B + i * 4]
              #x66 #x0f (ecase kind (:add #x58) (:sub #x5c)) #xc1
              #x66 #x0f #x11 #x44 #x90 data   ; MOVUPD [OUT + i * 4], XMM0
              #x48 #x83 #xc2 4 #x48 #x39 #xca)
        (branch #x82 step)
        (emit #x31 #xc0 #xe9)
        (egcl.abi::reference c 0 save)
        (egcl.abi::mark-label c slow)
        (emit #x49 #x8b #x47 egcl.abi::+exec-nil+)
        (egcl.abi::mark-label c save)
        (x64-leave-fp-region c)
        (funcall store flag 0)
        (funcall store next 2)))))

#+egcl
(defun lower-double-map (core)
  (when (eq egcl.abi::*target-os* :windows) (return-from lower-double-map nil))
  ;; The generated loop verifies all three layouts and lengths before
  ;; touching the destination. A miss takes the original scalar loop.
  ;; Keep declaration checks before the loop. Track the current value of
  ;; each temporary because the frontend may reuse a dead home for STORE
  ;; or the induction step. Never allow a write to an argument or bound.
  (let* ((ops (core-function-operations core)) (tail (integer-entry-checks core))
         (arity (core-function-arity core)) (id 0) (chunk (gensym))
         limit i defs)
    (labels ((check (ok) (unless ok (return-from lower-double-map nil)))
             (take (op)
               (let ((row (pop tail))) (check (eq (second row) op)) row))
             (source (home)
               (if (or (< home arity) (eql home i)) home
                   (cdr (assoc home defs))))
             (bind (dst value)
               (check (and value (>= dst arity) (not (eql dst limit)) (not (eql dst i))))
               (push (cons dst value) defs))
             (copies ()
               (loop while (eq (second (car tail)) :copy) for row = (pop tail)
                     do (bind (third row) (source (fourth row)))))
             (array-input (row)
               (let ((array (source (fourth row))))
                 (check (and (integerp array) (< array arity)
                             (eql (source (fifth row)) i)))
                 array))
             (new (op &rest args) (list* (incf id) op args)))
      (let* ((size (when (eq (second (car tail)) :array-size) (pop tail)))
             (bound (take :copy)) (zero (take :constant)))
        ;; The bound is an argument or the LENGTH of one. The emitted
        ;; chunk checks every array against the limit anyway.
        (when size
          (check (and (< (fourth size) arity) (>= (third size) arity)
                      (eql (fourth bound) (third size))))
          (bind (third size) :length))
        (setf limit (third bound) i (third zero))
        (check (and (if size (eql (source (fourth bound)) :length) (< (fourth bound) arity))
                    (eql (fourth zero) 0)
                    (>= limit arity) (>= i arity) (/= limit i)
                    (not (core-function-minimum core)) (not (core-function-rest-p core)))))
      (let* ((original tail) (head (take :label))
             (poll (take :poll)) (test (take :exit-ge)) flag value reads (operations 0))
        (declare (ignore poll))
        (check (and (eql (third test) i) (eql (fourth test) limit)))
        ;; Evaluate the body symbolically up to the single STORE.
        (loop for row = (car tail) for op = (second row) do
          (case op
            (:copy (copies))
            (:aref (bind (third (pop tail)) (list :element (array-input row)))
                   (push (array-input row) reads)
                   (unless flag (setf flag (third row))))
            ((:rational-product :add :sub)
             (pop tail)
             (incf operations)
             (bind (third row) (list op (source (fourth row)) (source (fifth row)))))
            (otherwise (return))))
        (let* ((store (take :store)) (out (array-input store))
               (one (take :constant)) (advance (take :add)) (jump (take :jump))
               (end (take :label))
               ;; DOTIMES without a result form stores NIL in a dead home.
               (ignored (when (eq (second (car tail)) :nil) (pop tail)))
               (ret (take :return)) (body (copy-core-function core)))
          (setf value (source (sixth store)))
          (bind (third store) :stored)
          (bind (third one) :step)
          (when ignored (check (= (length ignored) 3)) (bind (third ignored) :ignored))
          (check (and flag (eql (fourth one) 1) (eql (third advance) i)
                      (eql (fourth advance) i) (eql (fifth advance) (third one))
                      (eq (third jump) (third head)) (eq (fifth test) (third end))
                      (equal (cdr ret) (list :return out))
                      (consp value) (member (first value) '(:add :sub))))
          ;; OUT[I] = A[I] op B[I], or OUT[I] = (S * A[I]) op B[I] for a
          ;; double argument S. Either factor order is kept for NaNs.
          (destructuring-bind (kind left right) value
            (flet ((element (x) (and (consp x) (eq (first x) :element) (second x)))
                   (scalar (x) (and (integerp x) (< x arity) (/= x limit) x)))
              (check (element right))
              (let ((product (and (consp left) (eq (first left) :rational-product) left)))
                ;; Every read and operation must feed the stored value.
                ;; The packed loop would otherwise skip a signaling step.
                (check (or (element left)
                           (and product
                                (or (and (scalar (second product)) (element (third product)))
                                    (and (element (second product)) (scalar (third product)))))))
                (check (and (= operations (if product 2 1))
                            (equal (sort reads #'<)
                                   (sort (list (element right)
                                               (if product
                                                   (or (element (second product)) (element (third product)))
                                                   (element left)))
                                         #'<))))
                (dolist (row ops) (setf id (max id (first row))))
                (setf (core-function-operations body)
                      (append (ldiff ops original)
                              (list (new :label chunk) (new :poll)
                                    (if product
                                        (let ((first-scalar (scalar (second product))))
                                          (new :double-map (list kind (if first-scalar :left :right))
                                               (list flag i) out
                                               (element (if first-scalar (third product) (second product)))
                                               (element right) i limit
                                               (if first-scalar (second product) (third product))))
                                        (new :double-map kind (list flag i) out
                                             (element left) (element right) i limit))
                                    (new :branch-nil flag (third head))
                                    (new :branch-eq i limit (third end))
                                    (new :jump chunk))
                              original))
                body))))))))

(defun emit-octet-sum (c operands load store)
  ;; SSE2 is part of the x86-64 baseline. No interior pointer or SIMD
  ;; value survives the chunk. Even a failed guard returns tagged homes.
  (destructuring-bind ((flag out-i out-sum) array i limit sum) operands
    (let ((slow (gensym)) (step (gensym)) (save (gensym)))
      (flet ((emit (&rest bytes) (apply #'egcl.abi::octets c bytes))
             (reject (cc)
               (egcl.abi::octets c #x0f cc)
               (egcl.abi::reference c 0 slow)))
        (funcall load 2 i)
        (funcall load 6 sum)
        (funcall load 1 limit)
        (funcall load 0 array)
        (egcl.abi::check-rax-tag c egcl.abi::+heap-tag+ slow)
        (emit #x83 #x78 (- 256 egcl.abi::+heap-tag+) egcl.abi::+octet-vector-layout+)
        (reject #x85)
        ;; All three values must be fixnums. Unsigned comparisons prove
        ;; 0 <= index < limit <= length for this simple byte vector.
        (emit #x41 #x89 #xd3 #x41 #x09 #xcb #x41 #x09 #xf3 #x41 #xf6 #xc3 1)
        (reject #x85)
        (emit #x48 #x39 #xca)
        (reject #x83)
        (emit #x48 #x39 #x48 (- 8 egcl.abi::+heap-tag+))
        (reject #x82)
        ;; Every prefix fits if the tagged sum can grow by 256 * 255.
        (x64-rr c #x89 11 6)
        (emit #x49 #x81 #xc3)
        (egcl.abi::little c (* 2 256 255) 4)
        (reject #x80)
        ;; RCX = tagged min(limit - i, 256), rounded down to 16 bytes.
        (emit #x48 #x29 #xd1 #x41 #xbb 0 2 0 0 #x4c #x39 #xd9
              #x49 #x0f #x47 #xcb #x48 #x83 #xe1 #xe0)
        (reject #x84)
        ;; RDI and RCX bound the byte range. RDX holds the next index.
        (emit #x48 #x89 #xd7 #x48 #xd1 #xef
              #x48 #x8d #x7c #x38 (- 16 egcl.abi::+heap-tag+)
              #x48 #x01 #xca #x48 #xd1 #xe9 #x48 #x01 #xf9)
        (emit #x66 #x0f #xef #xc0 #x66 #x0f #xef #xc9)
        (egcl.abi::mark-label c step)
        (emit #xf3 #x0f #x6f #x17     ; MOVDQU XMM2, [RDI]
              #x66 #x0f #xf6 #xd1     ; PSADBW against zero sums two groups of eight
              #x66 #x0f #xd4 #xc2     ; PADDQ XMM0, XMM2
              #x48 #x83 #xc7 16 #x48 #x39 #xcf #x0f #x82)
        (egcl.abi::reference c 0 step)
        ;; Combine lanes and add twice the byte sum to the tagged prefix.
        (emit #x0f #x12 #xc8 #x66 #x0f #xd4 #xc1 #x66 #x48 #x0f #x7e #xc0
              #x48 #x8d #x34 #x46 #x31 #xc0 #xe9)
        (egcl.abi::reference c 0 save)
        (egcl.abi::mark-label c slow)
        (emit #x49 #x8b #x47 egcl.abi::+exec-nil+)
        (egcl.abi::mark-label c save)
        (funcall store flag 0)
        (funcall store out-i 2)
        (funcall store out-sum 6)))))

#+egcl
(defun lower-octet-sum (core)
  ;; Only the terminal counted reduction can discard its temporaries.
  ;; Keep the prefix (including LENGTH) and the entire scalar loop.
  (let* ((ops (core-function-operations core))
         (suffix (member :aref ops :key #'second))
         (tail suffix) (id 0) (chunk (gensym)))
    (labels ((check (ok) (unless ok (return-from lower-octet-sum nil)))
             (take (op)
               (let ((row (pop tail))) (check (eq (second row) op)) row))
             (new (op &rest args) (list* (incf id) op args)))
      ;; The packed path checks layout, range and accumulator on every chunk.
      (check suffix)
      (let* ((n (- (length ops) (length suffix)))
             (read (take :aref)) (flag (third read))
             ;; A modifying place can save the delta before reading SUM.
             (delta (and (eq (second (car tail)) :copy) (take :copy)))
             (add (take :add)) (copy (take :copy))
             ;; The packed guard proves that every partial sum fits a
             ;; fixnum. Keep narrower assertions on the scalar path.
             (assertion (and (eq (second (car tail)) :symbol) tail))
             (write (cond (assertion
                           (let ((test (second assertion)))
                             (setf tail (integer-assertion-tail assertion))
                             (check (and tail (eql (fourth test) (third copy))
                                         (eql (sixth test) +fix-low+)
                                         (eql (seventh test) +fix-high+))))
                           (take :copy))
                          ((eq (second (car tail)) :copy) (take :copy))
                          (t copy)))
             (one (take :constant)) (advance (take :add)) (jump (take :jump))
             (end (take :label)) (ret (take :return))
             (a (fourth read)) (i (fifth read)) (sum (third write)))
        (check (>= n 3))
        (let* ((loop-tail (nthcdr (- n 3) ops)) (head (first loop-tail))
               (test (third loop-tail)) (limit (fourth test))
               (live (list a i sum limit)))
          (check (and (eq (second head) :label) (eq (second (second loop-tail)) :poll)
                      (eq (second test) :exit-ge) (eql (third test) i)
                      (eq (fifth test) (third end)) (eq (third jump) (third head))
                      (eql (fourth add) sum) (eql (fifth add) (third (or delta read)))
                      (or (not delta) (and (eql (fourth delta) flag)
                                           (not (member (third delta) live))))
                      (eql (fourth copy) (third add))
                      (or (eq copy write) (eql (fourth write) (third copy)))
                      (eql (fourth one) 1) (eql (third advance) i)
                      (eql (fourth advance) i) (eql (fifth advance) (third one))
                      (equal (cdr ret) (list :return sum))
                      (= (length (remove-duplicates live)) 4)
                      (or (eq copy write) (not (member (third copy) live)))
                      (or (not assertion)
                          (let ((protected (cons (third copy) live)))
                            (and (not (member (third (first assertion)) protected))
                                 (not (member (third (second assertion)) protected)))))
                      (loop for row in (list read add one)
                            never (member (third row) live))))
          (dolist (op ops) (setf id (max id (first op))))
          (let ((body (copy-core-function core)))
            ;; A guard in the prefix can still resume T1. Keep its frame
            ;; size and operation IDs. AREF overwrites FLAG before any use.
            (setf (core-function-operations body)
                  (append (ldiff ops loop-tail)
                          (list (new :label chunk) (new :poll)
                                (new :octet-sum (list flag i sum) a i limit sum)
                                (new :branch-nil flag (third head))
                                (new :branch-eq i limit (third end))
                                (new :jump chunk))
                          loop-tail))
            body))))))

(defun lower-double-reduction (core)
  (when (eq egcl.abi::*target-os* :windows) (return-from lower-double-reduction nil))
  ;; Track the current expression in each home, including packed temporaries.
  ;; Ignore copies, but reject any other writes, effects or side exits.
  (let* ((ops (core-function-operations core)) (arity (core-function-arity core))
         (h (core-function-homes core)) (tail ops) (id 0) defs)
    (unless (and (not (core-function-minimum core)) (not (core-function-rest-p core))
                 (>= arity 1) (< h egcl.abi::+home-limit+)
                 (eq (second (first ops)) :constant)
                 (eq (second (fourth ops)) :words-double))
      (return-from lower-double-reduction nil))
    (labels ((check (ok) (unless ok (return-from lower-double-reduction nil)))
             (take (op)
               (let ((row (pop tail))) (check (eq (second row) op)) row))
             (bind (dst value)
               (check (and (>= dst arity)
                           (not (member (value dst) '(:acc :limit :index :low :high)))))
               (push (cons dst value) defs)
               dst)
             (value (src) (cdr (assoc src defs)))
             (new (op &rest args) (list* (incf id) op args)))
      (let* ((low (take :constant)) (high (take :constant))
             (lo (bind (third low) :low)) (hi (bind (third high) :high))
             (poll (take :poll)) (box (take :words-double))
             (initial (bind (third box) :initial)) (copy (take :copy))
             (acc (bind (third copy) :acc)) (size (take :array-size))
             (len (bind (third size) :length)) (bound (take :copy))
             (limit (bind (third bound) :limit)) (init (take :constant))
             (i (bind (third init) :index)) (head (take :label))
             (point (take :poll)) (test (take :exit-ge))
             (chunk (gensym)) (finish (gensym)) (miss (gensym)) sources update (arithmetic 0))
        (check (and (typep (fourth low) '(unsigned-byte 32))
                    (typep (fourth high) '(unsigned-byte 32))
                    (equal (cdddr box) (list lo hi)) (eql (fourth copy) initial)
                    (< (fourth size) arity) (eql (fourth bound) len)
                    (not (member initial (list limit i)))
                    (eql (fourth init) 0) (eql (third test) i) (eql (fourth test) limit)))
        ;; Only the accumulator, limit and index enter the loop. Packed
        ;; temporaries can overwrite the initial words here. On a chunk
        ;; miss the slow path boxes those words before reusing the slots.
        (setf defs (list (cons acc :acc) (cons limit :limit) (cons i :index)))
        (loop while tail for row = (first tail) for op = (second row)
              for dst = (third row) for a = (fourth row) for b = (fifth row) do
          (case op
            (:aref (check (and (< a arity) (eql b i)))
                   (push a sources) (bind dst (list :element a)))
            (:copy (check (value a))
                   (when (eql dst acc) (setf update (value a)) (pop tail) (return))
                   (bind dst (value a)))
            ((:rational-product :add :sub)
             (incf arithmetic)
             (bind dst (list op (value a) (value b))))
            (otherwise (check nil)))
          (pop tail))
        (check (and (= arithmetic (length sources)) (member arithmetic '(1 2))
                    (consp update) (member (first update) '(:add :sub))
                    (equal (cdr update)
                           (list :acc (if (= arithmetic 1)
                                          (list :element (first sources))
                                          (list :rational-product
                                                (list :element (second sources))
                                                (list :element (first sources))))))))
        (let* ((one (take :constant)) (advance (take :add)) (back (take :jump))
               (exit (take :label))
               ;; DOTIMES without a result form stores NIL in a dead home
               ;; before the body returns the accumulator.
               (ignored (when (eq (second (car tail)) :nil) (pop tail)))
               (ret (take :return)) (body (copy-core-function core)))
          (bind (third one) :step)
          (when ignored (check (= (length ignored) 3)) (bind (third ignored) :ignored))
          ;; A resident DEFUN can retain its implicit BLOCK landing after
          ;; RETURN. Keep it on the slow path only when unreferenced.
          (when tail
            (check (and (= (length tail) 2) (eq (second (car tail)) :label)
                        (equal (cdadr tail) '(:return-saved))
                        (not (loop for row in ops until (eq row (car tail))
                                   thereis (member (third (car tail)) (cddr row)))))))
          (check (and (eql (fourth one) 1)
                      (eql (third advance) i) (eql (fourth advance) i)
                      (eql (fifth advance) (third one)) (eq (third back) (third head))
                      (eq (third exit) (fifth test)) (equal (cddr ret) (list acc))))
          (dolist (row ops) (setf id (max id (first row))))
          (setf (core-function-homes body) (1+ h)
                (core-function-operations body)
                (append
                 (list low high poll size bound init (new :label chunk) (new :poll)
                       (apply #'new :double-reduce (first update) (list h i lo hi)
                              (car (last sources)) i limit lo hi
                              (when (second sources) (list (first sources))))
                       (new :branch-nil h miss) (new :branch-eq i limit finish)
                       (new :jump chunk) (new :label finish)
                       (new :words-double acc lo hi) (new :return acc)
                       (new :label miss) box copy head point test)
                 (cdr (member test ops))))
          body)))))

(defun x64-thread-jumps (ops schedule)
  ;; Empty targets can still be resume points. Keep their labels and
  ;; instructions, but let other branches bypass move-free jumps.
  (let ((links (make-hash-table)))
    (flet ((empty-p (op)
             (not (or (gethash (first op) (move-schedule-before schedule))
                      (gethash (first op) (move-schedule-after schedule))))))
      (loop for (label jump) on ops
            when (and (eq (second label) :label) (eq (second jump) :jump)
                      (empty-p label) (empty-p jump))
              do (setf (gethash (third label) links) (third jump))))
    (when (plusp (hash-table-count links))
      (loop for tail on ops for op = (car tail)
            for old = (case (second op)
                        (:jump (third op)) (:branch-nil (fourth op))
                        ((:branch-eq :branch-real-ge) (fifth op)))
            when (and old (gethash old links)) do
              (let ((target old))
                ;; Bound compilation time even for cyclic jumps.
                (loop repeat 8 for next = (gethash target links)
                      while next do (setf target next))
                (unless (eq old target)
                  (setf (car tail) (retarget-branch op target)))))))
  ops)

(defun x64-layout-failures (ops schedule &optional regions return-barriers)
  ;; Only outline normal returns when the preceding branch exits a loop.
  ;; The branch may already target an edge shuffle instead of the label.
  (let ((tail ops) previous cold exits)
    (dolist (region regions)
      (dolist (edge (natural-loop-exits region))
        (when (member (arc-kind edge) '(:eq :nil))
          (push (instruction-id (car (last (bb-instructions (arc-from edge))))) exits))))
    (loop while tail do
      (when (eq (second (car tail)) :jump)
        (destructuring-bind (jump &optional label a b c &rest rest) tail
          (declare (ignore rest))
          (let* ((count
                   (cond ((and (member (second a) '(:literal :symbol)) (eq (second b) :call)
                               (eq (second c) :numeric-failure)) 4)
                         ((and (eq (second a) :return) (member (caar previous) exits))
                          ;; An unreachable packet consumer can follow a
                          ;; lowered RETURN-FROM. Keep it with the return.
                          (if (eq (second b) :bind-values) 3 2))
                         ;; Branch to L, jump to B, L: jump to X, B:
                         ;; Thread the branch to X only across a move-free
                         ;; trampoline. Other predecessors still enter L.
                         ((and (eq (second a) :jump) (not return-barriers)
                               (case (second (car previous))
                                 ((:branch-eq :branch-real-ge) (eq (third label) (fifth (car previous))))
                                 (:branch-nil (eq (third label) (fourth (car previous)))))
                               (null (gethash (first label) (move-schedule-before schedule)))
                               (null (gethash (first label) (move-schedule-after schedule)))
                               (null (gethash (first a) (move-schedule-before schedule)))
                               (null (gethash (first a) (move-schedule-after schedule))))
                          ;; Lowered GO can leave the same unreachable
                          ;; packet consumer as RETURN-FROM above.
                          (if (eq (second b) :bind-values) 3 2))))
                 (done (and count (nth (1+ count) tail))))
            (when (and (eq (second label) :label)
                       (eq (second done) :label)
                       (eq (third jump) (third done))
                       (null (gethash (first jump) (move-schedule-after schedule)))
                       (null (gethash (first done) (move-schedule-before schedule))))
              ;; Preserve pre-jump moves and every original site ID.
              ;; Preserve the unlabeled dead consumer between two terminal
              ;; blocks. The writer requires a transfer as its last site.
              (when (eq (second a) :jump)
                (setf (car previous) (retarget-branch (car previous) (third a))))
              (when (= count 3) (push b cold))
              (push label cold)
              (push a cold)
              (when (= count 4) (push b cold) (push c cold))
              (setf (car tail) (list (first jump) :inline-keep)
                    (cdr tail) (nthcdr (1+ count) tail))))))
      (setf previous tail tail (cdr tail)))
    (if cold (nconc ops (nreverse cold)) ops)))

(defun x64-rotate-exits (ops schedule regions)
  ;; For a signed exit or an outlined equality exit, a jump over the body
  ;; lets its latch fall through to the original poll and comparison.
  ;; Keep the exit target (including any edge stub) on the final jump.
  (let ((headers (make-hash-table)) inverted)
    (flet ((stationary (id)
             (or (gethash id (move-schedule-before schedule))
                 (gethash id (move-schedule-after schedule)))))
      (dolist (region regions)
        (let ((backs (natural-loop-backedges region)))
          (when (and backs (null (rest backs)))
            (let ((head (first (bb-instructions (natural-loop-header region))))
                  (back (car (last (bb-instructions (arc-from (first backs)))))))
              (when (and head back (eq (instruction-op head) :label)
                         (eq (instruction-op back) :jump))
                (setf (gethash (instruction-id head) headers) (instruction-id back)))))))
      ;; Record only open candidates. Encountering the latch after its
      ;; header proves the body is contiguous in this layout.
      (let ((pending (make-hash-table)))
        (loop for tail on ops for id = (caar tail)
              for back = (gethash id headers)
              for start = (gethash id pending)
              for copied = (eq :copy (second (third start)))
              for kind = (second (if copied (fourth start) (third start))) do
          (when (and back (eq (second (second tail)) :poll)
                     (or (eq (second (third tail)) :exit-ge)
                         (let* ((test (if (eq :copy (second (third tail))) (fourth tail) (third tail)))
                                (cmp (and (eq :branch-real-ge (second test))
                                          (gethash (first test) (move-schedule-comparisons schedule)))))
                           (and cmp (= 3 (assigned-comparison-fixnum-mask cmp))))
                         (and (member (second (third tail)) '(:branch-eq :branch-nil))
                              (eq (second (fourth tail)) :inline-keep)
                              (eq (second (fifth tail)) :label))))
            (setf (gethash back pending) tail))
          (when (member kind '(:exit-ge :branch-real-ge))
            ;; Keep the original exit target, including any edge stub.
            ;; The new body label goes just after the moved jump, before
            ;; any scheduled moves for the first body operation.
            (let ((test (if copied (fourth start) (third start))))
              (when (and (eq (second (first tail)) :jump)
                         (eq (third (first tail)) (third (first start)))
                         (not (stationary id))
                         (null (gethash (first test) (move-schedule-after schedule)))
                         (null (gethash (caar start) (move-schedule-before schedule)))
                         (or (eq (second (second tail)) :label)
                             ;; A TAGBODY can leave an unreachable value
                             ;; binding between the latch and exit label.
                             ;; Both layouts jump over it on every path.
                             (and (eq kind :branch-real-ge)
                                  (eq (second (second tail)) :bind-values)
                                  (eq (second (third tail)) :label))))
                (unless inverted (setf inverted (make-hash-table)))
                (let ((step (egcl.abi::fresh-label)))
                  (setf (gethash (first test) inverted) step
                        (gethash id inverted) step))
                (let ((head (first start)) (poll (second start)) (copy (third start)))
                  (setf (gethash (first head) inverted) :fallthrough
                        (car start) (car tail)
                        (cdr start) (nthcdr (if copied 4 3) start)
                        (car tail) head
                        (cdr tail) (if copied (list* poll copy test (cdr tail))
                                       (list* poll test (cdr tail))))))))
          (when (member kind '(:branch-eq :branch-nil))
            (let* ((head (first start)) (poll (second start)) (test (third start))
                   (skip (fourth start)) (body (fifth start)) (jump (first tail))
                   (exit (if (eq kind :branch-nil) (fourth test) (fifth test))))
              (when (and (eq (second jump) :jump) (eq (third jump) (third head))
                         (not (stationary id)) (not (stationary (first skip)))
                         (null (gethash (first test) (move-schedule-after schedule)))
                         (null (gethash (first head) (move-schedule-before schedule)))
                         (null (gethash (first body) (move-schedule-before schedule))))
                (unless inverted (setf inverted (make-hash-table)))
                (setf (gethash (first head) inverted) :fallthrough
                      (gethash (first test) inverted) (third body)
                      (car start) jump
                      (cdr start) (nthcdr 4 start)
                      (car tail) head
                      (cdr tail) (list* poll test (list (first skip) :jump exit)
                                        (cdr tail)))))))))
    inverted))

(defun x64-rest-join-homes (machine bind)
  ;; Rejoin just before the allocator reloads registers after BIND.
  ;; Check the actual split locations at the clobber point.
  (let ((live (machine-function-liveness machine))
        (plan (machine-function-assignment machine)))
    (loop for block across (machine-function-blocks machine) for index from 0 do
      (dolist (op block)
        (when (eql bind (instruction-id (machine-op-source op)))
          (let ((point (1+ (gethash op (live-plan-positions live)))) homes)
            (loop for (name . segment) in (live-block-segments (aref (live-plan-blocks live) index))
                  when (< (live-segment-start segment) point (live-segment-end segment)) do
                    (unless (equal (assigned-location plan name point) (canonical-location name))
                      (return-from x64-rest-join-homes nil))
                    (push (ssa-name-variable name) homes))
            (return-from x64-rest-join-homes homes)))))))

(defun x64-exact-rest-stores (machine ops count drain)
  ;; Follow only the supplied-argument path to the initial packet loop.
  ;; Omitted defaults may contain arbitrary Lisp. Never execute them here.
  (let ((homes (x64-rest-join-homes machine (cdr drain)))
        (values nil))
    (unless homes (return-from x64-exact-rest-stores nil))
    (loop while ops for (id op dst src) = (pop ops) do
      (case op
        (:pop-value
         (unless (eql id (car drain)) (return-from x64-exact-rest-stores nil))
         ;; An empty packet produces two NILs. Only materialize live homes.
         (push (list dst :nil) values)
         (push (list src :nil) values)
         (return (loop for home in homes for value = (assoc home values)
                       when value collect value)))
        (:label)
        (:jump
         (loop while ops until (and (eq (second (car ops)) :label)
                                    (eql (third (car ops)) dst)) do (pop ops)))
        ((:exit-ge :branch-eq)
         ;; With exactly COUNT arguments, every smaller constant is
         ;; both unequal to COUNT and strictly below it.
         (let ((test (assoc dst values)))
           (unless (and (eq (second test) :constant) (eql src count)
                        (< (third test) count) (not (assoc count values)))
             (return-from x64-exact-rest-stores nil))))
        ((:symbol :nil :constant) (push (list dst op src) values))
        (:copy
         (let ((value (assoc src values)))
           (unless value (return-from x64-exact-rest-stores nil))
           (push (cons dst (cdr value)) values)))
        (otherwise (return-from x64-exact-rest-stores nil))))))

(defun x64-forwarding-mode (core ops)
  ;; A transfer must never find a dynamic record owned by a retired
  ;; frame. Conservatively exclude the whole function in that case.
  (if (or (> (or (core-function-minimum core) (core-function-arity core)) 6)
          (loop for op in ops
                thereis (member (second op)
                                '(:bind-special :bind-symbol :bind-symbols :bind-current :try-rebind :bind-lists :bind-progv :push-block :push-tags
                                  :push-catch :push-cleanup))))
      t
      :tail))

(defun x64-poll-location (name frame poll)
  ;; The value that defines a loop invariant can already be dead at
  ;; the poll. Use the location of a live copy in the recovery frame.
  ;; Compare SSA definitions, never home numbers reused by later writes.
  (let ((live (find (copy-source name) (recovery-names (instruction-before poll))
                    :key #'copy-source)))
    (when live (second (assoc (ssa-name-variable live) (frame-recipe-sources frame))))))

(defun x64-slice-update-limit (region body update predicates)
  ;; On the continuing edge, 1 <= index + 1 <= start + count.
  ;; Guard that exclusive endpoint once in the preheader. Only use
  ;; the actual latch value, and only replace a fused range branch
  ;; whose fixnum tag is already known and whose result is dead.
  (when predicates
    (dolist (block (natural-loop-blocks region))
      (when (dominates-block-p body block)
        (let* ((branch (car (last (bb-instructions block))))
               (test (branch-fixnum-test nil branch))
               (id (and test (instruction-id branch)))
               (guard (and id (gethash id predicates))))
          (when (and (consp guard) (eq (fourth guard) :tag)
                     (<= (second guard) 1 (third guard))
                     (eq update (copy-source (first (instruction-inputs test)))))
            (setf (gethash id predicates) :omit)
            (return (third guard))))))))

(defun x64-loop-slice (region block op frame poll iv predicates)
  ;; A zero-based trip counter and a second unit-stride phi imply
  ;; index = initial-index + counter at the loop header. Only the
  ;; continuing edge of the counter test licenses a read.
  (when (and iv (= (induction-stride iv) 1))
    (let* ((head (natural-loop-header region))
           (pre (natural-loop-preheader region))
           (entry (first (bb-outgoing pre)))
           (latch (induction-latch iv))
           (params (bb-parameters head))
           (counter (position (induction-counter iv) params))
           (args (machine-op-inputs op))
           (index (copy-source (second args)))
           (slot (position index params))
           (owner (copy-source (first args)))
           (exit (find (induction-test iv) (natural-loop-exits region)
                       :key (lambda (edge) (car (last (bb-instructions (arc-from edge)))))))
           (next (find :next (bb-outgoing (arc-from exit)) :key #'arc-kind)))
      (when (and slot counter next
                 (null (rest (bb-incoming (arc-to next))))
                 (dominates-block-p (arc-to next) block)
                 (dominates-block-p (arc-to next) (arc-from latch))
                 (dominates-block-p (ssa-name-block owner) pre)
                 (eql 0 (literal-step (nth counter (arc-arguments entry))))
                 (eql 1 (latch-stride index (nth slot (arc-arguments latch)))))
        (let ((source (x64-poll-location owner frame poll))
              (start (x64-poll-location index frame poll))
              (count (x64-poll-location (induction-bound iv) frame poll)))
          (when (and source start count)
            (list op source start count
                  (x64-slice-update-limit region (arc-to next)
                                          (copy-source (nth slot (arc-arguments latch)))
                                          predicates))))))))

(defun x64-check-loop-slice (c homes load store slice fail pass)
  (destructuring-bind (read source start count limit) slice
    (declare (ignore read))
    (encode-assigned-move c homes load store '(:reg 0) source)
    (egcl.abi::check-rax-tag c egcl.abi::+heap-tag+ fail)
    (egcl.abi::octets c #x83 #x78 (- 256 egcl.abi::+heap-tag+)
                      egcl.abi::+octet-vector-layout+ #x0f #x85)
    (egcl.abi::reference c 0 fail)
    ;; Keep both quantities tagged. Two nonnegative signed words
    ;; cannot wrap an unsigned addition. A signed overflow therefore
    ;; also fails the unsigned comparison with the array length.
    (loop for loc in (list start count) for first = t then nil do
      (encode-assigned-move c homes load store '(:reg 0) loc)
      (egcl.abi::octets c #xa8 1 #x0f #x85)
      (egcl.abi::reference c 0 fail)
      (egcl.abi::octets c #x48 #x85 #xc0 #x0f #x8c)
      (egcl.abi::reference c 0 fail)
      (if first (x64-rr c #x89 11 0) (x64-rr c #x01 11 0)))
    (when limit
      (x64-load-fixnum c 0 limit)
      (x64-rr c #x39 11 0)
      (egcl.abi::octets c #x0f #x87)
      (egcl.abi::reference c 0 fail))
    (encode-assigned-move c homes load store '(:reg 0) source)
    (egcl.abi::octets c #x4c #x39 #x58 (- 8 egcl.abi::+heap-tag+) #x0f #x83)
    (egcl.abi::reference c 0 pass)))

(defun x64-loop-vector-guard (machine schedule region placed &optional predicates)
  ;; A locally computed vector cannot be checked at function entry.
  ;; Require a unique fallthrough into LABEL, with only the backedge
  ;; jumping past the check. The following poll supplies its exact frame.
  (let* ((head (natural-loop-header region))
         (pre (natural-loop-preheader region))
         (last (car (last (bb-instructions pre))))
         (label (first (bb-instructions head))) (poll (second (bb-instructions head))))
    (when (and last poll (eq (instruction-op label) :label)
               (eq (instruction-op poll) :poll)
               (= 2 (length (bb-incoming head)))
               (eq :next (arc-kind (first (bb-outgoing pre))))
               (eq :jump (arc-kind (first (natural-loop-backedges region))))
               (not (gethash (instruction-id label) (move-schedule-after schedule)))
               (not (gethash (instruction-id poll) (move-schedule-before schedule)))
               (eql (instruction-id label)
                    (first (second (member (instruction-id last) placed :key #'first)))))
      (let* ((frame (gethash (resume-state-key (instruction-before poll))
                             (assignment-recipes (machine-function-assignment machine))))
             (ranges (machine-function-index-ranges machine))
             (iv (counted-induction region))
             (size 0) table source reads slice)
        (dolist (block (natural-loop-blocks region))
          (dolist (op (aref (machine-function-blocks machine) (bb-index block)))
            (when (and (null slice) (eq (machine-op-opcode op) :guard-aref)
                       (eql (machine-op-immediate op) egcl.abi::+octet-vector-layout+))
              (setf slice (x64-loop-slice region block op frame poll iv predicates)))
            (when (and (eq (machine-op-opcode op) :guard-aref)
                       (member (machine-op-immediate op) (list egcl.abi::+simple-vector-layout+
                                                               egcl.abi::+u16-vector-layout+))
                       (or (null reads) (eql (machine-op-immediate op) (machine-op-immediate (first reads)))))
              (let* ((args (machine-op-inputs op)) (owner (copy-source (first args)))
                     (loc (x64-poll-location owner frame poll)))
                (when (and loc (or (null table) (eq table owner))
                           (dominates-block-p (ssa-name-block owner) pre))
                  ;; Use each read's own SSA interval. The most demanding
                  ;; read owns the miss and stays first in the list.
                  (let* ((range (and ranges (second (gethash (machine-op-source op) ranges))))
                         (need (if (and (integer-fact-p range) (<= 0 (car range) (cdr range) #x3ffffffe))
                                   (1+ (cdr range))
                                   (vector-index-minimum (list region) block args nil owner))))
                    (when (and need (plusp need))
                      (if (> need size)
                          (progn (setf table owner source loc size need) (push op reads))
                          (push op (cdr reads))))))))))
        (when (or reads slice) (list (instruction-id label) reads frame source size slice))))))

(defun x64-xor-loop (machine region guard)
  ;; Match a byte recurrence on two unsigned halves. Interpret only
  ;; operations whose complete domain is covered by the slice guard,
  ;; the table guard and the helper's checks on the incoming state.
  (destructuring-bind (label reads frame table-loc size slice) guard
    (declare (ignore label))
    (unless (and slice (= size 512) (= (length reads) 2)
                 (eql (machine-op-immediate (first reads)) egcl.abi::+u16-vector-layout+))
      (return-from x64-xor-loop nil))
    (let* ((head (natural-loop-header region)) (block head)
           (poll (second (bb-instructions head)))
           (sources (frame-recipe-sources frame))
           (state (loop for (home) in sources collect (cons home home)))
           (sites (machine-function-sites machine))
           (iv (counted-induction region))
           hi lo index counter bound buffer table)
      (labels ((check (ok) (unless ok (return-from x64-xor-loop nil)))
               (value (home)
                 (or (cdr (assoc home state)) (return-from x64-xor-loop nil)))
               (bind (home expr)
                 (check expr)
                 (push (cons home expr) state))
               (loc (home) (second (assoc home sources))))
        (loop repeat (length (natural-loop-blocks region)) do
          (let ((path :next))
            (dolist (inst (bb-instructions block))
              (let* ((args (instruction-args inst)) (a (first args)) (b (second args))
                     (op (gethash (instruction-id inst) sites)))
                (case (instruction-op inst)
                  (:label)
                  (:poll (check (eq inst poll)))
                  (:jump (setf path :jump))
                  (:exit-ge
                   (check (eq inst (induction-test iv)))
                   (setf counter (value a) bound (value b)))
                  (:copy (bind a (value b)))
                  (:constant (bind a (case b (1 :one) (2 :two) (8 :eight) (255 :mask) (256 :scale))))
                  (:symbol (bind a :symbol))
                  (:fixnum-test
                   (let ((max (case (value b)
                                (:key 255) ((:even :odd) 511)
                                ((:upper :lower :new-hi :new-lo) 65535)
                                (:next-index (fifth slice)))))
                     (check (and max (eq (value (third args)) :symbol)
                                 (<= (fourth args) 0 max (fifth args))))
                     (bind a :true)))
                  (:branch-nil (check (eq (value a) :true)))
                  (:aref
                   (let ((owner (value b)) (sub (value (third args))))
                     (check counter)
                     (cond ((eq op (first slice))
                            (setf buffer owner index sub)
                            (bind a :byte))
                           ((member op reads)
                            (check (or (not table) (eql table owner)))
                            (setf table owner)
                            (bind a (case sub (:even :upper) (:odd :lower))))
                           (t (return-from x64-xor-loop nil)))))
                  (:logand
                   (check (and (not hi) (eq :mask (value (third args)))))
                   (if lo
                       (progn (setf hi (value b)) (bind a :hi-byte))
                       (progn (setf lo (value b)) (bind a :lo-byte))))
                  ((:logxor :add :integer-product :rational-product :ash-right)
                   (let ((x (value b)) (y (value (third args))))
                     (bind a
                           (case (instruction-op inst)
                             (:logxor (cond ((and (eq x :lo-byte) (eq y :byte)) :key)
                                            ((and (eq x :scaled) (eq y :lo-shift)) :shifted)
                                            ((and (eq x :shifted) (eq y :lower)) :new-lo)
                                            ((and (eq x :hi-shift) (eq y :upper)) :new-hi)))
                             (:add (and (eq y :one)
                                        (cond ((eq x :even) :odd)
                                              ((eql x index) :next-index)
                                              ((eql x counter) :next-counter))))
                             ((:integer-product :rational-product)
                              (cond ((and (eq x :key) (eq y :two)) :even)
                                    ((and (eq x :hi-byte) (eq y :scale)) :scaled)))
                             (:ash-right (and (eq y :eight)
                                              (cond ((eql x hi) :hi-shift)
                                                    ((eql x lo) :lo-shift))))))))
                  (otherwise (return-from x64-xor-loop nil)))))
            (let ((edge (find path (bb-outgoing block) :key #'arc-kind)))
              (check edge)
              (setf block (arc-to edge)))
            (when (eq block head) (return))
            (check (member block (natural-loop-blocks region)))))
        (let* ((changed (list hi lo index counter))
               (args (append changed (list bound buffer table)))
               (locs (mapcar #'loc args)))
          (check (and (eq block head) (every #'integerp args)
                      (= 7 (length (remove-duplicates args)))
                      (= 7 (length (remove-duplicates locs :test #'equal)))
                      (equal (mapcar #'value changed) '(:new-hi :new-lo :next-index :next-counter))
                      (equal (loc buffer) (second slice)) (equal (loc index) (third slice))
                      (equal (loc bound) (fourth slice)) (equal (loc table) table-loc)
                      (every (lambda (home) (x64-assigned-register (loc home))) changed)))
          (dolist (source sources)
            (let ((home (first source)))
              (check (or (member home changed) (eql (value home) home)))))
          ;; A second live copy could make the allocator omit a store.
          (loop for place being the hash-keys of
                    (gethash head (home-fact-entries machine (machine-function-assignment machine)))
                  using (hash-value name)
                for home = (ssa-name-variable name)
                do (check (or (not (member home changed)) (equal place (loc home)))))
          locs)))))

(defun x64-emit-xor-loop (c homes load store args)
  ;; Enter only from the guarded preheader. A rejection or a pending
  ;; interrupt falls through to the ordinary poll with all homes intact.
  (let ((again (gensym)) (scalar (gensym))
        (saved '(1 2 6 7 8 9 10)))
    (destructuring-bind (hi lo index counter &rest others) (mapcar #'x64-assigned-register args)
      (declare (ignore others))
      (egcl.abi::mark-label c again)
      (egcl.abi::octets c #x41 #x80 #xbf)
      (egcl.abi::little c egcl.abi::+exec-poll-requested+ 4)
      (egcl.abi::octets c 0 #x0f #x85)
      (egcl.abi::reference c 0 scalar)
      ;; Seven volatile registers and seven arguments keep RSP aligned.
      (dolist (reg saved)
        (when (> reg 7) (egcl.abi::octets c #x41))
        (egcl.abi::octets c (+ #x50 (mod reg 8))))
      (dolist (arg (reverse args))
        (encode-assigned-move c homes load store '(:reg 0) arg)
        (egcl.abi::octets c #x50))
      (egcl.abi::octets c #x4c #x89 #xff #xbe 8 0 0 0 #x48 #x89 #xe2 #xb9 7 0 0 0
                        #x41 #xff #x97)
      (egcl.abi::little c egcl.abi::+exec-install-code+ 4)
      (egcl.abi::octets c #x48 #x83 #xc4 56)
      (dolist (reg (reverse saved))
        (when (> reg 7) (egcl.abi::octets c #x41))
        (egcl.abi::octets c (+ #x58 (mod reg 8))))
      (egcl.abi::octets c #xa8 1 #x0f #x85)
      (egcl.abi::reference c 0 scalar)
      ;; RAX holds (progress << 33) | (high << 17) | (low << 1).
      (x64-rr c #x89 11 0)
      (egcl.abi::octets c #x49 #xc1 #xeb 32 #x49 #x83 #xe3 #xfe)
      (x64-rr c #x01 index 11)
      (x64-rr c #x01 counter 11)
      (x64-rr c #x89 11 0)
      (egcl.abi::octets c #x25 #xfe #xff 1 0)
      (x64-rr c #x89 lo 0)
      (egcl.abi::octets c #x49 #xc1 #xeb 16 #x41 #x81 #xe3 #xfe #xff 1 0)
      (x64-rr c #x89 hi 11)
      (egcl.abi::octets c #xe9)
      (egcl.abi::reference c 0 again)
      (egcl.abi::mark-label c scalar))))

(defun x64-scaled-word-reads (machine predicates reads placed)
  ;; A successful layout and length guard covers the original indices.
  ;; Carry the unscaled tagged value through its assigned copies and
  ;; apply the scale and byte displacement only at the load. Stop at
  ;; any operation that could observe the computed index or resume T1.
  (let ((by-id (make-hash-table)) (labels (make-hash-table))
        (plan (make-hash-table)) (live (machine-function-liveness machine)))
    (dolist (block (cfg-blocks (machine-function-cfg machine)))
      (when (= 1 (length (bb-incoming block)))
        (let ((first (first (bb-instructions block))))
          (when (and first (eq :label (instruction-op first)))
            (setf (gethash (instruction-id first) labels) t))))
      (dolist (op (aref (machine-function-blocks machine) (bb-index block)))
        (setf (gethash (instruction-id (machine-op-source op)) by-id) op)))
    (labels ((dead (name read)
               ;; A reused expression can remain live past its Core home.
               (let ((point (gethash read (live-plan-positions live)))
                     (inst (machine-op-source read)))
                 (and (or (not (member name (recovery-names (instruction-before inst))))
                          (member (ssa-name-variable name) (instruction-writes inst))
                          (not (mask-member-p (ssa-name-variable name) (instruction-live-after inst))))
                      (loop for segment in (live-interval-segments (gethash name (live-plan-by-name live)))
                            never (< (live-segment-start segment) (1+ point)
                                     (live-segment-end segment))))))
             (scan (tail)
               (let (addresses edits)
                 (loop repeat 32 for (id kind) in tail
                       for op = (gethash id by-id)
                       for code = (and op (machine-op-opcode op))
                       for args = (and op (machine-op-inputs op))
                       for dst = (and op (first (machine-op-outputs op)))
                       for imm = (and op (machine-op-immediate op))
                       for address = (cdr (assoc (first args) addresses)) do
                   (cond
                     ((and (member kind '(:integer-product :rational-product))
                           (eq code :leaf) (not address) dst (typep imm '(integer 1 3))
                           (not (eq :multiply (machine-op-interval-proof op))))
                      (push (list* dst imm 0) addresses)
                      (push (cons id :copy) edits))
                     ((null addresses) (return))
                     ((and (eq kind :copy) (eq code :copy))
                      (when address (push (cons dst address) addresses)))
                     ((and (eq code :add) address imm
                           (typep (+ (- 16 egcl.abi::+heap-tag+) imm (cdr address)) '(signed-byte 8)))
                      (push (list* dst (car address) (+ imm (cdr address))) addresses)
                      (push (cons id :copy) edits))
                     ((and (eq kind :aref) (not address)
                           (eql imm egcl.abi::+u16-vector-layout+) (member op reads))
                      (let ((index (cdr (assoc (second args) addresses))))
                        (when index
                          (push (cons id index) edits)
                          (when (loop for (name) in addresses always (dead name op))
                            (dolist (pair edits) (setf (gethash (car pair) plan) (cdr pair)))
                            (return)))))
                     ((member kind '(:constant :inline-keep)))
                     ((and (eq kind :label) (gethash id labels)))
                     ((and (member kind '(:symbol :fixnum-test :branch-nil))
                           predicates (eq :omit (gethash id predicates))))
                     (t (return)))))))
      (loop for tail on placed for (id kind) = (first tail)
            when (and (member kind '(:integer-product :rational-product))
                      (not (gethash id plan))) do (scan tail)))
    plan))

;;; Speculate on the interior of a flat vector scan. Interpret a trip
;;; from poll to poll symbolically. A leaf commits stores and advances
;;; two cursors. Every other outcome can run the existing scalar trip
;;; from its original state. No user code or safepoint may be skipped.
(defun scan-offset-p (x)
  (and (consp x) (eq (first x) :offset)))

(defun scan-base (x)
  (and (scan-offset-p x) (zerop (third x)) (second x)))

(defun scan-offset (x n)
  (let ((k (+ (third x) n)))
    (and (<= -8 k 8) (list :offset (second x) k))))

(defun scan-expr (x)
  (if (integerp x) x (fourth x)))

(defun scan-expression-fits-p (expr)
  ;; Cap both code expansion (including repeated uses of a subtree)
  ;; and the number of simultaneously live intermediates. The left
  ;; operand occupies one register while evaluating the right.
  (let ((budget 32))
    (labels ((fits (x n)
               (and (plusp n) (plusp (decf budget))
                    (or (integerp x) (member (car x) '(:char :byte :word))
                        (and (fits (second x) n)
                             (or (integerp (third x)) (fits (third x) (1- n))))))))
      (fits expr 4))))

(defun scan-number (lo hi expr)
  (when (<= -2147483648 lo hi 2147483647)
    (cond ((= lo hi) lo)
          ((scan-expression-fits-p expr) (list :number lo hi expr)))))

(defun scan-math (op x y)
  ;; Integer leaves are constants. Offsets are used only for indices,
  ;; loop limits and increments. Payload arithmetic fits signed dwords.
  (cond ((and (member op '(:add :sub)) (scan-offset-p x) (typep y '(integer -8 8)))
         (scan-offset x (if (eq op :sub) (- y) y)))
        ((and (eq op :add) (scan-offset-p y) (typep x '(integer -8 8)))
         (scan-offset y x))
        ((and (or (integerp x) (and (consp x) (eq (car x) :number)))
              (or (integerp y) (and (consp y) (eq (car y) :number))))
         (let* ((a (if (integerp x) x (second x))) (b (if (integerp x) x (third x)))
                (u (if (integerp y) y (second y))) (v (if (integerp y) y (third y)))
                (left (scan-expr x)) (right (scan-expr y)) (expr (list op left right)))
           (case op
             (:add (scan-number (+ a u) (+ b v) expr))
             (:sub (scan-number (- a v) (- b u) expr))
             (:integer-product
              (when (typep y '(integer 1 1048576))
                (scan-number (* a y) (* b y) expr)))
             (:ash-right
              (when (typep y '(integer 0 30))
                (scan-number (ash a (- y)) (ash b (- y)) expr)))
             (:logand
              (cond ((and (integerp x) (not (integerp y))) (scan-math op y x))
                    ((and (integerp y) (>= y 0))
                     (if (and (>= a 0) (<= b y) (zerop (logand y (1+ y))))
                         x (scan-number 0 y expr)))))
             ((:logior :logxor)
              (when (and (>= a 0) (>= u 0))
                ;; Adjacent high and low octets can use a single load.
                (if (and (eq op :logior) (consp left) (eq (car left) :integer-product)
                         (eql (third left) 256) (consp (second left)) (eq (caadr left) :byte)
                         (consp right) (eq (car right) :byte)
                         (= (second (second left)) (1+ (second right))))
                    (scan-number 0 65535 (list :word (second right)))
                    (scan-number 0 (1- (ash 1 (integer-length (max b v)))) expr)))))))))

(defun scan-interior (ops header homes count)
  ;; Offset expressions may refer to a live home only. The chosen trip
  ;; starts at least 16 positions before END, with eight free output
  ;; positions. Reject any path that needs a larger lookahead.
  (let ((labels (make-hash-table)) (env (make-array count :initial-element nil))
        (fuel 5000) (leaves 0) roles numeric)
    (loop for tail on ops when (eq (second (car tail)) :label)
          do (setf (gethash (third (car tail)) labels) tail))
    (labels
        ((role (key home)
           (let ((old (assoc key roles)))
             (cond (old (eql home (cdr old)))
                   ((and home (not (rassoc home roles)))
                    (push (cons key home) roles)))))
         (input (x)
           (when (scan-offset-p x)
             (pushnew (second x) numeric)
             (second x)))
         (limit-test (x y)
           ;; Infer the advancing index and its upper bound from
           ;; I >= END or END-k >= I. Subsequent tests must agree.
           (when (and (scan-offset-p x) (scan-offset-p y))
             (let ((i (input x)) (j (input y)))
               (when (/= i j)
                 (when (and (not (assoc :i roles)) (minusp (third x))) (role :i j))
                 (if (eql j (cdr (assoc :i roles)))
                     (and (role :end i) (> (- (third x) (third y)) -16) :above)
                     (and (role :i i) (or (role :end j) (role :mirror j))
                          (< (- (third x) (third y)) 16) :below))))))
         (finish (state writes)
           (let ((i (cdr (assoc :i roles))) di dj)
             (dolist (home homes)
               (let ((x (aref state home)))
                 (cond ((eql home (scan-base x)))
                       ((and (eq x :nil) (role :flag home)))
                       ((and (scan-offset-p x) (= home (second x)) (<= 1 (third x) 8))
                        (cond ((eql i home) (setf di (third x)))
                              ((role :j home) (setf dj (third x)))
                              (t (return-from finish nil))))
                       (t (return-from finish nil)))))
             (when (and di dj (assoc :src roles) (assoc :end roles) (< leaves 40))
               (incf leaves)
               (list :advance di dj (reverse writes)))))
         (split (test x cut left right state writes depth)
           ;; Refine every copy of X on both edges. An equality test can
           ;; refine only the matching edge to a contiguous interval.
           (let* ((other (copy-seq state)) (expr (scan-expr x))
                  (eqp (eq test :equal))
                  (lo (if eqp x (scan-number (second x) (1- cut) expr)))
                  (hi (if eqp cut (scan-number cut (third x) expr))))
             (dotimes (i (length state))
               (when (eq (aref state i) x)
                 (setf (aref state i) lo (aref other i) hi)))
             (let ((l (walk left state writes (1+ depth)))
                   (r (walk right other writes (1+ depth))))
               (if (equal l r) l (list test expr cut l r)))))
         (walk (pc state writes depth)
           (when (> depth 32) (return-from walk nil))
           (loop while (and pc (plusp (decf fuel))) do
             (let* ((row (pop pc)) (op (second row)) (dst (third row))
                    (a (fourth row)) (b (fifth row)) (k (sixth row)))
               (flet ((getv (n) (or (aref state n) (return-from walk nil)))
                      (put (v) (setf (aref state dst) (or v (return-from walk nil)))))
                 (case op
                   (:label (when (eq dst header) (return (finish state writes))))
                   (:jump (setf pc (gethash dst labels)))
                   (:copy (put (getv a)))
                   (:constant (put (and (typep a '(signed-byte 32)) a)))
                   (:nil (put :nil))
                   ;; Core represents NIL separately. Only truth is observable here.
                   (:symbol (put :true))
                   (:fixnum-test
                    (let ((x (getv a)) (truth (getv b)) (hi (seventh row)))
                      (unless (and (eq truth :true)
                                   (cond ((input x) (<= k -8 4294967304 hi))
                                         ((integerp x) (<= k x hi))
                                         ((and (consp x) (eq (car x) :number))
                                          (<= k (second x) (third x) hi))))
                        (return nil))
                      (put truth)))
                   (:branch-nil
                    (let ((x (getv dst)))
                      (cond ((or (eq x :nil) (role :flag (scan-base x)))
                             (setf pc (gethash a labels)))
                            ((eq x :true))
                            (t (return nil)))))
                   ((:add :sub :integer-product :logand :logior :logxor :ash-right)
                    (let ((x (getv a)) (y (getv b)))
                      (input x) (input y)
                      (put (scan-math op x y))))
                   ((:branch-real-ge :exit-ge :branch-eq)
                    (let* ((x (getv dst)) (y (getv a)) (target (gethash b labels))
                           (cmp (limit-test x y)) (eqp (eq op :branch-eq)))
                      (cond
                        ;; I and END are strictly separated in the interior.
                        (cmp (when (and (not eqp) (eq cmp :above)) (setf pc target)))
                        ((and (not eqp) (eql x 0) (role :maximum (scan-base y)))
                         (setf pc target))
                        ((and (integerp x) (integerp y))
                         (when (if eqp (= x y) (>= x y)) (setf pc target)))
                        (t
                         (when (integerp x)
                           (rotatef x y)
                           ;; C >= X is the complement of X >= C+1.
                           (unless eqp (incf y) (rotatef pc target)))
                         (unless (and (integerp y) (consp x) (eq (car x) :number))
                           (return nil))
                         (cond (eqp
                                (when (<= (second x) y (third x))
                                  (return (split :equal x y pc target state writes depth))))
                               ((< (third x) y))
                               ((>= (second x) y) (setf pc target))
                               (t (return (split :split x y pc target state writes depth))))))))
                   ((:schar :aref)
                    (let ((owner (scan-base (getv a))) (index (getv b)))
                      (unless (and (not writes) (role :src owner) (role :i (input index))
                                   (<= 0 (third index) 7) (role :read-kind op))
                        (return nil))
                      (put (if (eq op :schar) (list :char (third index))
                               (scan-number 0 255 (list :byte (third index)))))))
                   (:char-code
                    (let ((x (getv a)))
                      (unless (and (consp x) (eq (first x) :char)) (return nil))
                      (put (scan-number 0 1114111 x))))
                   (:code-char
                    (let ((x (getv a)))
                      (unless (or (and (integerp x) (<= 0 x #x10ffff) (not (<= #xd800 x #xdfff)))
                                  (and (consp x) (eq (car x) :number)
                                       (<= 0 (second x) (third x) #x7fffffff)))
                        (return nil))
                      (unless (or (integerp x)
                                  (and (<= (third x) #x10ffff)
                                       (or (< (third x) #xd800) (>= (second x) #xe000))))
                        (unless (eq (second (car pc)) :schar-store) (return nil))
                        (unless (and (eql (sixth (car pc)) dst) (not writes)) (return nil)))
                      (put (list :code x))))
                   ((:store :schar-store)
                    (let ((owner (scan-base (getv a))) (index (getv b)) (x (getv k)))
                      (unless (and (< (length writes) 8) (role :dst owner) (role :j (input index))
                                   (<= 0 (third index) 7) (role :write-kind op)
                                   (if (eq op :store)
                                       (or (and (integerp x) (<= 0 x 255))
                                           (and (consp x) (eq (car x) :number)
                                                (<= 0 (second x) (third x) 255)))
                                       (and (null writes) (consp x) (eq (car x) :code))))
                        (return nil))
                      (push (list (third index) (if (eq op :store) x (second x))) writes)
                      (setf (aref state dst) nil)))
                   (otherwise (return nil))))))))
      (let ((start (gethash header labels)))
        (dolist (h homes) (setf (aref env h) (list :offset h 0)))
        (let ((tree (walk (cddr start) env nil 0)))
          (when (and tree (plusp leaves)
                     (every (lambda (h) (member (car (rassoc h roles)) '(:i :end :mirror :j))) numeric))
            (list tree roles)))))))

(defun x64-scan-loop (machine schedule region)
  (let* ((head (natural-loop-header region)) (instructions (bb-instructions head))
         (poll (second instructions)) (plan (machine-function-assignment machine))
         (core (cfg-core (machine-function-cfg machine))) (ops (core-function-operations core)))
    (when (and poll (eq (instruction-op (first instructions)) :label)
               (eq (instruction-op poll) :poll)
               (not (gethash (instruction-id poll) (move-schedule-before schedule)))
               (or (find :aref ops :key #'second) (find :schar ops :key #'second)))
      (let* ((frame (gethash (resume-state-key (instruction-before poll)) (assignment-recipes plan)))
             (sources (and frame (frame-recipe-sources frame)))
             (start (member (instruction-id poll) ops :key #'first))
             (header (first (instruction-args (first instructions))))
             (trace (and sources (eq (second (car start)) :poll)
                         (eq start (cdr (member (instruction-id (first instructions)) ops :key #'first)))
                         (scan-interior ops header (mapcar #'first sources) (core-function-homes core)))))
        (when trace
          (let* ((roles (second trace)) (changed (list (cdr (assoc :i roles)) (cdr (assoc :j roles))))
                 (regs (loop for (key . home) in roles
                             collect (cons key (if (integerp home)
                                                   (x64-assigned-register (second (assoc home sources)))
                                                   home)))))
            ;; The recipe must be the only live copy of each cursor.
            (when (and (every #'cdr regs)
                       (loop for h in changed for loc = (second (assoc h sources))
                             always (= 1 (count loc sources :key #'second :test #'equal)))
                       (loop for loc being the hash-keys of (gethash head (home-fact-entries machine plan))
                             using (hash-value name) for home = (ssa-name-variable name)
                             always (or (not (member home changed))
                                        (equal loc (second (assoc home sources))))))
              (list (instruction-id poll) (gensym) :scan (list (first trace) regs)))))))))

(defun x64-scan-access (c kind r owner index offset)
  ;; All displacements fit disp8, including the header and heap tag.
  (let ((wide (member kind '(:char :schar-store))))
    (egcl.abi::octets c (+ #x40 (if (> r 7) 4 0) (if (> index 7) 2 0) (if (> owner 7) 1 0)))
    (ecase kind
      (:byte (egcl.abi::octets c #x0f #xb6))
      (:word (egcl.abi::octets c #x0f #xb7))
      (:char (egcl.abi::octets c #x8b))
      (:store (egcl.abi::octets c #x88))
      (:schar-store (egcl.abi::octets c #x89)))
    (egcl.abi::octets c (+ #x44 (* 8 (mod r 8)))
                      (+ (if wide #x80 0) (* 8 (mod index 8)) (mod owner 8))
                      (+ (- 16 egcl.abi::+heap-tag+) (* (if wide 4 1) offset)))))

(defun x64-scan-value (c x src i temps &optional current)
  (let ((r (first temps)))
    (cond ((equal x current))
          ((integerp x)
           (egcl.abi::octets c (if (> r 7) #x49 #x48) #xc7 (+ #xc0 (mod r 8)))
           (egcl.abi::little c x 4))
          ((member (car x) '(:byte :word :char))
           (x64-scan-access c (car x) r src i (second x)))
          (t
           (destructuring-bind (op a b) x
             (when (and (integerp a) (member op '(:logior :logxor :add))) (rotatef a b))
             (x64-scan-value c a src i temps current)
             (cond ((eq op :integer-product) (x64-multiply-immediate c r r b))
                   ((eq op :ash-right)
                    (egcl.abi::octets c (if (> r 7) #x49 #x48) #xc1 (+ #xf8 (mod r 8)) b))
                   ((integerp b) (x64-arithmetic-immediate c op r b))
                   (t
                    (x64-scan-value c b src i (rest temps))
                    (x64-rr c (ecase op (:add #x01) (:sub #x29) (:logior #x09) (:logxor #x31))
                            r (second temps)))))))))

(defun x64-emit-scan (c again trace)
  (destructuring-bind (tree regs) trace
    (let* ((scalar (gensym)) (repeat (gensym)) (done (gensym))
           (src (cdr (assoc :src regs))) (dst (cdr (assoc :dst regs)))
           (i (cdr (assoc :i regs))) (j (cdr (assoc :j regs))) (end (cdr (assoc :end regs)))
           (kind (cdr (assoc :write-kind regs)))
           (saved (subseq (remove-if (lambda (r) (member r (list src dst i j)))
                                     (register-bank :x64)) 0 4))
           (bound (first saved)) (temps (cons 0 (rest saved))))
      (labels ((jump (label &optional cc)
                 (if cc (egcl.abi::octets c #x0f cc) (egcl.abi::octets c #xe9))
                 (egcl.abi::reference c 0 label))
               (untag (r)
                 (egcl.abi::octets c (if (> r 7) #x49 #x48) #xd1 (+ #xe8 (mod r 8))))
               (poll (label)
                 (egcl.abi::octets c #x41 #x80 #xbf)
                 (egcl.abi::little c egcl.abi::+exec-poll-requested+ 4)
                 (egcl.abi::octets c 0)
                 (jump label #x85))
               (owner (r layout)
                 (x64-rr c #x89 0 r)
                 (egcl.abi::check-rax-tag c egcl.abi::+heap-tag+ scalar)
                 (if (eq layout :schar-store)
                     (egcl.abi::check-writable-string c scalar)
                     (progn
                       (egcl.abi::octets c #x83 #x78 (- 256 egcl.abi::+heap-tag+)
                                         (if (eq layout :schar) egcl.abi::+string-layout+
                                             egcl.abi::+octet-vector-layout+))
                       (jump scalar #x85))))
               (emit-path (node &optional current)
                 (case (car node)
                   ((nil) (jump done))
                   ((:equal :split)
                    (let ((other (gensym)))
                      (x64-scan-value c (second node) src i temps current)
                      (x64-arithmetic-immediate c :cmp 0 (third node))
                      (jump other (if (eq (first node) :equal) #x84 #x8d))
                      (emit-path (fourth node) (second node))
                      (egcl.abi::mark-label c other)
                      (emit-path (fifth node) (second node))))
                   (:advance
                    (loop for (offset x) in (fourth node) do
                      (x64-scan-value c (scan-expr x) src i temps current)
                      (setf current (scan-expr x))
                      (when (and (eq kind :schar-store) (consp x))
                        (when (> (third x) #x10ffff)
                          (x64-arithmetic-immediate c :cmp 0 #x10ffff)
                          (jump done #x87))
                        (when (and (>= (third x) #xd800) (< (second x) #xe000))
                          (x64-rr c #x89 (second temps) 0)
                          (x64-arithmetic-immediate c :sub (second temps) #xd800)
                          (x64-arithmetic-immediate c :cmp (second temps) #x800)
                          (jump done #x82)))
                      (x64-scan-access c kind 0 dst j offset))
                    (x64-arithmetic-immediate c :add i (second node))
                    (x64-arithmetic-immediate c :add j (third node))
                    (jump repeat)))))
        (let ((flag (cdr (assoc :flag regs))) (max (cdr (assoc :maximum regs)))
              (mirror (cdr (assoc :mirror regs))))
          (when flag
            (x64-rr c #x89 0 flag)
            (egcl.abi::octets c #x49 #x3b #x47 egcl.abi::+exec-nil+)
            (jump scalar #x85))
          (when max
            (x64-test-fixnum c max) (jump scalar #x85)
            (x64-arithmetic-immediate c :cmp max 0) (jump scalar #x8f))
          (when mirror (x64-rr c #x39 end mirror) (jump scalar #x85)))
        (dolist (r (list i j end))
          (x64-rr c #x89 0 r)
          (egcl.abi::emit-fixnum-guard c 0 #x3fffffff scalar))
        (owner src (cdr (assoc :read-kind regs)))
        (x64-field-operand c #x3b end src (- 8 egcl.abi::+heap-tag+))
        (jump scalar #x87)
        (when dst (owner dst kind) (x64-rr c #x39 src dst) (jump scalar #x84))
        ;; No safepoints until the borrowed registers and both tagged
        ;; cursors have been restored. Keep the source limit in R11.
        (x64-rr c #x89 11 end)
        (dolist (r saved)
          (when (> r 7) (egcl.abi::octets c #x41))
          (egcl.abi::octets c (+ #x50 (mod r 8))))
        (untag i) (untag j) (untag 11)
        (x64-arithmetic-immediate c :sub 11 16)
        (when dst
          (x64-field-operand c #x8b bound dst (- 8 egcl.abi::+heap-tag+))
          (untag bound)
          (x64-arithmetic-immediate c :sub bound 8))
        (egcl.abi::mark-label c repeat)
        (poll done)
        (x64-rr c #x39 i 11) (jump done #x8f)
        (if dst (x64-rr c #x39 j bound) (x64-arithmetic-immediate c :cmp j #x7fffffff))
        (jump done #x8f)
        (emit-path tree)
        (egcl.abi::mark-label c done)
        (x64-rr c #x01 i i) (x64-rr c #x01 j j)
        (dolist (r (reverse saved))
          (when (> r 7) (egcl.abi::octets c #x41))
          (egcl.abi::octets c (+ #x58 (mod r 8))))
        (poll again)
        (egcl.abi::mark-label c scalar)))))

(defun x64-copy-iteration (machine region homes first-p)
  ;; Trace one successful trip from poll to poll. A home number denotes
  ;; its value on entry, even if a temporary later reuses the same slot.
  ;; LOOP delays the second index increment until the next iteration.
  (let* ((head (natural-loop-header region)) (block head)
         (state (loop for home in homes collect (cons home home)))
         (sites (machine-function-sites machine))
         flag limits read write)
    (labels ((check (ok) (unless ok (return-from x64-copy-iteration nil)))
             (value (home)
               (or (cdr (assoc home state)) (return-from x64-copy-iteration nil)))
             (bind (home expr) (push (cons home expr) state)))
      (loop repeat (length (natural-loop-blocks region)) do
        (let ((path :next))
          (dolist (inst (bb-instructions block))
            (let* ((args (instruction-args inst)) (a (first args)) (b (second args))
                   (op (gethash (instruction-id inst) sites)))
              (case (instruction-op inst)
                (:label)
                (:poll (check (eq inst (second (bb-instructions head)))))
                (:jump (setf path :jump))
                (:branch-nil
                 (check (not flag))
                 (setf flag (value a) path (if first-p :next :nil)))
                ((:branch-real-ge :exit-ge)
                 (push (cons (value a) (value b)) limits))
                (:copy (bind a (value b)))
                (:constant (check (eql b 1)) (bind a :one))
                (:nil (bind a :nil))
                (:add
                 (check (and (integerp (value b)) (eq (value (third args)) :one)))
                 (bind a (list :next (value b))))
                (:aref
                 (check (and (not read) op (eq (machine-op-opcode op) :guard-aref)
                             (eql (machine-op-immediate op) egcl.abi::+octet-vector-layout+)))
                 (setf read (list (value b) (value (third args))))
                 (bind a :byte))
                (:store
                 (check (and (not write) op (eq (machine-op-opcode op) :guard-octet-store)
                             (eq :byte (value (fourth args)))))
                 (setf write (list (value b) (value (third args))))
                 (bind a :byte))
                (otherwise (return-from x64-copy-iteration nil)))))
          (let ((edge (find path (bb-outgoing block) :key #'arc-kind)))
            (check edge)
            (setf block (arc-to edge)))
          (when (eq block head) (return))
          (check (member block (natural-loop-blocks region)))))
      (check (and (eq block head) read write (= 2 (length limits))))
      (let* ((i (second write)) (index (second read))
             (j (if first-p index (and (consp index) (second index))))
             (args (list (first read) j (cdr (assoc index limits :test #'equal))
                         (first write) i (cdr (assoc i limits)) flag)))
        ;; Account for every potentially trapping addition, including
        ;; intermediate values that do not survive the backedge.
        (check (and (every #'integerp args)
                    (= 7 (length (remove-duplicates args)))
                    (equal index (if first-p j (list :next j)))
                    (equal (value i) (list :next i))
                    (equal (value j) index)
                    (eq (value flag) :nil)))
        (loop for (home . expr) in state when (consp expr) do
          (check (or (equal expr (list :next i))
                     (and (not first-p) (equal expr index)))))
        (dolist (home homes)
          (unless (member home (list i j flag)) (check (eql home (value home)))))
        args))))

(defun x64-copy-loop (machine schedule region)
  (let* ((head (natural-loop-header region)) (ops (bb-instructions head))
         (poll (second ops)) (plan (machine-function-assignment machine)))
    (when (and (= (length ops) 2) (eq (instruction-op (first ops)) :label)
               (eq (instruction-op poll) :poll)
               (not (gethash (instruction-id poll) (move-schedule-before schedule))))
      (let* ((frame (gethash (resume-state-key (instruction-before poll))
                             (assignment-recipes plan)))
             (sources (frame-recipe-sources frame)) (homes (mapcar #'first sources))
             (args (and (>= (length homes) 7)
                        (x64-copy-iteration machine region homes t))))
        (when (and args (equal args (x64-copy-iteration machine region homes nil)))
          (let* ((regs (loop for home in args
                             collect (x64-assigned-register (second (assoc home sources)))))
                 (facts (aref (machine-function-fixnum-entries machine) (bb-index head)))
                 (known (mapcar #'ssa-name-variable facts))
                 (changed (list (second args) (fifth args) (seventh args))))
            ;; Re-enter the original poll in precisely the same allocation.
            ;; Reject extra copies that an elided home store could rely on.
            (when (and (every #'integerp regs) (= 7 (length (remove-duplicates regs)))
                       (every (lambda (home) (member home known))
                              (list (second args) (third args) (fifth args) (sixth args)))
                       (loop for loc being the hash-keys of (gethash head (home-fact-entries machine plan))
                             using (hash-value name)
                             for home = (ssa-name-variable name)
                             always (or (not (member home changed))
                                        (equal loc (second (assoc home sources))))))
              (list (instruction-id poll) (gensym) regs))))))))

(defun x64-emit-copy-loop (c again regs)
  ;; Skip the scalar body only for two exact flat arrays and complete,
  ;; nonempty ranges. Preserve forward reads when the ranges overlap.
  (destructuring-bind (src j end-j dst i end-i flag) regs
    (let ((scalar (gensym)) (repeat (gensym)) (done (gensym)))
      (flet ((reject (cc)
               (egcl.abi::octets c #x0f cc)
               (egcl.abi::reference c 0 scalar))
             (untag (r)
               (egcl.abi::octets c (if (> r 7) #x49 #x48) #xd1 (+ #xe8 (mod r 8))))
             (access (opcode owner index)
               (egcl.abi::octets c (+ #x40 (if (> index 7) 2 0) (if (> owner 7) 1 0))
                                 opcode #x44 (+ (* 8 (mod index 8)) (mod owner 8))
                                 (- 16 egcl.abi::+heap-tag+))))
        (x64-rr c #x89 0 flag)
        (egcl.abi::octets c #x49 #x3b #x47 egcl.abi::+exec-nil+)
        (reject #x84)
        (loop for owner in (list src dst) for index in (list j i) for end in (list end-j end-i) do
          (x64-rr c #x89 0 owner)
          (egcl.abi::check-rax-tag c egcl.abi::+heap-tag+ scalar)
          (egcl.abi::octets c #x83 #x78 (- 256 egcl.abi::+heap-tag+) egcl.abi::+octet-vector-layout+)
          (reject #x85)
          ;; Unsigned index < end <= length excludes negative fixnums.
          (x64-rr c #x39 index end)
          (reject #x83)
          (egcl.abi::octets c (if (> end 7) #x4c #x48) #x3b (+ #x40 (* 8 (mod end 8)))
                            (- 8 egcl.abi::+heap-tag+))
          (reject #x87))
        ;; The destination limit must stop the loop first or at a tie.
        (x64-rr c #x89 0 end-j)
        (x64-rr c #x29 0 j)
        (x64-rr c #x89 11 end-i)
        (x64-rr c #x29 11 i)
        (x64-rr c #x39 0 11)
        (reject #x82)
        (x64-rr c #x89 11 end-i)
        (untag 11) (untag i) (untag j)
        (egcl.abi::mark-label c repeat)
        (access #x8a src j)
        (access #x88 dst i)
        (x64-arithmetic-immediate c :add j 1)
        (x64-arithmetic-immediate c :add i 1)
        (x64-rr c #x39 i 11)
        (egcl.abi::octets c #x74)
        (egcl.abi::reference-short c done)
        (egcl.abi::octets c #x41 #x80 #xbf)
        (egcl.abi::little c egcl.abi::+exec-poll-requested+ 4)
        (egcl.abi::octets c 0 #x74)
        (egcl.abi::reference-short c repeat)
        (egcl.abi::mark-label c done)
        ;; No interior pointer or raw integer reaches the collector.
        ;; At the poll J is still the index of the last byte read.
        (x64-rr c #x01 i i)
        (x64-rr c #x01 j j)
        (x64-arithmetic-immediate c :sub j 2)
        (egcl.abi::octets c (if (> flag 7) #x4d #x49) #x8b (+ #x47 (* 8 (mod flag 8)))
                          egcl.abi::+exec-nil+ #xe9)
        (egcl.abi::reference c 0 again)
        (egcl.abi::mark-label c scalar)))))

(defun x64-vector-pair (machine schedule predicates inverted start)
  ;; The rotated jump enters the original poll. Fall through from the
  ;; extra iteration to the scalar one only when skipping that poll and
  ;; comparison requires no moves. Keep every error edge in source order.
  (let ((sites (machine-function-sites machine)) (step (gethash (caar start) inverted))
        (head (third (car start))) (tail (cdr start)) body read arithmetic undo checked update)
    (labels ((check (ok) (unless ok (return-from x64-vector-pair nil)))
             (stationary (id)
               (check (not (or (gethash id (move-schedule-before schedule))
                               (gethash id (move-schedule-after schedule)))))))
      (check step)
      ;; Limit code growth. Only arithmetic can share a slow path.
      (loop repeat 24 for (id kind dst src) = (first tail)
            for op = (gethash id sites)
            for guard = (and predicates (gethash id predicates)) do
        (stationary id)
        (when (and (eq kind :label) (eq dst head)) (return))
        (cond (op
               (when (eq (machine-op-opcode op) :vector-read)
                 (check (and (not read) (machine-op-in-bounds op) (machine-op-outputs op)))
                 (setf read op))
               (when (member (machine-op-opcode op) '(:add :sub))
                 (check (not update))
                 (setf update (machine-op-source op)))
               (when (member (machine-op-opcode op) '(:guard-add :guard-sub))
                 ;; A speculative miss restores this iteration's operands
                 ;; and index before resuming T1 at the arithmetic site.
                 (check (and read (not arithmetic)))
                 (setf arithmetic id checked t))
               (check (member (machine-op-opcode op)
                              '(:vector-read :copy :literal :add :sub :guard-add :guard-sub)))
               (push (list :selected op) body))
              ((eq guard :omit))
              ((eq kind :branch-nil)
               (cond ((eq (first guard) :overflow)
                      (check (and arithmetic (eql (second guard) arithmetic)))
                      (setf checked t))
                     (t (check (and guard (integerp (second guard))))
                        (push (list :check guard src) body))))
              ((member kind '(:add :sub))
               ;; Both iterations share the original overflow stub. It
               ;; undoes the destructive operation with the untouched RHS.
               (let* ((leaf (gethash id (move-schedule-leaves schedule)))
                      (args (and leaf (assigned-leaf-inputs leaf)))
                      (a (x64-assigned-register (first args)))
                      (b (x64-assigned-register (second args))))
                 (check (and read (not arithmetic) a b (/= a b)
                             (equal (first args) (assigned-leaf-output leaf))
                             (= 3 (assigned-leaf-fixnum-mask leaf))))
                 (setf arithmetic id undo (gensym))
                 (push (list kind a b) body)))
              (t (check (member kind '(:inline-keep :label)))))
        (pop tail))
      (let* ((poll (second tail)) (exit (third tail)) (id (first exit))
             (cmp (gethash id (move-schedule-comparisons schedule)))
             (index (and read (copy-source (second (machine-op-inputs read)))))
             (region (and index (find (ssa-name-block index) (machine-function-regions machine)
                                      :key #'natural-loop-header)))
             (iv (and region (counted-induction region))))
        (check (and checked iv (eq update (induction-update iv))
                    (eq (second (first tail)) :label)
                    (eq (third (first tail)) head)
                    (eq (second poll) :poll) (eq (second exit) :exit-ge)
                    (eq (gethash id inverted) step)
                    (eq index (induction-counter iv)) (= 1 (induction-stride iv))
                    (eql id (instruction-id (induction-test iv)))
                    cmp (= (assigned-comparison-fixnum-mask cmp) 3)
                    (x64-assigned-register (assigned-comparison-left cmp))
                    (x64-assigned-register (assigned-comparison-right cmp))))
        (stationary (caar tail))
        (stationary (first poll))
        (stationary id)
        (let ((scalar (gensym)))
          (setf (gethash id inverted) scalar)
          (list id step scalar arithmetic undo (nreverse body)))))))

(defun x64-vector-pairs (machine schedule predicates inverted ops)
  (let ((pairs (make-hash-table)))
    (loop for tail on ops for id = (caar tail)
          when (and (eq (second (car tail)) :jump) (gethash id inverted)) do
      (let ((pair (x64-vector-pair machine schedule predicates inverted tail)))
        (when pair
          (destructuring-bind (exit step scalar arithmetic undo body) pair
            (setf (gethash id pairs) (list scalar undo body)
                  (gethash exit pairs) step
                  (gethash arithmetic pairs) undo)))))
    pairs))

(defun x64-add-sub (c kind a b)
  (if (consp b)
      (x64-arithmetic-immediate c kind a (ash (second b) 1))
      (x64-rr c (if (eq kind :add) #x01 #x29) a b)))

(defun x64-checked-arithmetic (c kind a b overflow)
  (x64-add-sub c kind a b)
  (egcl.abi::octets c #x0f #x80)
  (egcl.abi::reference c 0 overflow))

(defun x64-group-distances (ops schedule)
  ;; The distance check has no other entry. Keep I-N in scratch RAX
  ;; across the signed exit branch only when no edge moves intervene.
  (let ((shared (make-hash-table))
        (tests (move-schedule-comparisons schedule)))
    (loop for (exit group) on ops
          when (and (eq (second exit) :exit-ge)
                    (member (second group) '(:short-group :full-group))
                    (eql (third exit) (third group))
                    (eql (fourth exit) (fourth group))
                    (gethash (first exit) tests) (gethash (first group) tests)
                    (not (gethash (first exit) (move-schedule-after schedule)))
                    (not (gethash (first group) (move-schedule-before schedule))))
            do (setf (gethash (first exit) shared) :subtract
                     (gethash (first group) shared) :reuse))
    shared))

(defun assigned-frame-words (homes plan borrow-aggregate)
  (let ((total (+ homes (assignment-spill-count plan))))
    ;; A collecting call needs two aligned, initialized tagged slots
    ;; below every spill. Inline guards already disable sparse maps.
    (let ((size (when (consp (cdr borrow-aggregate))
                  (case (second borrow-aggregate)
                    (:rooted-cons 2)
                    (:capture 4)))))
      (if size (+ total (mod total 2) size) total))))

(defvar *direct-plain-calls* t
  "Encode plain named calls in the optimizing tier, not the shared template.")

(defun plain-call-sites (machine excluded)
  ;; Sites plus named calls (including self calls) and INVOKEs, with stack
  ;; arguments. Reader guards, borrowed aggregates and resident reads keep the
  ;; template's call paths, as do saved-packet calls.
  (let ((sites (machine-function-sites machine)))
    (if (or excluded (not *direct-plain-calls*) egcl.abi::*profile-t1*)
        sites
        (let ((copy (make-hash-table)))
          (maphash (lambda (k v) (setf (gethash k copy) v)) sites)
          (loop for ops across (machine-function-blocks machine) do
            (dolist (op ops)
              (let ((inst (machine-op-source op)))
                (when (and (eq (machine-op-opcode op) :call)
                           (member (instruction-op inst) '(:call :invoke :forward-call))
                           (<= (length (transfer-inputs (instruction-op inst) (machine-op-inputs op)))
                               egcl.abi::+stack-argument-limit+))
                  (setf (gethash (instruction-id inst) copy) op)))))
          copy))))

(defun emit-assigned-x64 (machine &key (layout (x64-entry-layout machine)) force-exit self-sites
                                    return-barriers inline-encoder inline-poll inline-roots osr-entries borrow-aggregate stack-rest-site recovery helper-backoff reader-guard reader-layouts reader-sizes reader-sites)
  (assert (eq :x64 (machine-function-target machine)))
  (assert (<= (count-if #'identity (list force-exit return-barriers inline-encoder)) 1))
  (let* ((cfg (machine-function-cfg machine)) (core (cfg-core cfg))
         (homes (core-function-homes core))
         (plan (verify-assignment machine (machine-function-assignment machine)))
         ;; Homes and spills share one frame. Decline a body that cannot
         ;; fit, as other unsupported T2 jobs do; T1 stays installed.
         (frame-words (let ((words (assigned-frame-words homes plan borrow-aggregate)))
                        (when (> words egcl.abi::+home-limit+)
                          (error 't2-decline :name (core-function-name core) :site words
                                             :operation :frame-limit))
                        words))
         ;; Forced Before exits consume the split locations, before any
         ;; edge moves. Keep profiled backedges in their original form too.
         (schedule (schedule-assignment machine :inline-jumps
                                        (not (or force-exit egcl.abi::*profile-t1*))))
         (copy-loop (unless (or force-exit inline-encoder return-barriers osr-entries
                                (machine-function-osr-headers machine) (cfg-origins cfg)
                                egcl.abi::*profile-t1*)
                      (loop for region in (machine-function-regions machine)
                            thereis (or (x64-copy-loop machine schedule region)
                                        (and helper-backoff (not recovery)
                                             (x64-scan-loop machine schedule region))))))
         (loop-vector nil) (xor-loop nil) (scaled-reads nil)
         (register-call nil)
         (pending-reader nil)
         (access-proofs (unless (or osr-entries force-exit inline-encoder (cfg-origins cfg))
                          (x64-access-proofs machine schedule)))
         (immediate-branches (unless (or force-exit (cfg-origins cfg))
                                (x64-immediate-branches machine schedule)))
         (predicate-branches (unless (or force-exit (cfg-origins cfg))
                               (x64-predicate-branches cfg schedule)))
         (character-codes (unless (or force-exit osr-entries inline-encoder (cfg-origins cfg))
                            (x64-character-codes cfg schedule)))
         (scalar-stores (unless (or force-exit osr-entries inline-encoder (cfg-origins cfg))
                          (x64-scalar-stores machine schedule)))
         (numeric-stubs nil) (compare-stubs nil) (special-stubs nil) (aref-stubs nil) (guard-stubs nil) (string-stubs nil) (store-stubs nil) (pairs nil) (retries nil)
         (checks (machine-function-entry-checks machine))
         (fused-entry nil)
         ;; An unsampled fixnum miss can use the same cold T1 frame
         ;; reconstruction as a reader guard. Keep the ordinary call
         ;; result registers and sparse root maps on the success path.
         (fixnum-entry (and checks helper-backoff (not reader-layouts)
                            (not (or inline-encoder return-barriers egcl.abi::*profile-t1*
                                     (core-function-minimum core) (core-function-rest-p core)))
                            (<= (core-function-arity core) 6)
                            (not (eq :environment (second (first (core-function-operations core)))))
                            (every (lambda (check) (null (cdr check))) checks)))
         (entry-exit (and (or reader-layouts fixnum-entry) (gensym)))
         (exits (make-hash-table))
         (recipe (when force-exit
                   (or (gethash force-exit (assignment-recipes plan))
                       (error "Unknown assigned exit ~S" force-exit))))
         ;; Core can keep operations after an unconditional transfer, such
         ;; as a RETURN-SAVED behind a plain RETURN. They have no SSA block
         ;; and nothing reaches them, so ordinary bodies do not emit them.
         (reachable (unless (or force-exit osr-entries recovery inline-encoder (cfg-origins cfg)
                                egcl.abi::*profile-t1*)
                      (let ((ids (make-hash-table)))
                        (dolist (b (cfg-blocks cfg) ids)
                          (dolist (inst (bb-instructions b))
                            (setf (gethash (instruction-id inst) ids) t))))))
         (ops (let ((kept (if reachable
                              (remove-if-not (lambda (form) (gethash (first form) reachable))
                                             (core-function-operations core))
                              (core-function-operations core))))
                ;; The emitter requires a terminating final operation.
                (unless (member (second (car (last kept)))
                                '(:return :return-saved :forward-call :numeric-failure))
                  (setf kept (core-function-operations core)))
                (loop for form in kept
                      for target = (gethash (first form) (move-schedule-targets schedule))
                      collect (if target (retarget-branch form target) form))))
         (distances (and (cfg-origins cfg)
                         (not (or force-exit return-barriers osr-entries egcl.abi::*profile-t1*))
                         (x64-group-distances ops schedule)))
         ;; Forced exits still materialize every original recovery home.
         (bases (and checks *direct-operands* (not (or force-exit osr-entries (cfg-origins cfg)))
                     (x64-vector-forwards machine schedule ops)))
         (direct (and self-sites (not (or force-exit return-barriers inline-encoder osr-entries
                                          (cfg-origins cfg) (core-function-minimum core)
                                          egcl.abi::*profile-t1*))))
         (candidates (and direct (make-hash-table)))
         (forwards (and direct (x64-call-forwards machine schedule ops self-sites candidates)))
         (offsets (when (and forwards *argument-offsets*)
                    (x64-argument-offsets machine schedule ops candidates)))
         ;; The result arrives after the call's GC point. Its destination
         ;; depends on the verified edge moves, not the width of the root map.
         (normal-calls (not (or (and checks (not fixnum-entry)) force-exit return-barriers inline-encoder osr-entries
                                (cfg-origins cfg) (core-function-rest-p core) egcl.abi::*profile-t1*)))
         (return-roots (or inline-roots
                           (when normal-calls
                             (x64-return-roots machine ops (+ homes (assignment-spill-count plan)) forwards))))
         (prefixes (and return-roots (x64-call-prefixes machine schedule ops return-roots self-sites)))
         ;; A rest list only changes the root map. Handing the primary
         ;; result to its register still needs every recovery home intact.
         (free-results (loop for fixed being the hash-values of (assignment-fixed plan)
                             thereis (eq :reg (first (first (fixed-transfer-result fixed))))))
         (result-registers (cond ((and *register-call-results*
                                       (not (or checks force-exit return-barriers inline-encoder osr-entries
                                                (cfg-origins cfg) egcl.abi::*profile-t1*)))
                                  (x64-result-registers plan schedule))
                                 ;; Only the result-register path publishes a
                                 ;; call result straight into a register.
                                 (free-results
                                  (error 't2-decline :name (core-function-name core) :site 0
                                                     :operation :free-call-result))))
         (reader-transfers
           (and reader-guard reader-sites return-roots result-registers prefixes
                (x64-reader-transfers machine ops schedule reader-sites return-roots
                                      result-registers prefixes))))
    (when (or checks (cfg-origins cfg))
      (assert (not (or osr-entries force-exit))))
    ;; Inline misses reconstruct logical frames directly for each copy.
    (when (and (cfg-origins cfg) (not inline-encoder))
      (maphash (lambda (id op)
                 (let ((source (gethash id (cfg-origins cfg))))
                   (when (and source (guarded-operation-p op))
                     (setf (gethash source exits) (gensym)))))
               (machine-function-sites machine)))
    (when (and recipe (eq (fourth force-exit) :before)
               (not (gethash (third force-exit) (machine-function-sites machine))))
      (error "Pre-commit exit needs selected arithmetic"))
    (labels ((self-dispatch (c id slot transfer prefix)
             (when (and (member id self-sites) (= (1+ slot) (cfg-definition cfg)))
               (let* ((key (list (cfg-definition cfg) (cfg-revision cfg) id :before))
                      ;; Arguments left in registers are in argument
                      ;; registers once staged.
                      (state (x64-staged-call-recipe
                              (gethash key (assignment-recipes plan))
                              (nthcdr 4 (find id ops :key #'first)))))
                 ;; Argument staging can overwrite other registers, but
                 ;; never the canonical homes or spills in this recipe.
                 (when (and state (every (lambda (source)
                                           (or (member (car (second source)) '(:slot :spill))
                                               (x64-argument-register-p (second source))))
                                         (frame-recipe-sources state)))
                   (let ((miss (gensym)) (home (gethash id forwards)))
                     ;; A miss occurs after staging but before CALL.
                     ;; Restore the skipped argument store from RDI.
                     (when home
                       (let ((sources (frame-recipe-sources state)))
                         (assert (equal (second (assoc home sources)) (list :slot home)))
                         (setf state (make-frame-recipe
                                      :sources (cons (list home '(:reg 7))
                                                     (remove home sources :key #'first))))))
                     (push (list miss nil id state) guard-stubs)
                     (x64-self-dispatch c slot miss transfer prefix))))))
           (encode (op c load store)
             (when (eq (machine-op-opcode op) :call)
               (return-from encode (encode-plain-call op c load store)))
             ;; A checked, unused SVREF can still have its type check
             ;; hoisted to entry and its bounds proved by the loop.
             (when (and (null (machine-op-outputs op))
                        (member (machine-op-opcode op) '(:dead :vector-read)))
               (return-from encode nil))
             (let ((id (instruction-id (machine-op-source op))))
               (let ((move (and reader-transfers (gethash id reader-transfers))))
                 (when move
                   (return-from encode (encode-assigned-move c homes load store (first move) (second move)))))
               (when (or (and prefixes (eq :omit (gethash id prefixes)))
                         (and access-proofs (eq :omit (gethash id access-proofs)))
                         (and immediate-branches (eq :omit (gethash id immediate-branches))))
                 (return-from encode nil)))
             (let ((offset (and offsets (gethash (instruction-id (machine-op-source op)) offsets))))
               (when offset
                 (unless (eq offset :omit)
                   (let ((stub (x64-offset-guard machine op c offset)))
                     (when stub (push stub guard-stubs))))
                 (return-from encode nil)))
             (when (and pairs (gethash op pairs))
               (egcl.abi::mark-label c (gethash op pairs)))
             (let ((read (or (member op (second loop-vector)) (eq op (first (sixth loop-vector)))))
                   (address (and scaled-reads (gethash (instruction-id (machine-op-source op)) scaled-reads))))
               (when (or read address)
                 (return-from encode (encode-assigned-operation machine op c load store nil read address))))
             (if (guarded-operation-p op)
                 (let* ((id (instruction-id (machine-op-source op)))
                        (stub (encode-guarded-operation machine op c load store
                                                        (and forwards (gethash id forwards)) reader-layouts reader-sizes)))
                   (if (member (machine-op-opcode op) '(:guard-aref :guard-vector-store))
                       (let ((done (gensym)))
                         (egcl.abi::octets c #xe9)
                         (egcl.abi::reference c 0 done)
                         (emit-guard-exit stub cfg c load store inline-encoder exits return-roots
                                          helper-backoff
                                          (x64-array-assumption op))
                         (egcl.abi::mark-label c done))
                       (when stub (push stub guard-stubs))))
                 (let ((base (and bases (gethash op bases))))
                   (unless (eq base :omit)
                     (encode-assigned-operation machine op c load store base)))))
           (encode-plain-call (op c load store)
             ;; Arguments by the fixed transfer, the argument count in
             ;; RCX, then the callable's entry through its binding.
             (destructuring-bind (transfer slot dst inputs load-callable symbol-miss frame self-call)
                 egcl.abi::*selected-call*
               (let* ((inst (machine-op-source op)) (id (instruction-id inst))
                      (invoke (eq :invoke (instruction-op inst)))
                      (forward (eq :forward-call (instruction-op inst)))
                      ;; Stack arguments are pushed from their homes before
                      ;; the register shuffle and released by restoring RSP.
                      (cleanup (and (> (length inputs) (length (argument-registers :x64))) frame)))
                 (egcl.abi::emit-overflow c inputs load)
                 (unless (shuffle :prefix id c load store)
                   (loop for src in inputs for reg in (argument-registers :x64)
                         do (funcall load reg src)))
                 (egcl.abi::octets c #xb9)
                 (egcl.abi::little c (length inputs) 4)
                 (if invoke
                     ;; The callable from its home. A symbol or other object
                     ;; takes the shared miss stub, which rejoins at ENTRY.
                     (let ((miss (egcl.abi::fresh-label)) (entry (egcl.abi::fresh-label)))
                       (funcall load-callable)
                       (egcl.abi::check-rax-tag c egcl.abi::+callable-tag+ miss egcl.abi::+invoke-guard+)
                       (funcall symbol-miss miss entry)
                       (egcl.abi::mark-label c entry)
                       (egcl.abi::emit-callable-dispatch c transfer cleanup))
                     (unless (funcall self-call)
                       ;; A promoted resident caller can be more than 2 GiB
                       ;; from the binding. Reserve the ten-byte load's bytes.
                       (when helper-backoff (egcl.abi::octets c #x0f #x1f #x00))
                       (egcl.abi::emit-named-dispatch c slot transfer cleanup)))
                 (if forward
                     ;; The callee owns its arguments and its results are
                     ;; this body's results. Only the epilogue follows.
                     (egcl.abi::octets c #xf8 #x48 #x8d #x65 0 #x5d #xc3)
                     (unless (shuffle :result id c load store)
                       (funcall store dst 0))))))
           (shuffle (phase id c load store &optional detail)
             ;; The loader checks seven-byte moves in poll save/reload
             ;; pairs, primary result stores and OSR imports.
             (flet ((wide-load (reg slot)
                      (egcl.abi::emit-home-operand c #x8b reg slot frame-words t))
                    (wide-store (slot reg)
                      (egcl.abi::emit-home-operand c #x89 reg slot frame-words t))
                    (moves (pairs)
                      (loop for (dst src) in pairs
                            do (encode-assigned-move c homes load store dst src))))
               (when (and recipe (eql id (third force-exit))
                          (eq phase (if (eq (fourth force-exit) :before) :before :after)))
                 ;; Before snapshots follow input splits. After snapshots
                 ;; precede normal edge moves and follow result publication.
                 (when (eq phase :before)
                   (moves (gethash id (move-schedule-before schedule))))
                 (emit-recipe-exit c core recipe id (fourth force-exit) load store)
                 (return-from shuffle t))
               (ecase phase
                 (:svstore
                  (let ((proof (and access-proofs (gethash id access-proofs))))
                    (when proof
                      (destructuring-bind (index owner value) proof
                        ;; RAX is reserved. Copy the owner before writing RDX.
                        (encode-assigned-move c homes load store '(:reg 0) owner)
                        (encode-assigned-move c homes load store '(:reg 2) value)
                        (egcl.abi::emit-tagged-store c (x64-vector-displacement index) nil)
                        (unless (and (machine-function-unused-store-results machine)
                                     (gethash id (machine-function-unused-store-results machine)))
                          (funcall store (first detail) 2))
                        t))))
                 (:leaf
                  (let ((pair (and scalar-stores (gethash id scalar-stores))))
                    (when (consp pair) (emit-x64-scalar-store c homes load store pair)))
                  (let ((source (and predicate-branches (gethash id predicate-branches))))
                    (cond ((and immediate-branches (eq :omit (gethash id immediate-branches))) nil)
                          ((and scaled-reads (eq :copy (gethash id scaled-reads)))
                           (let ((leaf (gethash id (move-schedule-leaves schedule))))
                             (encode-assigned-move c homes load store (assigned-leaf-output leaf)
                                                   (first (assigned-leaf-inputs leaf)))))
                          ((eq source :omit) nil)
                          ((eq (first source) :overflow)
                           ;; The helper restores A and all live registers before
                           ;; rejoining at DONE. Only bypass the check if DONE is
                           ;; this exact PC, with the result already in place.
                           (let ((stub (first numeric-stubs)) (guard (third source))
                                 (miss (second (second detail))))
                             (if (and (not osr-entries) (not inline-encoder)
                                      (eql (second source) (third stub))
                                      (eql (sixth stub) (x64-assigned-register (first guard)))
                                      (eql (egcl.abi::pc c)
                                           (gethash (second stub) (egcl.abi::body-code-labels c))))
                                 ;; Retarget only the pending stub's final jump.
                                 (setf (second stub) miss)
                                 (encode-interval-branch c homes load store guard miss))))
                          ((eq :structure (second source))
                           (let* ((a (or (x64-assigned-register (first source)) 0))
                                  (base (mod a 8)) (miss (second (second detail))))
                             (encode-assigned-move c homes load store (list :reg a) (first source))
                             (x64-test-pointer-tag c a egcl.abi::+instance-tag+)
                             (egcl.abi::octets c #x0f #x85)
                             (egcl.abi::reference c 0 miss)
                             (when (> a 7) (egcl.abi::octets c #x41))
                             (egcl.abi::octets c #x81 (+ #x78 base))
                             (when (= base 4) (egcl.abi::octets c #x24))
                             (egcl.abi::octets c (- 256 egcl.abi::+instance-tag+))
                             (egcl.abi::little c (third source) 4)
                             (egcl.abi::octets c #x0f #x85)
                             (egcl.abi::reference c 0 miss)))
                          ((keywordp (second source))
                           (encode-assigned-move c homes load store '(:reg 0) (first source))
                           (egcl.abi::emit-tag-branch c (second source) (second (second detail))))
                          (source
                           (encode-interval-branch c homes load store source (second (second detail))))
                          ((eq (first detail) :schar-store)
                           (let* ((leaf (gethash id (move-schedule-leaves schedule)))
                                  (inputs (assigned-leaf-inputs leaf))
                                  (dst (assigned-leaf-output leaf))
                                  (args (second detail))
                                  (slot (fifth args))
                                  (miss (if slot (gensym) (third detail))))
                             (when slot
                               (push (list miss
                                           (egcl.abi::indexed-miss c (third detail) slot
                                                                   (second args) (third args) (fourth args))
                                           (parallel-moves
                                            (remove-duplicates
                                             (loop for home in (rest args) for src in inputs
                                                   collect (list (list :slot home) src))
                                             :key #'first :test #'equal)))
                                     store-stubs))
                             (encode-assigned-move c homes load store '(:reg 11) (third inputs))
                             (egcl.abi::octets c #x41 #x83 #xe3 egcl.abi::+tag-mask+
                                               #x41 #x83 #xfb egcl.abi::+character-tag+ #x0f #x85)
                             (egcl.abi::reference c 0 miss)
                             (encode-assigned-move c homes load store '(:reg 0) (first inputs))
                             (egcl.abi::check-rax-tag c egcl.abi::+heap-tag+ miss)
                             (egcl.abi::check-writable-string c miss)
                             (egcl.abi::check-array-index
                              c (lambda () (encode-assigned-move c homes load store '(:reg 11)
                                                                  (second inputs))) miss)
                             ;; Form the address only after checking layout and bounds.
                             ;; No call or poll can occur before the store.
                             (egcl.abi::octets c #x4a #x8d #x44 #x58 (- 16 egcl.abi::+heap-tag+))
                             (encode-assigned-move c homes load store '(:reg 11) (third inputs))
                             (egcl.abi::octets c #x41 #xc1 #xeb 4 #x44 #x89 #x18)
                             (when dst (encode-assigned-move c homes load store dst (third inputs)))))
                          ((and (eq (first detail) :char-code) character-codes (gethash id character-codes))
                           (let* ((leaf (gethash id (move-schedule-leaves schedule)))
                                  (dst (assigned-leaf-output leaf)))
                             (when dst
                               (encode-assigned-move c homes load store dst
                                                     (first (assigned-leaf-inputs leaf))))))
                          ((member (first detail) '(:char :schar))
                           (let* ((leaf (gethash id (move-schedule-leaves schedule)))
                                  (inputs (assigned-leaf-inputs leaf))
                                  (dst (assigned-leaf-output leaf))
                                  (simple (eq (first detail) :schar))
                                  (slot (fourth (second detail)))
                                  (miss (if slot (gensym) (third detail))))
                             (when slot
                               (push (list miss (third (egcl.abi::svref-failure-labels c slot))
                                           inputs)
                                     string-stubs))
                             (encode-assigned-move c homes load store '(:reg 0) (first inputs))
                             (flet ((index ()
                                      (encode-assigned-move c homes load store '(:reg 11)
                                                            (second inputs))))
                               (when simple
                                 (egcl.abi::check-rax-tag c egcl.abi::+heap-tag+ miss)
                                 (index))
                               (egcl.abi::emit-string-ref
                                c #'index miss simple (logbitp 1 (assigned-leaf-fixnum-mask leaf))
                                (and character-codes (gethash id character-codes))))
                             (when dst (encode-assigned-move c homes load store dst '(:reg 0)))))
                          (t (encode-x64-leaf (gethash id (move-schedule-leaves schedule))
                                              detail c homes load store #'wide-store
                                              (and access-proofs (gethash id access-proofs)))))))
                 (:slow-arithmetic-p
                  ;; A scheduled helper may have no registers to preserve.
                  (nth-value 1 (gethash id (move-schedule-numeric-saves schedule))))
                 (:numeric
                  (destructuring-bind (kind overflow transfer failure) detail
                    (declare (ignore overflow))
                    (let* ((leaf (gethash id (move-schedule-leaves schedule)))
                           (miss (gensym)) (done (gensym))
                           ;; Overflow recovers LHS and joins the helper,
                           ;; which returns a bignum instead of failing.
                           (undo (or (and pairs (gethash id pairs)) (gensym))))
                      (destructuring-bind (lhs rhs) (assigned-leaf-inputs leaf)
                        (let* ((immediate (eq (first rhs) :immediate))
                               ;; Bitwise operations on fixnums cannot overflow.
                               ;; A constant right shift cannot grow the input.
                               (exact (and (or (member kind '(:logand :logior :logxor))
                                               (and immediate (eq kind :ash-right)))
                                           (= (assigned-leaf-fixnum-mask leaf) (if immediate 1 3))))
                               (dst (assigned-leaf-output leaf))
                               (b (if immediate rhs (or (x64-assigned-register rhs) 11)))
                               ;; Undo needs an untouched RHS. A fresh output
                               ;; register can hold the result directly when
                               ;; the slow path needs no old value from it.
                               (a (or (and exact (not (eql (x64-assigned-register dst) b))
                                           (x64-assigned-register dst))
                                      (and (member kind '(:add :sub))
                                           (x64-assigned-register dst)
                                           (not (eql (second dst) b))
                                           (not (find dst (gethash id (move-schedule-numeric-saves schedule))
                                                      :key #'second :test #'equal))
                                           (second dst))
                                      (and (not (member kind '(:rational-product :integer-product)))
                                           (equal lhs dst)
                                           (not (eql (x64-assigned-register lhs) b))
                                           (x64-assigned-register lhs))
                                      0)))
                          (moves (if immediate (list (list (list :reg a) lhs))
                                     (list (list (list :reg a) lhs) (list (list :reg b) rhs))))
                          ;; Keep RHS in its register until the helper needs RDX.
                          (loop for r in (if immediate (list a) (list a b)) for bit from 0
                                unless (logbitp bit (assigned-leaf-fixnum-mask leaf)) do
                                  (x64-test-fixnum c r)
                                  (egcl.abi::octets c #x0f #x85)
                                  (egcl.abi::reference c 0 miss))
                          (cond ((eq kind :ash-right) (x64-shift-right-immediate c (second rhs) a))
                                ((and immediate (member kind '(:logand :logior :logxor)))
                                 (x64-arithmetic-immediate c kind a (ash (second rhs) 1)))
                                ((eq kind :logand) (x64-rr c #x21 a b))
                                ((eq kind :logior) (x64-rr c #x09 a b))
                                ((eq kind :logxor) (x64-rr c #x31 a b))
                                ((member kind '(:rational-product :integer-product))
                                 ;; Untag one factor into RCX. IMUL overflow then
                                 ;; tests the tagged product. LHS stays in RAX, so
                                 ;; an overflow goes straight to the helper.
                                 (egcl.abi::octets c #x48 #x89 #xc1 #x48 #xd1 #xf9
                                                   (if (> b 7) #x49 #x48) #x0f #xaf (+ #xc8 (mod b 8))
                                                   #x0f #x80)
                                 (egcl.abi::reference c 0 miss)
                                 (egcl.abi::octets c #x48 #x89 #xc8))
                                (t (x64-checked-arithmetic c kind a b undo)))
                          (egcl.abi::mark-label c done)
                          (moves (list (list dst (list :reg a))))
                          (unless exact
                            (push (list miss done id kind transfer a b undo failure) numeric-stubs)))))))
                 (:single
                  (let ((choice (and (assignment-singles plan) (gethash id (assignment-singles plan)))))
                    (when choice
                      (encode-assigned-single machine choice c homes load store detail))))
                 (:exact-rest
                  (unless (or checks force-exit inline-encoder osr-entries (cfg-origins cfg))
                    (destructuring-bind (operations count drain) detail
                      (x64-exact-rest-stores machine operations count drain))))
                 (:progv-result
                  (let* ((key (list (cfg-definition cfg) (cfg-revision cfg) id :after-call))
                         (after (gethash key (assignment-recipes plan))))
                    (and after
                         (loop for home in detail
                               always (equal (second (assoc home (frame-recipe-sources after)))
                                             (list :slot home))))))
                 ((:bind-results :tail-results)
                  ;; No intervening split, entry or exit may touch the
                  ;; result registers before they reach the binder.
                  ;; :TAIL-RESULTS asks the same question without recording.
                  (let* ((bind detail)
                         (key (list (cfg-definition cfg) (cfg-revision cfg) id :after-call))
                         (after (gethash key (assignment-recipes plan))))
                    (when (and (not force-exit) (not inline-encoder)
                               (not (gethash id (move-schedule-after schedule)))
                               (not (gethash bind (move-schedule-before schedule)))
                               (not (gethash bind exits))
                               (or (not return-barriers)
                                   (and after
                                        (loop for (home loc) in (frame-recipe-sources after)
                                              always (equal loc (list :slot home))))))
                      (if (eq phase :tail-results) t (setf register-call id)))))
                 (:double-map (emit-double-map c detail load store))
                 (:octet-sum (emit-octet-sum c detail load store))
                 (:double-reduce (emit-double-reduction c detail load store))
                 (:double-run (x64-double-run c detail load store))
                 (:inline-guard (funcall inline-encoder :guard id c load store) t)
                 (:reader-save
                  (let ((move (and reader-transfers (gethash id reader-transfers))))
                    (when move
                      (moves (list (reverse move)))
                      (setf pending-reader detail))))
                 ((:prefix :result)
                  (let ((fixed (gethash id (assignment-fixed plan))))
                    (when fixed
                      (cond ((eq phase :result)
                             (let ((reg (and result-registers (gethash id result-registers))))
                               (if reg
                                   (x64-rr c #x89 reg 0)
                                   (destructuring-bind (dst src) (fixed-transfer-result fixed)
                                     (encode-assigned-move c homes load #'wide-store dst src)))))
                            ((and offsets (gethash id offsets))
                             (x64-offset-argument c (gethash id offsets)))
                            ((and forwards (gethash id forwards)) (x64-rr c #x89 7 0))
                            ((and prefixes (nth-value 1 (gethash id prefixes)))
                             (moves (gethash id prefixes)))
                            (t (moves (fixed-transfer-prefix fixed))))
                      t)))
                 (:landing
                  (when return-barriers
                    (let* ((key (list (cfg-definition cfg) (cfg-revision cfg) id :before))
                           (recipe (gethash key (assignment-recipes plan))))
                      (assert recipe)
                      (emit-return-barrier c core recipe id :before load store))))
                 (:ranged-register-entry
                  ;; Guard exits before the shuffle still need saved homes.
                  (unless (or checks reader-layouts)
                    (x64-register-entry schedule (core-function-arity core) t)))
                 (:register-entry
                  (setf fused-entry (x64-register-entry schedule (core-function-arity core))))
                 (:entry (unless (or checks reader-layouts) (moves (move-schedule-entry schedule))))
                 (:before
                  (when (and entry-exit (= id (caar ops)))
                    (if fixnum-entry
                        (dolist (check checks)
                          (x64-test-fixnum c (nth (car check) (argument-registers :x64)))
                          (egcl.abi::octets c #x0f #x85)
                          (egcl.abi::reference c 0 entry-exit))
                        (x64-reader-entry c reader-layouts load entry-exit (core-function-minimum core) reader-sizes))
                    (moves (move-schedule-entry schedule)))
                  (when (and checks (not fixnum-entry) (= id (caar ops)))
                    (x64-entry-checks c core checks load id inline-encoder helper-backoff)
                    (moves (move-schedule-entry schedule)))
                  (let ((exit (gethash id exits))
                        (op (gethash id (machine-function-sites machine))))
                    ;; A stronger scalar proof can remove the last guard.
                    (when (and exit (not (and op (guarded-operation-p op))))
                      (let ((skip (gensym)))
                        (egcl.abi::octets c #xe9)
                        (egcl.abi::reference c 0 skip)
                        (egcl.abi::mark-label c exit)
                        (emit-frame-exit c homes (core-function-minimum core) id :before)
                        (egcl.abi::mark-label c skip))))
                  (moves (gethash id (move-schedule-before schedule)))
                  (when (and loop-vector (eql id (first loop-vector)))
                    (destructuring-bind (label reads frame source size slice) loop-vector
                      (when slice
                        (let ((fail (gensym)) (pass (gensym))
                              (site (instruction-id (machine-op-source (first slice)))))
                          (x64-check-loop-slice c homes load store slice fail pass)
                          (emit-guard-exit (list fail nil site frame (cons label frame))
                                           cfg c load store nil exits return-roots t)
                          (egcl.abi::mark-label c pass)))
                      (when reads
                        (let ((fail (gensym)) (pass (gensym))
                              (site (instruction-id (machine-op-source (first reads)))))
                          (encode-assigned-move c homes load store '(:reg 0) source)
                          (egcl.abi::check-rax-tag c egcl.abi::+heap-tag+ fail)
                          (egcl.abi::octets c #x83 #x78 (- 256 egcl.abi::+heap-tag+)
                                            (machine-op-immediate (first reads)) #x0f #x85)
                          (egcl.abi::reference c 0 fail)
                          (egcl.abi::octets c #x48 #x81 #x78 (- 8 egcl.abi::+heap-tag+))
                          (egcl.abi::little c (ash size 1) 4)
                          (egcl.abi::octets c #x0f #x83)
                          (egcl.abi::reference c 0 pass)
                          ;; Charge the sampled read but resume before the
                          ;; loop. No effect from an iteration has run yet.
                          (emit-guard-exit (list fail nil site frame (cons label frame))
                                           cfg c load store nil exits return-roots t
                                           (x64-array-assumption (first reads)))
                          (egcl.abi::mark-label c pass)))))
                  (when (and xor-loop (eql id (first loop-vector)))
                    (x64-emit-xor-loop c homes load store xor-loop))
                  (when (eql id (first copy-loop))
                    (egcl.abi::mark-label c (second copy-loop))))
                 ((:distance :compare)
                  (let ((pair (and immediate-branches (gethash id immediate-branches))))
                    (when pair
                      (let* ((source (cdr pair)) (reg (or (x64-assigned-register source) 11)))
                        (encode-assigned-move c homes load store (list :reg reg) source)
                        (if (zerop (car pair))
                            (x64-rr c #x85 reg reg)
                            (x64-arithmetic-immediate c :cmp reg (car pair))))
                      (return-from shuffle t)))
                  (let ((test (gethash id (move-schedule-comparisons schedule))))
                    (when test
                      (let* ((distance (and distances (gethash id distances)))
                             (left (assigned-comparison-left test))
                             (right (assigned-comparison-right test))
                             (a (if distance 0 (or (x64-assigned-register left) 11)))
                             (b (if distance (or (x64-assigned-register right) 11)
                                    (or (and (eq phase :compare) (x64-assigned-register right)) 0))))
                        (when (and (eq (car detail) :real) (eq (first right) :immediate))
                          (assert (= 3 (assigned-comparison-fixnum-mask test)))
                          (moves (list (list (list :reg a) left)))
                          (x64-arithmetic-immediate c :cmp a (ash (second right) 1))
                          (return-from shuffle t))
                        (when (and (eq phase :compare) (not distance)
                                   (not (and pairs (gethash id pairs)))
                                   (= 3 (assigned-comparison-fixnum-mask test))
                                   (eq (first right) :slot) (< (second right) 16))
                          (moves (list (list (list :reg a) left)))
                          (x64-field-operand c #x3b a 5 (* -8 (1+ (second right))))
                          (return-from shuffle t))
                        (when (eq distance :reuse)
                          (egcl.abi::octets c #x48 #x83 #xf8 #xf8)
                          (return-from shuffle :negative))
                        (moves (list (list (list :reg a) left) (list (list :reg b) right)))
                        (when (eq (car detail) :real)
                          ;; A generic real comparison. Non-fixnums take a cold
                          ;; stub that leaves the helper's order flags in place.
                          (let ((slow (gensym)) (rejoin (gensym)))
                            (loop for r in (list a b) for bit from 0
                                  unless (logbitp bit (assigned-comparison-fixnum-mask test)) do
                                    (x64-test-fixnum c r)
                                    (egcl.abi::octets c #x0f #x85)
                                    (egcl.abi::reference c 0 slow))
                            (x64-rr c #x39 a b)
                            (egcl.abi::mark-label c rejoin)
                            (unless (= (assigned-comparison-fixnum-mask test) 3)
                              (push (list slow rejoin id a b (second detail) (third detail))
                                    compare-stubs))
                            (return-from shuffle t)))
                        (when detail
                          (loop for r in (list a b) for bit from 0
                                unless (logbitp bit (assigned-comparison-fixnum-mask test)) do
                                  (x64-test-fixnum c r)
                                  (egcl.abi::octets c #x0f #x85)
                                  ;; A bad counter is arithmetic overflow.
                                  ;; A noninteger bound is a type error.
                                  (egcl.abi::reference c 0 (if (zerop bit) (car detail) (cdr detail)))))
                        (when (and pairs (gethash id pairs))
                          ;; The vector bound proves I+1 fits. If there is
                          ;; only one element left, use the scalar body.
                          (x64-biased-address c 0 a 2)
                          (x64-rr c #x39 0 b)
                          (egcl.abi::emit-loop-backedge c #x8c (gethash id pairs)))
                        (when (eq distance :subtract)
                          (x64-rr c #x29 a b)
                          (return-from shuffle t))
                        (if (eq phase :distance)
                            (progn (x64-rr c #x29 b a)
                                   (egcl.abi::octets c #x48 #x83 #xf8 8))
                            (x64-rr c #x39 a b)))
                      t)))
                 (:aref
                  ;; Owner in RAX and index in R11 from their assigned
                  ;; locations. The template dispatch leaves the element in RAX.
                  (destructuring-bind (miss owner-home index-home transfer emit) detail
                    (let* ((leaf (gethash id (move-schedule-leaves schedule)))
                           (inputs (assigned-leaf-inputs leaf))
                           (dst (assigned-leaf-output leaf))
                           (fail (gensym)) (box (gensym)) (packed (gensym)) (done (gensym)))
                      (funcall emit
                               (lambda () (encode-assigned-move c homes load store '(:reg 0) (first inputs)))
                               (lambda () (encode-assigned-move c homes load store '(:reg 11) (second inputs)))
                               fail box packed)
                      (egcl.abi::mark-label c done)
                      (when dst (encode-assigned-move c homes load store dst '(:reg 0)))
                      (push (list fail box packed done id miss owner-home index-home inputs transfer) aref-stubs)
                      t)))
                 (:function
                  ;; MOV RAX,[RIP+cell] and the wide store to the result's
                  ;; home that the loader requires, as the template does.
                  ;; Then copy to the assigned location.
                  (destructuring-bind (home slot) detail
                    (let ((dst (assigned-leaf-output (gethash id (move-schedule-leaves schedule)))))
                      (egcl.abi::octets c #x48 #x8b #x05)
                      (egcl.abi::reference c egcl.abi::+function-slot+ slot)
                      (wide-store home 0)
                      (when (and dst (not (equal dst (list :slot home))))
                        (encode-assigned-move c homes load store dst '(:reg 0)))
                      t)))
                 (:special
                  ;; READ-SPECIAL: probe the checked global cache inline,
                  ;; as the template does. Misses go to a cold stub.
                  (destructuring-bind (index transfer) detail
                    (let ((dst (assigned-leaf-output (gethash id (move-schedule-leaves schedule))))
                          (slow (gensym)) (done (gensym)))
                      (if (< index #x7fffffff)
                          (let ((slot (* (mod index egcl.abi::+global-read-slots+)
                                         egcl.abi::+global-read-stride+)))
                            (egcl.abi::octets c #x49 #x8b #x87)
                            (egcl.abi::little c egcl.abi::+exec-chain+ 4)
                            (egcl.abi::octets c #x48 #x81 #x78 slot)
                            (egcl.abi::little c (1+ index) 4)
                            (egcl.abi::octets c #x0f #x85)
                            (egcl.abi::reference c 0 slow)
                            (egcl.abi::octets c #x48 #x8b #x40 (+ slot egcl.abi::+global-read-address+)
                                              #x48 #x8b #x00 #x48 #x83 #xf8 egcl.abi::+marker-tag+
                                              #x0f #x84)
                            (egcl.abi::reference c 0 slow))
                          (progn (egcl.abi::octets c #xe9) (egcl.abi::reference c 0 slow)))
                      (egcl.abi::mark-label c done)
                      (when dst (encode-assigned-move c homes load store dst '(:reg 0)))
                      (push (list slow done id index transfer) special-stubs)
                      t)))
                 (:cons
                  (let* ((leaf (gethash id (move-schedule-leaves schedule)))
                         (inputs (assigned-leaf-inputs leaf))
                         (dst (assigned-leaf-output leaf)))
                    (funcall detail
                             (lambda (reg which)
                               (encode-assigned-move c homes load store (list :reg reg)
                                                     (if (eq which :car) (first inputs) (second inputs))))
                             (lambda (which reg)
                               (declare (ignore which))
                               (when dst (encode-assigned-move c homes load store dst (list :reg reg)))))
                    t))
                 (:save-poll
                  ;; RAX already contains the helper address. Only direct
                  ;; register-to-slot stores are legal here.
                  (loop for (slot reg) in (gethash id (move-schedule-poll-saves schedule))
                        do (encode-assigned-move c homes load #'wide-store slot reg)))
                 (:after-poll
                  (when inline-poll (funcall inline-poll id c))
                  (when return-barriers
                    ;; No Core definition commits inside a poll. In
                    ;; particular CONS has not allocated its result yet.
                    (let* ((key (list (cfg-definition cfg) (cfg-revision cfg) id :before))
                           (before (gethash key (assignment-recipes plan))))
                      ;; The verifier requires the barrier at the exact
                      ;; resume PC. Recover saved registers from slots on
                      ;; invalidation and reload only on the valid edge.
                      (let ((saved (copy-frame-recipe before)))
                        (setf (frame-recipe-sources saved)
                              (loop for (home loc) in (frame-recipe-sources before)
                                    collect (list home (if (eq :reg (first loc))
                                                           (list :slot home) loc))))
                        (emit-return-barrier c core saved id :after-poll load store))))
                  (loop for (slot reg) in (gethash id (move-schedule-poll-saves schedule))
                        do (encode-assigned-move c homes #'wide-load store reg slot)))
                 (:after
                  (when (eql id (first copy-loop))
                    (if (eq :scan (third copy-loop))
                        (x64-emit-scan c (second copy-loop) (fourth copy-loop))
                        (x64-emit-copy-loop c (second copy-loop) (third copy-loop))))
                  (let ((done (and scalar-stores (gethash id scalar-stores))))
                    (when (and done (symbolp done)) (egcl.abi::mark-label c done)))
                  (when return-barriers
                    (let* ((key (list (cfg-definition cfg) (cfg-revision cfg) id :after-call))
                           (after (gethash key (assignment-recipes plan))))
                      (when after (emit-return-barrier c core after id :after-call load store
                                                       (eql id register-call)))))
                  (let ((transfer (and reader-transfers (gethash id reader-transfers))))
                    (when (and transfer (gethash id result-registers))
                      ;; The verifier requires the primary move immediately
                      ;; after CALL/JC. Reload relocated roots after its PC.
                      (assert pending-reader)
                      (moves (list transfer))
                      (egcl.abi::mark-label c pending-reader)
                      (setf pending-reader nil)
                      (x64-rr c #x89 (gethash id result-registers) 0)))
                  (moves (gethash id (move-schedule-after schedule)))
                  (let ((pair (and pairs (gethash id pairs))))
                    (when (consp pair)
                      (destructuring-bind (scalar undo body) pair
                        (loop for (kind a b) in body do
                          (case kind
                            (:selected
                             (if (guarded-operation-p a)
                                 ;; Only the scalar instruction owns a resume PC.
                                 ;; On a miss, retry its guard with the current
                                 ;; operands, skipping the read and earlier effects.
                                 (let ((stub (encode-guarded-operation machine a c load store)))
                                   (when stub
                                     (setf (gethash a pairs) (first stub))
                                     (when (second stub) (push stub retries))))
                                 (encode a c load store)))
                            (:check (encode-interval-branch c homes load store a b))
                            (otherwise (x64-checked-arithmetic c kind a b undo))))
                        (egcl.abi::mark-label c scalar)))))
                 (:stubs
                  ;; Displacement can change both scratch registers. Dispatch
                  ;; errors with the original string and logical index.
                  (loop for (miss target restore) in store-stubs do
                    (egcl.abi::mark-label c miss)
                    (moves restore)
                    (egcl.abi::octets c #xe9)
                    (egcl.abi::reference c 0 target))
                  (loop for (miss target (owner index)) in string-stubs do
                    (egcl.abi::mark-label c miss)
                    (encode-assigned-move c homes load store '(:reg 0) owner)
                    (encode-assigned-move c homes load store '(:reg 11) index)
                    (egcl.abi::octets c #xe9)
                    (egcl.abi::reference c 0 target))
                  (when entry-exit
                    (egcl.abi::mark-label c entry-exit)
                    ;; Reconstruct delayed T1 argument and local homes before resuming.
                    (when fused-entry
                      (loop for reg in (argument-registers :x64)
                            for i below (core-function-arity core) do (funcall store i reg)))
                    (when return-roots
                      (egcl.abi::octets c #x31 #xc0)
                      ;; Preserve the closure environment saved just after
                      ;; the arguments, including any tagged count.
                      (let ((first (core-function-arity core)))
                        (when (egcl.abi::environment-home ops first) (incf first))
                        (egcl.abi::clear-local-homes c first homes store
                                                     (core-function-minimum core) t)))
                    (cond (fixnum-entry (x64-helper-miss c))
                          ((and reader-layouts helper-backoff) (x64-helper-miss c 0 :structure)))
                    (emit-frame-exit c homes (core-function-minimum core) (caar ops) :before))
                  (dolist (stub retries)
                    (destructuring-bind (label kind out other) (second stub)
                      (egcl.abi::mark-label c label)
                      (x64-add-sub c kind out other)
                      (egcl.abi::octets c #xe9)
                      (egcl.abi::reference c 0 (first stub))))
                  (dolist (stub (nreverse guard-stubs))
                    (let ((op (gethash (third stub) (machine-function-sites machine))))
                      (emit-guard-exit stub cfg c load store inline-encoder exits return-roots helper-backoff
                                       (when op
                                         (case (machine-op-opcode op)
                                           (:guard-field :structure)
                                           (:guard-u16-store :u16s))))))
                  (loop for (miss done site kind transfer a b undo failure) in numeric-stubs
                        for saves = (gethash site (move-schedule-numeric-saves schedule)) do
                    ;; Invert the wrapped add/sub modulo 2^64. RHS is
                    ;; untouched, so the tag-miss path sees both originals.
                    (when (member kind '(:add :sub))
                      (egcl.abi::mark-label c undo)
                      (x64-add-sub c (if (eq kind :add) :sub :add) a b))
                    (egcl.abi::mark-label c miss)
                    (when (assigned-leaf-mixed-add (gethash site (move-schedule-leaves schedule)))
                      (x64-mixed-add c a b done))
                    (moves saves)
                    ;; RSI = LHS and RDX = RHS. Copy LHS directly unless RHS
                    ;; is already in RSI, which would be overwritten first.
                    (if (eql b 6)
                        (progn (unless (zerop a) (x64-rr c #x89 0 a))
                               (x64-rr c #x89 2 6)
                               (x64-rr c #x89 6 0))
                        (progn (unless (= a 6) (x64-rr c #x89 6 a))
                               (if (consp b)
                                   (x64-load-fixnum c 2 (second b))
                                   (unless (= b 2) (x64-rr c #x89 2 b)))))
                    (egcl.abi::octets c #x4c #x89 #xff #xb9)
                    (egcl.abi::little c (ecase kind (:add 0) (:sub 1) (:rational-product 5)
                                                (:ash-right 8) (:integer-product 11)
                                                ((:logand :logior :logxor) (egcl.abi::bit-operation-code kind))) 4)
                    ;; The noncollecting host helper clobbers its inputs.
                    ;; Preserve alignment and pop into Lisp argument order.
                    (when failure (egcl.abi::octets c #x56 #x52))
                    (egcl.abi::octets c #x41 #xff #x57 egcl.abi::+exec-arithmetic+)
                    (when failure (egcl.abi::octets c #x5e #x5f))
                    (egcl.abi::octets c #x49 #x83 #x7f egcl.abi::+exec-pending+ 0 #x0f #x85)
                    (egcl.abi::reference c 0 (or failure transfer))
                    ;; The result replaces A, so its saved value is not reloaded.
                    (loop for (slot reg) in saves
                          unless (equal reg (list :reg a))
                            do (encode-assigned-move c homes load store reg slot))
                    (unless (zerop a) (x64-rr c #x89 a 0))
                    (egcl.abi::octets c #xe9)
                    (egcl.abi::reference c 0 done))
                  (loop for (fail box packed done site miss owner-home index-home inputs transfer) in aref-stubs
                        for saves = (gethash site (move-schedule-numeric-saves schedule)) do
                    ;; A failure never resumes. Its linked handler reads the
                    ;; original operands from their homes, as in T1.
                    (egcl.abi::mark-label c fail)
                    (encode-assigned-move c homes load store (list :slot owner-home) (first inputs))
                    (encode-assigned-move c homes load store (list :slot index-home) (second inputs))
                    (egcl.abi::octets c #xe9)
                    (egcl.abi::reference c 0 miss)
                    (egcl.abi::mark-label c packed)
                    (moves saves)
                    (egcl.abi::emit-packed-access c nil nil transfer)
                    (loop for (slot reg) in saves do (encode-assigned-move c homes load store reg slot))
                    (egcl.abi::octets c #xe9)
                    (egcl.abi::reference c 0 done)
                    ;; Box a raw double from RAX with the noncollecting
                    ;; constructor, preserving the live registers.
                    (egcl.abi::mark-label c box)
                    (moves saves)
                    (egcl.abi::box-raw-double c transfer)
                    (loop for (slot reg) in saves do (encode-assigned-move c homes load store reg slot))
                    (egcl.abi::octets c #xe9)
                    (egcl.abi::reference c 0 done))
                  (loop for (slow done site index transfer) in special-stubs
                        for saves = (gethash site (move-schedule-numeric-saves schedule)) do
                    ;; The control helper reads the binding chain. It does not
                    ;; collect, but clobbers the host's caller-saved registers.
                    (egcl.abi::mark-label c slow)
                    (moves saves)
                    (egcl.abi::octets c #x48 #x89 #xee #xba)
                    (egcl.abi::little c egcl.abi::+ctrl-read+ 4)
                    (egcl.abi::octets c #xb9)
                    (egcl.abi::little c index 4)
                    (egcl.abi::octets c #x45 #x31 #xc0)
                    (egcl.abi::emit-helper c egcl.abi::+exec-control+)
                    (egcl.abi::octets c #x49 #x83 #x7f egcl.abi::+exec-pending+ 0 #x0f #x85)
                    (egcl.abi::reference c 0 transfer)
                    (loop for (slot reg) in saves do (encode-assigned-move c homes load store reg slot))
                    (egcl.abi::octets c #xe9)
                    (egcl.abi::reference c 0 done))
                  (loop for (slow rejoin site a b transfer failure) in compare-stubs
                        for saves = (gethash site (move-schedule-numeric-saves schedule)) do
                    ;; Save live registers, then RSI = A and RDX = B for operation 6,
                    ;; which returns the tagged order in RAX or a pending type error.
                    (egcl.abi::mark-label c slow)
                    (moves saves)
                    (unless (zerop b) (x64-rr c #x89 0 b))
                    (unless (= a 6) (x64-rr c #x89 6 a))
                    (x64-rr c #x89 2 0)
                    (egcl.abi::octets c #x4c #x89 #xff #xb9 6 0 0 0 #x56 #x52
                                      #x41 #xff #x57 egcl.abi::+exec-arithmetic+ #x5e #x5f
                                      #x49 #x83 #x7f egcl.abi::+exec-pending+ 0 #x0f #x85)
                    (egcl.abi::reference c 0 (or failure transfer))
                    (loop for (slot reg) in saves do (encode-assigned-move c homes load store reg slot))
                    ;; TEST sets SF and clears OF, so JGE reads the order.
                    (egcl.abi::octets c #x48 #x85 #xc0 #xe9)
                    (egcl.abi::reference c 0 rejoin))
                  (when inline-encoder (funcall inline-encoder :stubs nil c load store))
                  (when osr-entries
                    (funcall osr-entries c #'wide-load #'wide-store))
                  (loop for (label pairs target) in (move-schedule-stubs schedule) do
                    (egcl.abi::mark-label c label)
                    (moves pairs)
                    (egcl.abi::octets c #xe9)
                    (egcl.abi::reference c 0 target)))))))
      (multiple-value-bind (early covered)
          (unless (or force-exit return-barriers inline-encoder osr-entries
                      (core-function-minimum core) egcl.abi::*profile-t1*)
            (cond ((and (machine-function-regions machine) (not recovery)
                        (null (cfg-origins cfg)) (x64-octet-scan machine)))
                  ((not checks)
                   (multiple-value-bind (prefix site)
                       (x64-early-return ops (core-function-arity core) cfg schedule)
                     (if prefix
                         (values prefix site)
                         (unless (or recovery (cfg-origins cfg) (core-function-rest-p core))
                           (x64-masked-return core)))))))
      ;; A frameless prefix that covers a guarded + or - makes the framed
      ;; operation an unconditional miss. Nothing after it is reachable.
      (let ((covered-op (and covered (gethash covered (machine-function-sites machine)))))
        ;; Only an immediate guard: a literal in a register would place its
        ;; load between the arity fall-through and the arity exit.
        (unless (and covered-op (member (machine-op-opcode covered-op) '(:guard-add :guard-sub))
                     (null (rest (machine-op-inputs covered-op))))
          (setf covered nil))
        (when covered
          (setf ops (loop for form in ops collect form until (eql (first form) covered)))))
      (let* ((regions (machine-function-regions machine))
             (ordinary (and regions (not (or force-exit return-barriers inline-encoder osr-entries
                                             recovery (cfg-origins cfg) egcl.abi::*profile-t1*))))
             (placed (if (or force-exit (cfg-origins cfg) egcl.abi::*profile-t1*)
                         ops (x64-layout-failures ops schedule regions return-barriers)))
             ;; Rotation would move the header away from the one-time
             ;; guard. Prefer the bounds proof to saving a latch jump.
             (guard (and ordinary helper-backoff (not covered)
                         (not (machine-function-osr-headers machine))
                         (loop for region in regions
                               for candidate = (x64-loop-vector-guard machine schedule region placed predicate-branches)
                               when candidate return
                                 (progn (setf xor-loop (x64-xor-loop machine region candidate))
                                        candidate))))
             ;; Entry guards must stay on the original first operation.
             (inverted (and ordinary (not guard)
                            (or (not checks)
                                (and (not (eq (second (first placed)) :label))
                                     (or fixnum-entry
                                         (every (lambda (check)
                                                  (or (eql (cdr check) 0)
                                                      (and (consp (cdr check))
                                                           (member (second check) '(:octets :u16s :vector))
                                                           (zerop (third check)))))
                                                checks))))
                            (x64-rotate-exits placed schedule regions))))
        (setf loop-vector guard)
        (when (and (second guard)
                   (eql (machine-op-immediate (first (second guard))) egcl.abi::+u16-vector-layout+))
          (setf scaled-reads (x64-scaled-word-reads machine predicate-branches (second guard) placed)))
        (when (and ordinary (not inverted)) (x64-thread-jumps placed schedule))
        (when (and inverted checks (not offsets))
          (setf pairs (x64-vector-pairs machine schedule predicate-branches inverted placed)))
        (let* ((*prefix-covered-site* covered)
               (egcl.abi::*terminal-jump-site* covered)
               (egcl.abi::*covered-miss-label* (and covered (gensym)))
               (egcl.abi::*covered-exit-id* nil)
               (egcl.abi::*covered-layout-failure*
                 (lambda ()
                   (error 't2-decline :name (core-function-name core) :site covered
                                      :operation :covered-arity))))
        (egcl.abi::emit-baseline
         (cfg-definition cfg) (cfg-revision cfg) (core-function-arity core)
         frame-words
         placed
         (core-function-minimum core) (core-function-rest-p core)
         (plain-call-sites machine (or reader-guard borrow-aggregate egcl.abi::*resident-read-slot*))
         #'encode layout #'shuffle (move-schedule-leaves schedule)
         early
         (when direct #'self-dispatch) return-roots result-registers borrow-aggregate stack-rest-site recovery
         ordinary inverted
         (unless (or force-exit return-barriers inline-encoder osr-entries recovery
                     (cfg-origins cfg))
           (if (or return-roots stack-rest-site borrow-aggregate)
               t (x64-forwarding-mode core placed)))
         helper-backoff reader-guard (machine-function-unused-store-results machine))))))))

;; The guard pins the exact callable analyzed here. Accept only leaf
;; projections of the borrowed argument. A poll requires a fixed pair
;; with both fields mapped. No store, publication or return of the
;; borrowed address is permitted.
(defun pair-reader-summary (core)
  (when (and core (eql 1 (core-function-arity core))
             (not (core-function-minimum core)) (not (core-function-rest-p core)))
    (let ((fields nil))
      (loop for (op . more) on (core-function-operations core) do
        (case (second op)
          (:poll)
          ((:car :cdr)
           (unless (and (eql 0 (fourth op)) (plusp (third op))) (return nil))
           (push (cons (third op) (second op)) fields))
          (:copy
           (let ((src (assoc (fourth op) fields)))
             (unless (and src (plusp (third op))) (return nil))
             (push (cons (third op) (cdr src)) fields)))
          (:return
           (return (and (null more) (<= 1 (length (cddr op)) 3)
                        (every (lambda (i) (assoc i fields)) (cddr op))
                        (mapcar (lambda (i) (cdr (assoc i fields))) (cddr op)))))
          (otherwise (return nil)))))))

(defun packed-reader-shape (ops allocation homes)
  ;; Only literal sizes and validated literal fills can bypass all
  ;; constructor errors. Track copies at the point they occur.
  (let ((facts (make-array homes :initial-element nil))
        (mode (fourth allocation)))
    (dolist (op ops)
      (when (eq op allocation) (return))
      (case (second op)
        (:copy (setf (aref facts (third op)) (aref facts (fourth op))))
        (:nil (setf (aref facts (third op)) nil))
        ((:constant :character) (setf (aref facts (third op)) op))))
    (let* ((size (aref facts (fifth allocation)))
           (fill (aref facts (sixth allocation)))
           (n (fourth size)) (value (fourth fill)))
      (when (and (eq :constant (second size)) (plusp n)
                 (case mode
                   (:string (and (<= n 8) (eq :character (second fill))))
                   (:u16s (and (<= n 16) (eq :constant (second fill)) (<= 0 value 65535)))
                   (:octets (and (<= n 32) (eq :constant (second fill)) (<= 0 value 255)))
                   (:bits (and (<= n 256) (eq :constant (second fill)) (<= 0 value 1)))))
        (list mode n value)))))

(defun vector-reader-summary (core width &optional shape)
  ;; Each home denotes the borrowed owner, a constant subscript or a
  ;; projected field number. Only the last may leave the function.
  (when (and core (eql 1 (core-function-arity core))
             (not (core-function-minimum core)) (not (core-function-rest-p core)))
    (let ((facts (make-array (core-function-homes core) :initial-element nil)))
      (setf (aref facts 0) :owner)
      (loop for (op . more) on (core-function-operations core) do
        (case (second op)
          (:copy (setf (aref facts (third op)) (aref facts (fourth op))))
          (:constant (setf (aref facts (third op)) (list (fourth op))))
          ((:svref :aref :char :schar)
           (unless (case (second op)
                     (:svref (null shape))
                     ((:char :schar) (eq (first shape) :string))
                     (:aref t))
             (return nil))
           (let ((index (aref facts (fifth op))))
             (unless (and (eq :owner (aref facts (fourth op))) (consp index)
                          (<= 0 (car index)) (< (car index) width))
               (return nil))
             (setf (aref facts (third op)) (if shape 1 (car index)))))
          (:return
           (let ((results (mapcar (lambda (h) (aref facts h)) (cddr op))))
             (return (and (null more) (<= 1 (length results) 3)
                          (every #'integerp results) results))))
          (otherwise (return nil)))))))

(defun positional-instance-layout (core width)
  ;; Accept only an unchecked positional constructor. Even an unused
  ;; slot's type check could signal, so decline the whole optimization.
  (when (and core (eql (core-function-arity core) width)
             (not (core-function-minimum core)) (not (core-function-rest-p core)))
    (let ((origins (make-array (core-function-homes core) :initial-element nil)))
      (dotimes (i width) (setf (aref origins i) i))
      (loop for (op . more) on (core-function-operations core) do
        (case (second op)
          (:copy (setf (aref origins (third op)) (aref origins (fourth op))))
          (:poll)
          (:structure
           ;; Only an allocation counts; reads and writes carry other descriptors.
           (unless (and (eq (first (fourth op)) :allocate) (= (length (fourth op)) 3))
             (return nil))
           (destructuring-bind (kind layout checks) (fourth op)
             (return
               (and (eq kind :allocate) (integerp layout)
                    (>= layout egcl.abi::+first-instance-layout+)
                    (= width (length checks) (length (cddddr op)))
                    (every #'null checks)
                    (loop for h in (cddddr op) for i from 0 always (eql i (aref origins h)))
                    (= (length more) 1) (equal (cdar more) (list :return (third op)))
                    layout))))
          (otherwise (return nil)))))))

(defun instance-reader-fields (reader layout width)
  (let ((desc (instance-reader-descriptor reader)))
    (when (and desc (< (second desc) width) (assoc layout (third desc)))
      (list (second desc)))))

(defun pair-result-operations (body id results)
  ;; Materialize constants after the guard in fresh homes. The miss
  ;; recipe still sees the original constructor inputs.
  (let ((ops nil))
    (labels ((emit (op)
               (push (cons id op) ops)
               (incf id))
             (materialize (value)
               (if (integerp value)
                   value
                   (let ((h (core-function-homes body)))
                     (incf (core-function-homes body))
                     (emit (list* (car value) h (cdr value)))
                     h)))
             (lower (node)
               (case (first node)
                 (:if
                   (let* ((target (gensym)) (test (second node))
                          (args (mapcar #'materialize (cdr test))))
                     (emit (cons (car test) (append args (list target))))
                     (lower (third node))
                     (emit (list :label target))
                     (lower (fourth node))))
                 (:cons
                  ;; Ordinary CONS provides a mapped refill poll. Emit it
                  ;; once even when several results alias the same pair.
                  ;; Initialize self-links to NIL so every field is valid
                  ;; at a safepoint. Use the ordinary %WRITE-CAR/CDR
                  ;; operations to install the new identity before return.
                  (let* ((head (second node)) (tail (third node))
                         (pair (materialize
                                (list :cons (materialize (if (eq head :pair) '(:nil) head))
                                      (materialize (if (eq tail :pair) '(:nil) tail))))))
                    (when (eq head :pair) (materialize (list :symbol-cell 6 pair pair)))
                    (when (eq tail :pair) (materialize (list :symbol-cell 7 pair pair)))
                    (emit (cons :return (mapcar #'materialize
                                                (substitute pair :pair (cdddr node)))))))
                 (otherwise (emit (cons :return (mapcar #'materialize node)))))))
      (lower results)
      (nreverse ops))))

(defun emit-aggregate-reader (core definition allocation call fields collecting shape &optional helper results)
  (let* ((site (first allocation)) (slot (fourth call))
         (capture (and (consp shape) (eq (first shape) :capture)))
         (borrow (or collecting (cdr fields) (member (first call) (core-function-notinline core))))
         (inputs (if (eq :cons (second allocation)) (cdddr allocation) (cddddr allocation)))
         (mixed (and helper (third shape)))
         ;; Keep the ordinary argument shuffle. Pair positions are filled
         ;; with a tagged placeholder until the final LEA at dispatch.
         (actuals (if mixed (substitute (first inputs) :pair mixed) inputs))
         (body (copy-core-function core))
         (miss (gensym)))
    ;; No original call arguments or effects occur between allocation
    ;; and dispatch. A miss can safely resume T1 at the constructor.
    (when borrow
      (incf (core-function-homes body) (if capture 2 1)))
    (setf (core-function-operations body)
          (append (ldiff (core-function-operations core)
                         (member allocation (core-function-operations core)))
                  (list (list* site :inline-guard slot (if mixed (append inputs actuals) inputs)))
                  (cond (borrow (list (list* (first call) :forward-call nil slot actuals)))
                        (results (pair-result-operations body (first call) results))
                        (t (list (list (first call) :return (nth (first fields) inputs)))))))
    (when (> (core-function-homes body) egcl.abi::+home-limit+)
      (return-from emit-aggregate-reader nil))
    (let* ((machine (build-assigned-machine body definition 1 :target :x64))
           (recipes (assignment-recipes (machine-function-assignment machine)))
           (recipe (gethash (list definition 1 site :before) recipes)))
      (unless (and recipe
                   (or (not collecting)
                       (<= (+ (core-function-homes body)
                              (assignment-spill-count (machine-function-assignment machine))
                              (if capture 4 2))
                           egcl.abi::+home-limit+))
                   (every (lambda (h) (assoc h (frame-recipe-sources recipe))) inputs))
        (return-from emit-aggregate-reader nil))
      (flet ((guard (kind id c load store)
               (ecase kind
                 (:guard
                  (assert (= id site))
                  ;; Check both bindings before skipping the constructor.
                  ;; The reader must be last so R11 holds its callable.
                  (dolist (linked (cond (capture (list (second shape) slot))
                                        ((eq :call (second allocation)) (list (fourth allocation) slot))
                                        (t (list slot))))
                    (x64-guard-binding c linked miss (and helper 0))
                    (when (and capture (/= linked slot))
                      (funcall store (third shape) 11)))
                  ;; Keep the exit inside the constructor's verified
                  ;; before-operation interval, prior to any argument move.
                  (let ((hit (gensym)))
                    (egcl.abi::octets c #xe9)
                    (egcl.abi::reference c 0 hit)
                    (egcl.abi::mark-label c miss)
                    (restore-tagged-homes c core recipe load store)
                    (when helper (x64-helper-miss c))
                    (emit-frame-exit c (core-function-homes core) (core-function-minimum core) site :before)
                    (egcl.abi::mark-label c hit))
                  ;; Use the checked callable even if the slot changes.
                  (when borrow (funcall store (core-function-homes core) 11))
                  ;; Save both fields before the argument shuffle can
                  ;; overwrite them. No safepoint precedes the call.
                  (when (and borrow mixed)
                    (loop for h in inputs for offset from 0 by 8 do
                      (encode-assigned-move c (core-function-homes body) load store
                                            '(:reg 0) (second (assoc h (frame-recipe-sources recipe))))
                      (egcl.abi::octets c #x48 #x89 #x44 #x24 offset))))
                 (:stubs nil))))
        (emit-assigned-x64 machine :inline-encoder #'guard
                           :borrow-aggregate (when borrow
                                               (cons (core-function-homes core)
                                                     (or shape (if collecting '(:rooted-cons 1) (second allocation))))))))))

(defun shared-pair-reader-p (reader count &optional actuals)
  ;; A packed temporary may hold an argument to a call and later a copy
  ;; of the pair. Track possible aliases at each label, merging backedges
  ;; until stable. Only original pair arguments permit field projections.
  (when (and reader (= count (core-function-arity reader))
             (not (core-function-minimum reader)) (not (core-function-rest-p reader)))
    (let ((pairs nil) (joins nil) (changed t) (returned nil))
      (dotimes (i count)
        (when (or (null actuals) (eq (nth i actuals) :pair)) (push i pairs)))
      (loop while changed do
        (setf changed nil)
        (let ((aliases pairs))
          (flet ((edge (label)
                   (let ((entry (assoc label joins)))
                     (unless entry (push (setf entry (list label)) joins))
                     (dolist (h aliases)
                       (unless (member h (cdr entry))
                         (push h (cdr entry))
                         (setf changed t)))))
                 (independent (homes)
                   (when (intersection homes aliases) (return-from shared-pair-reader-p nil))))
            (dolist (op (core-function-operations reader))
              (let ((dst (third op)) (src (fourth op)))
                (case (second op)
                  (:label (setf aliases (union aliases (cdr (assoc dst joins)))))
                  (:branch-eq (edge (fifth op)))
                  (:branch-nil (edge src))
                  (:jump (edge dst) (setf aliases nil))
                  (:poll)
                  (:return
                   (unless (<= 1 (length (cddr op)) 3) (return-from shared-pair-reader-p nil))
                   (independent (cddr op))
                   (setf returned t aliases nil))
                  (otherwise
                   (case (second op)
                     ((:nil :symbol :constant :function :copy))
                     ((:car :cdr)
                      (unless (member src pairs) (return-from shared-pair-reader-p nil)))
                     (:call (independent (cddddr op)))
                     (:invoke (independent (cdddr op)))
                     (:tag-test
                      (unless (eq (sixth op) :function) (return-from shared-pair-reader-p nil))
                      (independent (list src (fifth op))))
                     (:symbol-cell
                      (unless (and (eql src 14) (= (length op) 6))
                        (return-from shared-pair-reader-p nil))
                      (independent (cddddr op)))
                     (otherwise (return-from shared-pair-reader-p nil)))
                   (when (< dst count) (return-from shared-pair-reader-p nil))
                   (setf aliases (if (and (eq (second op) :copy) (member src aliases))
                                     (adjoin dst aliases) (remove dst aliases))))))))))
      returned)))

(defun specialize-aggregate-call (core definition allocation op shape resolve)
  (let* ((reader (funcall resolve (1+ (fourth op)) 1))
         (count (length (cddddr op)))
         (width (length (cddddr allocation)))
         (fields
           (case (second allocation)
             (:cons
              (when (> count 1)
                (return-from specialize-aggregate-call
                  (when (and (not (eq (second op) :call)) (shared-pair-reader-p reader count))
                    (emit-aggregate-reader core definition allocation op nil t
                                           (list :rooted-cons count)))))
              (mapcar (lambda (field) (if (eq :car field) 0 1))
                      (pair-reader-summary reader)))
             (:call
              (let ((layout (positional-instance-layout
                             (funcall resolve (1+ (fourth allocation)) 1) width)))
                (when layout
                  (setf shape (list :instance layout))
                  (instance-reader-fields reader layout width))))
             (:vector-call (vector-reader-summary reader (or (second shape) width) shape)))))
    (when (and fields (or (not (eq :call (second op))) (null (cdr fields))))
      (emit-aggregate-reader core definition allocation op fields
                             (find :poll (core-function-operations reader) :key #'second) shape))))

(defun immediate-invoker-p (core)
  ;; The closure may only be invoked, never published or inspected.
  (when (fixed-core-p core 1)
    (let ((target 0) (ops (core-function-operations core)))
      (loop while (eq :copy (second (first ops))) do
        (unless (eql target (fourth (first ops))) (return-from immediate-invoker-p nil))
        (setf target (third (pop ops))))
      (and (= 2 (length ops))
           (equal (cdar ops) (list :save-invoke nil target))
           (equal (cdadr ops) '(:return-saved))))))

(defun captured-value-reader-p (core)
  ;; The first CAR reads the environment, the second the lexical cell.
  ;; Only the captured value can leave the frame.
  (when (fixed-core-p core 0)
    (let ((ops (core-function-operations core)))
      (when (= 4 (length ops))
        (destructuring-bind (env cell value ret) ops
          (and (equal (cdr env) '(:environment 0))
               (eq (second cell) :car) (equal (cdddr cell) '(0))
               (eq (second value) :car) (equal (cdddr value) (list (third cell)))
               (equal (cdr ret) (list :return (third value)))))))))

(defun guarded-downward-capture (core definition resolve)
  ;; Follow the cell and environment created by LIFT-LAMBDA. Require
  ;; distinct destinations so a later write cannot change either edge.
  (let ((ops (core-function-operations core)))
    (when (and (eq :nil (second (first ops))) (null (nthcdr 8 ops))
               (equal (mapcar #'second ops)
                      '(:nil :cons :function :nil :cons :poll :closure :forward-call)))
      (destructuring-bind (zero cell fn end env poll closure call) ops
        (declare (ignore poll))
        (let ((body (fourth fn)) (sink (fourth call)))
          (when (and (< (fourth cell) (core-function-arity core))
                     (not (eql (fourth cell) (third zero)))
                     (= 6 (length (remove-duplicates
                                   (mapcar #'third (list zero cell fn end env closure)))))
                     (eql (fifth cell) (third zero))
                     (equal (cdddr env) (list (third cell) (third end)))
                     (equal (cdddr closure) (list (third fn) (third env)))
                     (equal (cddddr call) (list (third closure)))
                     (/= (1+ body) definition (1+ sink))
                     (immediate-invoker-p (funcall resolve (1+ sink) 1))
                     (captured-value-reader-p (funcall resolve (1+ body) 1)))
            (emit-aggregate-reader core definition cell call nil t
                                   (list :capture body (1+ (core-function-homes core))))))))))

;; V2 is a compiler-local, topologically ordered recipe. Native exits
;; consume it at emission time. No raw pointers or new FASL records.
(defstruct materialization (version 2) steps inputs double-words)

(defun projected-double-word (kind value)
  (when (and (consp value) (eq (first value) :words-double))
    (if (eq kind :double-low) (second value) (third value))))

(defun graph-projection (reader root)
  ;; A virtual value is its constructor with the input homes replaced
  ;; by earlier values. An integer denotes a real, tagged input home.
  (when (fixed-core-p reader 1)
    (let ((values (make-array (core-function-homes reader) :initial-element nil)))
      (setf (aref values 0) root)
      (loop for (op . tail) on (core-function-operations reader)
            for dst = (third op) do
        (case (second op)
          (:copy (setf (aref values dst) (aref values (fourth op))))
          (:constant (setf (aref values dst) (list :constant (fourth op))))
          ((:car :cdr)
           (let ((pair (aref values (fourth op))))
             (unless (and (consp pair) (eq (car pair) :cons)) (return nil))
             (setf (aref values dst) (if (eq (second op) :car) (second pair) (third pair)))))
          ((:double-low :double-high)
           (let ((word (projected-double-word (second op) (aref values (fourth op)))))
             (unless word (return nil))
             (setf (aref values dst) word)))
          (:svref
           (let ((vec (aref values (fourth op))) (index (aref values (fifth op))))
             (unless (and (consp vec) (eq (car vec) :elements)
                          (consp index) (eq (car index) :constant)
                          (<= 0 (second index)) (< (second index) (length (cdr vec))))
               (return nil))
             (setf (aref values dst) (nth (second index) (cdr vec)))))
          (:return
           (return (when (and (null tail) (= 3 (length op)))
                     (let ((value (aref values dst)))
                       (and (integerp value) value)))))
          (otherwise (return nil)))))))

(defun plan-graph-exit (core suffix definition resolve)
  (let ((values (make-array (core-function-homes core) :initial-element nil))
        (nodes 0) inputs steps words)
    (labels ((source (h)
               (or (aref values h) (progn (pushnew h inputs) h)))
             (bind (dst value)
               ;; Only fresh destinations. No cycles, overwritten inputs
               ;; or ambiguous identities across an assignment.
               (when (or (aref values dst) (member dst inputs)
                         (< dst (core-function-arity core)))
                 (return-from plan-graph-exit nil))
               (setf (aref values dst) value)))
      (loop for (op . tail) on suffix for dst = (third op) do
        (case (second op)
          (:cons
           (incf nodes)
           (bind dst (list :cons (source (fourth op)) (source (fifth op)))))
          (:copy (bind dst (source (fourth op))))
          (:poll (unless (member (second (first tail)) '(:vector-call :words-double)) (return nil)))
          (:words-double
           (unless (eq :poll (second (first steps))) (return nil))
           (let ((lo (source (fourth op))) (hi (source (fifth op))))
             (unless (and (integerp lo) (integerp hi)) (return nil))
             (pushnew lo words)
             (pushnew hi words)
             (incf nodes)
             (bind dst (list :words-double lo hi))))
          ((:double-low :double-high)
           (let ((leaf (projected-double-word (second op) (aref values (fourth op)))))
             (when (and leaf (= 1 (length tail)) (equal (cdar tail) (list :return dst)))
               (return-from plan-graph-exit
                 (values (make-materialization :steps (nreverse steps) :inputs inputs
                                              :double-words words) op leaf))))
           (return nil))
          (:vector-call
           (unless (and (eq (fourth op) :elements) (eq :poll (second (first steps))))
             (return nil))
           (incf nodes)
           (bind dst (cons :elements (mapcar #'source (cddddr op)))))
          ((:call :save-call :forward-call)
           (when (and (or words (> nodes 1)) (= (length op) 5)
                      (/= definition (1+ (fourth op)))
                      (not (member (first op) (core-function-notinline core)))
                      (case (second op)
                        (:forward-call (null tail))
                        (:call (and (= 1 (length tail)) (equal (cdar tail) (list :return dst))))
                        (:save-call (and (= 1 (length tail)) (equal (cdar tail) '(:return-saved))))))
             (let* ((root (aref values (fifth op)))
                    (leaf (and (consp root)
                               (graph-projection (funcall resolve (1+ (fourth op)) 1) root))))
               (when leaf
                 (return-from plan-graph-exit
                   (values (make-materialization :steps (nreverse steps) :inputs inputs
                                                 :double-words words) op leaf)))))
           (return nil))
          (otherwise (return nil)))
        (push op steps)))))

(defun emit-graph-exit (core definition suffix graph call leaf osr bank)
  (assert (= 2 (materialization-version graph)))
  (let* ((body (copy-core-function core))
         (ops (core-function-operations core))
         (site (let ((last-id 0))
                 (dolist (op ops (1+ last-id))
                   (when (> (first op) last-id) (setf last-id (first op))))))
         (slot (unless (member (second call) '(:double-low :double-high)) (fourth call)))
         (miss (gensym))
         (inputs (materialization-inputs graph)))
    (setf (core-function-operations body)
          (append (ldiff ops suffix)
                  (list (list* site :inline-guard (or slot 0) inputs) (list (1+ site) :return leaf))))
    (let* ((machine (if osr
                        (build-osr-machine body definition 1 :x64 bank)
                        (build-assigned-machine body definition 1 :target :x64)))
           (plan (machine-function-assignment machine))
           (recipe (gethash (list definition 1 site :before) (assignment-recipes plan))))
      (unless (and recipe (zerop (frame-recipe-depth recipe))
                   (every (lambda (h) (assoc h (frame-recipe-sources recipe))) inputs))
        (return-from emit-graph-exit nil))
      (flet ((guard (kind id c load store)
               (ecase kind
                 (:guard
                  (assert (= id site))
                  ;; Match the constructor's unsigned 32-bit checks, including
                  ;; an unused half. Only R11 is scratch until all guards pass.
                  (dolist (home (materialization-double-words graph))
                    (encode-assigned-move c (core-function-homes core) load store '(:reg 11)
                                          (second (assoc home (frame-recipe-sources recipe))))
                    (egcl.abi::octets c #x41 #xf6 #xc3 1 #x0f #x85)
                    (egcl.abi::reference c 0 miss)
                    (egcl.abi::octets c #x49 #xc1 #xeb 33 #x0f #x85)
                    (egcl.abi::reference c 0 miss))
                  (when slot
                    (x64-guard-binding c slot miss)))
                 ;; Earlier OSR arithmetic can fail before any virtual object exists.
                 (:exit
                  (let ((state (gethash (list definition 1 id :before) (assignment-recipes plan))))
                    (assert state)
                    (emit-recipe-exit c core state id :before load store)))
                 (:stubs nil)))
             (recover (c load store emit)
               (egcl.abi::mark-label c miss)
               (restore-tagged-homes c core recipe load store)
               (dolist (step (materialization-steps graph)) (funcall emit step))
               (funcall emit (list (first call) :resume))
               (emit-frame-exit c (core-function-homes core) nil (first call) :before)))
        (if osr
            (let ((edges (osr-edges machine)))
              (values (emit-osr-target machine edges :inline-encoder #'guard :recovery #'recover)
                      edges))
            (emit-assigned-x64 machine :inline-encoder #'guard :recovery #'recover))))))

(defun guarded-graph-reader (core definition resolve &key osr bank)
  (unless (or (core-function-minimum core) (core-function-rest-p core))
    (loop for suffix on (core-function-operations core) for op = (second (first suffix)) do
      (cond ((or (and (eq op :poll) (eq (second (second suffix)) :words-double))
                 (and (or (eq op :cons)
                          (and (eq op :poll) (eq (second (second suffix)) :vector-call)))
                      (find-if (lambda (step) (member (second step) '(:cons :vector-call :words-double)))
                               (if (eq op :cons) (cdr suffix) (cddr suffix)))))
             (multiple-value-bind (graph call leaf) (plan-graph-exit core suffix definition resolve)
               (return (when graph (emit-graph-exit core definition suffix graph call leaf osr bank)))))
            ((member op '(:nil :constant :copy :character)))
            ((and osr (member op '(:label :jump :branch-eq :branch-nil :add :sub :poll))))
            (t (return nil))))))

(defun lower-double-accumulator (core &optional site operation (definition 0))
  (when (eq egcl.abi::*target-os* :windows) (return-from lower-double-accumulator nil))
  ;; Preserve the declaration checks before a counted loop. Only the
  ;; original entry can reach the new chunk, with index zero.
  (let* ((ops (core-function-operations core))
         (arity (core-function-arity core)) (h (core-function-homes core))
         (tail ops) (id 0) (chunk (gensym)) (finish (gensym)) (miss (gensym))
         (lo h) (hi (+ h 1)) (flag (+ h 2)) (zero (+ h 3))
         (next (+ h 4)) local literals)
    (labels ((check (ok) (unless ok (return-from lower-double-accumulator nil)))
             (take (kind)
               (let ((row (pop tail))) (check (eq (second row) kind)) row))
             (temporary (home)
               (and (<= arity home) (not (eql local home))))
             (literal (row)
               ;; A packed temporary can be reused by the second
               ;; operation. Keep each invariant in its own rooted home.
               (check (< next egcl.abi::+home-limit+))
               (push (list next (fourth row)) literals)
               (prog1 next (incf next)))
             (new (kind &rest args) (list* (incf id) kind args)))
      (check (and (plusp arity) (not (core-function-minimum core))
                  (not (core-function-rest-p core)) (< zero egcl.abi::+home-limit+)))
      (loop while (and tail (not (member (second (car tail)) '(:constant :copy)))) do
        (check (member (second (pop tail))
                       '(:symbol :fixnum-test :branch-nil :jump :label :call :numeric-failure))))
      ;; A local double accumulator is initialized once before the
      ;; bound. Leave construction in the prefix, including its poll.
      (when (eq (second (car tail)) :constant)
        (let* ((low (take :constant)) (high (take :constant))
               (point (take :poll)) (box (take :words-double)) (copy (take :copy)))
          (declare (ignore point))
          (check (and (every #'temporary (mapcar #'third (list low high box copy)))
                      (equal (cdddr box) (list (third low) (third high)))
                      (eql (fourth copy) (third box))))
          (setf local (third copy))))
      (let* ((bound (take :copy)) (init (take :constant))
             (loop-tail tail) (head (take :label)) (poll (take :poll)) (test (take :exit-ge))
             ;; Direct arithmetic can save its left argument just like
             ;; a linked call. Preserve the copy on the fallback path.
             (arg (and (or site (eq (second (car tail)) :copy)) (take :copy)))
             (factor (and (not site) (eq (second (car tail)) :literal) (pop tail)))
             (call (and site (take :call)))
             (update
               (if site
                   (let ((saved (third arg)))
                     ;; Keep the original call in LOOP-TAIL for all misses.
                     (check (and (eql site (first call)) (= (length call) 6)
                                 (not (member site (core-function-notinline core)))
                                 (eql (fifth call) saved) (<= arity saved)
                                 (not (member saved (list (third bound) (third init))))))
                     (list site operation (third call) (fourth arg) (sixth call)))
                   (let ((row (pop tail)))
                     (when arg
                       (check (and (<= arity (third arg))
                                   (not (member (third arg) (list (third bound) (third init))))
                                   (eql (third arg) (fourth row)))))
                     row)))
             (saved (and (eq (second (car tail)) :copy)
                         (eq (second (second tail)) :literal) (pop tail)))
             (offset (and (eq (second (car tail)) :literal) (pop tail)))
             (adjust (and (member (second (car tail))
                                  '(:add :sub :rational-product :rational-divide))
                          (pop tail)))
             (bias (if offset (literal offset) (fifth adjust)))
             (write (take :copy))
             (limit (third bound)) (i (third init)) (tmp (third update))
             (left (if arg (fourth arg) (fourth update))) (right (fifth update))
             ;; INCF may preserve the value of SETQ in a temporary.
             (copy (third write))
             (acc (if (or (< copy arity) (eql copy local)) copy
                      (let ((store (take :copy)))
                        (check (and (not (member copy (list limit i)))
                                    (eql (fourth store) copy)))
                        (third store))))
             (operand (if (eql left acc) right left))
             (term (if factor (literal factor) operand)))
        (declare (ignore poll))
        (check (if local (eql local acc) (< acc arity)))
        (dolist (row (list arg factor saved offset))
          (when row
            (check (and (temporary (third row)) (not (member (third row) (list i limit)))))))
        (when factor
          (check (and (eql operand (third factor))
                      (or (null arg) (/= (third arg) (third factor))))))
        (when offset
          (check (and adjust (eql (fifth adjust) (third offset))
                      (/= (third offset) (if saved (third saved) tmp)))))
        (check (and (member (second update) '(:add :sub :rational-product :rational-divide))
                    (eql (fourth init) 0) (eql (third test) i) (eql (fourth test) limit)
                    (< (fourth bound) arity) (member acc (list left right))
                    (or factor (< term arity))
                    (temporary limit) (temporary i) (/= limit i)
                    (temporary tmp) (not (member tmp (list limit i)))
                    (eql (fourth write) (third (or adjust update)))))
        (when adjust
          (check (and (if saved
                          (and (eql (fourth saved) tmp) (eql (fourth adjust) (third saved)))
                          (eql (fourth adjust) tmp))
                      (or offset (< bias arity) (eql bias acc))
                      (temporary (third adjust)) (not (member (third adjust) (list limit i))))))
        (let* ((one (take :constant)) (advance (take :add)) (back (take :jump))
               (done (take :label)) (ret (take :return)) (step (third one))
               (body (copy-core-function core)))
          (check (and (eql (fourth one) 1) (temporary step) (not (member step (list limit i)))
                      (eql (third advance) i) (eql (fourth advance) i) (eql (fifth advance) step)
                      (eq (third back) (third head)) (eq (fifth test) (third done))
                      (equal (cdr ret) (list :return acc))
                      (or (null tail) (and (= (length tail) 2)
                                           (eq (second (car tail)) :label)
                                           (equal (cdadr tail) '(:return-saved))))))
          (dolist (op ops) (setf id (max id (first op))))
          (setf (core-function-homes body) next
                (core-function-operations body)
                (append (ldiff ops loop-tail)
                        (loop for (dst index) in (nreverse literals)
                              collect (new :literal dst index))
                        (list (new :constant zero 0) (new :copy lo zero) (new :copy hi zero)
                              (new :label chunk) (new :poll)
                              (apply #'new :double-reduce
                                     (list :scalar (second update)
                                           (cond ((eql acc term) :both)
                                                 ((eql acc right) :right)
                                                 (t :left))
                                           (fourth call) definition (second adjust))
                                     (list flag i lo hi) acc i limit lo hi term
                                     (when (and adjust (/= bias acc)) (list bias)))
                              (new :branch-nil flag miss) (new :branch-eq i limit finish)
                              (new :jump chunk) (new :label finish)
                              (new :words-double acc lo hi) (new :return acc)
                              (new :label miss) (new :branch-eq i zero (third head))
                              (new :words-double acc lo hi))
                        loop-tail))
          body)))))

;; Values in a run are either (:input home) or the zero-based index
;; of an earlier SSE result. Only speculate before the first effect.
(defun lower-double-run (core &optional choice original sampled-site)
  (when (eq egcl.abi::*target-os* :windows) (return-from lower-double-run nil))
  ;; Skip unrelated definitions before allocating the value table.
  (unless (or choice original
              (loop for op in (core-function-operations core)
                    unless (eq (second op) :copy)
                      return (member (second op) '(:add :sub :rational-product :rational-divide))))
    (return-from lower-double-run nil))
  (let* ((ops (core-function-operations core)) (tail ops)
         (arity (core-function-arity core)) (homes (core-function-homes core))
         (values (make-array homes :initial-element nil))
         (body (copy-core-function core)) (id 0) (next (1+ homes)) slot
         (slow (gensym)) (n 0) inputs steps pairs boxes fast projected)
    (labels ((decline () (return-from lower-double-run nil))
             (emit (kind &rest args) (push (list* (incf id) kind args) fast))
             (source (h)
               (or (aref values h)
                   (when (< h arity)
                     (pushnew h inputs)
                     (list :input h))
                   (decline)))
             (bind (h value)
               (when (or (< h arity) (aref values h)) (decline))
               (setf (aref values h) value))
             (words (index)
               (or (assoc index pairs)
                   (car (push (list index (prog1 next (incf next))
                                   (prog1 next (incf next))) pairs))))
             (materialize (h)
               (let ((v (aref values h)))
                 (cond ((null v))
                       ((consp v) (emit :copy h (second v)))
                       ((assoc v boxes) (emit :copy h (cdr (assoc v boxes))))
                       (t (let ((pair (words v)))
                            (emit :poll)
                            (emit :words-double h (second pair) (third pair))
                            (push (cons v h) boxes))))
                 ;; A materialized home stays live until its last alias.
                 (when v (setf (aref values h) :boxed)))))
      (when original
        ;; Only a leading guarded call followed by pure arithmetic.
        ;; A miss runs the unflattened caller with untouched arguments.
        (loop for op = (car tail) while (eq (second op) :copy)
              do (bind (third op) (source (fourth op))) (pop tail))
        (unless (eq (second (car tail)) :inline-guard) (decline))
        (setf slot (third (pop tail))))
      (when choice
        ;; One pure operation on each edge writes the same join home.
        ;; Only the taken arm executes, including its operand checks.
        (when (or (core-function-minimum core) (core-function-rest-p core)
                  (< (length ops) 10)) (decline))
        (let* ((test (pop tail)) (yes (pop tail)) (left (pop tail)) (jump (pop tail))
               (other (pop tail)) (no (pop tail)) (right (pop tail)) (join (pop tail))
               (flag (third test)) (home (third left)))
          (unless (and (eq (second test) :branch-nil) (< flag arity)
                       (eq (second jump) :jump)
                       (equal (cdr other) (list :label (fourth test)))
                       (equal (cdr join) (list :label (third jump)))
                       (eq (second left) :copy) (eql home (third right))
                       (eq (second right) :copy))
            (decline))
          (flet ((arm (op write)
                   (unless (and (member (second op) '(:add :sub :rational-product :rational-divide))
                                (>= (third op) arity) (eql (third op) (fourth write)))
                     (decline))
                   (list (second op) (source (fourth op)) (source (fifth op)))))
            (pushnew flag inputs)
            (push (list :choice flag (arm yes left) (arm no right)) steps)
            (bind home n)
            (incf n))))
      (loop while tail for op = (car tail) do
        (case (second op)
          (:copy (bind (third op) (source (fourth op))))
          ((:add :sub :rational-product :rational-divide)
           (when (>= n 7) (decline))
           (push (list (second op) (source (fourth op)) (source (fifth op))) steps)
           (bind (third op) n)
           (incf n))
          (otherwise (return)))
        (pop tail))
      (when original
        (unless (and (null (cdr tail)) (eq (second (car tail)) :return)
                     (= 3 (length (car tail))) (integerp (aref values (third (car tail)))))
          (decline))
        (setf ops (core-function-operations original)))
      (when choice
        ;; Keep the implicit DEFUN landing only in the original body.
        (unless (and (eq (second (car tail)) :return)
                     (or (null (cdr tail))
                         (and (= (length tail) 3) (eq (second (second tail)) :label)
                              (equal (cdr (third tail)) '(:return-saved)))))
          (decline))
        (setf tail (list (car tail))))
      ;; A resident DEFUN keeps its implicit BLOCK landing after the
      ;; return. Leave it to the original body when nothing jumps to it.
      (let ((landing (last tail 2)))
        (when (and (not choice) (cddr tail)
                   (eq (second (first landing)) :label)
                   (equal (cdr (second landing)) '(:return-saved))
                   (eq (second (car (last tail 3))) :return)
                   (not (loop for op in ops
                              thereis (and (not (eq op (first landing)))
                                           (member (third (first landing)) (cddr op))))))
          (setf tail (butlast tail 2))))
      (unless (and (plusp n) tail (<= (length tail) 16)) (decline))
      (dolist (op ops) (when (> (first op) id) (setf id (first op))))
      ;; Forward tagged halves across unrelated calls and packet binds.
      ;; Only a real escape (including an argument or result) needs a box.
      (dolist (op tail)
        (let ((kind (second op)))
          (unless (member kind '(:call :save-call :forward-call :return :return-saved
                                 :bind-values :copy :poll :double-low :double-high))
            (decline))
          (multiple-value-bind (reads dst outs)
              (egcl.abi::decode-operands (egcl.abi::core-contract kind) (cddr op) homes)
            (when (or (and dst (or (< dst arity) (aref values dst)))
                      (some (lambda (h) (or (< h arity) (aref values h))) outs))
              (decline))
            (let ((v (and reads (aref values (first reads)))))
              (cond ((and (eq kind :copy) (integerp v)) (bind dst v))
                    ((and (member kind '(:double-low :double-high)) (integerp v))
                     (let ((pair (words v)))
                       (setf projected t)
                       (emit :copy dst (if (eq kind :double-low) (second pair) (third pair)))))
                    (t (dolist (h reads)
                         (unless (eq (aref values h) :boxed) (materialize h)))
                       (apply #'emit kind (cddr op))))))))
      (unless (and pairs (or projected (> n 1))
                   (<= next egcl.abi::+home-limit+))
        (decline))
      (setf pairs (nreverse pairs))
      (let* ((outputs (cons homes (loop for pair in pairs append (cdr pair))))
             ;; Only a sampled straight-line leaf can resume at its
             ;; original first operation with the original frame extent.
             (recovery (and sampled-site (not (or choice original slot
                                                   (core-function-minimum core)
                                                   (core-function-rest-p core)))
                            (null (cdr tail)) (eq (second (car tail)) :return)
                            (list homes (caar ops) sampled-site)))
             (run (list* (if recovery (caar ops) (incf id)) :double-run
                         (list* (nreverse steps) (mapcar #'first pairs)
                                (cond (recovery (list nil recovery)) (slot (list slot))))
                         outputs inputs)))
        (setf (core-function-homes body) next
              (core-function-operations body)
              (if recovery
                  (cons run (nreverse fast))
                  (append (list run (list (incf id) :branch-nil homes slow))
                          (nreverse fast) (list (list (incf id) :label slow)) ops))))
      body)))

(defun aggregate-call-site (core definition)
  ;; Helper import slots are local to the caller. A helper has no
  ;; corresponding global definition number in this name space.
  (unless (or (core-function-minimum core) (core-function-rest-p core))
    (let (allocation aliases shape copies)
      (loop for (op . more) on (core-function-operations core) do
        (case (second op)
          ((:cons :vector-call)
           (when allocation (return nil))
           (when (eq (second op) :vector-call)
             (case (fourth op)
               (:elements (unless (<= 1 (length (cddddr op)) 6) (return nil)))
               ((:string :octets :u16s :bits)
                (setf shape (packed-reader-shape (core-function-operations core) op
                                                 (core-function-homes core)))
                (unless shape (return nil)))
               (otherwise (return nil))))
           (setf allocation op aliases (list (third op))))
          (:copy
           (when allocation
             (let ((dst (third op)) (src (fourth op)))
               (cond ((member src aliases) (push dst aliases))
                     ((and (null definition) (eq (second allocation) :cons)
                           (>= dst (core-function-arity core)) (not (member dst aliases)))
                      ;; Only chase copies of existing parameters. A
                      ;; guard miss must resume before any of these moves.
                      (let ((home (or (cdr (assoc src copies)) src)))
                        (unless (< home (core-function-arity core)) (return nil))
                        (push (cons dst home) copies)))
                     (t (return nil))))))
          ((:poll :nil :constant :character) (when allocation (return nil)))
          ((:call :save-call :forward-call)
           (cond
             ((null allocation)
              (unless (and (eq :call (second op)) (third op)
                           (<= 1 (length (cddddr op)) 6)
                           (not (eql definition (1+ (fourth op))))
                           (not (member (first op) (core-function-notinline core))))
                (return nil))
              (setf allocation op aliases (list (third op))))
             (t
               (return
                 (when (and (<= 1 (length (cddddr op)) (if (eq (second allocation) :cons) 6 1))
                            (some (lambda (h) (member h aliases)) (cddddr op))
                            (not (eql definition (1+ (fourth op))))
                            (case (second op)
                              (:forward-call (null more))
                              (:call (and (= 1 (length more))
                                          (equal (cdar more) (list :return (third op)))))
                              (:save-call (and (= 1 (length more)) (eq :return-saved (second (car more)))))))
                   (let ((actuals (mapcar (lambda (h)
                                            (if (member h aliases) :pair
                                                (or (cdr (assoc h copies))
                                                    (and (< h (core-function-arity core)) h))))
                                          (cddddr op))))
                     (cond ((every (lambda (x) (eq x :pair)) actuals)
                            (values allocation op shape))
                           ((and (null definition) (eq (second allocation) :cons)
                                 (not (member nil actuals)))
                            (values allocation op shape actuals)))))))))
          (otherwise (return nil)))))))

(defun guarded-aggregate-reader (core definition resolve)
  ;; Only fixed-arity wrappers ending in a global reader call. Prove
  ;; that all intervening copies transfer the same fresh object.
  (unless (or (core-function-minimum core) (core-function-rest-p core))
    (let ((double (or (lower-double-run core) (lower-double-accumulator core)
                      (lower-double-reduction core))))
      (when double
        (return-from guarded-aggregate-reader
          (emit-assigned-x64 (build-assigned-machine double definition 1 :target :x64)))))
    (let ((graph (guarded-graph-reader core definition resolve)))
      (when graph (return-from guarded-aggregate-reader graph)))
    (let ((capture (guarded-downward-capture core definition resolve)))
      (when capture (return-from guarded-aggregate-reader capture)))
    (multiple-value-bind (allocation op shape) (aggregate-call-site core definition)
      (when allocation
        (specialize-aggregate-call core definition allocation op shape resolve)))))

(defun pair-result-operand-p (value fields actuals)
  (if (integerp value)
      (or (member value fields) (member value actuals))
      (and (consp value)
           (case (first value)
             (:nil (null (cdr value)))
             (:symbol (and (= (length value) 2) (typep (second value) '(unsigned-byte 32))))
             (:constant (and (= (length value) 2) (typep (second value) '(signed-byte 63))))
             (:character (and (= (length value) 2) (typep (second value) '(integer 0 #x10ffff))
                              (not (<= #xd800 (second value) #xdfff))))))))

(defun pair-results-valid-p (node fields actuals depth)
  (cond
    ((eq (first node) :if)
      (let ((test (second node)))
        (and (plusp depth) (= (length node) 4)
             (case (first test)
               (:branch-nil (= (length test) 2))
               (:branch-eq (= (length test) 3)))
             (every (lambda (h) (pair-result-operand-p h fields actuals))
                    (cdr test))
             (pair-results-valid-p (third node) fields actuals (1- depth))
             (pair-results-valid-p (fourth node) fields actuals (1- depth)))))
    ((eq (first node) :cons)
     (and (<= 4 (length node) 6)
          (member :pair (cdddr node))
          (every (lambda (h) (or (eq h :pair) (pair-result-operand-p h fields actuals)))
                 (cdr node))))
    (t (and (<= 1 (length node) 3)
            (every (lambda (h) (pair-result-operand-p h fields actuals)) node)))))

(defun emit-helper-pair (core slot results)
  (multiple-value-bind (allocation op shape actuals) (aggregate-call-site core nil)
    (declare (ignore shape))
    (when (and (eq (second allocation) :cons) (eq (second op) :forward-call)
               (eql (fourth op) slot)
               (or (null results)
                   (and (not (member (first op) (core-function-notinline core)))
                        (pair-results-valid-p results (cdddr allocation) actuals 2))))
      (emit-aggregate-reader core 1 allocation op nil (null results)
                             (list :rooted-cons (length (cddddr op)) actuals) t results))))

(defun x64-reader-forwarder (wrapper resolve)
  ;; (a b &optional c) -> (funcall (reader b) a b c). Prove the
  ;; default, argument order and multiple-value return from linked Core.
  ;; Home 3 holds the argument count and contributes to Core arity.
  (when (and wrapper (eql 4 (core-function-arity wrapper))
             (eql 2 (core-function-minimum wrapper)) (not (core-function-rest-p wrapper))
             (eql 10 (core-function-homes wrapper)) (null (core-function-types wrapper))
             (null (core-function-notinline wrapper)))
    (let* ((ops (core-function-operations wrapper)) (slot (fourth (sixth ops)))
           (label (fifth (second ops))))
      (when (and (integerp slot)
                 (equal (mapcar #'cdr ops)
                        `((:constant 4 3) (:branch-eq 4 3 ,label) (:nil 5)
                          (:copy 2 5) (:label ,label) (:call 6 ,slot 1)
                          (:copy 7 6) (:copy 8 0) (:copy 9 1)
                          (:save-invoke nil 7 8 9 2) (:return-saved))))
        (let* ((desc (instance-reader-descriptor (funcall resolve (1+ slot) 1 :structure)))
               (layout (x64-reader-layout desc)))
          (when layout (list slot layout (second desc))))))))

(defun x64-forwarded-call (c slot projection count imported)
  (destructuring-bind (reader layout field) projection
    (let ((miss (gensym)) (selected (gensym)))
      (x64-guard-binding c slot miss imported)
      ;; A helper's own slot numbers are local. Mark the nested slot
      ;; as belonging to the primary image for the publishing thread.
      (x64-guard-binding c (if imported (+ #x80000000 reader) reader)
                         miss (and imported (1+ reader)))
      ;; The receiver is RSI. Leave all arguments intact on every miss.
      (egcl.abi::octets c #x8d #x46 (- 256 egcl.abi::+instance-tag+)
                        #xa8 egcl.abi::+tag-mask+ #x0f #x85)
      (egcl.abi::reference c 0 miss)
      (egcl.abi::octets c #x81 #x7e (- 256 egcl.abi::+instance-tag+))
      (egcl.abi::little c layout 4)
      (egcl.abi::octets c #x0f #x85)
      (egcl.abi::reference c 0 miss)
      (egcl.abi::octets c #x48 #x8b #x86)
      (egcl.abi::little c (- (* 8 (1+ field)) egcl.abi::+instance-tag+) 4)
      (egcl.abi::check-rax-tag c egcl.abi::+callable-tag+ miss)
      (when (= count 2) (egcl.abi::octets c #x49 #x8b #x57 egcl.abi::+exec-nil+))
      (egcl.abi::octets c #xb9 3 0 0 0 #xe9)
      (egcl.abi::reference c 0 selected)
      (egcl.abi::mark-label c miss)
      selected)))

(defun x64-supplied-reader-home (cfg owner)
  ;; At full arity the entry count test jumps over the last default.
  ;; Only use that edge's SSA value when the other edge is reachable
  ;; solely from the failed count test. In particular, exclude loop phis.
  (let* ((core (cfg-core cfg)) (maximum (1- (core-function-arity core))))
    (when (and (core-function-minimum core) (eq :phi (ssa-name-origin owner)))
      (let* ((join (ssa-name-block owner))
             (index (position owner (bb-parameters join)))
             (entry (arc-to (first (bb-outgoing (cfg-entry cfg)))))
             (branch (car (last (bb-instructions entry))))
             (edges (bb-incoming join))
             (taken (find :eq edges :key #'arc-kind)))
        (when (and index (= (length edges) 2) taken (eq entry (arc-from taken))
                   (eq :branch-eq (instruction-op branch)))
          (let* ((other (arc-from (if (eq taken (first edges)) (second edges) (first edges))))
                 (count (second (instruction-inputs branch)))
                 (source (nth index (arc-arguments taken))))
            (when (and (= (length (bb-incoming other)) 1)
                       (eq entry (arc-from (first (bb-incoming other))))
                       (eq :next (arc-kind (first (bb-incoming other))))
                       (eql maximum (literal-step (first (instruction-inputs branch))))
                       (eq :entry (ssa-name-origin count)) (= maximum (ssa-name-variable count))
                       (eq :entry (ssa-name-origin source))
                       (<= (core-function-minimum core) (ssa-name-variable source))
                       (= (ssa-name-variable source) (1- maximum)))
              (ssa-name-variable source))))))))

(defun x64-reader-home (cfg input required)
  (let ((owner (copy-source input)))
    (if (and (eq (ssa-name-origin owner) :entry)
             (< (ssa-name-variable owner) required))
        (ssa-name-variable owner)
        (x64-supplied-reader-home cfg owner))))

(defun x64-buffer-prefix (core count)
  ;; Recognize only a probe that immediately returns the character on
  ;; success. No code in the (possibly very large) failure arm is cloned.
  (when (and (fixed-core-p core count) (null (core-function-types core)))
    (let* ((ops (core-function-operations core))
           (writep (= count 2))
           (probe (if writep (second ops) (first ops)))
           (copy (if writep (first ops) (second ops)))
           (desc (fourth probe))
           (test (third ops))
           (result (fourth ops)))
      (when (and (eq (second probe) :structure)
                 (if writep (eq (car desc) :buffer-write)
                     (and (= count 3) (member (car desc) '(:buffer-read :buffer-nonspace))))
                 (eq (second copy) :copy)
                 (>= (third copy) count)
                 (>= (third probe) count)
                 (if writep
                     (and (eql (fourth copy) 1)
                          (equal (cddddr probe) (list (third copy) 0)))
                     (and (equal (cddddr probe) '(0))
                          (eql (fourth copy) (third probe))))
                 (eq (second test) :branch-nil)
                 (eql (third test) (if writep (third probe) (third copy)))
                 (equal (cdr result) (list :return (if writep 0 (third copy)))))
        desc))))

(defun x64-inline-buffer (c slot desc imported multiple)
  ;; Preserve the staged call arguments across every miss. The writer
  ;; leaves RDI (the character) untouched. The reader also needs RDX.
  (let ((miss (gensym)) (hit (gensym))
        (readp (not (eq (car desc) :buffer-write))))
    (egcl.abi::octets c #x49 #x89 #xf1)
    (when readp (egcl.abi::octets c #x49 #x89 #xd0))
    (x64-guard-binding c slot miss imported)
    (egcl.abi::emit-buffer-character
     c desc (lambda (reg index)
              (if (zerop index)
                  (egcl.abi::octets c #x48 #x89 (if readp #xf8 #xf0))
                  (assert (= reg 7))))
     miss hit multiple)
    (egcl.abi::mark-label c miss)
    (egcl.abi::octets c #x4c #x89 #xce)
    (when readp (egcl.abi::octets c #x4c #x89 #xc2))
    (cons :result hit)))

(defun x64-linked-reader-plan (machine resolve &optional imports dynamic)
  ;; Only immutable DEFSTRUCT layouts follow an entry SSA value through
  ;; copies and collections. Never infer identity from a reused slot.
  (let* ((cfg (machine-function-cfg machine)) (core (cfg-core cfg))
         ;; Omitted optional arguments have no incoming value to test.
         ;; Rest collection can clobber the incoming argument registers.
         (required (or (core-function-minimum core) (core-function-arity core)))
         ;; The prologue saves a closure's environment before the entry
         ;; guard and the shared miss exit preserves that home.
         (eligible (not (or (core-function-rest-p core)
                            (cfg-origins cfg) (machine-function-entry-checks machine))))
         ;; Bound growth even in a parser with many cold call sites.
         (buffer-budget 3)
         (sites (make-hash-table)) (seen nil) (shared nil) (conflicts nil) writes sizes)
    (loop for block across (machine-function-blocks machine) do
      (dolist (op block)
        (let* ((inst (machine-op-source op)) (id (instruction-id inst)))
          (when (and eligible (eq (machine-op-opcode op) :guard-field))
            (let* ((desc (second (machine-op-immediate op)))
                   (layout (caar (third desc)))
                   (home (x64-reader-home cfg (car (last (machine-op-inputs op))) required))
                   (prior (assoc home seen)))
              (when home
                ;; Group only repeated stores. A lone writer keeps its
                ;; own size guard on the path where the store occurs.
                (when (eq (first desc) :write)
                  (let ((size (assoc home writes)) (need (+ 2 (second desc))))
                    (if size
                        (progn (setf (cdr size) (max need (cdr size))) (pushnew size sizes))
                        (push (cons home need) writes))))
                (cond ((not prior) (push (cons home layout) seen))
                      ((eql layout (cdr prior)) (pushnew prior shared))
                      (t (pushnew home conflicts))))))
          (when (and (case (instruction-op inst)
                       (:call (<= 1 (length (machine-op-inputs op)) 3))
                       ((:save-call :forward-call) (<= 2 (length (machine-op-inputs op)) 3)))
                     (not (member id (core-function-notinline core))))
            (let* ((slot (second (instruction-args inst)))
                   (definition (if imports
                                   (and (< slot (length imports)) (aref imports slot))
                                   (1+ slot)))
                   (unary (= 1 (length (machine-op-inputs op))))
                   (local (and unary (let ((d (cdr (assoc slot dynamic))))
                                       (unless (eq (car d) :write) d))))
                   (desc (or local (and unary definition (plusp definition)
                                        (instance-reader-descriptor
                                         (funcall resolve definition 1 :structure)))))
                   (layout (x64-reader-layout desc)))
              (when (and unary (not imports) (not desc))
                (let ((test (x64-predicate-descriptor (funcall resolve definition 1 :symbol))))
                  (when test
                    (setf (gethash id sites)
                          (list slot test (and eligible
                                               (x64-reader-home cfg (first (machine-op-inputs op))
                                                                required)))))))
              (when (equal local '(:read))
                (let ((origin (ssa-name-origin (copy-source (first (machine-op-inputs op))))))
                  (when (and (instruction-p origin) (eq (instruction-op origin) :symbol))
                    (setf (gethash id sites) (list slot local)))))
              ;; Only primary-result calls can use a writer. Saved calls
              ;; need a value count and their own packet handling.
              (when (and (eq (instruction-op inst) :call)
                         (= (length (machine-op-inputs op)) 2))
                (let ((writer (if imports (cdr (assoc slot dynamic))
                                  (x64-writer-descriptor
                                   (or (funcall resolve definition 1 :structure)
                                       (funcall resolve definition 1 :copy))))))
                  (when (eq (first writer) :write)
                    (setf (gethash id sites)
                          (list slot writer (and eligible
                                                 (x64-reader-home cfg (second (machine-op-inputs op))
                                                                  required))
                                (and imports 0))))))
              (when (and (plusp buffer-budget) (not unary) definition (plusp definition)
                         (not (gethash id sites)))
                (let* ((count (length (machine-op-inputs op)))
                       (body (funcall resolve definition 1 (if (= count 2) :copy :structure)))
                       (prefix (x64-buffer-prefix body count)))
                  (when prefix
                    (decf buffer-budget)
                    (setf (gethash id sites) (list slot prefix nil (and imports definition)
                                                   (not (eq (instruction-op inst) :call)))))))
              (when (and (not unary) definition (plusp definition) (not (gethash id sites)))
                (let ((projection (x64-reader-forwarder
                                   (funcall resolve definition 1 :reader-forwarder) resolve)))
                  (when projection
                    (setf (gethash id sites) (list slot projection nil (and imports definition))))))
              (when layout
                (let ((home (and eligible (x64-reader-home cfg (first (machine-op-inputs op))
                                                           required))))
                  ;; Zero selects a pinned helper, positive IDs select image bodies.
                  (setf (gethash id sites) (list slot desc home (and imports (if local 0 definition))))
                  (when home
                    (let ((prior (assoc home seen)))
                      (cond ((not prior) (push (cons home layout) seen))
                            ((eql layout (cdr prior)) (pushnew prior shared))
                            (t (pushnew home conflicts))))))))))))
    (flet ((conflict (pair) (member (car pair) conflicts)))
      (values sites (remove-if #'conflict shared) (remove-if #'conflict sizes)))))

(defun x64-capture-operation (core count product-import)
  ;; Only single-result leaves. A miss can replay the whole call because
  ;; no operation in this prefix has a visible effect.
  (cond ((and (zerop count) (captured-value-reader-p core)) :read)
        ;; The checked primitive has a failure slot and a separate return.
        ;; The original invoke handles non-fixnums and overflow on a miss.
        ((and (= count 1) (fixed-core-p core 1)
              (= 6 (length (core-function-operations core)))
              (null (core-function-notinline core))
              (member (mapcar #'cdr (core-function-operations core))
                      '(((:environment 1) (:car 3 1) (:copy 2 0) (:car 4 3)
                         (:rational-product 5 2 4 0) (:return 5))
                        ((:environment 1) (:car 2 1) (:car 3 2) (:copy 4 3)
                         (:rational-product 5 4 0 0) (:return 5)))
                      :test #'equal))
         :rational-product)
        ((and (= count 1) (fixed-core-p core 1)
              (= 5 (length (core-function-operations core))))
         ;; The fixed * helper is a tail call. Its first argument is
         ;; copied before the second is evaluated in either order.
         (when (and product-import (null (core-function-notinline core))
                    (member (mapcar #'cdr (core-function-operations core))
                            '(((:environment 1) (:car 3 1) (:copy 2 0) (:car 4 3)
                               (:forward-call nil 0 2 4))
                              ((:environment 1) (:car 2 1) (:car 3 2) (:copy 4 3)
                               (:forward-call nil 0 4 0)))
                            :test #'equal))
           (return-from x64-capture-operation :rational-product))
         (destructuring-bind (env cell value op ret) (core-function-operations core)
           (when (and (equal (cdr env) '(:environment 1))
                      (equal (cdr cell) '(:car 2 1))
                      (equal (cdr value) '(:car 3 2))
                      (member (second op) '(:add :sub))
                      (eql 4 (third op))
                      (equal (cdr ret) '(:return 4))
                      (not (member (first op) (core-function-notinline core))))
             (cond ((and (eql 3 (fourth op)) (eql 0 (fifth op))) (second op))
                   ((and (eql 0 (fourth op)) (eql 3 (fifth op)))
                    (if (eq :add (second op)) :add :argument-minus-capture))))))))

(defun x64-inline-capture (c slot definition operation)
  ;; RDI still holds the original argument on every failure edge.
  ;; The normal INVOKE reloads the target and owns the only call map.
  (let ((miss (gensym)) (hit (gensym)) (start (egcl.abi::pc c)))
    (flet ((fail (cc)
             (egcl.abi::octets c #x0f cc)
             (egcl.abi::reference c 0 miss)))
      (egcl.abi::octets c #x48 #x8b #x85)
      (egcl.abi::little c (* -8 (1+ slot)) 4)
      (x64-test-pointer-tag c 0 egcl.abi::+callable-tag+)
      (fail #x85)
      ;; A pinned descriptor has four words and no captured environment.
      (egcl.abi::octets c #x83 #x78 (- 4 egcl.abi::+callable-tag+) 5)
      (fail #x85)
      (egcl.abi::octets c #x81 #x78 (- (+ egcl.abi::+callable-version-offset+ 4)
                                        egcl.abi::+callable-tag+))
      (egcl.abi::little c definition 4)
      (fail #x85)
      (egcl.abi::octets c #x48 #x8b #x40 (- egcl.abi::+environment-offset+ egcl.abi::+callable-tag+))
      ;; Follow the actual environment and lexical cell on every hit.
      (dotimes (i 2)
        (x64-test-pointer-tag c 0 egcl.abi::+list-tag+)
        (fail #x85)
        (egcl.abi::octets c #x48 #x8b #x40 (- 256 egcl.abi::+list-tag+)))
      (unless (eq operation :read)
        (x64-test-fixnum c 0)
        (fail #x85)
        (x64-test-fixnum c 7)
        (fail #x85)
        (ecase operation
          ((:add :sub) (x64-rr c (if (eq operation :add) #x01 #x29) 0 7))
          (:argument-minus-capture
           ;; Preserve RDI for the miss. MOV leaves overflow intact.
           (x64-rr c #x89 11 7)
           (x64-rr c #x29 11 0)
           (x64-rr c #x89 0 11))
          (:rational-product
           ;; Untag the captured operand only. IMUL checks the tagged
           ;; result against the signed word range.
           (egcl.abi::octets c #x48 #xd1 #xf8 #x48 #x0f #xaf #xc7)))
        (fail #x80))
      (egcl.abi::octets c #xe9)
      (egcl.abi::reference c 0 hit)
      (egcl.abi::mark-label c miss)
      ;; One speculative call per helper. Count guards and the join
      ;; against the budget. A larger template must decline promotion.
      (assert (<= (- (egcl.abi::pc c) start) 128))
      hit)))

(defun x64-primary-values (body count)
  ;; The continuation in home zero is private. Track only argument
  ;; projections and immediate values through the short return prefix.
  (let ((ret (cdar (last body))) (locals nil))
    (unless (and (eq :return (first ret)) (<= (length (rest ret)) 3)
                 (<= (length body) 3))
      (return-from x64-primary-values nil))
    (flet ((source (home)
             (or (cdr (assoc home locals))
                 (and (<= 1 home) (< home count) (list :argument home))
                 (return-from x64-primary-values nil))))
      (dolist (inst (butlast body))
        (let ((dst (third inst)) (arg (fourth inst)))
          (unless (and (integerp dst) (>= dst count))
            (return-from x64-primary-values nil))
          (push (cons dst
                      (case (second inst)
                        (:copy (source arg))
                        (:nil '(:nil))
                        (:constant
                         (unless (typep arg 'fixnum) (return-from x64-primary-values nil))
                         (list :constant arg))
                        (otherwise (return-from x64-primary-values nil))))
                locals)))
      (cons :values (mapcar #'source (rest ret))))))

(defun x64-primary-operation (core count)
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
            (x64-primary-values body count))))))

(defun x64-inline-primary (c slot definition operation load-argument)
  ;; The dispatcher has already selected a line using the exact receiver
  ;; class and live method list. Guard the callable it actually selected.
  ;; A miss reloads the original arguments from their tagged homes.
  (let ((miss (gensym)) (hit (gensym)) (start (egcl.abi::pc c)))
    (flet ((fail (cc)
             (egcl.abi::octets c #x0f cc)
             (egcl.abi::reference c 0 miss)))
      (egcl.abi::octets c #x48 #x8b #x85)
      (egcl.abi::little c (* -8 (1+ slot)) 4)
      (x64-test-pointer-tag c 0 egcl.abi::+callable-tag+)
      (fail #x85)
      (egcl.abi::octets c #x81 #x78 (- (+ egcl.abi::+callable-version-offset+ 4)
                                        egcl.abi::+callable-tag+))
      (egcl.abi::little c definition 4)
      (fail #x85)
      (ecase (first operation)
        (:values
         ;; All sources remain in tagged homes, even for repeated or
         ;; permuted results. Zero values still require NIL in RAX.
         (loop for value in (or (rest operation) '((:nil)))
               for reg in (list egcl.abi::+x64-results-0+ egcl.abi::+x64-results-1+
                                egcl.abi::+x64-results-2+) do
           (ecase (first value)
             (:argument (funcall load-argument reg (second value)))
             (:constant (x64-load-fixnum c reg (second value)))
             (:nil (egcl.abi::octets c (if (< reg 8) #x49 #x4d) #x8b
                                     (+ #x47 (* 8 (mod reg 8))) egcl.abi::+exec-nil+)))))
        ((:add :sub)
         (funcall load-argument 0 2)
         (x64-test-fixnum c 0)
         (fail #x85)
         (if (typep (second operation) '(signed-byte 31))
             (x64-arithmetic-immediate c (first operation) 0 (ash (second operation) 1))
             (progn
               (x64-load-fixnum c 11 (second operation))
               (x64-rr c (if (eq (first operation) :add) #x01 #x29) 0 11)))
         (fail #x80)))
      ;; RETURN-SAVED forwards the result registers, including RCX.
      ;; The dispatch probe used RCX for its hit counter address.
      (egcl.abi::octets c #xb9 (if (eq :values (first operation)) (length (rest operation)) 1)
                        0 0 0 #xf8 #xe9)
      (egcl.abi::reference c 0 hit)
      (egcl.abi::mark-label c miss)
      (assert (<= (- (egcl.abi::pc c) start) 128))
      hit)))

#+egcl
(defun emit-reader-t2 (machine &optional imports dynamic indirect stack-rest-site retry)
  (multiple-value-bind (readers layouts sizes) (x64-linked-reader-plan machine #'linked-core imports dynamic)
    (when retry (setf layouts nil sizes nil))
    (flet ((reader-guard (c id slot count &optional load-argument)
             (cond
               (load-argument
                (when (and (eql id (first indirect)) (eq :primary (fourth indirect)))
                  (let* ((core (unpack-core-fields 'callee (third indirect)))
                         (op (x64-primary-operation core count)))
                    (when op (x64-inline-primary c slot (second indirect) op load-argument)))))
               ((eql id (first indirect))
                (unless (eq :primary (fourth indirect))
                  (let* ((core (unpack-core-fields 'callee (third indirect)))
                         (op (x64-capture-operation core count (fifth indirect))))
                    (when op (x64-inline-capture c slot (second indirect) op)))))
               (t
                (let ((site (gethash id readers)))
                  (when (eql slot (first site))
                    (if (= count 1)
                        (x64-linked-reader c slot (second site) (cdr (assoc (third site) layouts))
                                           (fourth site))
                        (case (first (second site))
                          ((:buffer-read :buffer-write :buffer-nonspace)
                           (x64-inline-buffer c slot (second site) (fourth site) (fifth site)))
                          (:write
                           (x64-linked-writer c slot (second site)
                                              (cdr (assoc (third site) layouts)) (fourth site)))
                          (t (x64-forwarded-call c slot (second site) count (fourth site)))))))))))
      (emit-assigned-x64 machine :reader-guard #'reader-guard :reader-layouts layouts :reader-sizes sizes :reader-sites readers
                         :helper-backoff (not (null imports)) :stack-rest-site stack-rest-site))))

#+egcl
(defun compile-linked-t2 (definition revision observations)
  ;; Each triple contains a Core operation ID, fixnum-pair hits and
  ;; total samples (including all other bins). A hint selects a guarded
  ;; operation. It cannot discharge the guard or prove a result range.
  (let ((core (linked-core definition revision)))
    (when core
      (when (= revision 1)
        (let ((special (guarded-aggregate-reader core definition #'linked-core)))
          (when special (return-from compile-linked-t2 (coerce special 'simple-vector)))))
      (flet ((emit (core stack-rest-site)
               (multiple-value-bind (cfg regions analysis) (build-analyzed-ssa core definition revision)
                 (let ((sites (apply-operand-observations cfg observations)))
                   (let ((machine (select-machine-function cfg regions analysis :x64 (and sites :profile))))
                     ;; Check loop-invariant argument tags once before the first
                     ;; effect. Liveness accounts for the new recovery edges.
                     (when sites (hoist-loop-guards machine analysis sites))
                     (let ((*prefer-ties* t))
                       (attach-assignment (attach-liveness machine) (register-bank :x64)))
                     (coerce (emit-reader-t2 machine nil nil nil stack-rest-site) 'simple-vector))))))
        ;; An exit to T1 shrinks the frame to T1's size and would drop a
        ;; stack rest area that live homes still point into. Keep the
        ;; stack list only when the body has no such exit.
        (let ((site (core-function-stack-rest-site core)))
          (or (and site
                   (let* ((*frame-exits* 0) (code (emit core site)))
                     (and (zerop *frame-exits*) code)))
              (emit (if site (linked-core definition revision) core) nil)))))))
