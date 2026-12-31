;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; T1 template steps shared by the AArch64, ppc64le and s390x emitters.
;;; Load after template.lisp and before template-arm64.lisp,
;;; template-ppc64le.lisp or template-s390x.lisp. s390x shares the steps
;;; whose instruction sequence it already matched; the rest of its
;;; templates use memory operands and stay in template-s390x.lisp.
;;;
;;; A step is written once over register roles and primitive emitters.
;;; Each port file fills a RISC-PORT and stores it in *RISC*. An image
;;; loads one port's templates, as it has one EMIT-BASELINE, so *RISC*
;;; names that port. A primitive emits exactly the instructions the
;;; port's own step used to emit, so the shared step writes the same
;;; bytes.
(in-package #:egcl.abi)

;;; NAME names the port in errors.
;;;
;;; Register roles, named for their use in a template step (AArch64,
;;; ppc64le, s390x):
;;;   OBJ   the object, operand and result (X0, r3, R2)
;;;   IDX   the tagged index and the layout scratch (X9, r12, R8)
;;;   ARG   a second value (X1, r4, R3)
;;;   AUX   the argument count, scratch inside a step (X6, r9, R0)
;;;   TMP   private to one step (X16, r14, none)
;;;   EXEC  the execution (X28, r30, R13)
;;;   CALLABLE  the callee between its load and the call (X7, r10, R1)
;;;   FP, SP
;;;   ARGS  the C argument registers, first to last (X0-X5, r3-r8,
;;;         R2-R7); OBJ and ARG are the first two
;;;   LINK  bytes a callee may write above SP, where a helper's slice
;;;         of words starts (0, 32)
;;;
;;; Primitive emitters. Each takes the code buffer first. Conditions
;;; are the A64 names: :EQ :NE :LO :LS :HI :HS for unsigned compares,
;;; :LT :LE :GT :GE for signed ones, and :AL. A port whose compares fix
;;; their signedness, such as ppc64le, gets the signedness from the
;;; primitive that sets the flags.
;;;   LD, ST (rt base disp)      load or store a word
;;;   LAYOUT (reg tag into)      the 32-bit layout of the header at REG-TAG
;;;   MOV (rd rs)
;;;   ADD, SUB, OR, AND, XOR (rd ra rb)  RD = RA op RB
;;;   ADD-IMM (rd ra imm)        RD = RA + IMM, IMM a 16-bit signed value
;;;                              or a multiple of 65536 that fits 32 bits
;;;   AND-IMM (rd rs mask)       RD = RS & MASK, for the masks steps use;
;;;                              :NOT-1 clears the fixnum tag bit
;;;   LSL, LSR (rd rs n)         shift by a constant
;;;   LSR-REG (rd rs rb)         shift right by a register
;;;   ASR-REG (rd rs rb)         arithmetic shift right by a register
;;;   INSERT-LOW (rd imm)        set the low halfword of RD, known zero
;;;   CMP, CMP-SIGNED (ra rb)    unsigned or signed full-word compare
;;;   CMP-IMM, CMPL-IMM (ra imm) signed or unsigned compare with IMM
;;;   CMP-W-IMM (ra imm)         unsigned low-word compare
;;;   TEST-BITS (reg mask)       :EQ when no bit of MASK is set in REG
;;;   BRANCH (condition label)
;;;   CBZ, CBNZ (reg label)      branch on a zero or nonzero register
;;;   LOAD-TAGGED-DIFFERENCE (rd value base)
;;;   LOAD-INDEXED (size rt base index)   SIZE is 3, 2, 1, 0 or :S16
;;;   LOAD-NIL (reg), COMPARE-NIL (reg)
;;;   LOAD-CONSTANT (rd value)
;;;   CALL-HELPER (offset)       call the execution's helper at OFFSET
;;;   SP-ADJUST (bytes)          move SP by a multiple of 16
;;;   HOME (load reg home homes) load or store a frame home
;;;   STORE-INDEXED (size rs base index)  SIZE is 3, 1 or 0
;;;   LSL-REG (rd rs rb)         shift left by a register
;;;   AND-NOT (rd ra rb)         RD = RA & ~RB
;;;   LOW-HALF (rd rs)           RD = the low 32 bits of RS
;;;   DOUBLE-ADDRESS (rd)        RD = OBJ + 4*IDX, a double-vector element
;;;                              less its payload offset
;;;   STORE-DOUBLE (load-value failure)   store the boxed double that
;;;                              LOAD-VALUE leaves in ARG at that element
;;;   ST-PAIR (r1 r2 base disp)  store R1 at DISP and R2 at DISP+8
;;;   ZERO ()                    a register holding zero, after any setup
;;;   ENTRY ()                   NIL, or more work after a ranged entry
;;;                              saves its count
;;;
;;; Compound primitives. A port whose instructions take memory or
;;; immediate operands, such as s390x, gives its own; NIL composes the
;;; primitives above.
;;;   CMP-MEM (reg base disp)    CMP REG with the word at BASE+DISP (via TMP)
;;;   CMP-MEM-IMM (base disp imm)  CMP-IMM the word at BASE+DISP (via IDX)
;;;   BRANCH-NONZERO-MEM (base disp label)  CBNZ on the word (via TMP)
;;;   ADD-IF-FIXNUM (rd base disp skip)  add the word at BASE+DISP to RD
;;;                              unless it is odd, else branch to SKIP (via TMP)
;;;   ADD-TAG, REMOVE-TAG (rd tag)  set or clear the low tag of RD
;;;   ADD-W-IMM (rd imm)         RD += IMM, only the low word read after
;;;   TEST-SIGN (reg)            set the flags for a signed compare with zero
;;;   PUSH-PAIR (r1 r2)          push 16 bytes above the LINK area below SP
;;;                              that hold R1 and R2
;;;   POP-PAIR (r1 r2)           load R1 and R2 from them and pop them
;;;
;;; Steps of EMIT-BASELINE (see RISC-OPERATION):
;;;   LOAD-TAGGED (rd number)    RD = the tagged fixnum NUMBER
;;;   ROOT-LOAD (reg kind index) load a root of the code window
;;;   LD-W (rt base disp)        load a zero-extended 32-bit word
;;;   PROFILE (kind site)        count a profile event
;;;   HEAT                       the register PROFILE leaves the new count in
;;;   DECISION (condition target id)  branch on CONDITION, sampling the
;;;                              outcome when every site is profiled
;;;   RESULTS                    the registers of the first three values
;;;   EPILOGUE (status)          return with STATUS
;;;   INVOKE (body target cleanup &optional site)  call the callable in
;;;                              home TARGET, resolving a symbol out of line
;;;   COMBINE-VALUES (groups slot transfer frame &optional site invoke)
;;;                              call with the values of GROUPS as arguments
;;;   PUSH-SPREAD ()             below SP, reserve COUNT-6 words rounded up to
;;;                              16 bytes and copy the spread arguments past
;;;                              the sixth into them in order, COUNT in AUX
;;;                              and the spread vector in IDX
;;;                              (RISC-COMBINE-VALUES)
;;;   VECTOR-CALL (mode inputs homes failure transfer)  a vector step
;;;   STRUCTURE (descriptor inputs homes failure transfer)
;;;   LISTED-SITES               true when a list of sampled sites also
;;;                              samples their layouts and callables
;;;   NAMED-DISPATCH (slot transfer frame &optional site)  call the
;;;                              function in global SLOT
;;;   INLINE-CALL (body op id slot inputs)  NIL, or emit a fast path
;;;                              before the call and return the label
;;;                              that follows it
;;;   HELPER                     the register a helper's address is loaded into
;;;   MAPPED-CALL (kind return)  call HELPER with the execution, FP and the
;;;                              return address, which a fixup of KIND
;;;                              names, and map the return at label RETURN
;;;   JUMP-REGISTER (reg)
;;;   STORE-BARRIER ()           order a new object's fields before the
;;;                              store that publishes it
;;;   CONS-PREFIX (body id car cdr)  NIL, or emit a fast path before a
;;;                              CONS and return the label that follows it
;;;   CHECKED (op overflow)      OBJ op ARG for tagged fixnums, OP :ADD, :SUB
;;;                              or :RATIONAL-PRODUCT; branch to OVERFLOW
;;;                              unless the result fits, else return the
;;;                              register that holds it
;;;   ASH-RIGHT ()               OBJ = OBJ shifted right by the tagged count
;;;                              in ARG, below 63, with the tag bit clear
;;;   TRY-ASH (&optional proof)  NIL, or ASH of the tagged OBJ by the tagged
;;;                              count in IDX (the assigned :TRY-ASH leaf)
;;;   FRAME-TO-SP (frame)        SP = FP - FRAME, keeping the flags
;;;   PENDING-CONVERSION (transfer)  signal a pending error code as a
;;;                              condition in this frame's handlers
;;;
;;; Steps of the profile samplers (see RISC-PROFILE-STUBS):
;;;   KEY                        the register a sampler leaves its key in
;;;   ST-W (rs base disp)        store the low 32 bits of RS
;;;   MUL32, ADD32 (rd ra rb)    RD = RA op RB in the low 32 bits
;;;   ADD32-IMM (rd ra imm)      RD = RA + IMM in the low 32 bits
;;;   LSR32 (rd rs n)            RD = the low 32 bits of RS shifted right
;;;   CMP32 (ra rb)              unsigned compare of the low 32 bits
;;;   LOAD-RESERVED (rt base)    load the word at BASE and reserve it
;;;   STORE-CONDITIONAL (rs base retry)  store RS at BASE if still
;;;                              reserved, else branch to RETRY
;;;   STUB-SAVE (), STUB-RETURN ()  save OBJ and ARG below SP; restore
;;;                              them and return from the stub
(defstruct risc-port
  name obj idx arg aux tmp exec callable fp sp args link
  load-tagged root-load ld-w profile heat decision results epilogue invoke combine-values push-spread
  vector-call structure listed-sites named-dispatch inline-call helper mapped-call
  jump-register store-barrier cons-prefix checked ash-right try-ash frame-to-sp
  pending-conversion
  key st-w mul32 add32 add32-imm lsr32 cmp32 load-reserved store-conditional stub-save
  stub-return
  asr clz popcount mul mul-high
  ld st load-constant call-helper sp-adjust home store-indexed lsl-reg and-not low-half
  double-address store-double st-pair zero entry
  cmp-mem cmp-mem-imm branch-nonzero-mem add-if-fixnum add-tag remove-tag add-w-imm
  test-sign push-pair pop-pair layout mov add sub or and xor add-imm and-imm lsl lsr lsr-reg asr-reg insert-low
  cmp cmp-signed cmp-imm cmpl-imm cmp-w-imm test-bits branch cbz cbnz
  load-tagged-difference load-indexed load-nil compare-nil)

(defvar *risc* nil "The RISC-PORT of the loaded T1 templates.")

(defmacro with-risc-registers (&body body)
  `(let ((obj (risc-port-obj *risc*)) (idx (risc-port-idx *risc*))
         (arg (risc-port-arg *risc*)) (aux (risc-port-aux *risc*))
         (tmp (risc-port-tmp *risc*)) (exec (risc-port-exec *risc*))
         (callable (risc-port-callable *risc*))
         (fp (risc-port-fp *risc*)) (sp (risc-port-sp *risc*))
         (args (risc-port-args *risc*)))
     (declare (ignorable obj idx arg aux tmp exec callable fp sp args))
     ,@body))

;;; One operation of the stack-assigned T2 (select.lisp), which has
;;; proved it needs no guard. Leave the result in OBJ and return OBJ.
;;; LOAD-HOME (reg home) reads home A or B. :COPY reads A, :LITERAL
;;; tags IMM, and :ADD, :SUB and :LOGAND combine A with B or with the
;;; constant IMM in ARG.
(defun risc-stack-operation (c op load-home a b imm)
  (with-risc-registers
    (case op
      (:copy (funcall load-home obj a))
      (:literal (r-load-constant c obj (ldb (byte 64 0) (ash imm 1))))
      (t
       (funcall load-home obj a)
       (if imm
           (r-load-constant c arg (ldb (byte 64 0) imm))
           (funcall load-home arg b))
       (ecase op
         (:add (r-add c obj obj arg))
         (:sub (r-sub c obj obj arg))
         (:logand (r-and c obj obj arg)))))
    obj))

(defun r-ld (c rt base disp) (funcall (risc-port-ld *risc*) c rt base disp))
(defun r-st (c rs base disp) (funcall (risc-port-st *risc*) c rs base disp))
(defun r-load-constant (c rd value) (funcall (risc-port-load-constant *risc*) c rd value))
(defun r-call-helper (c offset) (funcall (risc-port-call-helper *risc*) c offset))
(defun r-sp-adjust (c bytes) (funcall (risc-port-sp-adjust *risc*) c bytes))
(defun r-home (c load reg home homes) (funcall (risc-port-home *risc*) c load reg home homes))
(defun r-store-indexed (c size rs base index)
  (funcall (risc-port-store-indexed *risc*) c size rs base index))
(defun r-lsl-reg (c rd rs rb) (funcall (risc-port-lsl-reg *risc*) c rd rs rb))
(defun r-and-not (c rd ra rb) (funcall (risc-port-and-not *risc*) c rd ra rb))
(defun r-low-half (c rd rs) (funcall (risc-port-low-half *risc*) c rd rs))
(defun r-double-address (c rd) (funcall (risc-port-double-address *risc*) c rd))
(defun r-store-double (c load-value failure)
  (funcall (risc-port-store-double *risc*) c load-value failure))
(defun r-st-pair (c r1 r2 base disp) (funcall (risc-port-st-pair *risc*) c r1 r2 base disp))
(defun r-layout (c reg tag &optional (into (risc-port-idx *risc*)))
  (funcall (risc-port-layout *risc*) c reg tag into))
(defun r-mov (c rd rs) (funcall (risc-port-mov *risc*) c rd rs))
(defun r-add (c rd ra rb) (funcall (risc-port-add *risc*) c rd ra rb))
(defun r-sub (c rd ra rb) (funcall (risc-port-sub *risc*) c rd ra rb))
(defun r-or (c rd ra rb) (funcall (risc-port-or *risc*) c rd ra rb))
(defun r-and (c rd ra rb) (funcall (risc-port-and *risc*) c rd ra rb))
(defun r-xor (c rd ra rb) (funcall (risc-port-xor *risc*) c rd ra rb))
(defun r-add-imm (c rd ra imm) (funcall (risc-port-add-imm *risc*) c rd ra imm))
(defun r-and-imm (c rd rs mask) (funcall (risc-port-and-imm *risc*) c rd rs mask))
(defun r-lsl (c rd rs n) (funcall (risc-port-lsl *risc*) c rd rs n))
(defun r-lsr (c rd rs n) (funcall (risc-port-lsr *risc*) c rd rs n))
(defun r-lsr-reg (c rd rs rb) (funcall (risc-port-lsr-reg *risc*) c rd rs rb))
(defun r-asr-reg (c rd rs rb) (funcall (risc-port-asr-reg *risc*) c rd rs rb))
(defun r-insert-low (c rd imm) (funcall (risc-port-insert-low *risc*) c rd imm))
(defun r-cmp (c ra rb) (funcall (risc-port-cmp *risc*) c ra rb))
(defun r-cmp-signed (c ra rb) (funcall (risc-port-cmp-signed *risc*) c ra rb))
(defun r-cmp-imm (c ra imm) (funcall (risc-port-cmp-imm *risc*) c ra imm))
(defun r-cmpl-imm (c ra imm) (funcall (risc-port-cmpl-imm *risc*) c ra imm))
(defun r-cmp-w-imm (c ra imm) (funcall (risc-port-cmp-w-imm *risc*) c ra imm))
(defun r-test-bits (c reg mask) (funcall (risc-port-test-bits *risc*) c reg mask))
(defun r-branch (c condition label) (funcall (risc-port-branch *risc*) c condition label))
(defun r-cbz (c reg label) (funcall (risc-port-cbz *risc*) c reg label))
(defun r-cbnz (c reg label) (funcall (risc-port-cbnz *risc*) c reg label))
(defun r-load-tagged-difference (c rd value &optional (base 0))
  (funcall (risc-port-load-tagged-difference *risc*) c rd value base))
(defun r-load-indexed (c size rt base index)
  (funcall (risc-port-load-indexed *risc*) c size rt base index))
(defun r-load-tagged (c rd number) (funcall (risc-port-load-tagged *risc*) c rd number))
(defun r-root-load (c reg kind index) (funcall (risc-port-root-load *risc*) c reg kind index))
(defun r-ld-w (c rt base disp) (funcall (risc-port-ld-w *risc*) c rt base disp))
(defun r-profile (c kind site) (funcall (risc-port-profile *risc*) c kind site))
(defun r-decision (c condition target id)
  (funcall (risc-port-decision *risc*) c condition target id))
(defun r-epilogue (c status) (funcall (risc-port-epilogue *risc*) c status))
(defun r-invoke (c body target cleanup &optional site)
  (funcall (risc-port-invoke *risc*) c body target cleanup site))
(defun r-combine-values (c groups slot transfer frame &optional site invoke)
  (funcall (risc-port-combine-values *risc*) c groups slot transfer frame site invoke))
(defun r-vector-call (c mode inputs homes failure transfer)
  (funcall (risc-port-vector-call *risc*) c mode inputs homes failure transfer))
(defun r-structure (c descriptor inputs homes failure transfer)
  (with-risc-registers
    (case (first descriptor)
      (:layout-id (r-load-tagged c obj (second descriptor)))
      (:layout-of
       (let ((miss (gensym)) (done (gensym)))
         (r-home c t obj (first inputs) homes)
         (risc-check-tag c +instance-tag+ miss)
         (r-layout c obj +instance-tag+)
         (r-lsl c obj idx 1)
         (r-branch c :al done)
         (mark-label c miss)
         (r-load-nil c obj)
         (mark-label c done)))
      (otherwise
       (funcall (risc-port-structure *risc*) c descriptor inputs homes failure transfer)))))
(defun r-named-dispatch (c slot transfer frame &optional site)
  (funcall (risc-port-named-dispatch *risc*) c slot transfer frame site))
(defun r-mapped-call (c kind return) (funcall (risc-port-mapped-call *risc*) c kind return))
(defun r-jump-register (c reg) (funcall (risc-port-jump-register *risc*) c reg))
(defun r-checked (c op overflow) (funcall (risc-port-checked *risc*) c op overflow))
(defun r-st-w (c rs base disp) (funcall (risc-port-st-w *risc*) c rs base disp))
(defun r-mul32 (c rd ra rb) (funcall (risc-port-mul32 *risc*) c rd ra rb))
(defun r-add32 (c rd ra rb) (funcall (risc-port-add32 *risc*) c rd ra rb))
(defun r-add32-imm (c rd ra imm) (funcall (risc-port-add32-imm *risc*) c rd ra imm))
(defun r-lsr32 (c rd rs n) (funcall (risc-port-lsr32 *risc*) c rd rs n))
(defun r-cmp32 (c ra rb) (funcall (risc-port-cmp32 *risc*) c ra rb))
(defun r-load-nil (c reg) (funcall (risc-port-load-nil *risc*) c reg))
(defun r-compare-nil (c reg) (funcall (risc-port-compare-nil *risc*) c reg))

(defun r-cmp-mem (c reg base disp)
  (let ((own (risc-port-cmp-mem *risc*)) (tmp (risc-port-tmp *risc*)))
    (cond (own (funcall own c reg base disp))
          (t (r-ld c tmp base disp) (r-cmp c reg tmp)))))
(defun r-cmp-mem-imm (c base disp imm)
  (let ((own (risc-port-cmp-mem-imm *risc*)) (idx (risc-port-idx *risc*)))
    (cond (own (funcall own c base disp imm))
          (t (r-ld c idx base disp) (r-cmp-imm c idx imm)))))
(defun r-branch-nonzero-mem (c base disp label)
  (let ((own (risc-port-branch-nonzero-mem *risc*)) (tmp (risc-port-tmp *risc*)))
    (cond (own (funcall own c base disp label))
          (t (r-ld c tmp base disp) (r-cbnz c tmp label)))))
(defun r-add-if-fixnum (c rd base disp skip)
  (let ((own (risc-port-add-if-fixnum *risc*)) (tmp (risc-port-tmp *risc*)))
    (cond (own (funcall own c rd base disp skip))
          (t (r-ld c tmp base disp)
             (r-test-bits c tmp 1)
             (r-branch c :ne skip)
             (r-add c rd rd tmp)))))
(defun r-add-tag (c rd tag)
  (let ((own (risc-port-add-tag *risc*)))
    (if own (funcall own c rd tag) (r-add-imm c rd rd tag))))
(defun r-remove-tag (c rd tag)
  (let ((own (risc-port-remove-tag *risc*)))
    (if own (funcall own c rd tag) (r-add-imm c rd rd (- tag)))))
(defun r-test-sign (c reg)
  (let ((own (risc-port-test-sign *risc*)))
    (if own (funcall own c reg) (r-cmp-imm c reg 0))))
(defun r-add-w-imm (c rd imm)
  (let ((own (risc-port-add-w-imm *risc*)))
    (if own (funcall own c rd imm) (r-add-imm c rd rd imm))))
(defun r-push-pair (c r1 r2)
  (let ((own (risc-port-push-pair *risc*)) (link (risc-port-link *risc*)))
    (if own
        (funcall own c r1 r2)
        (progn (r-sp-adjust c (- (+ link 16)))
               (r-st-pair c r1 r2 (risc-port-sp *risc*) link)))))
(defun r-pop-pair (c r1 r2)
  (let ((own (risc-port-pop-pair *risc*)) (link (risc-port-link *risc*))
        (sp (risc-port-sp *risc*)))
    (if own
        (funcall own c r1 r2)
        (progn (r-ld c r1 sp link)
               (r-ld c r2 sp (+ link 8))
               (r-drop-pair c)))))
(defun r-drop-pair (c)
  ;; Pop a pushed pair without loading it.
  (r-sp-adjust c (+ (risc-port-link *risc*) 16)))

;;; AArch64 logical immediates, for template-arm64.lisp.
(defun a64-logical-immediate (value)
  "Return the N:immr:imms field encoding VALUE as a 64-bit logical immediate,
or NIL. An encodable value repeats an element of 2 to 64 bits that is a
rotated run of ones; all-zero and all-one words are not encodable."
  (setf value (ldb (byte 64 0) value))
  (loop for width in '(2 4 8 16 32 64)
        for mask = (1- (ash 1 width)) for element = (logand mask value)
        when (and (< 0 element mask)
                  (= value (* element (/ #xffffffffffffffff mask))))
          do (dotimes (r width)
               ;; Rotating the element left by R gives a low run of ones,
               ;; so the encoded rotate-right amount is R.
               (let ((rotated (logand mask (logior (ash element r) (ash element (- r width))))))
                 (when (zerop (logand rotated (1+ rotated)))
                   (return-from a64-logical-immediate
                     (logior (if (= width 64) #x400000 0) (ash r 16)
                             (ash (logior (logand 63 (* -2 width)) (1- (logcount element))) 10))))))))

;;; Tags and fixnums.

(defun risc-check-tag (c tag failure)
  ;; IDX = OBJ & tag mask. Branch to FAILURE unless it equals TAG.
  (with-risc-registers
    (r-and-imm c idx obj 15)
    (r-cmp-imm c idx tag)
    (r-branch c :ne failure)))

(defun risc-single-cast (c op failure)
  ;; OBJ holds the operand. A tagged unsigned word is in [0, 2^33) and
  ;; even. Integer shifts preserve every NaN payload, signaling ones too.
  (with-risc-registers
    (ecase op
      (:bits-single
       (r-test-bits c obj 1)
       (r-branch c :ne failure)
       (r-lsr c idx obj 33)
       (r-cbnz c idx failure)
       (r-lsl c obj obj 31)
       (r-insert-low c obj +single-tag+))
      (:single-bits
       (r-cmp-w-imm c obj +single-tag+)
       (r-branch c :ne failure)
       (r-lsr c obj obj 31)))))

(defun risc-bit-address (c)
  ;; IDX holds the tagged index 2I. Leave the byte offset I/8 in IDX and
  ;; the bit number I mod 8 in AUX.
  (with-risc-registers
    (r-lsr c idx idx 1)
    (r-and-imm c aux idx 7)
    (r-lsr c idx idx 3)))

(defun risc-check-simple-string (c failure)
  (with-risc-registers
    (risc-check-tag c +heap-tag+ failure)
    (assert (= (1+ +string-layout+) +latin1-string-layout+ (1- +bmp-string-layout+)))
    (r-layout c obj +heap-tag+)
    (r-add-w-imm c idx (- +string-layout+))
    (r-cmp-w-imm c idx 3)
    (r-branch c :hs failure)))

(defun risc-fixnum-pair (c failure)
  ;; Both OBJ and ARG are fixnums when neither low tag bit is set.
  (with-risc-registers
    (r-or c idx obj arg)
    (r-test-bits c idx 1)
    (r-branch c :ne failure)))

(defun risc-fixnum-guard (c low high miss)
  ;; OBJ carries the operand. After the tag check an unsigned range
  ;; test of the offset value also rejects values below LOW.
  (check-type low (signed-byte 63))
  (check-type high (signed-byte 63))
  (assert (<= low high))
  (with-risc-registers
    (r-test-bits c obj 1)
    (r-branch c :ne miss)
    (unless (and (= low -4611686018427387904) (= high 4611686018427387903))
      (unless (zerop low)
        (r-load-tagged-difference c idx low)
        (r-sub c obj obj idx))
      (r-load-tagged-difference c idx high low)
      (r-cmp c idx obj)
      (r-branch c :lo miss))))

(defun risc-code-char (c failure)
  ;; OBJ holds a tagged fixnum. Leave its character, or NIL for a
  ;; surrogate, in OBJ. IDX is scratch.
  (with-risc-registers
    (let ((scalar (gensym)) (done (gensym)))
      (risc-fixnum-guard c 0 #x10ffff failure)
      ;; All surrogate code points share the same high bits.
      (r-lsr c idx obj 12)
      (r-cmp-imm c idx 27)
      (r-branch c :ne scalar)
      (r-load-nil c obj)
      (r-branch c :al done)
      (mark-label c scalar)
      (r-lsl c obj obj 3)
      (r-add-tag c obj +character-tag+)
      (mark-label c done))))

(defun risc-char-code (c failure)
  (with-risc-registers
    (risc-check-tag c +character-tag+ failure)
    ;; Remove the low tag and leave the scalar shifted once.
    (r-remove-tag c obj +character-tag+)
    (r-lsr c obj obj 3)))

;;; Arrays and structures. OBJ carries the object and result, IDX the
;;; tagged index and ARG a second value. Payloads start 16 bytes into
;;; the object. Elements load at their natural width.

(defun risc-unwrap-vector (c &optional size-done logical)
  ;; Type predicates follow the entire descriptor chain. Size queries
  ;; stop at the first descriptor: its fill pointer when LOGICAL and
  ;; active, otherwise its size, regardless of any parent's fill.
  (with-risc-registers
    (let ((again (gensym)) (plain (gensym)) (capacity (gensym)))
      (mark-label c again)
      (risc-check-tag c +instance-tag+ plain)
      (r-layout c obj +instance-tag+)
      (r-cmp-w-imm c idx +adjustable-vector-layout+)
      (r-branch c :ne plain)
      (cond (size-done
             (when logical
               (r-ld c idx obj (- 16 +instance-tag+))
               (r-compare-nil c idx)
               (r-branch c :eq capacity)
               (r-mov c obj idx)
               (r-branch c :al size-done)
               (mark-label c capacity))
             (r-ld c obj obj (- 32 +instance-tag+))
             (r-branch c :al size-done))
            (t (r-ld c obj obj (- 8 +instance-tag+))
               (r-branch c :al again)))
      (mark-label c plain))))

(defun risc-resolve-array-index (c load-index failure)
  ;; Leave the physical owner in OBJ and a tagged index in IDX. Each
  ;; descriptor bounds the index by its size and may add a displaced
  ;; fixnum offset. AUX and TMP are scratch, so the index survives.
  (with-risc-registers
    (let ((wrapper (gensym)) (again (gensym)) (owned (gensym)) (done (gensym)))
      (risc-check-tag c +heap-tag+ wrapper)               ; IDX = low tag
      (funcall load-index)
      (r-branch c :al done)
      (mark-label c wrapper)
      (r-cmp-imm c idx +instance-tag+)
      (r-branch c :ne failure)
      (funcall load-index)
      (mark-label c again)
      (r-layout c obj +instance-tag+ aux)
      (r-cmp-w-imm c aux +adjustable-vector-layout+)
      (r-branch c :ne failure)
      (r-cmp-mem c idx obj (- 32 +instance-tag+))
      (r-branch c :hs failure)
      ;; NIL is odd. Only displaced descriptors hold a fixnum offset.
      (r-add-if-fixnum c idx obj (- 40 +instance-tag+) owned)
      (mark-label c owned)
      (assert (and (= 0 (logand 2 +instance-tag+)) (= 2 (logand 2 +heap-tag+))))
      (r-ld c obj obj (- 8 +instance-tag+))               ; storage link
      (r-test-bits c obj 2)
      (r-branch c :eq again)                              ; another descriptor
      (mark-label c done))))

(defun risc-check-string-layout (c failure)
  ;; The heap tag is already checked. AUX is scratch; IDX keeps the index.
  (with-risc-registers
    (r-layout c obj +heap-tag+ aux)
    (r-cmp-w-imm c aux +string-layout+)
    (r-branch c :lo failure)
    (r-cmp-w-imm c aux +bmp-string-layout+)
    (r-branch c :hi failure)))

(defun risc-check-octet-vector (c failure)
  (with-risc-registers
    (risc-unwrap-vector c)
    (risc-check-tag c +heap-tag+ failure)
    (r-layout c obj +heap-tag+)
    (r-cmp-w-imm c idx +octet-vector-layout+)
    (r-branch c :ne failure)))

(defun risc-check-array-index (c load-index failure)
  (with-risc-registers
    (funcall load-index)                                  ; IDX = tagged index
    (r-test-bits c idx 1)
    (r-branch c :ne failure)
    ;; Unsigned comparison with the tagged length rejects negatives too.
    (r-cmp-mem c idx obj (- 8 +heap-tag+))
    (r-branch c :hs failure)))

(defun risc-array-payload (c layout)
  ;; OBJ is the checked owner and IDX the tagged index 2I. The element
  ;; replaces OBJ before any safepoint can see an interior address.
  (with-risc-registers
    (r-add-imm c tmp obj (- 16 +heap-tag+))
    (cond ((= layout +simple-vector-layout+)
           (r-lsl c idx idx 2)
           (r-load-indexed c 3 obj tmp idx))
          ((= layout +string-layout+)
           (r-lsl c idx idx 1)
           (r-load-indexed c 2 obj tmp idx))
          ((= layout +i16-vector-layout+) (r-load-indexed c :s16 obj tmp idx))
          ((or (= layout +bmp-string-layout+) (= layout +u16-vector-layout+))
           (r-load-indexed c 1 obj tmp idx))
          ((= layout +bit-vector-layout+)
           (risc-bit-address c)
           (r-load-indexed c 0 obj tmp idx)
           (r-lsr-reg c obj obj aux)
           (r-and-imm c obj obj 1))
          (t (assert (or (= layout +latin1-string-layout+) (= layout +octet-vector-layout+)))
             (r-lsr c idx idx 1)
             (r-load-indexed c 0 obj tmp idx)))))

(defun risc-array-tag (c layout)
  (with-risc-registers
    (cond ((or (= layout +octet-vector-layout+) (= layout +u16-vector-layout+)
               (= layout +i16-vector-layout+) (= layout +bit-vector-layout+))
           (r-lsl c obj obj 1))
          ((/= layout +simple-vector-layout+)
           (r-lsl c obj obj 4)
           (r-add-tag c obj +character-tag+)))))

(defun risc-string-ref (c load-index failure &optional unwrapped)
  (with-risc-registers
    (unless unwrapped (risc-resolve-array-index c load-index failure))
    (let ((narrow (gensym)) (medium (gensym)) (tag (gensym)))
      (flet ((if-layout (layout label)
               (r-layout c obj +heap-tag+ aux)
               (r-cmp-w-imm c aux layout)
               (r-branch c :eq label)))
        (risc-check-string-layout c failure)
        (risc-check-array-index c (lambda ()) failure)
        (if-layout +latin1-string-layout+ narrow)
        (if-layout +bmp-string-layout+ medium)
        (risc-array-payload c +string-layout+)
        (r-branch c :al tag)
        (mark-label c medium)
        (risc-array-payload c +bmp-string-layout+)
        (r-branch c :al tag)
        (mark-label c narrow)
        (risc-array-payload c +latin1-string-layout+)
        (mark-label c tag)
        (risc-array-tag c +string-layout+)))))

(defun risc-tag-test (c kind load-truth)
  ;; OBJ holds the operand. Leave TRUTH or NIL in OBJ.
  (with-risc-registers
    (let ((hit (gensym)) (miss (gensym)) (done (gensym)))
      (flet ((jump (label) (r-branch c :al label)))
        (emit-kind-test
         kind hit miss
         :if-nil (lambda (label) (r-compare-nil c obj) (r-branch c :eq label))
         :jump #'jump
         :mark (lambda (label) (mark-label c label))
         :check-tag (lambda (tag label) (risc-check-tag c tag label))
         :unwrap (lambda () (risc-unwrap-vector c))
         :simple-string (lambda (label) (risc-check-simple-string c label))
         :single-float (lambda (label)
                         (r-cmp-w-imm c obj +single-tag+)
                         (r-branch c :ne label))
         :layout (lambda (layout label)
                   (r-layout c obj +heap-tag+)
                   (r-cmp-w-imm c idx layout)
                   (r-branch c :ne label))
         :simple-descriptor (lambda (label)
                              (r-layout c obj +instance-tag+)
                              (r-cmp-w-imm c idx +adjustable-vector-layout+)
                              (r-branch c :ne label)
                              (r-cmp-mem-imm c obj (- 24 +instance-tag+) 0)
                              (r-branch c :ne label)))
        (mark-label c hit)
        (funcall load-truth)
        (jump done)
        (mark-label c miss)
        (r-load-nil c obj)
        (mark-label c done)))))

(defun risc-fixnum-test (c low high load-truth)
  (with-risc-registers
    (let ((miss (gensym)) (done (gensym)))
      (risc-fixnum-guard c low high miss)
      (funcall load-truth)
      (r-branch c :al done)
      (mark-label c miss)
      (r-load-nil c obj)
      (mark-label c done))))

;;; Helper calls and multiple values. A helper takes the execution
;;; first, in the first C argument register, and returns there.

(defun risc-pending (c transfer)
  ;; A helper left a pending transfer.
  (with-risc-registers
    (r-branch-nonzero-mem c exec +exec-pending+ transfer)))

(defun risc-count-deopt (c)
  ;; Count one exit on the execution.
  (with-risc-registers
    (r-ld c tmp exec +exec-deopts+)
    (r-add-imm c tmp tmp 1)
    (r-st c tmp exec +exec-deopts+)))

(defun risc-arithmetic-call (c operation &optional (rhs (risc-port-arg *risc*)))
  ;; Noncollecting arithmetic(exec, OBJ, RHS, OPERATION) with the
  ;; original tagged operands. It returns the exact integer in OBJ or
  ;; leaves a pending type error.
  (with-risc-registers
    (destructuring-bind (a0 a1 a2 a3 &rest more) args
      (declare (ignore more))
      (r-mov c a2 rhs)
      (r-mov c a1 a0)
      (r-mov c a0 exec)
      (r-load-constant c a3 operation)
      (r-call-helper c +exec-arithmetic+))))

(defun risc-integer-helper (c operation transfer)
  (risc-arithmetic-call c operation)
  (risc-pending c transfer))

(defun risc-capture (c)
  ;; capture(exec, a, b, n, c) publishes the results in the first three
  ;; argument registers and the count in AUX. Move them into C argument
  ;; order first.
  (with-risc-registers
    (destructuring-bind (a0 a1 a2 a3 a4 &rest more) args
      (declare (ignore more))
      (r-mov c a4 a2)
      (r-mov c a3 aux)
      (r-mov c a2 a1)
      (r-mov c a1 a0)
      (r-mov c a0 exec)
      (r-call-helper c +exec-capture+))))

;;; The values of GROUPS as the arguments of a call (AArch64, ppc64le).
(defun risc-combine-values (c groups slot transfer frame &optional site invoke)
  (check-type groups (unsigned-byte 32))
  (check-type slot (or null (unsigned-byte 32)))
  (with-risc-registers
    ;; combine(exec, groups, call) returns the spread prefix COUNT,
    ;; A0..A5, then the tail, or zero on transfer.
    (r-load-constant c (second args) groups)
    (r-load-constant c (third args) (if (or slot invoke) 1 0))
    (r-mov c obj exec)
    (r-call-helper c +exec-combine+)
    (r-cbz c obj transfer)
    (when (or slot invoke)
      ;; No poll until the callee owns the arguments.
      (let ((ready (gensym)) (stack (gensym)))
        (r-mov c idx obj)
        (r-ld c aux idx 0)
        (r-cmpl-imm c aux 7)
        (r-branch c :lo ready)
        (r-cmpl-imm c aux (1+ +stack-argument-limit+))
        (r-branch c :lo stack)
        ;; Beyond the limit the callee receives the packed vector.
        (r-sp-adjust c -16)
        (r-ld c obj idx (* 7 +word+))
        (r-st c obj sp 0)
        (r-branch c :al ready)
        (mark-label c stack)
        (funcall (risc-port-push-spread *risc*) c)
        (mark-label c ready))
      (loop for reg in args
            for offset from +word+ by +word+
            do (r-ld c reg idx offset))
      (r-ld c aux idx 0)
      (if invoke (funcall invoke) (r-named-dispatch c slot transfer frame site))
      (risc-capture c))))

(defun risc-peek-primary (c)
  (with-risc-registers
    (r-mov c obj exec)
    (r-call-helper c +exec-peek-primary+)))

(defun risc-restore (c)
  ;; restore(exec) returns the saved prefix: count, then three results.
  (with-risc-registers
    (r-mov c obj exec)
    (r-call-helper c +exec-restore+)))

(defun risc-saved-results (c)
  (with-risc-registers
    (risc-restore c)
    (r-ld c aux obj 0)
    (r-ld c arg obj 16)
    (r-ld c (third args) obj 24)
    (r-ld c obj obj 8)))

(defun risc-control (c action index load-key)
  ;; control(exec, owner, action, index, key), owner = FP.
  (with-risc-registers
    (destructuring-bind (a0 a1 a2 a3 a4 &rest more) args
      (declare (ignore more))
      (r-mov c a1 fp)
      (r-load-constant c a2 action)
      (r-load-constant c a3 index)
      (if load-key (funcall load-key) (r-load-constant c a4 0))
      (r-mov c a0 exec)
      (r-call-helper c +exec-control+))))

(defun risc-special (c op index load-key transfer)
  (check-type index (unsigned-byte 32))
  (risc-control c (ecase op (:bind-special +ctrl-bind+) (:write-special +ctrl-write+)
                            (:read-special +ctrl-read+))
                index (unless (eq op :read-special) load-key))
  (risc-pending c transfer))

(defun risc-prepare (c tail exhausted)
  ;; prepare(exec, tail) is zero once the packet can hold TAIL.
  (with-risc-registers
    (r-load-constant c arg tail)
    (r-mov c obj exec)
    (r-call-helper c +exec-prepare+)
    (r-cbnz c obj exhausted)))

(defun risc-result-tail (c sources grow load-source)
  ;; GROW may call out while every operand is still rooted. Once the
  ;; first tail word is written there is no poll before the return or
  ;; capture.
  (with-risc-registers
    (when sources
      (let ((ready (gensym)) (tail (length sources)))
        (assert (< (+ 3 tail) +count-limit+))
        (r-ld c idx exec +exec-capacity+)
        (r-cmpl-imm c idx tail)
        (r-branch c :hs ready)
        (funcall grow tail)
        (mark-label c ready)
        (r-ld c idx exec +exec-scratch+)
        (loop for src in sources for offset from 0 by +word+
              do (funcall load-source obj src)
                 (r-st c obj idx offset))))))

(defun risc-overflow (c inputs load-source)
  ;; Overflow words go at SP in source order, so the callee reads
  ;; argument 6 at 16(FP). Padding sits above. Returns T if any.
  (with-risc-registers
    (let* ((tail (nthcdr 6 inputs))
           (reserve (* +word+ (+ (length tail) (if (oddp (length tail)) 1 0)))))
      (assert (<= (length inputs) +stack-argument-limit+))
      (when tail
        (r-sp-adjust c (- reserve))
        (loop for src in tail for k from 0
              do (funcall load-source obj src)
                 (r-st c obj sp (* +word+ k)))
        t))))

(defun risc-count (c n) (r-load-constant c (risc-port-aux *risc*) n))

(defun risc-nth-value (c load-index invalid)
  ;; Guard before consuming the packet, so T2 can resume in T1.
  (with-risc-registers
    (let ((prefix (gensym)) (missing (gensym)) (done (gensym)))
      (funcall load-index arg)
      (r-test-bits c arg 1)
      (r-branch c :ne invalid)
      (r-cmp-imm c arg 0)
      (r-branch c :lt invalid)
      (risc-restore c)
      (funcall load-index arg)
      (r-lsr c arg arg 1)
      (r-ld c tmp obj 0)
      (r-cmp c arg tmp)
      (r-branch c :hs missing)                            ; index >= count
      (r-cmpl-imm c arg 3)
      (r-lsl c arg arg 3)                                 ; leaves the flags
      (r-branch c :lo prefix)
      (r-ld c idx exec +exec-scratch+)
      (r-add-imm c idx idx (- (* 3 +word+)))
      (r-load-indexed c 3 obj idx arg)
      (r-branch c :al done)
      (mark-label c prefix)
      (r-add-imm c tmp obj +word+)
      (r-load-indexed c 3 obj tmp arg)
      (r-branch c :al done)
      (mark-label c missing)
      (r-load-nil c obj)
      (mark-label c done))))

(defun risc-pop-value (c item present store)
  ;; pop_value(exec) returns a 16-byte pair in OBJ and ARG.
  (with-risc-registers
    (r-mov c obj exec)
    (r-call-helper c +exec-pop-value+)
    (funcall store item obj)
    (funcall store present arg)))

(defun risc-bind-values (c destinations store)
  ;; The restored tail is untraced until every home is filled.
  (with-risc-registers
    (risc-restore c)
    (r-ld c aux obj 0)
    (r-ld c idx exec +exec-scratch+)
    (loop for dst in destinations for i from 0 for ready = (gensym)
          do (r-load-nil c arg)
             (r-cmpl-imm c aux (1+ i))
             (r-branch c :lo ready)                       ; count <= i
             (if (< i 3)
                 (r-ld c arg obj (* +word+ (1+ i)))
                 (r-ld c arg idx (* +word+ (- i 3))))
             (mark-label c ready)
             (funcall store dst arg))))

;; The count is checked before the first load. Beyond the stack argument
;; limit the single incoming word is the tagged packed vector. Every
;; register argument is already in its home, so OBJ is free.
(defun risc-incoming (c arity store)
  (with-risc-registers
    (let ((packed (> arity +stack-argument-limit+)))
      (when packed
        (r-ld c idx fp +incoming+)
        (r-add-imm c idx idx (- (* 2 +word+) +heap-tag+)))
      (loop for i from 6 below arity do
        (if packed
            (r-ld c obj idx (* +word+ (- i 6)))
            (r-ld c obj fp (+ +incoming+ (* +word+ (- i 6)))))
        (funcall store i obj)))))

(defun risc-spill-environment (c home store)
  ;; CALLABLE still holds the callee. The argument registers hold
  ;; arguments, so stage in IDX.
  (with-risc-registers
    (when home
      (r-ld c idx callable (- +environment-offset+ +callable-tag+))
      (funcall store home idx))))

;;; Vectors.

(defun risc-buffer-call (c helper plan inputs homes transfer &key owner-in-obj)
  ;; Noncollecting helper(exec, plan, words, count). Live words are in
  ;; their homes. The words form a temporary slice above the link area
  ;; at SP, in source order.
  (with-risc-registers
    (destructuring-bind (a0 a1 a2 a3 &rest more) args
      (declare (ignore more))
      (let* ((n (length inputs)) (link (risc-port-link *risc*))
             (reserve (+ link (* 16 (ceiling n 2)))))
        (r-sp-adjust c (- reserve))
        ;; The resolved physical owner and tagged index replace the first two.
        (when owner-in-obj
          (r-st c obj sp link)
          (r-st c idx sp (+ link +word+)))
        (loop for h in (if owner-in-obj (cddr inputs) inputs)
              for offset from (+ link (if owner-in-obj (* 2 +word+) 0)) by +word+
              do (r-home c t arg h homes)
                 (r-st c arg sp offset))
        (r-add-imm c a2 sp link)
        (r-load-constant c a1 plan)
        (r-load-constant c a3 n)
        (r-mov c a0 exec)
        (r-call-helper c helper)
        (r-sp-adjust c reserve)
        (if (or (= helper +exec-symbol-cell+) (= helper +exec-process-env+) (= helper +exec-key+))
            ;; Symbol cells, file offsets, bytes and integer kernels can
            ;; return tagged zero.
            (risc-pending c transfer)
            (r-cbz c obj transfer))))))                   ; zero means transfer

;;; The vector steps of AArch64 and ppc64le. CHARACTER-CHECK, if given,
;;; runs after the character tag test of a string store, with the
;;; resolved owner in OBJ, the index in IDX and the character in ARG.
(defun risc-vector-call (c mode inputs homes failure transfer &key character-check)
  ;; A dense T1 frame reports a bad sequence or size with the object in
  ;; OBJ through the runtime-error stubs, as template.lisp does.
  (with-risc-registers
    (flet ((load-input (reg h) (r-home c t reg h homes))
           (reported (kind) (if (body-code-runtime-ok c) (runtime-failure-label c kind) failure)))
      (ecase mode
        (:length
         (load-input obj (first inputs))
         (risc-vector-access c :array-size nil (reported +runtime-sequence-error+) :logical t))
        (:require
         (load-input obj (first inputs))
         (r-compare-nil c obj)
         (r-branch c :eq failure))
        (:elements (risc-buffer-call c +exec-vector+ 0 inputs homes transfer))
        (:packed (risc-buffer-call c +exec-vector+ 9 inputs homes transfer))
        (:packed-kind (risc-buffer-call c +exec-vector+ 10 inputs homes transfer))
        ((:fill :octets :u16s :i16s :bits :string :base-string :doubles)
         (assert (= 2 (length inputs)))
         (load-input obj (first inputs))
         (risc-fixnum-guard c 0 (- #xffffffff 2) (reported +runtime-size-error+))
         (when (eq mode :doubles)
           (load-input arg (second inputs))
           (risc-check-double c arg failure))
         (when (member mode '(:octets :u16s :i16s :bits :base-string))
           (load-input obj (second inputs))
           (risc-fixnum-guard c (if (eq mode :i16s) -32768 0)
                             (ecase mode (:bits 1) ((:octets :base-string) 255) (:u16s 65535) (:i16s 32767)) failure))
         (when (eq mode :string)
           (load-input obj (second inputs))
           (risc-check-tag c +character-tag+ failure))
         (risc-buffer-call c +exec-vector+ (ecase mode (:fill 1) (:octets 2) (:string 3) (:bits 4) (:doubles 5) (:u16s 6) (:base-string 7) (:i16s 8))
                          inputs homes transfer))
        ((:store :svstore :char-store :schar-store)
         (destructuring-bind (owner index value) inputs
           (load-input obj owner)
           (when (eq mode :schar-store)
             (risc-check-simple-string c failure)
             (setf mode :char-store))
           (risc-vector-access
            c mode (lambda () (load-input idx index)) failure
            :store-character
            (lambda ()
              ;; Preserve the resolved owner in OBJ and index in IDX.
              (load-input arg value)
              (r-and-imm c aux arg 15)
              (r-cmp-imm c aux +character-tag+)
              (r-branch c :ne failure)
              (when character-check (funcall character-check))
              (risc-buffer-call c +exec-store-slot+ 1 inputs homes transfer :owner-in-obj t))
            :load-byte (lambda () (load-input arg value))
            :store-word (lambda ()
                          (risc-buffer-call c +exec-store-slot+ 0 inputs homes transfer
                                           :owner-in-obj t)))
           (load-input obj value)))))))

(defun risc-box-raw-double (c transfer)
  ;; OBJ holds the raw binary64 payload. Pass its two halves as tagged
  ;; words to the noncollecting constructor, above the link area. No
  ;; interior pointer survives the call.
  (with-risc-registers
    (destructuring-bind (a0 a1 a2 a3 &rest more) args
      (declare (ignore more))
      (let* ((link (risc-port-link *risc*)) (reserve (+ link 16)))
        (r-sp-adjust c (- reserve))
        (r-low-half c tmp obj)
        (r-lsl c tmp tmp 1)
        (r-st c tmp sp link)
        (r-lsr c tmp obj 32)
        (r-lsl c tmp tmp 1)
        (r-st c tmp sp (+ link +word+))
        (r-add-imm c a2 sp link)
        (r-load-constant c a1 +double-layout+)
        (r-load-constant c a3 2)
        (r-mov c a0 exec)
        (r-call-helper c +exec-instance+)
        (r-sp-adjust c reserve)
        (r-cbz c obj transfer)))))

(defun risc-check-double (c reg failure)
  ;; REG holds a boxed double-float, or branch to FAILURE. TMP is scratch.
  (with-risc-registers
    (r-and-imm c tmp reg 15)
    (r-cmp-imm c tmp +heap-tag+)
    (r-branch c :ne failure)
    (r-layout c reg +heap-tag+ tmp)
    (r-cmp-w-imm c tmp +double-layout+)
    (r-branch c :ne failure)))

(defun risc-vector-access (c op load-index failure
                           &key strings store-word store-character load-byte logical svref-slot
                             transfer)
  ;; Both vector layouts have a tagged length. No interior address
  ;; survives a poll. Only tagged writes need the remembered-set helper.
  (with-risc-registers
    (let ((words (gensym)) (done (gensym)) (index-failure failure)
          (a2 (third args)) (a3 (fourth args)))
      (when svref-slot
        ;; SVREF reports the owner and the index it was given.
        (assert (eq op :svref))
        (let ((labels (or (assoc svref-slot (body-code-svref-failures c))
                          (let ((entry (list svref-slot (gensym) (gensym))))
                            (push entry (body-code-svref-failures c))
                            entry))))
          (setf failure (second labels) index-failure (third labels))))
      (labels ((if-layout (layout label)
                 ;; IDX holds the resolved index; test the layout in AUX.
                 (r-layout c obj +heap-tag+ aux)
                 (r-cmp-w-imm c aux layout)
                 (r-branch c :eq label))
               (index () (risc-check-array-index c (lambda ()) index-failure)))
        (case op
          (:array-size (risc-unwrap-vector c done logical) (risc-check-tag c +heap-tag+ failure))
          ((:svref :svstore) (risc-check-tag c +heap-tag+ failure) (funcall load-index))
          (otherwise (risc-resolve-array-index c load-index failure)))
        (when (eq op :char-store) (risc-check-string-layout c failure))
        (if-layout +simple-vector-layout+ words)
        (case op
          (:array-size
           (if-layout +bit-vector-layout+ words)
           (if-layout +octet-vector-layout+ words)
           (if-layout +u16-vector-layout+ words)
           (if-layout +i16-vector-layout+ words)
           (if-layout +packed-vector-layout+ words)
           (if-layout +double-vector-layout+ words)
           (risc-check-simple-string c failure))
          ((:svref :svstore) (r-branch c :al failure))
          (otherwise
           (let ((octets (gensym)) (u16s (gensym)) (i16s (gensym)) (packed (gensym))
                 (bits (gensym)) (doubles (gensym)))
             (if-layout +double-vector-layout+ doubles)
             (if-layout +bit-vector-layout+ bits)
             (if-layout +octet-vector-layout+ octets)
             (if-layout +u16-vector-layout+ u16s)
             (if-layout +i16-vector-layout+ i16s)
             (when (member op '(:aref :store))
               (if-layout +packed-vector-layout+ packed))
             (cond (strings (risc-string-ref c load-index failure t) (r-branch c :al done))
                   (store-character
                    (risc-check-string-layout c failure)
                    (index)
                    (funcall store-character)
                    (r-branch c :al done))
                   (t (r-branch c :al failure)))
             (mark-label c packed)
             (index)
             (cond
               ((or load-byte transfer)
                (if load-byte
                    (progn (funcall load-byte) (r-mov c a3 arg))
                    (r-load-constant c a3 +reserved-tag+))
                (r-mov c a2 idx)
                (r-mov c arg obj)
                (r-mov c obj exec)
                (r-call-helper c +exec-packed+)
                (if load-byte (r-cbz c obj failure) (risc-pending c transfer))
                (r-branch c :al done))
               (t (r-branch c :al failure)))
             (mark-label c bits)
             (index)
             (if load-byte
                 (let ((clear (gensym)) (write (gensym)))
                   ;; Store only tagged 0 or 1. ARG and the next two
                   ;; argument registers are free: stores happen only in
                   ;; templates, with values in homes.
                   (funcall load-byte)                    ; ARG = tagged value
                   (r-cmp-imm c arg 2)
                   (r-branch c :eq write)
                   (r-cbnz c arg failure)
                   (mark-label c write)
                   (risc-bit-address c)
                   (r-add-imm c tmp obj (- 16 +heap-tag+))
                   (r-load-indexed c 0 a3 tmp idx)
                   (r-load-constant c a2 1)
                   (r-lsl-reg c a2 a2 aux)
                   (r-cbz c arg clear)
                   (r-or c a3 a3 a2)
                   (r-store-indexed c 0 a3 tmp idx)
                   (r-branch c :al done)
                   (mark-label c clear)
                   (r-and-not c a3 a3 a2)
                   (r-store-indexed c 0 a3 tmp idx))
                 (progn
                   (risc-array-payload c +bit-vector-layout+)
                   (risc-array-tag c +bit-vector-layout+)))
             (r-branch c :al done)
             (dolist (layout (list +u16-vector-layout+ +i16-vector-layout+))
               (let ((signed (= layout +i16-vector-layout+)))
                 (mark-label c (if signed i16s u16s))
                 (index)
                 (if load-byte
                     (progn
                       (funcall load-byte)                ; ARG = tagged value
                       ;; Bias only for the unsigned range check.
                       (when signed (r-add-imm c arg arg 65536))
                       (r-test-bits c arg 1)
                       (r-branch c :ne failure)
                       (r-cmpl-imm c arg 131070)
                       (r-branch c :hi failure)
                       (when signed (r-add-imm c arg arg -65536))
                       (r-lsr c arg arg 1)
                       (r-add-imm c tmp obj (- 16 +heap-tag+))
                       (r-store-indexed c 1 arg tmp idx))
                     (progn
                       (risc-array-payload c layout)
                       (risc-array-tag c layout)))
                 (r-branch c :al done)))
             (mark-label c octets)
             (index)
             (if load-byte
                 (progn
                   (r-lsr c idx idx 1)
                   (funcall load-byte)                    ; ARG = tagged value
                   (r-test-bits c arg 1)
                   (r-branch c :ne failure)
                   (r-cmpl-imm c arg 510)
                   (r-branch c :hi failure)
                   (r-lsr c arg arg 1)
                   (r-add-imm c tmp obj (- 16 +heap-tag+))
                   (r-store-indexed c 0 arg tmp idx))
                 (progn
                   (risc-array-payload c +octet-vector-layout+)
                   (risc-array-tag c +octet-vector-layout+)))
             (r-branch c :al done)
             ;; Packed binary64 elements, eight bytes each. IDX is the
             ;; tagged index 2I, so the byte offset is IDX*4.
             (mark-label c doubles)
             (index)
             (if load-byte
                 (r-store-double c load-byte failure)
                 (progn
                   (r-double-address c tmp)
                   (r-ld c obj tmp (- 16 +heap-tag+))
                   (if transfer (risc-box-raw-double c transfer) (r-branch c :al failure))))
             (r-branch c :al done))))
        (mark-label c words)
        (if (eq op :array-size)
            (r-ld c obj obj (- 8 +heap-tag+))
            (progn
              (index)
              (if store-word
                  (funcall store-word)
                  (risc-array-payload c +simple-vector-layout+))))
        (mark-label c done)))))

;;; Entry.

(defun risc-ranged-entry (c minimum maximum homes registers store failure rest-p transfer
                          &optional environment)
  ;; Keep the raw count at the frame bottom for the walker. The tagged
  ;; copy is an ordinary input and may die before the first poll.
  (assert (<= 0 minimum (if rest-p maximum (1- maximum))))
  (with-risc-registers
    (flet ((compare-count (count condition label)
             (r-cmpl-imm c aux count)
             (r-branch c condition label)))
      (compare-count minimum :lo failure)
      (compare-count (if rest-p (1- +count-limit+) maximum) :hi failure)
      (r-st c aux sp 0)
      (let ((entry (risc-port-entry *risc*))) (when entry (funcall entry c)))
      (risc-spill-environment c environment store)
      ;; The argument registers still hold arguments, so stage the count
      ;; in IDX.
      (r-add c idx aux aux)
      (funcall store maximum idx)
      (let ((zero (funcall (risc-port-zero *risc*) c)))
        (loop for i from minimum below homes
              unless (or (= i maximum) (eql i environment)) do (funcall store i zero)))
      (let ((done (gensym)))
        (dotimes (i maximum)
          ;; An omitted register may hold arbitrary bits. No unprovided
          ;; argument, including a stack word, may be read as a Lisp value.
          (when (>= i minimum) (compare-count i :eq done))
          (cond ((< i 6) (funcall store i (elt registers i)))
                (t
                 (when (= i 6)
                   (r-add-imm c idx fp +incoming+)
                   (when (or rest-p (> maximum +stack-argument-limit+))
                     (let ((ready (gensym)))
                       (compare-count +stack-argument-limit+ :ls ready)
                       (r-ld c idx idx 0)
                       (r-add-imm c idx idx (- (* 2 +word+) +heap-tag+))
                       (mark-label c ready))))
                 (r-ld c obj idx (* +word+ (- i 6)))
                 (funcall store i obj))))
        (mark-label c done))
      (when rest-p
        ;; Spill the register prefix above the link area in source order.
        ;; save_rest(exec, prefix, incoming, count, maximum) reads only
        ;; supplied positions and cannot poll.
        (destructuring-bind (a0 a1 a2 a3 a4 &rest more) args
          (declare (ignore more))
          (let* ((link (risc-port-link *risc*)) (reserve (+ link 48)))
            (r-sp-adjust c (- reserve))
            (loop for (r1 r2) on args by #'cddr for offset from link by 16
                  do (r-st-pair c r1 r2 sp offset))
            (r-add-imm c a1 sp link)
            (r-add-imm c a2 fp +incoming+)
            (r-mov c a3 aux)
            (r-load-constant c a4 maximum)
            (r-mov c a0 exec)
            (r-call-helper c +exec-save-rest+)
            (r-sp-adjust c reserve)
            (r-cbnz c obj transfer)))))))

;;; ARG, or the REG of a stub, holds the limit of a counted loop that
;;; failed the fixnum test. A fixnum limit means the counter overflowed.
;;; A bignum limit is beyond every fixnum, so its sign decides. Anything
;;; else is not an integer, as with EMIT-LIMIT-STUBS on x86-64. The
;;; AArch64 stubs branch on the sign directly and keep their own copy.
(defun risc-limit-stubs (c)
  (with-risc-registers
    (loop for (label op done resume bad-number bad-type reg) in (reverse (body-code-limit-stubs c))
          for limit = (or reg arg) do
      (let ((negative (gensym)) (other (gensym)))
        (mark-label c label)
        (r-test-bits c limit +fixnum-mask+)
        (r-branch c :eq bad-number)
        (unless (= limit obj) (r-mov c obj limit))
        (risc-check-tag c +heap-tag+ other)
        (r-layout c obj +heap-tag+)
        (r-cmp-w-imm c idx +bignum-layout+)
        (r-branch c :ne other)
        ;; The tagged signed limb count.
        (r-ld c idx obj (- 8 +heap-tag+))
        (r-test-sign c idx)
        (r-branch c :lt negative)
        (r-branch c :al (if (eq op :exit-ge) resume done))
        (mark-label c negative)
        (r-branch c :al (if (eq op :exit-ge) done resume))
        (mark-label c other)
        (r-branch c :al (if (body-code-runtime-ok c)
                            (runtime-failure-label c +runtime-integer-error+)
                            bad-type))))))

;;; EMIT-BASELINE. A port's driver emits the prologue, the operations
;;; whose instructions are its own, and the stubs. It passes every other
;;; operation to RISC-OPERATION with the RISC-BODY it is building: the
;;; homes, the frame, the exits that stubs resolve, the landings, the
;;; loop headers entered past their checkpoint, and the (MISS . ENTRY)
;;; label of each call whose callable may be a symbol, and the home
;;; that the previous operation loaded if it was a :SYMBOL, for the
;;; AArch64 resident read.
(defstruct (risc-body (:conc-name rb-) (:constructor %make-risc-body))
  arity homes frame operations shuffle load-home store-home
  (transfer (gensym)) (bad-arity (gensym)) (bad-number (gensym))
  (bad-list (gensym)) (exhausted (gensym))
  (landings nil) (fast-headers nil) (symbol-calls nil) (previous-symbol nil))

(defun make-risc-body (c arity homes frame operations shuffle)
  (%make-risc-body :arity arity :homes homes :frame frame :operations operations :shuffle shuffle
                   :load-home (lambda (reg home) (r-home c t reg home homes))
                   :store-home (lambda (home reg) (r-home c nil reg home homes))))

(defun risc-resume (c id phase)
  (push (list id phase (pc c)) (body-code-resumes c)))

(defun risc-poll (c body disabled id)
  ;; poll(exec, fp, pc) with the exact return address. The map covers
  ;; the homes, which are the only roots here.
  (with-risc-registers
    (let ((helper (risc-port-helper *risc*)) (shuffle (rb-shuffle body)) (start nil))
      (r-ld c helper exec +exec-poll+)
      (r-cbz c helper disabled)
      ;; Assigned T2 publishes register roots only on this slow edge. Its
      ;; stores may use the helper register; then reload the helper so
      ;; its load directly precedes the arguments.
      (setf start (pc c))
      (when shuffle (funcall shuffle :save-poll id c (rb-load-home body) (rb-store-home body)))
      (unless (= start (pc c)) (r-ld c helper exec +exec-poll+))
      (r-mapped-call c 3 (gensym))
      (r-cbnz c obj (rb-transfer body))
      ;; A slow allocation resumes before the bump. All tagged inputs are
      ;; still in their collector-updated homes.
      (risc-resume c id 2)
      (when shuffle (funcall shuffle :after-poll id c (rb-load-home body) (rb-store-home body))))))

(defun risc-listed-site-p (id)
  ;; The port samples layouts and callables at the listed site ID.
  (and (risc-port-listed-sites *risc*) (consp *profile-t1*) (member id *profile-t1*)))

(defun risc-sampled-site-p (id)
  (or (eq t *profile-t1*) (risc-listed-site-p id)))

(defun risc-body-control (c body action &optional key landing (index 0) (literal 0))
  ;; Landing numbers never escape their owning body. The key is the
  ;; fifth C argument.
  (let ((reg (fifth (risc-port-args *risc*))))
    (risc-control c action (if landing (length (push landing (rb-landings body))) index)
                  (cond (key (lambda () (funcall (rb-load-home body) reg key)))
                        ((plusp literal) (lambda () (r-load-constant c reg literal)))))))

(defun risc-operation (c body id op operands)
  "Emit the operation ID, OP with OPERANDS of BODY, and return true.
Return NIL for an operation the port emits itself."
  (with-risc-registers
    (let ((shuffle (rb-shuffle body)) (load-home (rb-load-home body))
          (store-home (rb-store-home body))
          (bad-arity (rb-bad-arity body)) (bad-number (rb-bad-number body))
          (bad-list (rb-bad-list body)) (transfer (rb-transfer body))
          (homes (rb-homes body)) (frame (rb-frame body)))
      (flet ((load-home (reg home) (funcall load-home reg home))
             (store-home (home reg) (funcall store-home home reg))
             (shuffle (step &rest more)
               (and shuffle (apply shuffle step id c load-home store-home more)))
             (control (action &rest more) (apply #'risc-body-control c body action more))
             (prepare (tail) (risc-prepare c tail (rb-exhausted body))))
        (case op
          (:label
           (destructuring-bind (name) operands
             (mark-label c name)
             (when (member name (rb-landings body)) (shuffle :landing))))
          (:jump
           (destructuring-bind (name) operands
             (when (and *profile-t1* (gethash name (body-code-labels c)))
               (r-profile c +profile-backedge+ id)
               (let ((fast (cdr (assoc name (rb-fast-headers body)))))
                 (when fast
                   (r-test-bits c (risc-port-heat *risc*) #x3fff)
                   (r-branch c :ne fast))))
             (r-branch c :al name)))
          (:constant
           (destructuring-bind (dst number) operands
             (check-type number (signed-byte 63))
             (r-load-tagged c obj number)
             (store-home dst obj)))
          (:copy
           (destructuring-bind (dst src) operands
             (load-home obj src)
             (store-home dst obj)))
          (:nil
           (destructuring-bind (dst) operands
             (r-load-nil c obj)
             (store-home dst obj)))
          ((:symbol :string :literal :function)
           ;; Load from the window's pinned roots, then the home store.
           (destructuring-bind (dst index) operands
             (r-root-load c obj (ecase op (:symbol 2) (:string 9) (:literal 10)
                                  (:function +function-slot+))
                          index)
             (store-home dst obj)))
          (:character
           (destructuring-bind (dst code) operands
             (assert (and (<= 0 code #x10ffff) (not (<= #xd800 code #xdfff))))
             (r-load-constant c obj (logior (ash code 4) +character-tag+))
             (store-home dst obj)))
          (:environment (assert (eql id (caar (rb-operations body)))))
          (:numeric-failure (r-branch c :al bad-number))
          (:fixnum-test
           (destructuring-bind (dst src truth low high) operands
             (load-home obj src)
             (risc-fixnum-test c low high (lambda () (load-home obj truth)))
             (store-home dst obj)))
          (:tag-test
           (destructuring-bind (dst src truth kind) operands
             (load-home obj src)
             (risc-tag-test c kind (lambda () (load-home obj truth)))
             (store-home dst obj)))
          (:branch-eq
           (destructuring-bind (a b target) operands
             (unless (shuffle :compare)
               (load-home obj a)
               (load-home arg b)
               (r-cmp-signed c obj arg))
             (r-decision c :eq target id)))
          (:branch-nil
           (destructuring-bind (src target) operands
             (load-home obj src)
             (r-compare-nil c obj)
             (r-decision c :eq target id)))
          (:check-end
           (destructuring-bind (src) operands
             (load-home obj src)
             (r-compare-nil c obj)
             (r-branch c :ne bad-arity)))
          ((:short-group :full-group)
           ;; The dominating signed test proved both tags and I < N.
           ;; Tagged N-I can span the entire unsigned word.
           (destructuring-bind (i n target) operands
             (unless (shuffle :distance)
               (load-home obj n)
               (load-home arg i)
               (r-sub c obj obj arg)
               (r-cmpl-imm c obj 8))
             (r-branch c (if (eq op :short-group) :lo :hs) target)))
          ((:exit-ge :exit-lt)
           (destructuring-bind (a b done) operands
             (let ((limit nil))
               (unless (shuffle :compare bad-number)
                 (setf limit (gensym))
                 (load-home obj a)
                 (load-home arg b)
                 (risc-fixnum-pair c limit)
                 (r-cmp-signed c obj arg))
               (r-decision c (if (eq op :exit-ge) :ge :lt) done id)
               ;; A limit that is not a fixnum goes to an out-of-line stub
               ;; (CLHS DOTIMES: a negative count runs no iterations).
               (when limit
                 (let ((resume (gensym)))
                   (mark-label c resume)
                   (push (list limit op done resume bad-number bad-list)
                         (body-code-limit-stubs c)))))))
          ((:car :cdr :require-cons)
           (destructuring-bind (dst src &optional failure)
               (if (eq op :require-cons) (cons nil operands) operands)
             (load-home obj src)
             (risc-check-tag c +list-tag+ (unary-failure-label c obj failure bad-list))
             (cond ((eq op :require-cons)
                    (r-compare-nil c obj)
                    (r-branch c :eq bad-arity))
                   (t
                    (r-ld c obj obj (- (if (eq op :car) +car-offset+ +cdr-offset+) +list-tag+))
                    (store-home dst obj)))))
          (:cons-ref
           ;; Only materialize a derived address inside the final load.
           ;; The byte offset is a tagged fixnum, either 0 or 8.
           (destructuring-bind (dst owner offset) operands
             (load-home obj owner)
             (risc-check-tag c +list-tag+ bad-list)
             (load-home idx offset)
             (r-cmpl-imm c idx (* 2 +cdr-offset+))
             (r-branch c :hi bad-list)
             (r-test-bits c idx 15)
             (r-branch c :ne bad-list)
             (r-lsr c idx idx 1)
             (r-add-imm c tmp obj (- +list-tag+))
             (r-load-indexed c 3 obj tmp idx)
             (store-home dst obj)))
          (:char-code
           (destructuring-bind (dst value &optional failure) operands
             (load-home obj value)
             (risc-char-code c (unary-failure-label c obj failure bad-list))
             (store-home dst obj)))
          (:code-char
           (destructuring-bind (dst value &optional failure) operands
             (load-home obj value)
             (risc-code-char c (unary-failure-label c obj failure bad-list))
             (store-home dst obj)))
          ((:bits-single :single-bits)
           (destructuring-bind (dst value) operands
             (load-home obj value)
             (risc-single-cast c op bad-list)
             (store-home dst obj)))
          ((:complex-real :complex-imag :double-low :double-high)
           (destructuring-bind (dst value) operands
             (load-home obj value)
             (risc-check-tag c +heap-tag+ bad-list)
             (r-layout c obj +heap-tag+)
             (r-cmp-w-imm c idx (if (member op '(:complex-real :complex-imag))
                                    +complex-layout+ +double-layout+))
             (r-branch c :ne bad-list)
             (ecase op
               (:complex-real (r-ld c obj obj (- 8 +heap-tag+)))
               (:complex-imag (r-ld c obj obj (- 16 +heap-tag+)))
               ;; The binary64 word is little-endian: low half first.
               ((:double-low :double-high)
                (r-ld-w c obj obj (- (if (eq op :double-low) 8 12) +heap-tag+))
                (r-lsl c obj obj 1)))
             (store-home dst obj)))
          ((:logand :logior :logxor)
           (destructuring-bind (dst a b &optional slot) operands
             (let ((slow (gensym)) (done (gensym)))
               (load-home obj a)
               (load-home arg b)
               (risc-fixnum-pair c slow)
               (ecase op
                 (:logand (r-and c obj obj arg))
                 (:logior (r-or c obj obj arg))
                 (:logxor (r-xor c obj obj arg)))
               (r-branch c :al done)
               (mark-label c slow)
               (risc-integer-helper c (bit-operation-code op)
                                    (numeric-miss c transfer slot a b +exec-type-error+))
               (mark-label c done)
               (store-home dst obj))))
          (:branch-real-ge
           (destructuring-bind (a b done &optional slot) operands
             (load-home (second args) a)
             (load-home (third args) b)
             (r-mov c obj exec)
             (r-load-constant c (fourth args) 6)
             (r-call-helper c +exec-arithmetic+)
             (risc-pending c (numeric-miss c transfer slot a b +exec-type-error+))
             (r-cmp-imm c obj 0)
             (r-decision c :ge done id)))
          ((:real-compare :rational-divide :rational-numerator :rational-denominator)
           (destructuring-bind (dst lhs &optional third fourth) operands
             ;; Binary operations carry RHS then the error slot, unary
             ;; ones only the slot. A linked slot reports the operands.
             (let* ((binary (member op '(:real-compare :rational-divide)))
                    (rhs (and binary third))
                    (slot (if binary fourth third)))
               ;; Noncollecting helper: arithmetic(exec, lhs, rhs, op).
               (load-home (second args) lhs)
               (if rhs (load-home (third args) rhs) (r-load-constant c (third args) 0))
               (r-mov c obj exec)
               (r-load-constant c (fourth args) (ecase op (:real-compare 6) (:rational-divide 2)
                                                  (:rational-numerator 3) (:rational-denominator 4)))
               (r-call-helper c +exec-arithmetic+)
               (risc-pending c (numeric-miss c transfer slot lhs rhs
                                            (if (eq op :real-compare) +exec-type-error+ +exec-number-error+)))
               (store-home dst obj))))
          ((:words-double :make-complex)
           (destructuring-bind (dst a b) operands
             (risc-buffer-call c +exec-instance+
                               (if (eq op :words-double) +double-layout+ +complex-layout+)
                               (list a b) homes transfer)
             (store-home dst obj)))
          (:closure
           (destructuring-bind (dst entry env) operands
             (risc-buffer-call c +exec-instance+ +callable-layout+ (list entry env) homes transfer)
             (store-home dst obj)))
          (:cell-store (risc-buffer-call c +exec-store-slot+ 0 operands homes transfer))
          ((:pack-arguments :extend-values)
           ;; pack(exec, groups) and extend_values(exec, cursor) return
           ;; zero when they leave a pending transfer.
           (destructuring-bind (dst value) operands
             (if (eq op :pack-arguments)
                 (r-load-constant c arg value)
                 (load-home arg value))
             (r-mov c obj exec)
             (r-call-helper c (if (eq op :pack-arguments) +exec-pack+ +exec-extend-values+))
             (r-cbz c obj transfer)
             (store-home dst obj)))
          ((:bind-special :write-special :read-special)
           (destructuring-bind (home index) operands
             (risc-special c op index (lambda () (load-home (fifth args) home)) transfer)
             (when (eq op :read-special) (store-home home obj))))
          (:bind-progv
           (control +ctrl-progv+ (first operands))
           (risc-pending c transfer))
          (:end-progv (control +ctrl-end-progv+))
          (:unbind-special (control +ctrl-unbind+))
          ((:push-block :push-tags)
           (destructuring-bind (dst &rest targets) operands
             (assert (and targets (or (eq op :push-tags) (null (cdr targets)))))
             (let ((base (1+ (length (rb-landings body)))))
               (dolist (target targets) (push target (rb-landings body)))
               (control +ctrl-target+ nil nil base (if (eq op :push-tags) (length targets) 0)))
             (r-cbz c obj transfer)
             (store-home dst obj)))
          (:return-from
           (destructuring-bind (key) operands
             (control +ctrl-return+ key)
             (r-branch c :al transfer)))
          (:go
           (destructuring-bind (key index) operands
             (check-type index (unsigned-byte 31))
             (control +ctrl-go+ key nil index)
             (r-branch c :al transfer)))
          (:push-catch
           (destructuring-bind (tag landing) operands
             (control +ctrl-catch+ tag landing)
             (r-cbnz c obj transfer)))
          ((:pop-catch :pop-target) (control +ctrl-pop+))
          (:push-cleanup
           (destructuring-bind (landing) operands
             (control +ctrl-protect+ nil landing)
             (r-cbnz c obj transfer)))
          (:begin-cleanup (control +ctrl-begin+))
          (:end-cleanup
           (control +ctrl-end+)
           (r-cbnz c obj transfer))
          (:throw
           (destructuring-bind (tag) operands
             (control +ctrl-throw+ tag)
             (r-branch c :al transfer)))
          ((:return :save-values :inline-publish)
           (when (eq op :inline-publish) (assert shuffle))
           (assert (< (length operands) +count-limit+))
           (when (eq op :save-values) (prepare 0))
           (unless operands (r-load-nil c obj))
           (risc-result-tail c (cdddr operands) #'prepare load-home)
           (unless (shuffle :prefix)
             (loop for src in operands for reg in (risc-port-results *risc*)
                   do (load-home reg src)))
           (risc-count c (length operands))
           (if (eq op :return)
               (r-epilogue c +status-normal+)
               (risc-capture c)))
          (:return-saved
           (assert (null operands))
           (risc-saved-results c)
           (r-epilogue c +status-normal+))
          (:peek-primary
           (risc-peek-primary c)
           (store-home (first operands) obj))
          (:take-primary
           (destructuring-bind (dst) operands
             (risc-restore c)
             (r-ld c obj obj 8)
             (store-home dst obj)))
          (:bind-values (risc-bind-values c operands store-home))
          (:nth-value
           (destructuring-bind (dst index) operands
             (risc-nth-value c (lambda (r) (load-home r index)) bad-list)
             (store-home dst obj)))
          (:pop-value
           (destructuring-bind (item present) operands
             (risc-pop-value c item present store-home)))
          (:invoke-packet
           (destructuring-bind (groups target) operands
             (r-combine-values c groups nil transfer frame nil
                               (lambda () (r-invoke c body target frame)))))
          (:combine-values
           (destructuring-bind (groups slot) operands
             (r-combine-values c groups slot transfer frame (and (eq t *profile-t1*) id))))
          (:u16le
           (destructuring-bind (dst array index) operands
             (let ((miss (gensym)) (done (gensym)))
               (load-home obj array)
               (risc-check-tag c +heap-tag+ miss)
               (r-layout c obj +heap-tag+)
               (r-cmp-w-imm c idx +octet-vector-layout+)
               (r-branch c :ne miss)
               ;; Reject negative indices before advancing to the second
               ;; byte. Neither byte may come from allocation padding.
               (risc-check-array-index c (lambda () (load-home idx index)) miss)
               (r-add-imm c idx idx 2)
               (r-ld c tmp obj (- 8 +heap-tag+))
               (r-cmp c idx tmp)
               (r-branch c :hs miss)
               (r-lsr c idx idx 1)
               (r-add-imm c tmp obj (- 15 +heap-tag+))
               (r-load-indexed c 1 arg tmp idx)
               (r-lsl c obj arg 1)
               (r-branch c :al done)
               (mark-label c miss)
               (r-load-nil c obj)
               (mark-label c done)
               (store-home dst obj))))
          (:aref
           (destructuring-bind (dst array index &optional slot) operands
             (load-home obj array)
             (when (risc-sampled-site-p id) (r-profile c +profile-layout+ id))
             (risc-vector-access c :aref (lambda () (load-home idx index))
                                 (indexed-miss c bad-list slot array index)
                                 :strings t :transfer transfer)
             (store-home dst obj)))
          ((:char :schar)
           ;; A linked failure slot reports the owner and index.
           (destructuring-bind (dst owner index &optional slot) operands
             (let ((miss (indexed-miss c bad-list slot owner index)))
               (load-home obj owner)
               (when (eq op :schar) (risc-check-simple-string c miss))
               (risc-string-ref c (lambda () (load-home idx index)) miss)
               (store-home dst obj))))
          ((:store :svstore :char-store :schar-store)
           (destructuring-bind (dst owner index value &optional slot) operands
             (when (and (eq op :store) (risc-listed-site-p id))
               (load-home obj owner)
               (r-profile c +profile-layout+ id))
             (r-vector-call c op (list owner index value) homes
                            (indexed-miss c bad-list slot owner index value) transfer)
             (store-home dst obj)))
          (:vector-call
           (destructuring-bind (dst mode &rest inputs) operands
             ;; Dense T1 reports through its runtime stub. Assigned frames
             ;; pass the offending OBJ to the linked sequence error handler.
             (r-vector-call c (if (consp mode) (car mode) mode) inputs homes
                            (if (and (consp mode) (not (body-code-runtime-ok c)))
                                (unary-failure-label c obj (cdr mode) bad-list)
                                bad-list)
                            transfer)
             (store-home dst obj)))
          (:structure
           (destructuring-bind (dst descriptor &rest inputs) operands
             (r-structure c descriptor inputs homes bad-list transfer)
             (store-home dst obj)))
          ((:format :key-call :process-env :install-code :symbol-cell)
           (destructuring-bind (dst plan &rest inputs) operands
             (risc-buffer-call c (ecase op (:format +exec-format+) (:key-call +exec-key+)
                                   (:process-env +exec-process-env+)
                                   (:install-code +exec-install-code+)
                                   (:symbol-cell +exec-symbol-cell+))
                               plan inputs homes transfer)
             (store-home dst obj)))
          ((:call :save-call :forward-call :invoke :save-invoke)
           (destructuring-bind (dst slot &rest inputs) operands
             (when (member op '(:save-call :save-invoke))
               (assert (null dst))
               (prepare 0))
             (check-type slot (unsigned-byte 32))
             (let ((tail (risc-overflow c inputs load-home)))
               (unless (shuffle :prefix)
                 (loop for src in inputs for reg in args do (load-home reg src)))
               (risc-count c (length inputs))
               (let ((cleanup (and tail frame))
                     (hit (let ((inline (risc-port-inline-call *risc*)))
                            (and inline (funcall inline c body op id slot inputs)))))
                 ;; Sample the callable as x86-64 INVOKE-SAMPLE-SITE does:
                 ;; at every site under T, else at a listed one. Only
                 ;; AArch64's INVOKE records it.
                 (let ((site (and (risc-sampled-site-p id) id)))
                   (if (member op '(:invoke :save-invoke))
                       (r-invoke c body slot cleanup site)
                       (r-named-dispatch c slot transfer cleanup site)))
                 (when hit (mark-label c hit))))
             (ecase op
               (:forward-call (assert (null dst)) (r-epilogue c +status-normal+))
               ((:save-call :save-invoke) (risc-capture c))
               ((:call :invoke)
                (unless (shuffle :result)
                  (store-home dst (first (risc-port-results *risc*))))))))
          (:inline-keep (assert shuffle))
          (:inline-guard (assert (shuffle :inline-guard)))
          ((:checkpoint :osr-header)
           ;; A probe can request an in-frame transition at a canonical
           ;; loop header or just after packet publication. No scratch
           ;; values or register-only roots may cross this call.
           (let ((phase (if (eq op :osr-header) :before (first operands)))
                 (helper (risc-port-helper *risc*)) (done (gensym)))
             (when (eq op :osr-header)
               (mark-label c (first operands))
               (risc-resume c id 3))
             (r-ld c helper exec +exec-checkpoint+)
             (r-cbz c helper done)
             (r-mapped-call c (ecase phase (:before 7) (:after-call 8)) (gensym))
             ;; Zero stays, one transfers, and anything else is the
             ;; address of an entry stub.
             (r-cmpl-imm c obj 1)
             (r-branch c :eq transfer)
             (r-branch c :lo done)
             (r-jump-register c obj)
             (mark-label c done)
             (when (eq op :osr-header)
               (check-type (second operands) (unsigned-byte 15))
               (r-load-constant c idx (second operands))
               (when (third operands) (mark-label c (third operands))))))
          (:poll
           (let ((resume (gensym)))
             (risc-poll c body resume id)
             (mark-label c resume)))
          (:cons
           (destructuring-bind (dst car cdr) operands
             (let ((done (let ((prefix (risc-port-cons-prefix *risc*)))
                           (and prefix (funcall prefix c body id car cdr))))
                   (exhausted (rb-exhausted body)) (ready (gensym)))
               ;; Bump a 16-byte cons span. The cursor and limit are aligned.
               (r-ld c obj exec +exec-cons-next+)
               (r-ld c idx exec +exec-cons-end+)
               (r-cmp-signed c obj idx)
               (r-branch c :ne ready)
               (risc-poll c body exhausted id)
               ;; Reload the new semispace and all operands after collection.
               (r-ld c obj exec +exec-cons-next+)
               (r-ld c idx exec +exec-cons-end+)
               (r-cmp-signed c obj idx)
               (r-branch c :eq exhausted)
               (mark-label c ready)
               (load-home arg car)
               (r-st c arg obj +car-offset+)
               (load-home arg cdr)
               (r-st c arg obj +cdr-offset+)
               ;; Publish the fields before the new cons itself.
               (funcall (risc-port-store-barrier *risc*) c)
               (r-add-imm c idx obj +alignment+)
               (r-st c idx exec +exec-cons-next+)
               (r-add-imm c obj obj +list-tag+)
               (when done (mark-label c done))
               (store-home dst obj))))
          (:fixnum-add
           ;; Both tag failures and overflow branch before committing DST.
           (destructuring-bind (dst lhs rhs slow) operands
             (load-home obj lhs)
             (load-home arg rhs)
             (r-test-bits c obj 1)
             (r-branch c :ne slow)
             (r-test-bits c arg 1)
             (r-branch c :ne slow)
             (store-home dst (r-checked c :add slow))))
          ((:add :sub :rational-product)
           (destructuring-bind (dst lhs rhs &optional slot) operands
             (let ((slow (gensym)) (done (gensym)) (overflow (gensym))
                   (miss (numeric-miss c transfer slot lhs rhs +exec-number-error+)))
               (load-home obj lhs)
               (load-home arg rhs)
               ;; A guarded T2 exit resumes here. The owner uses the
               ;; advancing T1 counter to identify which body to demote.
               (when (or (member *profile-t1* '(t :arithmetic))
                         (and (consp *profile-t1*) (member id *profile-t1*)))
                 (r-profile c +profile-tags+ id))
               ;; Both tags clear in the low bit means two fixnums.
               (risc-fixnum-pair c slow)
               (let ((result (r-checked c op overflow)))
                 (unless (= result obj) (r-mov c obj result)))
               (r-branch c :al done)
               ;; ARG still holds RHS. Reload LHS, and the exact helper
               ;; returns the bignum result so execution resumes.
               (mark-label c overflow)
               (load-home obj lhs)
               (mark-label c slow)
               (risc-integer-helper c (ecase op (:add 0) (:sub 1) (:rational-product 5)) miss)
               (mark-label c done)
               (store-home dst obj))))
          (:ash-right
           (destructuring-bind (dst value count) operands
             (let ((slow (gensym)) (done (gensym)))
               (load-home obj value)
               (load-home arg count)
               ;; A bignum dividend, or a negative or oversized count,
               ;; takes the exact helper.
               (risc-fixnum-pair c slow)
               (r-cmpl-imm c arg 124)
               (r-branch c :hi slow)
               (funcall (risc-port-ash-right *risc*) c)
               (r-branch c :al done)
               (mark-label c slow)
               (risc-integer-helper c 8 transfer)
               (mark-label c done)
               (store-home dst obj))))
          (:bit-measure
           (destructuring-bind (dst value kind) operands
             (load-home obj value)
             (risc-bit-measure c kind)
             (store-home dst obj)))
          (:divide-immediate
           (destructuring-bind (dst value (kind divisor)) operands
             (risc-divide-immediate c kind divisor (lambda (reg) (load-home reg value)))
             (store-home dst obj)))
          (t (return-from risc-operation nil)))
        t))))

;;; LOGCOUNT, INTEGER-LENGTH and division by a constant for a tagged
;;; fixnum, as EMIT-BIT-MEASURE and EMIT-DIVIDE-IMMEDIATE on x86-64.
;;; Each step writes its first register from itself, so two-address
;;; s390x can run them. Only OBJ, ARG and AUX change, and the result is
;;; the tagged fixnum in OBJ.
(defun r-asr (c rd rs n) (funcall (risc-port-asr *risc*) c rd rs n))
(defun r-clz (c) (funcall (risc-port-clz *risc*) c))
(defun r-popcount (c) (funcall (risc-port-popcount *risc*) c))
(defun r-mul (c) (funcall (risc-port-mul *risc*) c))
(defun r-mul-high (c signed) (funcall (risc-port-mul-high *risc*) c signed))

(defun risc-bit-measure (c kind)
  ;; OBJ holds N = 2x. Both measures are defined on Y = x for x >= 0
  ;; and -1-x otherwise, and N XOR its sign is 2Y or 2Y+1.
  (with-risc-registers
    (r-mov c arg obj)
    (r-asr c arg arg 63)
    (r-xor c obj obj arg)
    (ecase kind
      (:integer-length
       ;; With the low bit set, the index of the top bit is the length of
       ;; Y, including zero.
       (r-load-constant c aux 1)
       (r-or c obj obj aux)
       (r-clz c)
       (r-load-constant c aux 63)
       (r-sub c aux aux obj)
       (r-mov c obj aux))
      (:logcount
       (r-lsr c obj obj 1)
       (r-popcount c)))
    (r-add c obj obj obj)))

(defun risc-divide-immediate (c kind divisor load-value)
  ;; LOAD-VALUE loads the tagged dividend N = 2x into a register. See
  ;; DIVIDE-MULTIPLIER and DIVISIBLE-CONSTANTS for the constants.
  (assert (<= 2 divisor #x3fffffff))
  (with-risc-registers
    (let ((doubled (+ divisor divisor)) (done (gensym)))
      (flet ((remainder ()
               ;; OBJ holds the tagged quotient. The remainder is N - 2D*Q.
               (r-mov c arg obj)
               (r-load-constant c aux divisor)
               (r-mul c)
               (funcall load-value arg)
               (r-sub c arg arg obj)
               (r-mov c obj arg)))
        (cond
          ((eq kind :divisible)
           (multiple-value-bind (inverse bias k bound) (divisible-constants divisor)
             (funcall load-value arg)
             (r-load-constant c aux inverse)
             (r-mul c)
             (r-load-constant c aux bias)
             (r-add c obj obj aux)
             ;; Rotate right by K.
             (r-mov c arg obj)
             (r-lsr c obj obj k)
             (r-lsl c arg arg (- 64 k))
             (r-or c obj obj arg)
             (r-load-constant c aux bound)
             ;; Branch on the comparison itself: a constant load may set
             ;; the flags on some ports.
             (let ((other (gensym)))
               (r-cmp c obj aux)
               (r-branch c :hi other)
               (r-load-constant c obj 0)
               (r-branch c :al done)
               (mark-label c other)
               (r-load-constant c obj 2)
               (mark-label c done))))
          ((zerop (logand divisor (1- divisor)))
           (let ((bits (1- (integer-length divisor))))
             (ecase kind
               (:floor (funcall load-value obj)
                       (r-asr c obj obj (1+ bits))
                       (r-lsl c obj obj 1))
               (:mod (funcall load-value obj)
                     (r-load-constant c aux (- doubled 2))
                     (r-and c obj obj aux))
               ((:truncate :rem)
                ;; Bias a negative dividend by 2D-1 so that the shift
                ;; rounds toward zero.
                (funcall load-value arg)
                (r-asr c arg arg 63)
                (r-lsr c arg arg (- 63 bits))
                (funcall load-value obj)
                (r-add c arg arg obj)
                (if (eq kind :truncate)
                    (progn (r-asr c arg arg (1+ bits))
                           (r-lsl c arg arg 1)
                           (r-mov c obj arg))
                    (progn (r-load-constant c aux (- doubled))
                           (r-and c arg arg aux)
                           (r-sub c obj obj arg)))))))
          (t
           (multiple-value-bind (multiplier shift)
               (divide-multiplier (if (member kind '(:truncate :rem)) :truncate :floor) divisor)
             (if (member kind '(:truncate :rem))
                 (progn
                   ;; A signed product, rounded up for a negative dividend.
                   (funcall load-value arg)
                   (r-load-constant c aux multiplier)
                   (r-mul-high c t)
                   (r-asr c obj obj shift)
                   (funcall load-value arg)
                   (r-asr c arg arg 63)
                   (r-sub c obj obj arg))
                 (progn
                   ;; Map a negative x to -1-x, divide unsigned, map back.
                   (funcall load-value arg)
                   (r-mov c obj arg)
                   (r-asr c obj obj 63)
                   (r-xor c arg arg obj)
                   (r-load-constant c aux multiplier)
                   (r-mul-high c nil)
                   (r-lsr c obj obj shift)
                   (funcall load-value arg)
                   (r-asr c arg arg 63)
                   (r-xor c obj obj arg)))
             (r-add c obj obj obj)
             (when (member kind '(:rem :mod)) (remainder)))))))))

(defun risc-operations (c body selected leaves own)
  "Emit the operations of BODY. OWN takes the kind of an operation, its
ID, OP, OPERANDS and SELECTED replacement, and returns true when it
emitted the operation. The kind is :SELECTED for an operation in
SELECTED, :LEAF for one in LEAVES, and otherwise OP; RISC-OPERATION
emits what OWN does not."
  (let ((seen (make-hash-table)) (shuffle (rb-shuffle body))
        (load-home (rb-load-home body)) (store-home (rb-store-home body))
        (operations (rb-operations body)))
    (loop for (id op . operands) in operations
          for contract = (core-contract op)
          for replacement = (and selected (gethash id selected))
          for kind = (cond (replacement :selected) ((and leaves (gethash id leaves)) :leaf) (t op))
          for prior-maps = (body-code-calls c) do
      (check-type id (unsigned-byte 32))
      (assert (not (gethash id seen)))
      (setf (gethash id seen) t)
      ;; Only scheduled backedges enter the mapped checkpoint. Keep the
      ;; Before PC and OSR source together after the bypass.
      (when (and (eq op :osr-header) (third operands))
        (push (cons (first operands) (third operands)) (rb-fast-headers body))
        (r-branch c :al (third operands)))
      (risc-resume c id 0)
      (when shuffle (funcall shuffle :before id c load-home store-home))
      (unless (or (funcall own kind id op operands replacement)
                  (and (eq kind op) (risc-operation c body id op operands)))
        (error "The ~A T1 emitter does not support ~S yet" (risc-port-name *risc*) op))
      (let ((maps (body-code-calls c)) (point (core-safepoint contract operands)))
        (unless (eq point (unless (eq maps prior-maps)
                            (assert (eq (rest maps) prior-maps))
                            (if (logbitp 31 (first maps)) :poll :call)))
          (error "Wrong safepoint map for ~S at ~D" op id))
        (when (after-call-p contract point) (risc-resume c id 1)))
      (setf (rb-previous-symbol body) (and (eq op :symbol) (first operands)))
      (when shuffle (funcall shuffle :after id c load-home store-home)))
    (assert (core-leaves-body-p (second (car (last operations)))))))

(defun risc-symbol-stubs (c body)
  ;; Resolve symbols only after argument evaluation and packing.
  ;; CALLABLE holds the designator and IDX its low tag. AUX and the
  ;; argument registers survive.
  (with-risc-registers
    (let ((unbound (gensym)) (bad-call (gensym)) (frame (rb-frame body)))
      (loop for (miss . entry) in (rb-symbol-calls body) do
        (mark-label c miss)
        (r-compare-nil c callable)
        (r-branch c :eq unbound)
        (r-cmp-imm c idx +heap-tag+)
        (r-branch c :ne bad-call)
        (r-layout c callable +heap-tag+)
        (r-cmp-w-imm c idx +symbol-layout+)
        (r-branch c :ne bad-call)
        (r-ld c callable callable (- +symbol-link-offset+ +heap-tag+))
        (r-cbz c callable unbound)
        (r-ld c callable callable 0)
        (r-cbz c callable unbound)
        (r-branch c :al entry))
      (when (rb-symbol-calls body)
        ;; Failed checks can still have outgoing arguments on the stack.
        (mark-label c unbound)
        (funcall (risc-port-frame-to-sp *risc*) c frame)
        (r-ld c obj exec +exec-undefined-function+)
        (r-st c obj exec +exec-pending+)
        (r-branch c :al (rb-transfer body))
        (mark-label c bad-call)
        (funcall (risc-port-frame-to-sp *risc*) c frame)
        (r-branch c :al (rb-bad-list body))))))

(defun risc-transfer-exit (c body)
  ;; Only frames with dynamic obligations pay for dispatch, and only on
  ;; transfer. The unwinder has installed the target's dynamic state and
  ;; packet before it returns a landing number.
  (with-risc-registers
    (let ((transfer (rb-transfer body)) (shuffle (rb-shuffle body)))
      (mark-label c transfer)
      (when (dynamic-frame-p (rb-operations body) (rb-landings body))
        (funcall (risc-port-pending-conversion *risc*) c transfer)
        (risc-body-control c body +ctrl-unwind+)
        (loop for target in (reverse (rb-landings body)) for i from 1
              do (r-cmp-imm c obj i)
                 (r-branch c :eq target)))
      (r-epilogue c +status-transfer+)
      (when shuffle (funcall shuffle :stubs nil c (rb-load-home body) (rb-store-home body))))))

;;; Profile samplers. RISC-PORT PROFILE counts an event in the site's
;;; record and, for a sampled kind, branches and links to the kind's
;;; stub here once the count passes the record's next sample. TMP then
;;; points at the record and HEAT holds the count. Each stub is a
;;; private, non-collecting leaf entry. It leaves the key in KEY, saves
;;; OBJ and ARG below SP for scratch, and lets no pointer escape into
;;; the profile page.
(defun risc-profile-stubs (c)
  (when (body-code-profile-stubs c)
    (with-risc-registers
      (let ((key (risc-port-key *risc*)) (heat (risc-port-heat *risc*)) (page tmp)
            (record (gensym)) (histogram (gensym)) (done (gensym)) (hits nil))
        (flet ((jump (condition label) (r-branch c condition label))
               (advance (warm)
                 ;; The same 32-bit LCG and interval as x86-64.
                 (multiple-value-bind (shift minimum) (sample-spacing warm)
                   (r-ld-w c idx page +profile-seed+)
                   (r-load-constant c obj +sample-multiplier+)
                   (r-mul32 c idx idx obj)
                   (r-load-constant c obj +sample-increment+)
                   (r-add32 c idx idx obj)
                   (r-st-w c idx page +profile-seed+)
                   (r-lsr32 c idx idx shift)
                   (r-add32 c idx idx heat)
                   (r-add32-imm c idx idx minimum)
                   (r-st-w c idx page 4)))
               (bump (offset)
                 (r-ld-w c idx page offset)
                 (r-add32-imm c idx idx 1)
                 (r-st-w c idx page offset)))
          (loop for (kind . label) in (body-code-profile-stubs c) do
            (mark-label c label)
            (funcall (risc-port-stub-save *risc*) c)
            (cond
              ((or (= kind +profile-call+) (= kind +profile-invoke+))
               ;; The callable is in CALLABLE between its slot load and the call.
               (r-ld c key callable (- +callable-version-offset+ +callable-tag+)))
              ((= kind +profile-layout+)
               ;; Token one denotes a non-heap operand. Read only the layout
               ;; half of the header after checking the tag.
               (r-load-constant c key 1)
               (risc-check-tag c +heap-tag+ record)
               (r-layout c obj +heap-tag+ key)
               (r-add-imm c key key 1))
              ((= kind +profile-trips+)
               ;; OBJ is the tagged completed count at the taken exit. Keys
               ;; are 1 (zero), 2 (1..3), 3 (4..15) and 4 (16 or more).
               (r-load-constant c key 4)
               (dolist (threshold (trip-thresholds))
                 (let ((reached (gensym)))
                   (check-type threshold (unsigned-byte 15))
                   (r-cmpl-imm c obj (* 2 threshold))
                   (jump :hs reached)
                   (r-add-imm c key key -1)
                   (mark-label c reached))))
              ((= kind +profile-tags+)
               ;; Normalize every even low nibble to fixnum tag zero.
               (flet ((nibble (reg from)
                        (let ((odd (gensym)))
                          (r-and-imm c reg from 15)
                          (r-test-bits c reg 1)
                          (jump :ne odd)
                          (r-load-constant c reg 0)
                          (mark-label c odd))))
                 (nibble key obj)
                 (nibble idx arg)
                 (r-lsl c key key 4)
                 (r-or c key key idx)
                 (r-add-imm c key key 1)))
              (t
               (assert (= kind +profile-branch+))
               ;; Only the branch sampler pays for the warmup test.
               (r-load-constant c obj +branch-warm-visits+)
               (r-cmp32 c heat obj)
               (jump :hs record)
               (advance t)
               (jump :al histogram)))
            (unless (= kind +profile-branch+) (jump :al record)))
          (mark-label c record)
          (advance nil)
          (mark-label c histogram)
          (dotimes (i 4)
            (let ((hit (gensym)) (next (gensym)) (retry (gensym)) (claimed (gensym))
                  (slot (+ +profile-keys+ (* i 8))))
              (push (cons hit (+ +profile-counts+ (* i 4))) hits)
              (r-ld c idx page slot)
              (r-cmp-signed c idx key)
              (jump :eq hit)
              (r-cbnz c idx next)
              ;; Only a first observation competes to claim a zero key.
              (r-add-imm c obj page slot)
              (mark-label c retry)
              (funcall (risc-port-load-reserved *risc*) c idx obj)
              (r-cbnz c idx claimed)
              (funcall (risc-port-store-conditional *risc*) c key obj retry)
              (jump :al hit)
              (mark-label c claimed)
              (r-cmp-signed c idx key)
              (jump :eq hit)
              (mark-label c next)))
          (bump +profile-other+)
          (jump :al done)
          (loop for (label . count) in hits do
            (mark-label c label)
            (bump count)
            (jump :al done))
          (mark-label c done)
          (funcall (risc-port-stub-return *risc*) c))))))
