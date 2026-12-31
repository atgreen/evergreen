;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; Bootstrap emitter for x86-64. Load the generated abi.lisp first.
(in-package #:egcl.abi)

(defstruct body-code
  (bytes (make-array 128 :element-type '(unsigned-byte 8))
         :type (vector (unsigned-byte 8)))
  (cursor 0)
  ;; PC just after a covered framed arity branch (see *COVERED-MISS-LABEL*).
  (covered-fallthrough nil)
  ;; (PC . LABEL) of rel8 branches resolved here, not by the loader.
  (short-fixups nil)
  unary-failures svref-failures indexed-failures numeric-inputs numeric-errors
  (labels (make-hash-table :test #'eql))
  fixups calls resumes profile-stubs site-masks
  ;; Reverse emission order, each row (poll PC, definition, Core operation).
  inline-polls
  ;; The label of the wrong-argument-count stub, made on first use.
  entry-arity
  ;; (KIND . LABEL) for each runtime-error stub this body references.
  runtime-failures
  ;; Every tagged home is valid and current: no return roots, no
  ;; register caching. Only then may a stub expose the frame to the GC.
  runtime-ok
  ;; (LABEL OP DONE RESUME BAD-NUMBER) for loop limits that are not fixnums.
  limit-stubs)

(defconstant +sample-multiplier+ 1664525)
(defconstant +sample-increment+ 1013904223)
(defconstant +branch-warm-visits+ 16384)
(defun sample-spacing (warm)
  ;; Extract high bits from the LCG and add the minimum interval.
  (if warm (values 29 8) (values 27 16)))
(defun trip-thresholds () '(1 4 16))

;;; Software IEEE traps. Every target but x86-64 Linux, which keeps
;;; EXEC-FP-REGION at 664, has the execution's enabled trap mask and
;;; last fault here (asserted in code.rs). The bits are MXCSR's.
(defconstant +exec-fp-traps+ 664)
(defconstant +exec-fp-fault+ 668)
(defconstant +fp-invalid-trap+ 1)
(defconstant +fp-overflow-trap+ 8)

(defun emit-single-fault-check (c &key result operand trap)
  "Derive the IEEE exception of a single-float sum or product as x86-64
hardware would raise it, for a port whose FPU runs with traps masked.
An infinity from finite operands is overflow and a NaN from operands
that are not NaN is invalid. The port's steps:
  RESULT (finite nan)          branch to FINITE or NAN, or fall through
                               for an infinity
  OPERAND (which class label)  branch to LABEL if operand WHICH (:A or :B)
                               is of CLASS: :SPECIAL (infinite or NaN) or :NAN
  TRAP (code done)             branch to DONE if trap CODE is masked;
                               otherwise record it as the fault and fail."
  (let ((done (gensym)) (nan (gensym)))
    (funcall result done nan)
    (funcall operand :a :special done)
    (funcall operand :b :special done)
    (funcall trap +fp-overflow-trap+ done)
    (mark-label c nan)
    (funcall operand :a :nan done)
    (funcall operand :b :nan done)
    (funcall trap +fp-invalid-trap+ done)
    (mark-label c done)))

(defvar *object-target* (if (eq *target-os* :windows) +windows-x64+ +linux-x64+)
  "ABI target identifier written into each EGC1 header.")
(defvar *target-feature* :x86-64 "Target architecture feature visible to compiled source.")
(defvar *target-byte-order* :little-endian "Byte order feature visible to compiled source.")
(defvar *machine-target* :x64 "Instruction set the optimizing tiers select for.")
(defvar *osr-compiler* nil
  "When set, the OSR pair compiler for another target. It takes COMPILE-OSR-PAIR's arguments.")
(defvar *baseline-emitter* nil
  "When set, the T1 emitter for another target. It takes EMIT-BASELINE's arguments.")
(defvar *profile-trip-tests* nil "Trip sites map to (home thresholds exit-kind) or T for a count already in RAX.")
(defvar *profile-t1* nil "NIL disables instrumentation, :HEAT counts entries and backedges, :ARITHMETIC adds operand tags, a list selects helper arithmetic site IDs, T samples all sites.")

(defun pc (code) (body-code-cursor code))

(defun copy-code-prefix (dest start source count)
  ;; Both buffers are private simple octet arrays. Keep only offsets
  ;; and tagged vectors live between bounded copies.
  #+egcl
  (let ((at 0))
    (loop while (< at count) do
      (let ((n (min 4096 (- count at))))
        (unless (egcl-prim:copy-octets dest (+ start at) source at n)
          (error "Invalid code buffer span"))
        (incf at n))))
  #-egcl
  (replace dest source :start1 start :end2 count)
  dest)

(defun reserve-code (code end)
  (let* ((bytes (body-code-bytes code)) (size (length bytes)))
    (if (typep (- size end) '(integer 0 4294967295))
        bytes
        (let ((next (make-array (max end (+ size size)) :element-type '(unsigned-byte 8))))
          (copy-code-prefix next 0 bytes (pc code))
          (setf (body-code-bytes code) next)))))

;; Keep traversal visible in the two dynamic-extent callers. Evaluate
;; both forms before introducing any of the loop's local variables.
(defmacro append-octets (destination elements)
  `(let ((code ,destination) (bytes ,elements))
     (let* ((at (pc code)) (end (+ at (length bytes))) (out (reserve-code code end)))
       (dolist (b bytes)
         (setf (aref out at) b)
         (incf at))
       (setf (body-code-cursor code) end)
       nil)))

(defun octets (code &rest bytes)
  (declare (dynamic-extent bytes))
  (append-octets code bytes))

;; Reserve once and publish the new PC only after the complete write.
(defun octets-2 (code a b)
  (let* ((at (pc code)) (end (+ at 2)) (out (reserve-code code end)))
    (setf (aref out at) a (aref out (1+ at)) b
          (body-code-cursor code) end)
    nil))
(defun octets-3 (code a b c)
  (let* ((at (pc code)) (end (+ at 3)) (out (reserve-code code end)))
    (setf (aref out at) a (aref out (1+ at)) b (aref out (+ at 2)) c
          (body-code-cursor code) end)
    nil))
(defun octets-4 (code a b c d)
  (let* ((at (pc code)) (end (+ at 4)) (out (reserve-code code end)))
    (setf (aref out at) a (aref out (1+ at)) b
          (aref out (+ at 2)) c (aref out (+ at 3)) d
          (body-code-cursor code) end)
    nil))
(defun octets-5 (code a b c d x)
  (let* ((at (pc code)) (end (+ at 5)) (out (reserve-code code end)))
    (setf (aref out at) a (aref out (1+ at)) b
          (aref out (+ at 2)) c (aref out (+ at 3)) d
          (aref out (+ at 4)) x (body-code-cursor code) end)
    nil))

(defun little (code value width)
  ;; Arithmetic shift sign-extends negative displacements. Stop shifting
  ;; once only padding remains, without constructing a BYTE per octet.
  (let* ((at (pc code)) (end (+ at width)) (out (reserve-code code end)))
    (dotimes (i width)
      (setf (aref out (+ at i)) (logand value 255))
      (unless (or (eql value 0) (eql value -1))
        (setf value (ash value -8))))
    (setf (body-code-cursor code) end)
    nil))
(defun little-tagged-difference (code value &optional (base 0))
  ;; Emit 2*(value-base) modulo 2^64. A target fixnum can hold either
  ;; half, but neither the unsigned span nor the tagged limit in general.
  (let* ((lo (- (ldb (byte 31 0) value) (ldb (byte 31 0) base)))
         (hi (- (- (ash value -31) (ash base -31)) (if (minusp lo) 1 0))))
    (little code (+ lo lo) 4)
    (little code hi 4)))

(defun emit-fixnum-constant (c value)
  ;; Load tagged VALUE into RAX with the shortest encoding. XOR also
  ;; breaks the dependency on the old register, but it changes the
  ;; flags, so call this only between Core operations.
  (cond ((eql value 0) (octets-2 c #x31 #xc0))             ; xor eax,eax
        ((typep value '(integer 1 #x7fffffff))
         ;; Writing a 32-bit register clears its high half.
         (octets c #xb8)
         (little c (+ value value) 4))
        ((typep value '(integer #x-40000000 -1))
         (octets-3 c #x48 #xc7 #xc0)                       ; mov rax, simm32
         (little c (+ value value) 4))
        (t (octets-2 c #x48 #xb8)                          ; movabs rax
           (little-tagged-difference c value))))

(defun fresh-label ()
  ;; The label table compares identity. A printed serial number would
  ;; only spend time formatting and advance the user's GENSYM counter.
  (make-symbol "L"))

(defun mark-label (code label)
  ;; An offset of zero is a binding. Only NIL denotes an unseen label.
  (let ((labels (body-code-labels code)))
    (assert (not (gethash label labels)))
    (setf (gethash label labels) (pc code))))
(defun reference-short (code target)
  ;; A forward rel8 local branch. RESOLVE-SHORT-FIXUPS patches it.
  (push (cons (pc code) target) (body-code-short-fixups code))
  (octets code 0))

(defun resolve-short-fixups (code out-of-range)
  (loop for (at . target) in (body-code-short-fixups code)
        for delta = (- (or (gethash target (body-code-labels code))
                           (error "Undefined label ~S" target))
                       (1+ at))
        do (if (typep delta '(signed-byte 8))
               (setf (aref (body-code-bytes code) at) (ldb (byte 8 0) delta))
               (funcall out-of-range))))

(defun label-referenced-p (code label)
  ;; Any local rel32 or rel8 branch recorded so far.
  (or (find label (body-code-fixups code) :key #'third)
      (find label (body-code-short-fixups code) :key #'cdr)))

(defun reference (code kind target)
  (push (list (pc code) kind target) (body-code-fixups code))
  (little code 0 4))

;; Expand constant register choices while compiling the compiler. Only
;; displacements, labels and the output buffer are evaluated at emission.
;; Use explicit widths where the loader recognizes a fixed instruction.
(defmacro x64 (out &rest instructions)
  ;; OUT names a lexical buffer. Each write refers to that same binding.
  (unless (atom out) (error "Expected a code buffer variable, got ~S" out))
  (let (bytes forms)
    (labels ((reg (name)
               (case name
                 (:rax 0) (:rcx 1) (:rdx 2) (:rbx 3) (:rsp 4) (:rbp 5) (:rsi 6) (:rdi 7)
                 (:r8 8) (:r9 9) (:r10 10) (:r11 11) (:r12 12) (:r13 13) (:r14 14) (:r15 15)
                 (otherwise (error "Invalid x64 register ~S" name))))
             (emit (&rest values) (dolist (value values) (push value bytes)))
             (flush ()
               (when bytes
                 (push `(octets ,out ,@(nreverse bytes)) forms)
                 (setf bytes nil)))
             (encode (opcode field base mode wide)
               ;; REX.W selects 64 bits. R and B hold the high register
               ;; bits. The remaining three bits go into ModR/M.
               (let ((rex (+ #x40 (if wide 8 0) (ash (logand field 8) -1) (ash base -3))))
                 (unless (eql rex #x40) (emit rex))
                 (emit opcode (+ mode (ash (logand field 7) 3) (logand base 7)))))
             (memory (opcode field address wide)
               (destructuring-bind (width name disp) address
                 (let ((base (reg name)))
                   (encode opcode field base (case width (:disp8 #x40) (:disp32 #x80)
                                                  (otherwise (error "Invalid x64 address ~S" address))) wide)
                   (when (eql 4 (logand base 7)) (emit #x24))
                   (case width
                     (:disp8
                      (unless (typep disp '(signed-byte 8)) (error "Invalid x64 disp8 ~S" disp))
                      (emit (logand disp #xff)))
                     (:disp32 (flush) (push `(little ,out ,disp 4) forms)))))))
      (dolist (insn instructions)
        (destructuring-bind (op dst &optional src) insn
          (case op
            ((:mov :test)
             (if (and (eq op :mov) (not (atom src)))
                 (memory #x8b (reg dst) src t)
                 (encode (if (eq op :mov) #x89 #x85) (reg src) (reg dst) #xc0 t)))
            (:lea (memory #x8d (reg dst) src t))
            (:call
             (when src (error "Invalid x64 call ~S" insn))
             (if (not (atom dst))
                 (memory #xff 2 dst nil)
                 (encode #xff 2 (reg dst) #xc0 nil)))
            ((:jcc :jcc8)
             (unless src (error "Missing x64 label ~S" insn))
             (let ((cc (case dst (:equal #x84) (:not-equal #x85)
                         (otherwise (error "Invalid x64 condition ~S" dst)))))
               (if (eq op :jcc8)
                   (progn (emit (- cc 16)) (flush) (push `(reference-short ,out ,src) forms))
                   (progn (emit #x0f cc) (flush) (push `(reference ,out 0 ,src) forms)))))
            (otherwise (error "Invalid x64 instruction ~S" insn)))))
      (flush)
      `(progn ,@(nreverse forms)))))

(defun emit-loop-backedge (c cc target)
  ;; Assigned layout has already bound the body label. Its distance
  ;; from the end of a two-byte Jcc is invariant under code relocation.
  ;; Keep the ordinary rel32 fixup for bodies beyond signed-byte reach.
  (let* ((start (gethash target (body-code-labels c)))
         (delta (- start (+ (pc c) 2))))
    (if (>= delta -128)
        (octets-2 c (- cc #x10) (logand delta #xff))
        (progn (octets-2 c #x0f cc) (reference c 0 target)))))

(defun bounded-operand-profile-p (kind)
  ;; Helper promotion consumes one initial sample window per operation.
  (and (consp *profile-t1*)
       (or (= kind +profile-tags+) (= kind +profile-layout+)
           (= kind +profile-call+) (= kind +profile-invoke+))))

(defun sampled-dispatcher-p (operations)
  (and (consp *profile-t1*)
       (loop for op in operations
             thereis (and (eq (second op) :save-invoke)
                          (member (first op) *profile-t1*)))))

(defun invoke-sample-site (id)
  (and (or (eq t *profile-t1*) (and (consp *profile-t1*) (member id *profile-t1*))) id))

(defun emit-profile (c kind site &optional thresholds)
  ;; R11 points into a non-executable page. Aligned load/add/store
  ;; deliberately permits lost increments, never wrap a saturated counter.
  (let ((sample (or (= kind +profile-call+) (= kind +profile-branch+) (= kind +profile-tags+)
                    (= kind +profile-layout+) (= kind +profile-trips+) (= kind +profile-invoke+))))
    (octets c #x4c #x8d #x1d)
    (reference c kind site)
    (if (bounded-operand-profile-p kind)
        ;; CMP [R11],16384 / JAE past CALL. No further writes after warmup.
        (octets c #x41 #x81 #x3b 0 #x40 0 0 #x73 5)
        (octets c #x41 #x8b #x1b #x83 #xfb #xff #x74 (if sample 17 6)
                #x83 #xc3 1 #x41 #x89 #x1b))
    (when sample
      (let* ((key (if (= kind +profile-trips+) (or thresholds (trip-thresholds)) kind))
             (stub (or (assoc key (body-code-profile-stubs c) :test #'equal)
                       (first (push (cons key (fresh-label)) (body-code-profile-stubs c))))))
        (unless (bounded-operand-profile-p kind)
          (octets c #x41 #x3b #x5b 4 #x72 5))
        (octets c #xe8)
        (reference c +profile-sample+ (cdr stub))))))

(defun emit-profile-stubs (c)
  ;; Private, non-collecting leaf entries. Preserve RAX, the argument
  ;; registers and count. No pointer escapes into the profile page.
  (when (body-code-profile-stubs c)
    (let ((record (fresh-label)) (histogram (fresh-label)))
      (flet ((jump (cc label)
               (if cc (octets c #x0f cc) (octets c #xe9))
               (reference c 0 label))
             (advance (warm)
               (multiple-value-bind (shift minimum) (sample-spacing warm)
                 (octets c #x45 #x69 #x6b +profile-seed+) (little c +sample-multiplier+ 4)
                 (octets c #x41 #x81 #xc5) (little c +sample-increment+ 4)
                 (octets c #x45 #x89 #x6b +profile-seed+ #x41 #xc1 #xed shift
                         #x42 #x8d #x5c #x2b minimum #x41 #x89 #x5b 4))))
        (loop for ((key . label) . more) on (body-code-profile-stubs c)
              for kind = (if (consp key) +profile-trips+ key) do
          (mark-label c label)
          (when (bounded-operand-profile-p kind)
            ;; Bump visits and return early until the next random sample.
            (octets c #x41 #x8b #x1b #x83 #xc3 1 #x41 #x89 #x1b
                    #x41 #x3b #x5b 4 #x73 1 #xc3))
          (cond
            ((or (= kind +profile-call+) (= kind +profile-invoke+))
             (octets c #x4c #x8b #x60 (- +callable-version-offset+ +callable-tag+)))
            ((= kind +profile-layout+)
             ;; Token one denotes a non-heap operand. Read only the low
             ;; layout word after checking the tag. Zero means empty.
             (octets c #x41 #xbc 1 0 0 0
                     #x41 #x89 #xc5 #x41 #x83 #xe5 +tag-mask+
                     #x41 #x83 #xfd +heap-tag+)
             (jump #x85 record)
             (octets c #x44 #x8b #x60 (ldb (byte 8 0) (- +heap-tag+))
                     #x49 #xff #xc4))
            ((= kind +profile-trips+)
             ;; A monotone counter starting in fixnum range must cross
             ;; every representable threshold before becoming a bignum.
             (octets c #x41 #xbc 4 0 0 0 #xa8 1)
             (jump #x85 record)
             (dolist (threshold key)
               (let ((tagged (* 2 threshold)))
                 (cond ((typep tagged '(signed-byte 8))
                        (octets c #x48 #x83 #xf8 (ldb (byte 8 0) tagged)))
                       ((typep tagged '(signed-byte 32))
                        (octets c #x48 #x3d) (little c tagged 4))
                       (t
                        (octets c #x49 #xbd) (little c tagged 8)
                        (octets c #x4c #x39 #xe8)))) ; cmp rax,r13
               ;; Subtract one for each threshold still ahead. R12
               ;; stays in [1,4], so only the low byte needs updating.
               (octets c #x41 #x0f (if (> (first key) (second key)) #x9f #x9c)
                       #xc5 #x45 #x28 #xec))) ; setg/setl r13b; sub r12b,r13b
            ((= kind +profile-tags+)
             ;; Normalize every even low nibble to fixnum tag zero.
             (octets c #x41 #x89 #xc4 #x41 #x83 #xe4 +tag-mask+
                     #x41 #xf6 #xc4 1 #x75 3 #x45 #x31 #xe4
                     #x41 #x89 #xd5 #x41 #x83 #xe5 +tag-mask+
                     #x41 #xf6 #xc5 1 #x75 3 #x45 #x31 #xed
                     #x41 #xc1 #xe4 4 #x45 #x09 #xec #x41 #xff #xc4))
            (t
             (assert (= kind +profile-branch+))
             ;; Only the branch sampler pays for the warmup test.
             (octets c #x81 #xfb) (little c +branch-warm-visits+ 4)
             (jump #x83 record)
             (advance t)
             (jump nil histogram)))
          (when (and more (/= kind +profile-branch+)) (jump nil record)))
        (mark-label c record)
        (advance nil)
        (mark-label c histogram)
        ;; R13 is free after advancing the sampling cursor. Use it to
        ;; index the four 64-bit keys and their 32-bit hit counters.
        ;; Index four lands on OTHER after all four comparisons miss.
        (assert (= +profile-other+ (+ +profile-counts+ 16)))
        (let ((probe (fresh-label)) (next (fresh-label)) (hit (fresh-label)))
          (octets c #x49 #x89 #xc6 #x45 #x31 #xed) ; save RAX in R14, zero R13D
          (mark-label c probe)
          (octets c #x4b #x8b #x44 #xeb +profile-keys+ #x4c #x39 #xe0)
          (x64 c (:jcc8 :equal hit))
          (x64 c (:test :rax :rax) (:jcc8 :not-equal next))
          ;; Claim an empty key. If another writer won, CMPXCHG left
          ;; its key in RAX. Count a matching claim in this same bin.
          (octets c #xf0 #x4f #x0f #xb1 #x64 #xeb +profile-keys+)
          (x64 c (:jcc8 :equal hit))
          (octets c #x4c #x39 #xe0)
          (x64 c (:jcc8 :equal hit))
          (mark-label c next)
          (octets c #x41 #xff #xc5 #x41 #x83 #xfd 4) ; INC R13D, CMP R13D,4
          (emit-loop-backedge c #x82 probe)
          (mark-label c hit)
          (octets c #x43 #xff #x44 #xab +profile-counts+ ; INC [R11+R13*4+counts]
                  #x4c #x89 #xf0 #xc3))))))

(defun emit-character (c code)
  (assert (and (<= 0 code #x10ffff) (not (<= #xd800 code #xdfff))))
  (octets c #xb8)
  (little c (logior (ash code 4) +character-tag+) 4))

(defun check-rax-tag (c tag failure &optional (kind 0))
  ;; The loader validates the exact byte sequence at an invoke guard.
  ;; Elsewhere the low bits of EAX - tag are zero iff the tag matches.
  (if (= kind +invoke-guard+)
      (octets c #x41 #x89 #xc3 #x41 #x83 #xe3 +tag-mask+
                #x41 #x83 #xfb tag #x0f #x85)
      (octets c #x44 #x8d #x58 (- 256 tag) #x41 #xf6 #xc3 +tag-mask+ #x0f #x85))
  (reference c kind failure))

(defun emit-char-code (c failure)
  (check-rax-tag c +character-tag+ failure)
  ;; Remove the low tag and leave the scalar shifted once as a fixnum.
  (octets c #x34 +character-tag+ #x48 #xc1 #xe8 3))

(defun emit-single-cast (c op failure)
  ;; A tagged unsigned word is in [0, 2^33) and even. Shift it left 31
  ;; to position the payload. The inverse drops the entire low tag word.
  ;; Integer shifts preserve all NaN payloads, including signaling NaNs.
  (ecase op
    (:bits-single
     (octets c #xa8 +fixnum-mask+ #x0f #x85)
     (reference c 0 failure)
     (octets c #x49 #x89 #xc3 #x49 #xc1 #xeb 33 #x0f #x85)
     (reference c 0 failure)
     (octets c #x48 #xc1 #xe0 31 #x0c +single-tag+))
    (:single-bits
     (octets c #x83 #xf8 +single-tag+ #x0f #x85)
     (reference c 0 failure)
     (octets c #x48 #xc1 #xe8 31))))

(defun emit-fixnum-guard (c low high miss)
  ;; RAX carries the operand and result. R11 is reserved in both tiers.
  ;; After the tag check unsigned subtraction also rejects values below LOW.
  (check-type low (signed-byte 63))
  (check-type high (signed-byte 63))
  (assert (<= low high))
  (octets c #xa8 +fixnum-mask+ #x0f #x85)
  (reference c 0 miss)
  (unless (and (= low -4611686018427387904) (= high 4611686018427387903))
    (unless (zerop low)
      (octets c #x49 #xbb) (little-tagged-difference c low)
      (octets c #x4c #x29 #xd8))
    (octets c #x49 #xbb) (little-tagged-difference c high low)
    (octets c #x49 #x39 #xc3 #x0f #x82)
    (reference c 0 miss)))

;; RAX holds a tagged fixnum. Leave its character, or NIL for a
;; surrogate, in RAX. R11 is scratch.
(defun emit-code-char (c failure)
  (let ((scalar (fresh-label)) (done (fresh-label)))
    (emit-fixnum-guard c 0 #x10ffff failure)
    ;; All surrogate code points share the same high bits.
    (octets c #x41 #x89 #xc3 #x41 #xc1 #xeb 12 #x41 #x83 #xfb 27 #x0f #x85)
    (reference c 0 scalar)
    (octets c #x49 #x8b #x47 +exec-nil+ #xe9)
    (reference c 0 done)
    (mark-label c scalar)
    (octets c #xc1 #xe0 3 #x0c +character-tag+)
    (mark-label c done)))

(defun check-simple-string (c failure)
  (check-rax-tag c +heap-tag+ failure)
  (assert (= (1+ +string-layout+) +latin1-string-layout+ (1- +bmp-string-layout+)))
  (octets c #x44 #x8b #x58 (ldb (byte 8 0) (- +heap-tag+))
                #x41 #x83 #xeb +string-layout+ #x41 #x83 #xfb 3)
  (octets c #x0f #x83)
  (reference c 0 failure))

(defun unwrap-vector (c &optional size-done logical)
  ;; Type predicates follow the entire chain. Size queries stop at the
  ;; first descriptor, regardless of any fill pointer on its parent.
  (let ((again (fresh-label)) (plain (fresh-label)) (capacity (fresh-label)))
    (mark-label c again)
    (check-rax-tag c +instance-tag+ plain)
    (octets c #x83 #x78 (ldb (byte 8 0) (- +instance-tag+)) +adjustable-vector-layout+ #x0f #x85)
    (reference c 0 plain)
    (cond (size-done
           (when logical
             (octets c #x4c #x8b #x58 (- 16 +instance-tag+) #x4d #x3b #x5f +exec-nil+ #x0f #x84)
             (reference c 0 capacity)
             (octets c #x4c #x89 #xd8 #xe9)
             (reference c 0 size-done)
             (mark-label c capacity))
           (octets c #x48 #x8b #x40 (- 32 +instance-tag+) #xe9)
           (reference c 0 size-done))
          (t (octets c #x48 #x8b #x40 (- 8 +instance-tag+) #xe9)
             (reference c 0 again)))
    (mark-label c plain)))

(defun resolve-array-index (c load-index failure)
  ;; Keep the physical owner in RAX and a tagged index in R11. No
  ;; interior pointer crosses a call. The private storage link is always
  ;; either another descriptor or a heap payload, even after growth.
  (let ((wrapper (fresh-label)) (again (fresh-label)) (owned (fresh-label)) (done (fresh-label)))
    (check-rax-tag c +heap-tag+ wrapper)
    (funcall load-index)
    (octets c #xe9)
    (reference c 0 done)
    (mark-label c wrapper)
    (check-rax-tag c +instance-tag+ failure)
    (funcall load-index)
    (mark-label c again)
    (octets c #x83 #x78 (ldb (byte 8 0) (- +instance-tag+)) +adjustable-vector-layout+ #x0f #x85)
    (reference c 0 failure)
    (octets c #x4c #x3b #x58 (- 32 +instance-tag+) #x0f #x83)
    (reference c 0 failure)
    ;; NIL is odd. Only displaced descriptors have a fixnum offset.
    (octets c #xf6 #x40 (- 40 +instance-tag+) +fixnum-mask+ #x0f #x85)
    (reference c 0 owned)
    (octets c #x4c #x03 #x58 (- 40 +instance-tag+))
    (mark-label c owned)
    (assert (and (= 0 (logand 2 +instance-tag+)) (= 2 (logand 2 +heap-tag+))))
    (octets c #x48 #x8b #x40 (- 8 +instance-tag+) #xa8 2 #x0f #x84)
    (reference c 0 again)
    (mark-label c done)))

(defun check-string-layout (c failure)
  ;; The heap tag is already checked. Preserve the resolved R11 index.
  (dolist (bound (list (cons +string-layout+ #x82) (cons +bmp-string-layout+ #x87)))
    (octets c #x83 #x78 (ldb (byte 8 0) (- +heap-tag+)) (car bound) #x0f (cdr bound))
    (reference c 0 failure)))

(defun check-octet-vector (c failure)
  (unwrap-vector c)
  (check-rax-tag c +heap-tag+ failure)
  (octets c #x83 #x78 (ldb (byte 8 0) (- +heap-tag+)) +octet-vector-layout+ #x0f #x85)
  (reference c 0 failure))

(defun tag-test-layout (kind)
  ;; The header layout a heap-object kind of TAG-TEST checks.
  (ecase kind
    (:symbol +symbol-layout+)
    ((:bit-vector :simple-bit-vector) +bit-vector-layout+)
    (:complex +complex-layout+)
    (:double-float +double-layout+)
    (:u16-vector +u16-vector-layout+)
    (:i16-vector +i16-vector-layout+)
    (:double-vector +double-vector-layout+)
    (:ratio +ratio-layout+)
    (:bignum +bignum-layout+)
    (:simple-vector +simple-vector-layout+)))

(defun emit-kind-test (kind hit miss &key if-nil jump mark check-tag unwrap simple-string
                                          single-float layout simple-descriptor
                                          if-not-nil if-tag)
  "Branch to MISS unless the operand is of KIND; fall through or branch to
HIT when it is. Every port's TAG-TEST runs this over its own steps:
  IF-NIL (label), JUMP (label), MARK (label), UNWRAP ()
  CHECK-TAG (tag label)      branch to LABEL unless the low tag is TAG
  SIMPLE-STRING (label)      branch to LABEL unless a simple string
  SINGLE-FLOAT (label)       branch to LABEL unless an immediate single
  LAYOUT (layout label)      after the heap tag, unless the header is LAYOUT
  SIMPLE-DESCRIPTOR (label)  after the instance tag, unless an adjustable
                             vector descriptor whose flag is zero
A port with a one-branch test passes IF-NOT-NIL (label) for :NULL or
IF-TAG (tag label) for :ATOM."
  (ecase kind
    (:null (cond (if-not-nil (funcall if-not-nil miss))
                 (t (funcall if-nil hit) (funcall jump miss))))
    (:list (funcall check-tag +list-tag+ miss))
    (:cons (funcall if-nil miss) (funcall check-tag +list-tag+ miss))
    (:atom (funcall if-nil hit)
           (cond (if-tag (funcall if-tag +list-tag+ miss))
                 (t (funcall check-tag +list-tag+ hit) (funcall jump miss))))
    (:character (funcall check-tag +character-tag+ miss))
    (:function (funcall check-tag +callable-tag+ miss))
    ;; Any object with a heap header. For a vector: a simple one.
    (:heap (funcall check-tag +heap-tag+ miss))
    (:single-float (funcall single-float miss))
    (:octet-vector (funcall unwrap)
                   (funcall check-tag +heap-tag+ miss)
                   (funcall layout +octet-vector-layout+ miss))
    (:string (funcall unwrap) (funcall simple-string miss))
    (:simple-string
     ;; Only a simple NIL vector has a zero adjustable flag.
     (let ((descriptor (fresh-label)))
       (funcall simple-string descriptor)
       (funcall jump hit)
       (funcall mark descriptor)
       (funcall check-tag +instance-tag+ miss)
       (funcall simple-descriptor miss)))
    ((:symbol :simple-vector :ratio :bignum :double-float :complex :bit-vector :simple-bit-vector
      :u16-vector :i16-vector :double-vector)
     (when (member kind '(:bit-vector :u16-vector :i16-vector :double-vector)) (funcall unwrap))
     (when (eq kind :symbol) (funcall if-nil hit))
     (funcall check-tag +heap-tag+ miss)
     (funcall layout (tag-test-layout kind) miss))))

(defun emit-tag-branch (c kind miss)
  ;; RAX holds the tested value. Fall through on success, including
  ;; early successes such as NIL for SYMBOLP and ATOM.
  (let ((hit (fresh-label)))
    (flet ((branch (opcode label) (octets c #x0f opcode) (reference c 0 label)))
      (emit-kind-test
       kind hit miss
       :if-nil (lambda (label) (octets c #x49 #x3b #x47 +exec-nil+) (branch #x84 label))
       :if-not-nil (lambda (label) (octets c #x49 #x3b #x47 +exec-nil+) (branch #x85 label))
       :jump (lambda (label) (octets c #xe9) (reference c 0 label))
       :mark (lambda (label) (mark-label c label))
       :check-tag (lambda (tag label) (check-rax-tag c tag label))
       :unwrap (lambda () (unwrap-vector c))
       :simple-string (lambda (label) (check-simple-string c label))
       :single-float (lambda (label) (octets c #x83 #xf8 +single-tag+) (branch #x85 label))
       :layout (lambda (layout label)
                 (octets c #x83 #x78 (ldb (byte 8 0) (- +heap-tag+)) layout)
                 (branch #x85 label))
       :simple-descriptor (lambda (label)
                            (octets c #x83 #x78 (- 256 +instance-tag+) +adjustable-vector-layout+)
                            (branch #x85 label)
                            (octets c #x48 #x83 #x78 (- 24 +instance-tag+) 0)
                            (branch #x85 label))))
    (mark-label c hit)))

(defun emit-tag-test (c kind load-truth)
  (let ((miss (fresh-label)) (done (fresh-label)))
    (emit-tag-branch c kind miss)
    (funcall load-truth)
    (octets c #xe9)
    (reference c 0 done)
    (mark-label c miss)
    (octets c #x49 #x8b #x47 +exec-nil+)
    (mark-label c done)))

(defun check-array-index (c load-index failure &optional known-fixnum)
  (funcall load-index)
  (unless known-fixnum
    (octets c #x41 #xf6 #xc3 +fixnum-mask+ #x0f #x85)
    (reference c 0 failure))
  ;; Unsigned comparison rejects negative fixnums too.
  (octets c #x4c #x3b #x58 (- 8 +heap-tag+) #x0f #x83)
  (reference c 0 failure))

(defun emit-array-payload (c layout)
  ;; RAX is the checked owner and R11 the tagged index. The result
  ;; replaces RAX before any safepoint can observe an interior address.
  (cond ((= layout +simple-vector-layout+)
         (octets c #x4a #x8b #x44 #x98 (- 16 +heap-tag+)))
        ((= layout +bit-vector-layout+)
         ;; BT with a memory operand selects the word as well as its bit.
         (octets c #x49 #xd1 #xeb #x4c #x0f #xa3 #x58 (- 16 +heap-tag+)
                   #x0f #x92 #xc0 #x0f #xb6 #xc0))
        ((= layout +string-layout+) (octets c #x42 #x8b #x44 #x58 (- 16 +heap-tag+)))
        ((= layout +i16-vector-layout+) (octets c #x4a #x0f #xbf #x44 #x18 (- 16 +heap-tag+))) ; MOVSWQ
        ((or (= layout +bmp-string-layout+) (= layout +u16-vector-layout+)) (octets c #x42 #x0f #xb7 #x44 #x18 (- 16 +heap-tag+)))
        (t (assert (or (= layout +latin1-string-layout+) (= layout +octet-vector-layout+)))
           (octets c #x49 #xd1 #xeb #x42 #x0f #xb6 #x44 #x18 (- 16 +heap-tag+)))))

(defun emit-array-tag (c layout)
  (cond ((or (= layout +octet-vector-layout+) (= layout +u16-vector-layout+) (= layout +i16-vector-layout+) (= layout +bit-vector-layout+)) (octets c #x48 #xd1 #xe0))
        ((/= layout +simple-vector-layout+) (octets c #xc1 #xe0 4 #x83 #xc8 +character-tag+))))

(defun emit-string-ref (c load-index failure &optional unwrapped known-fixnum code)
  (unless unwrapped (resolve-array-index c load-index failure))
  (let ((narrow (fresh-label)) (medium (fresh-label)) (tag (fresh-label)))
    (flet ((branch (cc label)
             (if cc (octets c #x0f cc) (octets c #xe9))
             (reference c 0 label))
           (compare-layout (layout)
             (octets c #x83 #x78 (ldb (byte 8 0) (- +heap-tag+)) layout)))
      (check-string-layout c failure)
      (check-array-index c (lambda ()) failure known-fixnum)
      (compare-layout +latin1-string-layout+)
      (branch #x84 narrow)
      (compare-layout +bmp-string-layout+)
      (branch #x84 medium)
      (emit-array-payload c +string-layout+)
      (branch nil tag)
      (mark-label c medium)
      (emit-array-payload c +bmp-string-layout+)
      (branch nil tag)
      (mark-label c narrow)
      (emit-array-payload c +latin1-string-layout+)
      (mark-label c tag)
      (if code (octets c #xd1 #xe0) (emit-array-tag c +string-layout+)))))

(defun emit-helper (c offset)
  (x64 c (:mov :rdi :r15)
         (:call (:disp32 :r15 offset))))

(defun emit-runtime-error-call (c return)
  ;; R8 and ECX hold the datum and error kind. Record the return address
  ;; as a poll so the nested signaller can walk this frame.
  (x64 c (:mov :rax (:disp32 :r15 +exec-runtime-error+))
         (:mov :rdi :r15)
         (:mov :rsi :rbp))
  (octets c #x48 #x8d #x15) ; lea rdx,[rip+return]
  (reference c 3 return)
  (x64 c (:call :rax))
  (mark-label c return)
  (push (logior #x80000000 (pc c)) (body-code-calls c)))

;;; A body entered with the wrong number of arguments. The key helper's
;;; arity mode runs the Lisp signaller nested at the caller's call site,
;;; so a PROGRAM-ERROR is signalled in the caller's dynamic context. It
;;; leaves either the handler's transfer or the arity code pending. This
;;; frame is never resumed: its homes are not yet initialized, and the
;;; nested walk starts at the caller, above it.
(defun emit-arity-signal (c)
  (octets c #xff #x75 #x08)             ; push [rbp+8]: the caller's return PC
  (octets c #xff #x75 #x00)             ; push [rbp]: the caller's frame
  (octets c #x48 #x89 #xe2)             ; mov rdx,rsp
  (octets c #xb9) (little c 2 4)        ; mov ecx,2
  (octets c #xbe) (little c 4 4)        ; mov esi,4: the arity mode
  (emit-helper c +exec-key+)
  (octets c #x48 #x83 #xc4 #x10))       ; add rsp,16

;;; Kinds of type error a stub reports with the datum in RAX. The runtime
;;; passes the kind to %SIGNAL-RUNTIME-ERROR; 0 is a wrong argument count.
(defconstant +runtime-sequence-error+ 1)
(defconstant +runtime-size-error+ 2)
(defconstant +runtime-integer-error+ 3)

(defun runtime-failure-label (c kind)
  (or (cdr (assoc kind (body-code-runtime-failures c)))
      (let ((label (fresh-label)))
        (push (cons kind label) (body-code-runtime-failures c))
        label)))

;;; The object in RAX failed a type check. Run the Lisp signaller nested
;;; at this frame, through a poll-shaped site whose map covers every home:
;;; only bodies without return roots or register caching use it, so all
;;; tagged homes are valid and current. A handler's transfer leaves its
;;; token pending; otherwise the type error code does, as before.
(defun emit-runtime-failure-stubs (c branch transfer)
  (loop for (kind . label) in (reverse (body-code-runtime-failures c)) do
    (let ((return (fresh-label)))
      (mark-label c label)
      (octets c #x49 #x89 #xc0)           ; mov r8,rax: the datum
      (octets c #xb9) (little c (* 2 kind) 4) ; mov ecx,KIND as a fixnum
      (emit-runtime-error-call c return)
      (octets c #x85 #xc0)                ; test eax,eax
      (funcall branch #x85 transfer)
      (funcall branch nil transfer))))

(defun entry-arity-label (c)
  (or (body-code-entry-arity c) (setf (body-code-entry-arity c) (fresh-label))))

;;; Emit the stub when an entry check referenced it. Kept out of
;;; EMIT-BASELINE, whose frame is close to the home limit.
;;; A counted loop's limit check. The counter is a fixnum; a bignum limit
;;; leaves the fast compare for an out-of-line stub (CLHS DOTIMES: a
;;; negative count runs no iterations).
(defun emit-exit-compare (c op operands id shuffle inverted-tests bad-number bad-type load-home store-home
                          branch decision)
  (destructuring-bind (a b done) operands
    (let ((limit nil) (step (and inverted-tests (gethash id inverted-tests))))
      (unless (and shuffle (funcall shuffle :compare id c load-home store-home (cons bad-number bad-type)))
        (setf limit (fresh-label))
        (funcall load-home 0 a)
        (funcall load-home 2 b)
        (octets c #x89 #xc1 #x09 #xd1 #xf6 #xc1 +fixnum-mask+)
        (funcall branch #x85 limit)
        (octets c #x48 #x39 #xd0))
      (if step
          (progn (emit-loop-backedge c #x8c step) (funcall branch nil done))
          (funcall decision (if (eq op :exit-ge) #x8d #x8c) done id))
      ;; Continuing is the backedge to STEP when the test is inverted, or
      ;; the fall-through after the decision.
      (when limit
        (let ((resume (or step (fresh-label))))
          (unless step (mark-label c resume))
          (push (list limit op done resume bad-number bad-type) (body-code-limit-stubs c)))))))

;;; RAX holds the counter and RDX the limit. A counter that left the
;;; fixnum range keeps the numeric error. A bignum limit is beyond every
;;; fixnum: its sign decides. Anything else is not an integer.
(defun emit-limit-stubs (c branch)
  (loop for (label op done resume bad-number bad-type) in (reverse (body-code-limit-stubs c)) do
    (let ((negative (fresh-label)) (other (fresh-label)))
      (mark-label c label)
      (octets c #xf6 #xc2 +fixnum-mask+)  ; test dl,mask: a fixnum limit
      (funcall branch #x84 bad-number)    ; means the counter overflowed
      (octets c #x48 #x89 #xd0)           ; mov rax,rdx: the limit
      (check-rax-tag c +heap-tag+ other)
      (octets c #x83 #x78 (ldb (byte 8 0) (- +heap-tag+)) +bignum-layout+ #x0f #x85)
      (reference c 0 other)
      ;; cmp qword [rax+8-tag],0: the tagged signed limb count.
      (octets c #x48 #x83 #x78 (ldb (byte 8 0) (- 8 +heap-tag+)) 0)
      (funcall branch #x8c negative)
      (funcall branch nil (if (eq op :exit-ge) resume done))
      (mark-label c negative)
      (funcall branch nil (if (eq op :exit-ge) done resume))
      ;; The integer comparison keeps the original bound in RAX.
      (mark-label c other)
      (funcall branch nil (if (body-code-runtime-ok c)
                              (runtime-failure-label c +runtime-integer-error+)
                              bad-type)))))

;;; At the transfer label of a frame with handlers or bindings: an error
;;; code still pending from a failed check or helper becomes its Lisp
;;; condition here, in this frame's dynamic context, through the same
;;; poll-shaped runtime site (kind 16 + code). A handler's transfer comes
;;; back to TRANSFER; an unhandled signal leaves the code, as before.
(defun emit-pending-conversion (c branch transfer return-roots)
  ;; Even in assigned code, transfer edges have canonical homes. A
  ;; dense frame can be walked during the nested signal. A sparse frame
  ;; would need a site mask for this extra call. Revocable bodies also
  ;; require a barrier and an AfterPoll resume for every poll site.
  (unless (or return-roots (find +return-barrier+ (body-code-fixups c) :key #'second))
    (let ((skip (fresh-label)) (return (fresh-label)))
      (octets c #x49 #x8b #x47 +exec-pending+)    ; mov rax,[r15+pending]
      (octets c #x48 #x85 #xc0)                   ; test rax,rax
      (funcall branch #x84 skip)
      (octets c #x48 #x83 #xf8 9)                 ; cmp rax,9: the largest error code
      (funcall branch #x87 skip)
      (octets c #x48 #x83 #xf8 6)                 ; cmp rax,6: DELIVER is a transfer
      (funcall branch #x84 skip)
      (octets c #x4d #x8b #x47 +exec-nil+)        ; mov r8,[r15+nil]: no datum
      (octets c #x8d #x0c #x45) (little c 32 4)   ; lea ecx,[rax*2+32]: fixnum 16+code
      (emit-runtime-error-call c return)
      (octets c #x85 #xc0)                        ; test eax,eax
      (funcall branch #x85 transfer)
      (mark-label c skip))))

(defun emit-entry-arity-stub (c branch transfer &optional deferred)
  ;; DEFERRED: the caller emits the stub just before TRANSFER instead.
  (when (and (body-code-entry-arity c) (not deferred))
    (mark-label c (body-code-entry-arity c))
    (emit-arity-signal c)
    (funcall branch nil transfer))
  ;; Limit stubs may reference the runtime-error stubs, so they go first.
  (emit-limit-stubs c branch)
  (emit-runtime-failure-stubs c branch transfer))

(defun emit-capture (c)
  (octets c #x48 #x89 #xc6) ; mov rsi,rax
  (emit-helper c +exec-capture+))

(defun emit-arity-check (c arity)
  (if (< arity 128)
      (octets c #x48 #x83 #xf9 arity)
      (progn (octets c #x48 #x81 #xf9) (little c arity 4))))

(defun entry-frame-size (homes minimum)
  (* +alignment+ (ceiling (* (+ homes (if minimum 1 0)) +word+) +alignment+)))

(defun emit-home-operand (c opcode reg home homes &optional wide)
  ;; Homes descend from RBP-8. Slot 15 is exactly the disp8 limit.
  ;; The loader recognizes some instruction sequences by their full width.
  (assert (<= 0 home (1- homes)))
  (let ((rex (if (< reg 8) #x48 #x4c))
        (field (ash (logand reg 7) 3))
        (offset (- (* +word+ (1+ home)))))
    (if (and (not wide) (< home 16))
        (octets-4 c rex opcode (logior #x45 field) (+ 256 offset))
        (progn
          (octets-3 c rex opcode (logior #x85 field))
          (little c offset 4)))))

(defun environment-home (operations arity)
  ;; The loader checks the arity prefix. Save the environment immediately
  ;; after that prefix and before incoming stack copies can overwrite RAX.
  (when (eq (second (first operations)) :environment)
    (let ((h (third (first operations))))
      (assert (= h arity))
      h)))

(defun spill-environment (c home store)
  (when home
    (octets c #x48 #x8b #x40 (- +environment-offset+ +callable-tag+))
    (funcall store home 0)))

(defun clear-local-homes (c first homes store ranged &optional cold)
  ;; RAX is zero. Clear [first, homes) without touching the padding,
  ;; raw count, environment or arguments.
  (let ((count (- homes first)))
    (cond
      ;; Two aligned pairs replace four scalar stores. For an odd
      ;; start, leave room to peel the leading word first.
      ((< count (cond (cold 8) ((oddp first) 5) (t 4)))
       (loop for i from first below homes do (funcall store i 0)))
      ((and (not cold) (< count 384))
       ;; Pair stores on a 16-byte boundary. Both endpoints can be odd.
       (when (oddp first) (funcall store first 0) (incf first))
       (octets-3 c #x0f #x57 #xc0) ; xorps xmm0,xmm0
       (loop for i from (+ first 2) to homes by 2 do
         (if (<= i 16)
             (octets-4 c #x0f #x11 #x45 (- 256 (* i +word+)))
             (progn
               (octets-3 c #x0f #x11 #x85) ; movups [rbp+disp32],xmm0
               (little c (- (* i +word+)) 4))))
       (when (oddp homes) (funcall store (1- homes) 0)))
      (t
       ;; Preserve RDI for the entry shuffle or rest helper. Ranged
       ;; entries also need the original argument count back in RCX.
       (octets c #x49 #x89 #xfb #x48 #x8d #xbd) ; r11=rdi, lea rdi,[rbp+disp32]
       (little c (- (* +word+ homes)) 4)
       (octets c #xb9) (little c count 4)
       (octets c #xf3 #x48 #xab #x4c #x89 #xdf) ; rep stosq, rdi=r11
       (when ranged (octets c #x48 #x8b #x0c #x24))))))

(defun keyword-drain-sites (operations)
  ;; SCAN-KEYS runs before any defaults. With no surplus arguments its
  ;; first pop produces two NILs and its final BIND-VALUES drops an
  ;; empty packet. Only elide that packet for this initial key loop.
  (let ((tail operations))
    (loop while (member (second (car tail)) '(:nil :symbol)) do (pop tail))
    (let ((head (pop tail)) (value (pop tail)) (done (pop tail))
          (key (pop tail)) (odd (pop tail)))
      (when (and (eq (second head) :label)
                 (eq (second value) :pop-value)
                 (eq (second done) :branch-nil) (eql (third done) (fourth value))
                 (eq (second key) :pop-value)
                 (eq (second odd) :branch-nil) (eql (third odd) (fourth key)))
        ;; A missing value jumps over all matching and rest-list work.
        ;; The validation suffix may branch or signal an arity error
        ;; but cannot call another function or consume another packet.
        (loop for op = (pop tail) while op do
          (when (and (eq (second op) :jump) (eql (third op) (third head)))
            (let ((end (pop tail)))
              (when (and (eq (second end) :label) (eql (third end) (fourth done)))
                (loop while (member (second (car tail)) '(:branch-nil :jump :label :check-end))
                      do (pop tail))
                (when (and (eq (second (car tail)) :bind-values) (null (cddar tail)))
                  (return (cons (first value) (caar tail))))))
            (return nil)))))))

(defun rest-drain-sites (operations)
  ;; Recognize only the front end's initial PACKET-LIST loop. Optional
  ;; defaults before it must not call, poll or touch another packet.
  ;; In particular &KEY and optimized destructuring use different drains.
  (let ((tail operations) init head)
    ;; A lifted closure only unpacks its private capture list here.
    (when (eq (second (car tail)) :environment)
      (let ((env (third (pop tail))))
        (loop while (and (member (second (car tail)) '(:car :cdr))
                         (eql (fourth (car tail)) env))
              do (pop tail))))
    (loop while (member (second (car tail))
                        '(:constant :copy :label :nil :symbol :exit-ge :branch-eq :jump))
          do (setf init head head (pop tail)))
    (when (and (eq (second init) :nil) (eq (second head) :label)
               (eq (second (first tail)) :pop-value))
      (let ((take (pop tail)) (test (pop tail)) (pair (pop tail))
            (poll (pop tail)) (jump (pop tail)) (end (pop tail)) (bind (pop tail)))
        (when (and (eq (second test) :branch-nil) (eql (third test) (fourth take))
                   (eq (second pair) :cons) (eql (fourth pair) (third take))
                   (eql (third pair) (third init)) (eql (fifth pair) (third init))
                   (eq (second poll) :poll)
                   (eq (second jump) :jump) (eql (third jump) (third head))
                   (eq (second end) :label) (eql (third end) (fourth test))
                   (eq (second bind) :bind-values) (null (cddr bind)))
          (cons (first take) (first bind)))))))

(defvar *inline-heap-rest* t "Cons a register-argument rest list inline at entry.")

(defun rest-entry-plan (ops minimum count drain site shuffle c load store)
  ;; T2 must prove the join uses canonical homes. In T1 the frontend's
  ;; private drain temporaries are dead after the initial BIND-VALUES.
  (let* ((stores (when shuffle
                   (funcall shuffle :exact-rest nil c load store (list ops count drain))))
         (root (third (first ops))))
    (cond ((and site (not *profile-t1*) (= minimum count) (< count 6)
                (eq (second (first ops)) :nil)
                (eql (first (third ops)) (car drain))
                (eql (first (fifth ops)) site)
                (or (not shuffle) (equal stores (list (list root :nil nil)))))
           (list (fresh-label) :stack root))
          ;; An escaping rest list of register arguments is consed on the
          ;; heap at entry when the current cons block has room. Profiled
          ;; T1 must still reach its entry counter, so it resumes after the
          ;; packet call and tests the rest home before the drain instead.
          ((and (not site) *inline-heap-rest* (= minimum count) (< count 6)
                (eq (second (first ops)) :nil)
                (eql (first (third ops)) (car drain))
                (if *profile-t1*
                    (and (not shuffle) (> root count))
                    (or (not shuffle) (equal stores (list (list root :nil nil))))))
           (list (fresh-label) :heap root (and *profile-t1* (fresh-label))))
          ((not *profile-t1*) (and stores (cons (fresh-label) stores))))))

(defun emit-heap-rest (c plan count registers store)
  ;; All required arguments have been saved and RCX holds the raw count.
  ;; With every argument in a register and room in the current cons
  ;; block, build the rest list there directly, first element lowest.
  ;; No helper or poll runs before the cursor covers every new cell,
  ;; so no collection can see a partial list. Otherwise fall through to
  ;; the packet path. Uses only RAX and R11; RCX is preserved.
  (let ((normal (fresh-label)) (resume (fourth plan)))
    (when resume
      ;; The drain test reads this home: zero means use the packet.
      (octets c #x31 #xc0)                              ; xor eax,eax
      (funcall store (third plan) 0))
    (octets c #x48 #x83 #xf9 6 #x0f #x87) ; cmp rcx,6 / ja normal
    (reference c 0 normal)
    (octets c #x49 #x8b #x47 +exec-cons-next+          ; mov rax,[r15+next]
            #x49 #x89 #xcb                              ; mov r11,rcx
            #x49 #x83 #xeb count                        ; sub r11,count
            #x49 #xc1 #xe3 4                            ; shl r11,4
            #x49 #x01 #xc3                              ; add r11,rax
            #x4d #x3b #x5f +exec-cons-end+              ; cmp r11,[r15+end]
            #x0f #x87)                                  ; ja normal
    (reference c 0 normal)
    (octets c #x41 #x53                                 ; push r11 (new cursor)
            #x4d #x8b #x5f +exec-nil+)                  ; mov r11,[r15+nil]
    (loop for i downfrom 5 to count
          for reg = (aref registers i)
          for offset = (* (- i count) +alignment+) do
      (let ((skip (fresh-label)))
        (octets c #x48 #x83 #xf9 i #x0f #x86)           ; cmp rcx,i / jbe skip
        (reference c 0 skip)
        (octets c (if (< reg 8) #x48 #x4c) #x89 (+ #x40 (* 8 (mod reg 8))) (+ offset +car-offset+)
                #x4c #x89 #x58 (+ offset +cdr-offset+)  ; mov [rax+cdr],r11
                #x4c #x8d #x58 (+ offset +list-tag+))   ; lea r11,[rax+cell+tag]
        (mark-label c skip)))
    (octets c #x58                                      ; pop rax
            #x49 #x89 #x47 +exec-cons-next+             ; mov [r15+next],rax
            #x4c #x89 #xd8)                             ; mov rax,r11
    (funcall store (third plan) 0)
    (octets c #xe9)
    (reference c 0 (or resume (car plan)))
    (mark-label c normal)))

(defun emit-register-rest (c plan count homes registers store)
  ;; All required arguments have been saved. Build the same aligned list
  ;; as EMIT-REST-CONS in the reserved, densely traced frame extension.
  ;; No helper or poll can see a partial list. Never read an omitted arg.
  (let ((normal (fresh-label)))
    (octets c #x48 #x83 #xf9 6 #x0f #x87)
    (reference c 0 normal)
    (octets c #x49 #x8b #x47 +exec-nil+)
    (loop for i downfrom 5 to count for cell = (- homes 1 (* 2 (- i count))) do
      (let ((skip (fresh-label)))
        (octets c #x48 #x83 #xf9 i #x0f #x86)
        (reference c 0 skip)
        (funcall store cell (aref registers i))
        (funcall store (1- cell) 0)
        (octets c #x48 #x8d #x85)
        (little c (- +list-tag+ (* (1+ cell) +word+)) 4)
        (mark-label c skip)))
    (funcall store (third plan) 0)
    (octets c #xe9)
    (reference c 0 (car plan))
    (mark-label c normal)))

(defun emit-ranged-entry (c minimum maximum homes registers store failure rest-p transfer
                          &optional environment empty-rest exact-rest sparse register-entry accessor-ops)
  ;; Keep a raw count at the frame bottom for the walker. The tagged
  ;; copy is an ordinary SSA input and may die before the first poll.
  (assert (<= 0 minimum (if rest-p maximum (1- maximum))))
  (flet ((compare-count (count condition label)
           ;; CMP r64, imm8 sign-extends its operand.
           (if (<= 0 count 127)
               (octets c #x48 #x83 #xf9 count)
               (progn (octets c #x48 #x81 #xf9) (little c count 4)))
           (octets c #x0f condition) (reference c 0 label)))
    ;; RCX is unsigned. The upper bound still rejects oversized counts.
    (unless (zerop minimum) (compare-count minimum #x82 failure))
    (compare-count (if rest-p (1- +count-limit+) maximum) #x87 failure)
    (octets c #x48 #x89 #x0c #x24) ; mov [rsp], rcx
    (when accessor-ops (emit-accessor-entry c accessor-ops))
    (spill-environment c environment store)
    (when register-entry
      ;; Keep the incoming register for each supplied argument. Replace
      ;; missing ones with tagged zero before any shuffle or safepoint.
      (octets c #x31 #xc0)
      (loop for i from minimum below maximum for reg = (aref registers i) do
        (octets c #x48 #x83 #xf9 i
                (if (< reg 8) #x48 #x4c) #x0f #x46 (+ #xc0 (* 8 (mod reg 8)))))
      (octets c #x48 #x01 #xc9) ; add rcx, rcx
      (return-from emit-ranged-entry nil))
    (octets c #x48 #x8d #x04 #x09) ; lea rax, [rcx+rcx]
    (funcall store maximum 0)
    (octets c #x31 #xc0)
    ;; Omitted optional inputs still need valid placeholders. Only locals
    ;; beyond the argument count can skip initialization.
    (unless sparse
      (clear-local-homes c (+ maximum (if environment 2 1)) homes store t))
    ;; Select the supplied register or the zero already in RAX. Never
    ;; conditionally read memory for a possibly missing stack argument.
    (when (and sparse (not rest-p) (= maximum (1+ minimum)) (<= maximum 6))
      (dotimes (i minimum) (funcall store i (aref registers i)))
      (let ((reg (aref registers minimum)))
        (octets c #x48 #x83 #xf9 minimum ; cmp rcx, minimum
                (if (< reg 8) #x48 #x49) #x0f #x47 (+ #xc0 (mod reg 8))) ; cmova rax, reg
        (funcall store minimum 0))
      (return-from emit-ranged-entry nil))
    (when (and exact-rest (not (member (second exact-rest) '(:stack :heap))))
      ;; The equality guard proves every argument register is supplied.
      ;; A miss still has the original registers and zero in RAX.
      (let ((normal (fresh-label)) loaded)
        (compare-count maximum #x85 normal)
        (dotimes (i maximum) (funcall store i (aref registers i)))
        (dolist (write (cdr exact-rest))
          (unless (equal (cdr write) loaded)
            (setf loaded (cdr write))
            (ecase (first loaded)
              (:nil (octets c #x49 #x8b #x47 +exec-nil+))
              (:symbol (octets c #x48 #x8b #x05) (reference c 2 (second loaded)))
              (:constant (emit-fixnum-constant c (second loaded)))))
          ;; A relocated symbol loaded into RAX must publish its home
          ;; with the full-width store recognized by the loader.
          (if (eq (first loaded) :symbol)
              (emit-home-operand c #x89 0 (car write) homes t)
              (funcall store (car write) 0)))
        (octets c #xe9)
        (reference c 0 (car exact-rest))
        (mark-label c normal)))
    (loop for i from minimum below maximum do (funcall store i 0))
    (let ((done (fresh-label)))
      (dotimes (i maximum)
        ;; An omitted register may contain arbitrary bits. No unprovided
        ;; argument, including a stack word, may be read as a Lisp value.
        (when (>= i minimum) (compare-count i #x84 done))
        (cond ((< i 6) (funcall store i (elt registers i)))
              (t
               (when (= i 6)
                 (octets c #x4c #x8d #x5d +incoming+) ; lea r11, [rbp+16]
                 (when (or rest-p (> maximum +stack-argument-limit+))
                   (let ((ready (fresh-label)))
                     (compare-count +stack-argument-limit+ #x86 ready)
                     (octets c #x4d #x8b #x1b #x49 #x83 #xc3 (- (* 2 +word+) +heap-tag+))
                     (mark-label c ready))))
               (octets c #x49 #x8b #x83)
               (little c (* +word+ (- i 6)) 4)
               (funcall store i 0))))
      (mark-label c done))
    (when rest-p
      (when (eq (second exact-rest) :stack)
        (emit-register-rest c exact-rest maximum homes registers store))
      (when (eq (second exact-rest) :heap)
        (emit-heap-rest c exact-rest maximum registers store))
      (when empty-rest (compare-count maximum #x86 empty-rest))
      ;; Spill the register prefix below the frame, in source order.
      ;; The helper reads only supplied positions and cannot poll.
      (octets c #x41 #x52 #x41 #x51 #x41 #x50 #x52 #x56 #x57)
      (octets c #x48 #x89 #xe6 #x48 #x8d #x55 +incoming+ #x41 #xb8)
      (little c maximum 4)
      (emit-helper c +exec-save-rest+)
      (octets c #x48 #x83 #xc4 48 #x85 #xc0 #x0f #x85)
      (reference c 0 transfer)
      (when empty-rest (mark-label c empty-rest))
      (when (and (eq (second exact-rest) :heap) (fourth exact-rest))
        (mark-label c (fourth exact-rest))))))

(defun emit-incoming (c arity store)
  ;; Count is checked before the first load. Copy before any mapped PC.
  (let ((packed (> arity +stack-argument-limit+)))
    (when packed (octets c #x4c #x8b #x5d +incoming+)) ; r11 = tagged vector
    (loop for i from 6 below arity do
      (if packed
          (octets c #x49 #x8b #x83) ; [r11 + disp32]
          (octets c #x48 #x8b #x85))
      (little c (+ (if packed (- (* 2 +word+) +heap-tag+) +incoming+)
                   (* +word+ (- i 6))) 4)
      (funcall store i 0))))

(defun emit-overflow (c inputs load-source)
  ;; Materialize the tail before the parallel register shuffle. RAX
  ;; is reserved scratch in both compilers.
  (assert (<= (length inputs) +stack-argument-limit+))
  (let ((tail (nthcdr 6 inputs)))
    (when (oddp (length tail)) (octets c #x48 #x83 #xec 8))
    (dolist (src (reverse tail))
      (funcall load-source 0 src)
      (octets c #x50))))

(defvar *terminal-jump-site* nil
  "A final operation that ends in an unconditional jump instead of a return.")

(defvar *covered-exit-id* nil
  "The operation whose Before state the covered miss exit resumes.")

(defvar *covered-miss-label* nil
  "With a covered frameless prefix, the framed arity check branches here on
a matching count and falls through into the arity stub otherwise.")

(defvar *covered-layout-failure* nil
  "Called when the arity stub cannot directly follow that branch.")

(defun emit-rsp-below-fp (c size)
  ;; LEA RSP,[RBP-SIZE]. A small frame takes the disp8 form (see the
  ;; loader's RSP_BELOW_FP).
  (if (<= size 128)
      (octets c #x48 #x8d #x65 (ldb (byte 8 0) (- size)))
      (progn (octets c #x48 #x8d #xa5) (little c (- size) 4))))

(defun emit-stack-probes (c size)
  ;; Touch successive guard pages before moving RSP. TEST changes only
  ;; flags and preserves the incoming argument registers and closure.
  (when (eq *target-os* :windows)
    (loop for offset from 4096 to size by 4096 do
      (octets c #xf6 #x84 #x24) (little c (- offset) 4) (octets c 0))))

(defun emit-frame-reservation (c size)
  (emit-stack-probes c size)
  ;; SUB RSP,SIZE, with imm8 below 128 (see FRAME_RESERVATION).
  (if (< size 128)
      (octets c #x48 #x83 #xec size)
      (progn (octets c #x48 #x81 #xec) (little c size 4))))

(defun emit-callable-dispatch (c transfer frame)
  (octets c #xff #x50 (- +entry-offset+ +callable-tag+))
  (push (pc c) (body-code-calls c))
  ;; Restore the fixed frame on both edges without destroying carry.
  (when frame (emit-rsp-below-fp c frame))
  (octets c #x0f #x82)
  (reference c 0 transfer))

(defun unary-failure-label (c source slot fallback)
  ;; Each source register needs one cold move into the first argument.
  (if slot
      (let ((key (cons source slot)))
        (or (cdr (assoc key (body-code-unary-failures c) :test #'equal))
            (let ((label (fresh-label)))
              (push (cons key label) (body-code-unary-failures c))
              label)))
      fallback))

(defvar *selected-call* nil
  "While the optimizing tier encodes a plain call: its transfer label,
callable slot (INVOKE: the callable's home), destination home, argument
homes, a function loading the callable for INVOKE, one recording a
symbol-miss stub, the frame size that stack arguments restore, and a
function that emits a verified self call and returns true, or returns
false.")

(defun emit-named-dispatch (c slot transfer &optional frame site selected tail)
  (octets c #x48 #x8b #x05)
  (reference c (if site +profile-slot+ 1) slot)
  (when site (emit-profile c +profile-call+ site))
  (when selected (mark-label c selected))
  ;; Keep the CALL after a tail jump. T2 recovery enters it directly.
  (when tail (emit-tail-invoke c (eq tail :ranged)))
  (emit-callable-dispatch c transfer frame))

(defun emit-svref-failures (c transfer return-roots)
  (loop for (slot owner index store) in (body-code-svref-failures c) do
    (mark-label c owner)
    ;; The tag check uses R11 as scratch. Supply a safe tagged zero
    ;; when the owner failed before the index was loaded.
    (octets c #x45 #x31 #xdb)
    (mark-label c index)
    (octets c #x48 #x89 #xc7 #x4c #x89 #xde) ; RDI = owner, RSI = index
    (octets-5 c #xb9 (if store 3 2) 0 0 0)
    (emit-named-dispatch c slot transfer)
    ;; A failed load cannot resume. The callee owns both arguments.
    (when return-roots (push 0 (body-code-site-masks c)))
    (octets c #xf8 #x48 #x8d #x65 0 #x5d #xc3)))

;; Forward the failure to Lisp. No normal continuation can resume the
;; load. The callee owns the datum, and dynamic landing sites already
;; require canonical frame homes.
(defun emit-unary-failures (c transfer return-roots)
  (loop for ((reg . slot) . label) in (body-code-unary-failures c) do
    (mark-label c label)
    (unless (= reg +x64-args-0+)
      (octets-3 c (if (> reg 7) #x4c #x48) #x89 (+ #xc7 (* 8 (mod reg 8)))))
    ;; Linked readers carry (handler-slot . expected-symbol-index).
    ;; Only the failure path needs the second argument in RSI.
    (when (consp slot)
      (octets c #x48 #x8b #x35)
      (reference c 2 (cdr slot)))
    (octets-5 c #xb9 (if (consp slot) 2 1) 0 0 0)
    (emit-named-dispatch c (if (consp slot) (car slot) slot) transfer)
    (when return-roots (push 0 (body-code-site-masks c)))
    (octets c #xf8 #x48 #x8d #x65 0 #x5d #xc3)))

(defun emit-control-call (c action index load-key)
  ;; A vector PROGV may need the team lock. Let the runtime select that
  ;; entry, even when the invoking frame predates the first worker.
  (assert (<= 1 action +ctrl-unbind-specials+))
  (let ((generic (or (= action +ctrl-progv+) (= action +ctrl-progv-lists+))))
    (octets c #x48 #x89 #xee) ; owner = rbp
    (when generic
      (octets c #xba) ; action in edx
      (little c action 4))
    (when index
      (octets c #xb9)
      (little c index 4))
    (if load-key (funcall load-key) (octets c #x45 #x31 #xc0))
    (emit-helper c (if generic +exec-control+ (+ +exec-controls+ (* +word+ action))))))

(defun emit-special (c op index load-key transfer)
  (check-type index (unsigned-byte 32))
  (let ((done (fresh-label)))
    (when (and (eq op :read-special) (< index #x7fffffff))
      ;; Only the runtime can establish a checked, unshadowed global.
      ;; Reload the atomic word on every hit (MOV is acquire on x86-64).
      (let ((slow (fresh-label))
            (slot (* (mod index +global-read-slots+) +global-read-stride+)))
        (octets c #x49 #x8b #x87) (little c +exec-chain+ 4)
        (octets c #x48 #x81 #x78 slot) (little c (1+ index) 4)
        (octets c #x0f #x85) (reference c 0 slow)
        (octets c #x48 #x8b #x40 (+ slot +global-read-address+))
        (octets c #x48 #x8b #x00 #x48 #x83 #xf8 +marker-tag+)
        (octets c #x0f #x85) (reference c 0 done)
        (mark-label c slow)))
    (emit-control-call c (ecase op (:bind-special +ctrl-bind+) (:write-special +ctrl-write+)
                                   (:read-special +ctrl-read+))
                       index (unless (eq op :read-special) load-key))
    (octets c #x49 #x83 #x7f +exec-pending+ 0)
    (octets c #x0f #x85)
    (reference c 0 transfer)
    (mark-label c done)))

(defun emit-pack-arguments (c groups transfer)
  (octets c #xbe) (little c groups 4)
  (emit-helper c +exec-pack+)
  (octets c #x48 #x85 #xc0 #x0f #x84)
  (reference c 0 transfer))

(defun emit-combine-values (c groups slot transfer frame &optional site invoke entry results)
  ;; RESULTS NIL captures the callee's values into the reserved packet.
  ;; In tail position no packet is reserved: :RECOVER (T1) skips the
  ;; RESTORE that only a recovery enters, :REGISTERS (T2) keeps them live.
  (check-type groups (unsigned-byte 32))
  (check-type slot (or null (unsigned-byte 32)))
  (octets c #xbe) (little c groups 4)
  (octets c #xba) (little c (cond (results 2) ((or slot invoke) 1) (t 0)) 4)
  (emit-helper c +exec-combine+)
  (octets c #x48 #x85 #xc0 #x0f #x84)
  (reference c 0 transfer)
  (when (or slot invoke)
    ;; No poll until the callee has taken ownership of the arguments.
    (let ((ready (fresh-label)) (stack (fresh-label)))
      (octets c #x48 #x8b #x08 #x48 #x83 #xf9 7 #x0f #x82)
      (reference c 0 ready)
      (octets c #x48 #x81 #xf9) (little c (1+ +stack-argument-limit+) 4)
      (octets c #x0f #x82) (reference c 0 stack)
      (octets c #x48 #x83 #xec 8 #xff #x70 56 #xe9) ; pad and push vector
      (reference c 0 ready)
      (mark-label c stack)
      ;; Round (count - 6) words up to 16 bytes and copy in order.
      (octets c #x4c #x8d #x1c #xcd) (little c (- 15 48) 4)
      (octets c #x49 #x83 #xe3 #xf0 #x4c #x29 #xdc ; sub rsp,r11
                #x48 #x8d #x70 56 #x48 #x89 #xe7 ; rsi=tail, rdi=rsp
                #x48 #x83 #xe9 6 #xf3 #x48 #xa5  ; rep movsq
                #x48 #x8b #x08)
      (mark-label c ready))
    (loop for reg in (list +x64-args-0+ +x64-args-1+ +x64-args-2+
                           +x64-args-3+ +x64-args-4+ +x64-args-5+)
          for offset from +word+ by +word+
          do (octets c (if (< reg 8) #x48 #x4c) #x8b
                     (logior #x40 (ash (logand 7 reg) 3)) offset))
    ;; A spread fast path joins here with the count in RCX, the
    ;; arguments in registers and the result packet reserved.
    (when entry (mark-label c entry))
    (if invoke (funcall invoke) (emit-named-dispatch c slot transfer frame site))
    (emit-call-capture c results (lambda () (emit-capture c)))))

(defun emit-saved-results (c)
  (emit-helper c +exec-restore+)
  (octets c #x48 #x8b #x08      ; count
            #x48 #x8b #x50 16   ; secondary
            #x4c #x8b #x40 24   ; tertiary
            #x48 #x8b #x40 8))  ; primary

(defun emit-nth-value (c load-index invalid)
  ;; Guard before consuming the packet so T2 can resume in T1.
  ;; LOAD-INDEX reloads RCX from a tagged home across RESTORE.
  (let ((prefix (fresh-label)) (missing (fresh-label)) (done (fresh-label)))
    (funcall load-index)
    (octets c #x48 #x85 #xc9 #x0f #x8c) ; negative
    (reference c 0 invalid)
    (octets c #xf6 #xc1 +fixnum-mask+ #x0f #x85)
    (reference c 0 invalid)
    (emit-helper c +exec-restore+)
    (funcall load-index)
    (octets c #x48 #xd1 #xe9            ; shr rcx,1
              #x48 #x3b #x08 #x0f #x83) ; index >= count
    (reference c 0 missing)
    (octets c #x48 #x83 #xf9 3 #x0f #x82)
    (reference c 0 prefix)
    (octets c #x49 #x8b #x07            ; scratch
              #x48 #x8b #x44 #xc8 #xe8 #xe9) ; scratch[index-3]
    (reference c 0 done)
    (mark-label c prefix)
    (octets c #x48 #x8b #x44 #xc8 8 #xe9) ; prefix[index+1]
    (reference c 0 done)
    (mark-label c missing)
    (octets c #x49 #x8b #x47 +exec-nil+)
    (mark-label c done)))

(defun emit-extend-values (c transfer)
  (emit-helper c +exec-extend-values+)
  (octets c #x48 #x85 #xc0 #x0f #x84)
  (reference c 0 transfer))

(defun emit-packet-result (c op operands bad-list transfer load store)
  ;; These packet operations all return one tagged result in RAX.
  (ecase op
    (:nth-value
     (emit-nth-value c (lambda () (funcall load 1 (second operands))) bad-list))
    (:extend-values
     (funcall load 6 (second operands))
     (emit-extend-values c transfer))
    (:peek-primary (emit-helper c +exec-peek-primary+))
    (:take-primary
     (emit-helper c +exec-restore+)
     (octets c #x48 #x8b #x40 8)))
  (funcall store (first operands) 0))

(defun emit-pop-value (c destinations store)
  (destructuring-bind (item present) destinations
    (emit-helper c +exec-pop-value+)
    (funcall store item 0)
    (funcall store present 2)))

(defun emit-resolver-probe (c symbol resolver miss done load-home branch binding)
  (flet ((check (tag)
           (octets c #x44 #x8d #x58 (ldb (byte 8 0) (- tag))
                 #x41 #xf6 #xc3 +tag-mask+)
           (funcall branch #x85 miss)))
    (funcall load-home 0 resolver)
    (check +callable-tag+)
    (octets c #x48 #x8b #x40 (- +environment-offset+ +callable-tag+))
    ;; Environment -> captured cell -> state -> ticket.
    (loop repeat 3 do
      (check +list-tag+)
      (octets c #x48 #x8b #x40 (ldb (byte 8 0) (- +car-offset+ +list-tag+))))
    (check +list-tag+)
    (octets c #x49 #x89 #xc3)
    (funcall load-home 0 symbol)
    (let ((other (fresh-label)) (ordinary (fresh-label)))
      ;; Leave a single ordinary name on the straight-line path.
      (octets c #x49 #x3b #x43 (ldb (byte 8 0) (- +car-offset+ +list-tag+)))
      (funcall branch #x85 other)
      (mark-label c ordinary)
      (check +heap-tag+)
      (funcall binding miss miss)
      (funcall branch nil done)
      (mark-label c other)
      (octets c #x49 #x8b #x43 (- +cdr-offset+ +list-tag+))
      (check +heap-tag+)
      (octets c #x83 #x78 (ldb (byte 8 0) (- +heap-tag+)) +simple-vector-layout+)
      (funcall branch #x85 miss)
      (octets c #x48 #x83 #x78 (- 8 +heap-tag+) 50) ; tagged length 25
      (funcall branch #x85 miss)
      (octets c #x49 #x89 #xc3)
      (funcall load-home 0 symbol)
      (octets c #x49 #x3b #x47 +exec-nil+)
      (funcall branch #x84 miss)
      ;; Match the first two keys directly. The last ordinary name
      ;; was already checked above, so three rotating names stay fast.
      ;; Each short jump skips the remaining 12-byte probes and the
      ;; 39-byte paired search (5+7+7+3+3+2+5+2+5).
      (dotimes (i 2)
        (let ((offset (- (+ 16 (* i 8)) +heap-tag+)))
          (octets c #x49 #x3b #x43 offset #x75 6
                    #x4d #x8b #x5b (+ offset 96) #xeb (+ 39 (* 12 (- 1 i))))))
      ;; The remaining ten slots form five pairs. Keep RCX at the
      ;; even key until a hit, then select its matching payload. No
      ;; poll intervenes between the key check and the helper load.
      (octets c #xb9 2 0 0 0                   ; mov ecx,2
                #x49 #x3b #x44 #xcb (- 16 +heap-tag+) #x74 22 ; even -> hit
                #x49 #x3b #x44 #xcb (- 24 +heap-tag+) #x74 13 ; odd -> adjust
                #x83 #xc1 2 #x83 #xf9 12      ; add ecx,2 / cmp ecx,12
                #x72 #xea)                    ; jb compare
      (funcall branch nil miss)
      (octets c #xff #xc1                     ; adjust: inc ecx
                #x4d #x8b #x5c #xcb (- 112 +heap-tag+)) ; hit
      (octets c #x4d #x3b #x5f +exec-nil+)
      (funcall branch #x84 ordinary)
      (octets c #x4c #x89 #xd8)
      (funcall branch nil done))))

(defun emit-tail-invoke (c ranged)
  ;; A ranged caller can have extra incoming stack words. The walker
  ;; derives the parent's position from the callee count. Keep the
  ;; normal CALL when replacing this frame would hide any words.
  (when ranged
    (octets c #x48 #x83 #x3c #x24 6 #x77 8)) ; JA past teardown and JMP
  (octets c #x48 #x8d #x65 0 #x5d #xff #x60 (- +entry-offset+ +callable-tag+)))

(defun emit-symbol-failures (c symbol-calls frame transfer bad-list branch symbol-binding)
  (when symbol-calls
    (let ((bad-call (fresh-label)) (unbound-call (fresh-label)))
      ;; Resolve symbols only after argument evaluation and packing.
      ;; Preserve RCX and the six argument registers until CALL.
      (loop for (miss . entry) in symbol-calls do
        (mark-label c miss)
        (octets-4 c #x49 #x3b #x47 +exec-nil+)
        (funcall branch #x84 unbound-call)
        (octets c #x41 #x83 #xfb +heap-tag+) ; R11D still contains the low tag
        (funcall branch #x85 bad-call)
        (funcall symbol-binding bad-call unbound-call)
        (funcall branch nil entry))
      (mark-label c unbound-call)
      (emit-rsp-below-fp c frame)
      (octets c #x49 #x8b #x87)
      (little c +exec-undefined-function+ 4)
      (octets c #x49 #x89 #x47 +exec-pending+)
      (funcall branch nil transfer)
      (mark-label c bad-call)
      ;; Failed tag checks can still have outgoing arguments on stack.
      (emit-rsp-below-fp c frame)
      (funcall branch nil bad-list))))

(defun record-site-p (tail minimum id cold-polls)
  ;; Fixed tail jumps have no return PC. Ranged ones retain the
  ;; fallback CALL even when their request poll is emitted out of line.
  (if tail minimum (not (eql id (caar cold-polls)))))

(defun tail-invoke-p (op mode bind forward remaining inputs)
  (and (eq mode :tail) (eq op :save-invoke) (eq bind :registers)
       (or forward (eq (second (car remaining)) :return-saved))
       (<= (length inputs) 6)))

(defun saved-return-labels (operations)
  ;; Track direct returns and a bounded chain of conditional PROGV
  ;; restores. END-PROGV cannot poll, allocate or touch the value tail.
  (let ((labels (make-hash-table)) (returns nil) (next nil) (after nil))
    (dolist (op (reverse operations) labels)
      (case (second op)
        (:return-saved (setf returns t))
        (:label (when returns (setf (gethash (third op) labels) returns)))
        (:jump (setf returns (gethash (third op) labels)))
        (:branch-nil
         (let ((rest (gethash (fourth op) labels)))
           (setf returns
                 (when (and rest (eq (second next) :end-progv)
                            (eq (second after) :label)
                            (eq (fourth op) (third after))
                            (or (eq rest t) (< (length rest) 3)))
                   (cons (third op) (unless (eq rest t) rest))))))
        (otherwise (setf returns nil)))
      (setf after next next op))))

(defun emit-progv-result (c tests load)
  ;; The result may contain more than three values. Preserve the count
  ;; and all three ABI registers. The tail stays in the thread scratch.
  (octets c #x50 #x52 #x41 #x50 #x51)
  (dolist (home tests)
    (let ((skip (fresh-label)))
      (funcall load 0 home)
      (octets c #x49 #x3b #x47 +exec-nil+ #x74)
      (reference-short c skip)
      (emit-control-call c +ctrl-end-progv+ nil nil)
      (mark-label c skip)))
  (octets c #x59 #x41 #x58 #x5a #x58))

(defvar *inline-value-lists* t "Cons a saved call's values into a list inline.")

(defun value-list-drain (remaining)
  ;; The front end's PACKET-LIST loop over one saved call, as in
  ;; MULTIPLE-VALUE-LIST: NIL, then pop/cons until empty, then bind.
  ;; Return the list home and the BIND-VALUES id.
  (destructuring-bind (&optional init head take test pair poll jump end bind &rest more)
      remaining
    (declare (ignore more))
    (when (and (eq (second init) :nil)
               (eq (second head) :label)
               (eq (second take) :pop-value)
               (eq (second test) :branch-nil) (eql (third test) (fourth take))
               (eq (second pair) :cons) (eql (third pair) (third init))
               (eql (fourth pair) (third take)) (eql (fifth pair) (third init))
               (eq (second poll) :poll)
               (eq (second jump) :jump) (eql (third jump) (third head))
               (eq (second end) :label) (eql (third end) (fourth test))
               (eq (second bind) :bind-values) (null (cddr bind)))
      (cons (third init) (first bind)))))

(defvar *inline-spread-calls* t
  "Load APPLY and MULTIPLE-VALUE-CALL arguments straight into registers.")

(defun spread-call-plan (remaining)
  ;; After SAVE-VALUES or SAVE-CALL: the front end's optional list loop
  ;; (EXTEND-VALUES until NIL), its PACK-ARGUMENTS loop, then one named
  ;; COMBINE-VALUES over that single packet. Return the spread list home
  ;; (or NIL) and the COMBINE-VALUES id.
  (let ((tail remaining) (list-home nil))
    (flet ((loop-p (op)
             ;; LABEL, OP, BRANCH-NIL on its result, POLL, JUMP, LABEL.
             (destructuring-bind (&optional head step test poll jump end &rest more) tail
               (declare (ignore more))
               (when (and (eq (second head) :label) (eq (second step) op)
                          (eq (second test) :branch-nil) (eql (third test) (third step))
                          (eq (second poll) :poll)
                          (eq (second jump) :jump) (eql (third jump) (third head))
                          (eq (second end) :label) (eql (third end) (fourth test)))
                 (prog1 step (setf tail (nthcdr 6 tail)))))))
      (let ((extend (loop-p :extend-values)))
        (when extend
          (unless (eql (third extend) (fourth extend)) (return-from spread-call-plan nil))
          (setf list-home (third extend))))
      (let ((pack (loop-p :pack-arguments))
            (combine (first tail)))
        (when (and pack (eql (fourth pack) 1)
                   (eq (second combine) :combine-values)
                   (eql (third combine) 1) (fourth combine))
          (values list-home (first combine)))))))

(defvar *tail-combine* t
  "Pass a named COMBINE-VALUES call's results in registers to its binder or return.")

(defun tail-return-id (remaining operations)
  ;; The RETURN-SAVED that follows, past labels nothing else refers to.
  (loop for (id op . operands) in remaining do
    (case op
      (:label (when (loop for form in operations
                          thereis (and (not (eq (second form) :label))
                                       (member (first operands) (cddr form))))
                (return nil)))
      (:return-saved (return id))
      (t (return nil)))))

(defun spread-call-sites (operations)
  ;; SAVE-VALUES, SAVE-CALL or SAVE-INVOKE id -> (list-home combine-id entry-label).
  (let ((sites (make-hash-table)))
    (when *inline-spread-calls*
      (loop for ((id op . operands) . remaining) on operations
            when (member op '(:save-values :save-call :save-invoke)) do
              (multiple-value-bind (list-home combine) (spread-call-plan remaining)
                (when (and combine
                           (if (eq op :save-values)
                               (and list-home (<= (length operands) 6))
                               (null list-home)))
                  (setf (gethash id sites) (list list-home combine (fresh-label)))))))
    sites))

(defun emit-spread-apply (c fixed list-home entry slow load-home helper branch exhausted
                          &optional tail)
  ;; APPLY of a named function with FIXED leading argument homes and a
  ;; proper list of at most 6 - |FIXED| elements: count the list, reserve
  ;; the result packet, load every argument register and join the
  ;; COMBINE-VALUES dispatch at ENTRY. Anything else goes to SLOW.
  (let ((counted (fresh-label)) (registers (list +x64-args-0+ +x64-args-1+ +x64-args-2+
                                                 +x64-args-3+ +x64-args-4+ +x64-args-5+))
        (room (- 6 (length fixed))))
    (funcall load-home 0 list-home)
    (octets c #xb9) (little c (length fixed) 4)          ; mov ecx,|fixed|
    (dotimes (i (1+ room))
      (octets c #x49 #x3b #x47 +exec-nil+ #x0f #x84)     ; cmp rax,[r15+nil] / je counted
      (reference c 0 counted)
      (if (= i room)
          (progn (octets c #xe9) (reference c 0 slow))
          (progn
            (octets c #x8d #x50 (- 256 +list-tag+) #xf6 #xc2 +tag-mask+ #x0f #x85)
            (reference c 0 slow)                         ; not a cons
            (octets c #x48 #x8b #x40 (- +cdr-offset+ +list-tag+) ; rax = cdr
                    #xff #xc1))))                         ; inc ecx
    (mark-label c counted)
    ;; PREPARE cannot collect. Keep RCX, with 16-byte alignment. A tail
    ;; call returns its registers and needs no result packet.
    (unless tail
      (octets c #x51 #x51 #xbe 0 0 0 0)
      (funcall helper +exec-prepare+)
      (octets c #x85 #xc0 #x59 #x59)
      (funcall branch #x85 exhausted))
    (loop for src in fixed for reg in registers do (funcall load-home reg src))
    (funcall load-home 0 list-home)
    (loop for reg in (nthcdr (length fixed) registers) for i from (length fixed) do
      (let ((skip (fresh-label)))
        (octets c #x48 #x83 #xf9 i #x0f #x86)             ; cmp rcx,i / jbe entry
        (reference c 0 entry)
        (octets c (if (< reg 8) #x48 #x4c) #x8b (+ #x40 (* 8 (mod reg 8)))
                (ldb (byte 8 0) (- +car-offset+ +list-tag+)) ; reg = car
                #x48 #x8b #x40 (- +cdr-offset+ +list-tag+))  ; rax = cdr
        (mark-label c skip)))
    (octets c #xe9)
    (reference c 0 entry)))

(defun result-binding-mode (remaining shuffle selected id c load store spread-site)
  (cond ((member (second (car remaining)) '(:bind-values :return-saved))
         (cond (shuffle
                (when (funcall shuffle :bind-results id c load store (caar remaining))
                  :registers))
               ((not selected) :recover)))
        (spread-site
         ;; The site owns the entry label and the COMBINE-VALUES id.
         ;; Never select the register path without a jump destination.
         (cond (shuffle
                (when (funcall shuffle :bind-results id c load store (second spread-site))
                  :register-spread))
               ((not selected) :spread)))
        ((and *inline-value-lists* (value-list-drain remaining))
         (cond (shuffle
                ;; T2 checks that no move touches the result registers
                ;; before the list code, as for a register binder.
                (when (funcall shuffle :bind-results id c load store
                               (cdr (value-list-drain remaining)))
                  :register-list))
               ((not selected) :list)))))

(defun emit-value-list (c root done store)
  ;; After the RESTORE block of a :LIST binding, RCX and RAX, RDX, R8
  ;; hold the call's values, as on a normal return. With at most three
  ;; values and room in the cons block, cons them into ROOT here and jump
  ;; to DONE, after the drain. No helper or poll runs before the cursor
  ;; covers the new cells. Return the label of the packet fallback.
  (let ((slow (fresh-label)))
    (octets c #x48 #x83 #xf9 3 #x0f #x87)              ; cmp rcx,3 / ja slow
    (reference c 0 slow)
    (octets c #x4d #x8b #x5f +exec-cons-next+          ; mov r11,[r15+next]
            #x48 #x89 #xce                              ; mov rsi,rcx
            #x48 #xc1 #xe6 4                            ; shl rsi,4
            #x4c #x01 #xde                              ; add rsi,r11
            #x49 #x3b #x77 +exec-cons-end+              ; cmp rsi,[r15+end]
            #x0f #x87)                                  ; ja slow
    (reference c 0 slow)
    (octets c #x49 #x8b #x7f +exec-nil+)               ; mov rdi,[r15+nil]
    (loop for i downfrom 2 to 0
          for reg in '(8 2 0)
          for offset = (* i +alignment+) do
      (let ((skip (fresh-label)))
        (octets c #x48 #x83 #xf9 i #x0f #x86)           ; cmp rcx,i / jbe skip
        (reference c 0 skip)
        (octets c (if (< reg 8) #x49 #x4d) #x89 (+ #x43 (* 8 (mod reg 8))) (+ offset +car-offset+)
                #x49 #x89 #x7b (+ offset +cdr-offset+)  ; mov [r11+cdr],rdi
                #x49 #x8d #x7b (+ offset +list-tag+))   ; lea rdi,[r11+cell+tag]
        (mark-label c skip)))
    (octets c #x49 #x89 #x77 +exec-cons-next+)         ; mov [r15+next],rsi
    (funcall store root 7)
    (octets c #xe9)
    (reference c 0 done)
    slow))

(defun emit-call-capture (c mode capture)
  (case mode
    ((:recover :list :spread) (octets c #xeb 25))
    ((:registers :register-list :register-spread) nil)
    (otherwise (funcall capture))))

(defun emit-register-bind (c destinations store recover)
  ;; Normal returns jump over RESTORE. An after-call or before-bind
  ;; recovery arrives with the saved packet and reconstructs the same
  ;; ABI registers. No helper or poll until every home is initialized.
  (when recover
    (let ((start (pc c)))
      (emit-saved-results c)
      (assert (= (- (pc c) start) 25))))
  (when destinations
    ;; Zero values already return NIL in RAX.
    (funcall store (first destinations) +x64-results-0+)
    (when (cdr destinations)
      (octets c #x48 #x83 #xf9 2 #x49 #x0f #x42 #x57 +exec-nil+)
      (funcall store (second destinations) +x64-results-1+))
    (when (cddr destinations)
      (octets c #x48 #x83 #xf9 3 #x4d #x0f #x42 #x47 +exec-nil+)
      (funcall store (third destinations) +x64-results-2+))
    (when (cdddr destinations)
      (octets c #x4d #x8b #x1f)
      (loop for dst in (cdddr destinations) for i from 0 for ready = (fresh-label)
            do (octets c #x49 #x8b #x57 +exec-nil+ #x48 #x81 #xf9)
               (little c (+ i 4) 4)
               (octets c #x0f #x82)
               (reference c 0 ready)
               (octets c #x49 #x8b #x93) (little c (* 8 i) 4)
               (mark-label c ready)
               (funcall store dst 2)))))

(defun emit-bind-values (c destinations store)
  ;; The restored tail is untraced until all tagged homes are filled.
  (emit-helper c +exec-restore+)
  (octets c #x48 #x8b #x08 #x4d #x8b #x1f)
  (loop for dst in destinations for i from 0 for ready = (fresh-label)
        do (octets c #x49 #x8b #x57 +exec-nil+ #x48 #x81 #xf9)
           (little c (1+ i) 4)
           (octets c #x0f #x82)
           (reference c 0 ready)
           (if (< i 3)
               (octets c #x48 #x8b #x50 (* 8 (1+ i)))
               (progn (octets c #x49 #x8b #x93) (little c (* 8 (- i 3)) 4)))
           (mark-label c ready)
           (funcall store dst 2)))

(defun emit-result-tail (c sources grow load-source)
  ;; GROW may call out while all operands are still rooted. Once the
  ;; first tail word is written there must be no poll before return.
  (when sources
    (let ((ready (fresh-label)) (tail (length sources)))
      (assert (< (+ 3 tail) +count-limit+))
      (octets c #x49 #x81 #x7f +exec-capacity+)
      (little c tail 4)
      (octets c #x0f #x83)
      (reference c 0 ready)
      (funcall grow tail)
      (mark-label c ready)
      (octets c #x4d #x8b #x1f)
      (loop for src in sources for offset from 0 by +word+
            do (funcall load-source 0 src)
               (octets c #x49 #x89 #x83)
               (little c offset 4)))))

(defun x64-interval-mask (low high)
  ;; Bound both operands before subtracting. The bias and the
  ;; sign-extended TEST immediate must both fit signed 32 bits.
  (when (and (typep low '(signed-byte 30)) (typep high '(signed-byte 30)))
    (let ((span (- high low)))
      (when (and (<= 0 span) (zerop (logand span (1+ span))))
        ;; A 2^n-wide interval becomes 0..2^n-1 after biasing.
        ;; Tagged values may then set only bits 1 through n.
        (- -1 (* 2 span))))))

(defun emit-interval-mask (c mask miss)
  (octets c #x48 #xa9)
  (little c mask 4)
  (octets c #x0f #x85)
  (reference c 0 miss))

(defun emit-fixnum-branch (c low high miss)
  ;; RAX is scratch after either form of the predicate.
  (let ((mask (x64-interval-mask low high)))
    (if mask
        (progn
          (unless (zerop low)
            (octets c #x48 #x05)
            (little c (* -2 low) 4))
          (emit-interval-mask c mask miss))
        (emit-fixnum-guard c low high miss))))

(defun emit-fixnum-test (c low high load-truth)
  (let ((miss (fresh-label)) (done (fresh-label)))
    (emit-fixnum-branch c low high miss)
    (funcall load-truth)
    (octets c #xe9)
    (reference c 0 done)
    (mark-label c miss)
    (octets c #x49 #x8b #x47 +exec-nil+)
    (mark-label c done)))

(defun instance-payload-size (count raw)
  (if (zerop raw) count
      (progn
        (assert (and (<= 1 raw count) (< raw #x8000) (< count +mixed-word-mask+)))
        (logior +mixed-size+ (ash raw +raw-count-shift+) count))))

(defvar *resident-read-slot* nil)

(defun emit-resident-read (c)
  ;; As for a guarded structure reader, keep RDI intact for the mapped
  ;; call and use only RAX and R11 as scratch. A direct :READ link has
  ;; a symbol argument, so it cannot match an empty (zero) cache key.
  (let ((miss (gensym)) (hit (gensym)))
    (flet ((jne-miss ()
             (octets c #x0f #x85)
             (reference c 0 miss)))
      (octets c #x49 #x8b #x87)
      (little c +exec-chain+ 4)
      (octets c #x4c #x8b #x98)
      (little c +chain-keyword-adoption+ 4)
      (octets c #x49 #x83 #x3b 0)
      (jne-miss)
      (octets c #x41 #x89 #xfb #x41 #x81 #xe3)
      (little c (* +alignment+ (1- +movable-read-slots+)) 4)
      (octets c #x4a #x39 #xbc #x18)
      (little c +chain-movable-reads+ 4)
      (jne-miss)
      (octets c #x4a #x8b #x84 #x18)
      (little c (+ +chain-movable-reads+ +word+) 4)
      (octets c #x48 #x83 #xf8 +reserved-tag+
                #x48 #x0f #x44 #x47 (- +symbol-value-offset+ +heap-tag+)
                #x48 #x83 #xf8 +marker-tag+ #x0f #x85)
      (reference c 0 hit)
      (mark-label c miss)
      hit)))

(defun emit-movable-read (c inputs homes slow done)
  ;; Exact symbol identity proves a validated heap symbol in this
  ;; execution. A zero key is empty. Both homes are live across a miss.
  (emit-home-operand c #x8b 2 (first inputs) homes)
  (octets c #x48 #x85 #xd2 #x0f #x84) (reference c 0 slow)
  (octets c #x89 #xd1 #x81 #xe1)
  (little c (* +alignment+ (1- +movable-read-slots+)) 4)
  (octets c #x49 #x8b #x87) (little c +exec-chain+ 4)
  (octets c #x48 #x39 #x94 #x08) (little c +chain-movable-reads+ 4)
  (octets c #x0f #x85) (reference c 0 slow)
  (octets c #x48 #x8b #x84 #x08) (little c (+ +chain-movable-reads+ +word+) 4)
  ;; CMOVE can read its source unconditionally. A hit always has a
  ;; valid atomic global word, even when a local binding shadows it.
  (octets c #x48 #x83 #xf8 +reserved-tag+
            #x48 #x0f #x44 #x42 (- +symbol-value-offset+ +heap-tag+)
            #x48 #x83 #xf8 +marker-tag+ #x48 #x0f #x44 #x85)
  (little c (* -8 (1+ (second inputs))) 4)
  (octets c #xe9) (reference c 0 done))

(defun check-writable-string (c failure &optional allow-base)
  ;; Bulk stores require 32-bit lanes. Scalar stores also handle layout
  ;; 6, but both must reject the packed literal pool before writing.
  (let ((ok (when allow-base (fresh-label))))
    (when ok
      (octets c #x83 #x78 (ldb (byte 8 0) (- +heap-tag+)) +latin1-string-layout+ #x0f #x84)
      (reference c 0 ok))
    (octets c #x83 #x78 (ldb (byte 8 0) (- +heap-tag+)) +string-layout+ #x0f #x85)
    (reference c 0 failure)
    (when ok (mark-label c ok)))
  (octets c #xf6 #x40 (- 7 +heap-tag+) (ash +literal-string-size+ -24) #x0f #x85)
  (reference c 0 failure))

(defun emit-short-character-copy (c inputs homes slow done)
  ;; The caller has homed all live values for a noncollecting helper.
  ;; RCX, RDI and RSI hold tagged count, destination and source offsets.
  (destructuring-bind (dest to source from count) inputs
    (let ((one (fresh-label)) (few (fresh-label)))
      (flet ((miss (condition)
               (octets c #x0f condition) (reference c 0 slow))
             (finish-copy ()
               (octets c #xe9) (reference c 0 done)))
        (emit-home-operand c #x8b 1 count homes)
        (octets c #x48 #x8d #x41 #xfe #x48 #x83 #xf8 14) ; 1..8
        (miss #x87)
        (emit-home-operand c #x8b 7 to homes)
        (emit-home-operand c #x8b 6 from homes)
        ;; Nonnegative fixnums. Adding at most 16 cannot wrap unsigned.
        (octets c #x48 #x89 #xf8 #x48 #x09 #xf0 #x48 #x09 #xc8)
        (miss #x8c)
        (octets c #xa8 +fixnum-mask+)
        (miss #x85)
        (emit-home-operand c #x8b 0 source homes)
        (check-rax-tag c +heap-tag+ slow)
        (octets c #x83 #x78 (ldb (byte 8 0) (- +heap-tag+)) +string-layout+)
        (miss #x85)
        (octets c #x48 #x8d #x14 #x0e #x48 #x3b #x50 (- 8 +heap-tag+))
        (miss #x87)
        (octets c #x48 #x89 #xc2)
        (emit-home-operand c #x8b 0 dest homes)
        (check-rax-tag c +heap-tag+ slow)
        (check-writable-string c slow)
        (octets c #x4c #x8d #x04 #x0f #x4c #x3b #x40 (- 8 +heap-tag+))
        (miss #x87)
        ;; Full-width strings have unboxed 32-bit lanes. Load both
        ;; ends before writing either, including when the spans overlap.
        (octets c #x48 #x8d #x7c #x78 (- 16 +heap-tag+)
                  #x48 #x8d #x74 #x72 (- 16 +heap-tag+)
                  #x83 #xf9 8 #x0f #x82)
        (reference c 0 few)
        (octets c #xf3 #x0f #x6f #x06 #xf3 #x0f #x6f #x4c #x4e #xf0
                  #xf3 #x0f #x7f #x07 #xf3 #x0f #x7f #x4c #x4f #xf0)
        (finish-copy)
        (mark-label c few)
        (octets c #x83 #xf9 2 #x0f #x84) (reference c 0 one)
        (octets c #x48 #x8b #x16 #x4c #x8b #x44 #x4e #xf8
                  #x48 #x89 #x17 #x4c #x89 #x44 #x4f #xf8)
        (finish-copy)
        (mark-label c one)
        (octets c #x8b #x16 #x89 #x17)
        (finish-copy)))))

(defun emit-young-pair-store (c plan inputs homes slow done)
  ;; A pair allocated in this grant needs neither a card nor a SATB
  ;; barrier. The helper validates every other owner and reports errors.
  (emit-home-operand c #x8b 0 (first inputs) homes)
  (check-rax-tag c +list-tag+ slow)
  (octets c #x49 #x3b #x87) (little c +exec-cons-start+ 4)
  (octets c #x72) (reference-short c slow)
  (octets c #x49 #x3b #x47 +exec-cons-next+ #x73) (reference-short c slow)
  (octets c #x48 #x89 #xc2)
  (emit-home-operand c #x8b 0 (second inputs) homes)
  (octets c #x48 #x89 #x42 (if (= plan 6) (- (+ 256 +car-offset+) +list-tag+)
                             (- +cdr-offset+ +list-tag+)))
  (octets c #xe9) (reference c 0 done))

(defun emit-buffer-call (c helper plan inputs homes transfer &key (raw 0))
  ;; Noncollecting SysV helper. Both allocators have spilled live words.
  ;; Stack arguments are a temporary contiguous slice in source order.
  (let* ((n (length inputs))
         (readp (and (= helper +exec-symbol-cell+) (eql plan 0) (= n 2) (zerop raw)))
         (copyp (and (= helper +exec-install-code+) (eql plan 4) (= n 5) (zerop raw)))
         (storep (and (= helper +exec-symbol-cell+) (member plan '(6 7)) (= n 2) (zerop raw)))
         (done (when (or readp copyp storep) (fresh-label))))
    (when done
      (let ((slow (fresh-label)))
        (cond (readp (emit-movable-read c inputs homes slow done))
              (storep (emit-young-pair-store c plan inputs homes slow done))
              (t (emit-short-character-copy c inputs homes slow done)))
        (mark-label c slow)))
    (when (oddp n) (octets c #x48 #x83 #xec 8))
    (loop for h in (reverse inputs) for i from 0 do
      (assert (<= 0 h (1- homes)))
      (if (< i raw)
          (progn
            ;; All source boxes have been validated before the first push.
            (emit-home-operand c #x8b 0 h homes)
            (octets c #xff #x70 (- 8 +heap-tag+)))
          (progn (octets c #xff #xb5) (little c (* -8 (1+ h)) 4))))
    (octets c #x4c #x89 #xff #xbe) (little c plan 4) ; rdi=exec, esi=plan
    (octets c #x48 #x89 #xe2 #xb9) (little c (instance-payload-size n raw) 4)
    (octets c #x41 #xff #x97) (little c helper 4)
    (octets c #x48 #x81 #xc4) (little c (* 16 (ceiling n 2)) 4)
    ;; Symbol cells, file offsets, bytes and integer kernels can return
    ;; tagged zero, so they report failure through the pending word.
    (if (or (= helper +exec-symbol-cell+) (= helper +exec-process-env+) (= helper +exec-key+))
        (octets c #x49 #x83 #x7f +exec-pending+ 0 #x0f #x85)
        (octets c #x48 #x85 #xc0 #x0f #x84))
    (reference c 0 transfer)
    (when done (mark-label c done))))

(defun emit-binding-group (c action inputs homes transfer)
  ;; The helper is noncollecting. Keep the argument array on the native
  ;; stack only until the ordinary, traced binding records take over.
  (let ((count (length inputs)))
    (assert (<= 2 count +progv-list-limit+))
    (when (= action +ctrl-bind-symbols+) (assert (evenp count)))
    (when (oddp count) (octets c #x48 #x83 #xec 8))
    (dolist (home (reverse inputs))
      (assert (<= 0 home (1- homes)))
      (octets c #xff #xb5)
      (little c (* -8 (1+ home)) 4))
    (emit-control-call c action count
                       (lambda () (octets c #x49 #x89 #xe0))) ; mov r8,rsp
    (octets c #x48 #x81 #xc4)
    (little c (* 16 (ceiling count 2)) 4)
    (octets c #x49 #x83 #x7f +exec-pending+ 0 #x0f #x85)
    (reference c 0 transfer)))

(defun emit-fixnum-hash (c)
  ;; RAX holds the tagged word. Mix high and low bits before taking
  ;; the upper half of the second product, as in runtime key_operation.
  ;; Split the multipliers into halves that fit target fixnums.
  (flet ((mix (shift lo hi)
           (octets c #x48 #x89 #xc2              ; mov rdx, rax
                   #x48 #xc1 #xea shift           ; shr rdx, shift
                   #x48 #x31 #xd0 #x48 #xba)     ; xor rax, rdx / movabs rdx, ...
           (little c lo 4) (little c hi 4)
           (octets c #x48 #x0f #xaf #xc2)))       ; imul rax, rdx
    (mix 30 #x1ce4e5b9 #xbf58476d)
    (mix 27 #x133111eb #x94d049bb))
  (octets c #x48 #xc1 #xe8 32 #x48 #x8d #x44 #x00 2)) ; tag(hash + 1)

(defun box-raw-double (c transfer)
  ;; RAX is the raw payload. Pass two tagged words to the existing
  ;; non-collecting constructor. No interior pointer survives the call.
  (octets c #x89 #xc2 #x48 #xd1 #xe2 #x48 #xc1 #xe8 32 #x48 #xd1 #xe0)
  (octets c #x50 #x52 #x4c #x89 #xff #xbe) (little c +double-layout+ 4)
  (octets c #x48 #x89 #xe2 #xb9) (little c 2 4)
  (octets c #x41 #xff #x97) (little c +exec-instance+ 4)
  (octets c #x48 #x83 #xc4 16 #x48 #x85 #xc0 #x0f #x84)
  (reference c 0 transfer))

(defun unbox-rdx (c failure)
  ;; Preserve the storage address and checked tagged index in RAX/R11.
  (octets c #x89 #xd1 #x83 #xe1 +tag-mask+ #x83 #xf9 +heap-tag+ #x0f #x85)
  (reference c 0 failure)
  (octets c #x83 #x7a (- 256 +heap-tag+) +double-layout+ #x0f #x85)
  (reference c 0 failure)
  (octets c #x48 #x8b #x52 (- 8 +heap-tag+)))

(defun svref-failure-labels (c slot &optional store)
  ;; STORE entries also pass the value, already in RDX, as a third argument.
  (or (find-if (lambda (entry) (and (eql (first entry) slot) (eq (fourth entry) store)))
               (body-code-svref-failures c))
      (let ((entry (list slot (fresh-label) (fresh-label) store)))
        (push entry (body-code-svref-failures c))
        entry)))

;; The index is already checked and includes all displacement. A read
;; can box a 64-bit integer, so T2 saves live registers as for doubles.
(defun emit-packed-access (c load-byte failure transfer)
  (if load-byte
      (progn (funcall load-byte) (octets c #x48 #x89 #xd1)) ; RCX = value
      (progn (octets c #xb9) (little c +reserved-tag+ 4)))
  (octets c #x4c #x89 #xda #x48 #x89 #xc6) ; RDX = R11, RSI = RAX
  (emit-helper c +exec-packed+)
  (if load-byte
      (progn (octets c #x48 #x85 #xc0 #x0f #x84) (reference c 0 failure))
      (progn (octets c #x49 #x83 #x7f +exec-pending+ 0 #x0f #x85)
             (reference c 0 transfer))))

(defun emit-vector-access (c op load-index failure &key strings store-word store-character load-byte logical
                                                        svref-slot transfer box packed-stub)
  ;; Both vector layouts have a tagged length. No interior address survives
  ;; a poll. Only tagged writes need the remembered-set helper.
  (let ((words (fresh-label)) (done (fresh-label)) (index-failure failure))
    (when svref-slot
      (assert (eq op :svref))
      (let ((labels (svref-failure-labels c svref-slot)))
        (setf failure (second labels) index-failure (third labels))))
    (labels ((if-layout (layout label)
               (octets c #x83 #x78 (ldb (byte 8 0) (- +heap-tag+)) layout #x0f #x84)
               (reference c 0 label))
             (jump (label) (octets c #xe9) (reference c 0 label))
             (index () (check-array-index c (lambda ()) index-failure)))
      (case op
        (:array-size (unwrap-vector c done logical) (check-rax-tag c +heap-tag+ failure))
        ((:svref :svstore :schar-store) (check-rax-tag c +heap-tag+ failure) (funcall load-index))
        (otherwise (resolve-array-index c load-index failure)))
      (when (member op '(:char-store :schar-store))
        (check-writable-string c failure t)
        (index)
        (funcall store-character)
        (return-from emit-vector-access nil))
      (if-layout +simple-vector-layout+ words)
      (case op
        (:array-size
         (if-layout +double-vector-layout+ words)
         (if-layout +bit-vector-layout+ words)
         (if-layout +octet-vector-layout+ words)
         (if-layout +u16-vector-layout+ words)
         (if-layout +i16-vector-layout+ words)
         (if-layout +packed-vector-layout+ words)
         (check-simple-string c failure))
        ((:svref :svstore) (jump failure))
        (otherwise
         (let ((octets (fresh-label)) (u16s (fresh-label)) (i16s (fresh-label)) (packed (fresh-label)) (bits (fresh-label)) (doubles (fresh-label)))
           (if-layout +double-vector-layout+ doubles)
           (if-layout +bit-vector-layout+ bits)
           (if-layout +octet-vector-layout+ octets)
           (if-layout +u16-vector-layout+ u16s)
           (if-layout +i16-vector-layout+ i16s)
           (when (member op '(:aref :store))
             (if-layout +packed-vector-layout+ packed))
           (cond (strings (emit-string-ref c load-index failure t) (jump done))
                 (store-character
                  (check-writable-string c failure t)
                  (index)
                  (funcall store-character)
                  (jump done))
                 (t (jump failure)))
           (mark-label c packed)
           (index)
           (cond (packed-stub (jump packed-stub))
                   ((or load-byte transfer)
                    (emit-packed-access c load-byte failure transfer)
                    (jump done))
                   (t (jump failure)))
           (mark-label c doubles)
           (index)
           (if load-byte
               (progn
                 (funcall load-byte)
                 (unbox-rdx c failure)
                 (octets c #x4a #x89 #x54 #x98 (- 16 +heap-tag+)))
               (progn
                 (octets c #x4a #x8b #x44 #x98 (- 16 +heap-tag+))
                 ;; A T2 leaf boxes the raw payload in RAX out of line.
                 (cond (box (jump box))
                       (transfer (box-raw-double c transfer))
                       (t (jump failure)))))
           (jump done)
           (mark-label c bits)
           (index)
           (if load-byte
               (let ((clear (fresh-label)))
                 (octets c #x49 #xd1 #xeb)
                 (funcall load-byte)
                 (octets c #x48 #x85 #xd2 #x0f #x84)
                 (reference c 0 clear)
                 (octets c #x48 #x83 #xfa 2 #x0f #x85)
                 (reference c 0 failure)
                 (octets c #x4c #x0f #xab #x58 (- 16 +heap-tag+)) ; BTS
                 (jump done)
                 (mark-label c clear)
                 (octets c #x4c #x0f #xb3 #x58 (- 16 +heap-tag+))) ; BTR
               (progn
                 (emit-array-payload c +bit-vector-layout+)
                 (emit-array-tag c +bit-vector-layout+)))
           (jump done)
           (dolist (layout (list +u16-vector-layout+ +i16-vector-layout+))
             (let ((signed (= layout +i16-vector-layout+)))
               (mark-label c (if signed i16s u16s))
               (index)
               (if load-byte
                   (progn
                     (funcall load-byte)
                     ;; Bias only for the unsigned range check.
                     (when signed
                       (octets c #x48 #x81 #xc2) (little c 65536 4))
                     (octets c #x48 #xf7 #xc2) (little c #xfffe0001 4)
                     (octets c #x0f #x85) (reference c 0 failure)
                     (when signed (octets c #x48 #x81 #xea) (little c 65536 4))
                     ;; The tagged index in R11 is the byte offset.
                     (octets c #x48 #xd1 #xea #x66 #x42 #x89 #x54 #x18 (- 16 +heap-tag+)))
                   (progn
                     (emit-array-payload c layout)
                     (emit-array-tag c layout)))
               (jump done)))
           (mark-label c octets)
           (index)
           (if load-byte
               (progn
                 (octets c #x49 #xd1 #xeb) ; R11 = byte offset
                 (funcall load-byte) ; RDX = tagged value
                 (octets c #xf6 #xc2 +fixnum-mask+ #x0f #x85)
                 (reference c 0 failure)
                 (octets c #x48 #x81 #xfa) (little c 510 4)
                 (octets c #x0f #x87) (reference c 0 failure)
                 (octets c #x48 #xd1 #xea #x42 #x88 #x54 #x18 (- 16 +heap-tag+)))
               (progn
                 (emit-array-payload c +octet-vector-layout+)
                 (emit-array-tag c +octet-vector-layout+)))
           (jump done))))
      (mark-label c words)
      (if (eq op :array-size)
          (octets c #x48 #x8b #x40 (- 8 +heap-tag+))
          (progn
            (index)
            (if store-word
                (funcall store-word)
                (emit-array-payload c +simple-vector-layout+))))
      (mark-label c done))))

(defun indexed-miss (c fallback slot owner index &optional value)
  (if slot
      (let ((miss (fresh-label)))
        (push (list miss slot owner index value) (body-code-indexed-failures c))
        miss)
      fallback))

(defun emit-indexed-read (c op id operands load-home store-home fallback transfer)
  (destructuring-bind (dst owner &optional index slot) operands
    (funcall load-home 0 owner)
    (when (and (eq op :aref)
               (or (eq t *profile-t1*) (and (consp *profile-t1*) (member id *profile-t1*))))
      (emit-profile c +profile-layout+ id))
    (let ((miss (indexed-miss c fallback (unless (eq op :svref) slot) owner index)))
      (flet ((subscript () (funcall load-home 11 index)))
        (case op
          (:schar
           (check-rax-tag c +heap-tag+ miss)
           (subscript)
           (emit-string-ref c #'subscript miss t))
          (:char (emit-string-ref c #'subscript miss))
          (otherwise
           (emit-vector-access c op #'subscript miss :strings (eq op :aref) :transfer transfer
                               :svref-slot (and (eq op :svref) slot))))))
    (funcall store-home dst 0)))

(defun numeric-error-label (c slot &optional (sentinel +exec-number-error+) (count 2))
  (when slot
    (or (second (assoc slot (body-code-numeric-errors c)))
        (let ((label (fresh-label)))
          (push (list slot label sentinel count) (body-code-numeric-errors c))
          label))))

(defun numeric-miss (c transfer slot a b sentinel &optional literal)
  (if slot
      (let ((miss (fresh-label)))
        (push (list miss a b (numeric-error-label c slot sentinel (if b 2 1)) literal)
              (body-code-numeric-inputs c))
        miss)
      transfer))

;; The arithmetic helper's comparison: 6 signals for an unordered pair,
;; as Common Lisp requires. 12 answers "greater" for one (:IEEE-COMPARE).
(defvar *compare-operation* 6)

(defun emit-inline-double (c operation call after)
  ;; RSI and RDX hold the operands of arithmetic helper OPERATION: 0 add,
  ;; 1 subtract, 2 divide, 5 multiply or 6 compare. A quotient that is
  ;; not finite, as for a zero divisor, is left to the helper. When both are doubles, compute
  ;; here and jump to AFTER with the helper's answer in RAX. Anything
  ;; else, a result that is not finite, an unordered comparison or a full
  ;; run of double storage jumps to CALL with RSI and RDX intact. This
  ;; uses RAX, RCX, RDI, R8, XMM0 and the flags, which the helper call
  ;; clobbers too.
  (flet ((to-call (condition) (octets c #x0f condition) (reference c 0 call)))
    (let ((header (ldb (byte 8 0) (- +heap-tag+)))
          (value (- +word+ +heap-tag+)))
      (octets c #x8d #x46 header #xa8 +tag-mask+) ; LEA EAX,[RSI-tag] / TEST AL,mask
      (to-call #x85)
      (octets c #x8d #x42 header #xa8 +tag-mask+)
      (to-call #x85)
      (octets c #x83 #x7e header +double-layout+) ; CMP DWORD [RSI-tag],layout
      (to-call #x85)
      (octets c #x83 #x7a header +double-layout+)
      (to-call #x85)
      (octets c #xf2 #x0f #x10 #x46 value)        ; MOVSD XMM0,[RSI-tag+8]
      (cond ((member operation '(6 12))
             (octets c #x66 #x0f #x2e #x42 value) ; UCOMISD XMM0,[RDX-tag+8]
             ;; The loader accepts no JP. SETP AL / SETA CL / SETB DIL /
             ;; TEST AL,AL, then JNE for an unordered pair.
             (octets c #x0f #x9a #xc0 #x0f #x97 #xc1 #x40 #x0f #x92 #xc7 #x84 #xc0)
             (to-call #x85)
             ;; SUB CL,DIL / MOVSX RAX,CL / ADD RAX,RAX
             (octets c #x40 #x28 #xf9 #x48 #x0f #xbe #xc1 #x48 #x01 #xc0))
            (t
             (octets c #xf2 #x0f (ecase operation (0 #x58) (1 #x5c) (2 #x5e) (5 #x59)) #x42 value)
             ;; MOVQ RCX,XMM0 / MOV RAX,RCX / SHR RAX,52 / AND EAX,0x7ff / CMP EAX,0x7ff
             (octets c #x66 #x48 #x0f #x7e #xc1 #x48 #x89 #xc8 #x48 #xc1 #xe8 52
                       #x25 #xff #x07 0 0 #x3d #xff #x07 0 0)
             (to-call #x84)
             (octets c #x4d #x8b #x87) (little c +exec-double-chunk+ 4) ; MOV R8,[R15+chunk]
             (octets c #x49 #x8b #x00 #x49 #x3b #x40 #x08) ; MOV RAX,[R8] / CMP RAX,[R8+8]
             (to-call #x83)
             ;; LEA RDI,[RAX+16] / MOV [R8],RDI / MOV [RAX+8],RCX / ADD RAX,tag
             ;; The block already has its header.
             (octets c #x48 #x8d #x78 +alignment+ #x49 #x89 #x38 #x48 #x89 #x48 +word+
                       #x48 #x83 #xc0 +heap-tag+)))
      (octets c #xe9) (reference c 0 after))))

(defun emit-real-comparison (c a b slot transfer load-home branch done &optional tested deferred-literal)
  ;; Branches consume signed flags. Value contexts need tagged -1, 0 or 1.
  (let ((fast (fresh-label)) (decide (fresh-label)))
    (funcall load-home 6 a)
    ;; The prefix returned every fixnum below the literal.
    ;; Arity errors have already branched away. Only non-fixnums
    ;; still need the helper, which returns tagged order in RAX.
    (when tested
      (octets c #x40 #xf6 #xc6 +fixnum-mask+)
      (funcall branch #x84 done))
    (if (and tested deferred-literal)
        (progn
          ;; MOV RDX, sign-extended imm32 only on a tag miss.
          (octets c #x48 #xc7 #xc2)
          (little c (* 2 deferred-literal) 4))
        (funcall load-home 2 b))
    (unless tested
      (octets c #x89 #xf0 #x09 #xd0 #xa8 +fixnum-mask+)
      (funcall branch #x84 fast))
    (let ((call (fresh-label)) (after (fresh-label)))
      (emit-inline-double c *compare-operation* call after)
      (mark-label c call)
      (octets c #x4c #x89 #xff #xb9 *compare-operation* 0 0 0 #x41 #xff #x57 +exec-arithmetic+
            #x49 #x83 #x7f +exec-pending+ 0)
      (funcall branch #x85 (numeric-miss c transfer slot a b +exec-type-error+ (and tested deferred-literal)))
      (mark-label c after))
    (when done (octets c #x48 #x85 #xc0))
    (unless tested
      (funcall branch nil decide)
      (mark-label c fast)
      (octets c #x48 #x39 #xd6) ; CMP RSI,RDX
      (unless done
        ;; Subtract the condition bits, never the possibly extreme inputs.
        (octets c #x0f #x9f #xc0 #x0f #x9c #xc1 ; SETG AL / SETL CL
                  #x28 #xc8 #x00 #xc0             ; SUB AL,CL / ADD AL,AL
                  #x48 #x0f #xbe #xc0))          ; MOVSX RAX,AL
      (mark-label c decide))))

(defun emit-real-branch (c id operands entry-test deferred-literal transfer load-home branch decision)
  (destructuring-bind (a b done &optional slot) operands
    (emit-real-comparison c a b slot transfer load-home branch done (eql id entry-test) deferred-literal)
    (funcall decision #x8d done id)))

(defun emit-real-result (c op operands transfer load-home store-home branch)
  (destructuring-bind (dst lhs &optional third fourth) operands
    (if (member op '(:real-compare :ieee-compare))
        (let ((*compare-operation* (if (eq op :ieee-compare) 12 6)))
          (emit-real-comparison c lhs third fourth transfer load-home branch nil))
        (let* ((binary (eq op :rational-divide))
               (rhs (and binary third))
               (slot (if binary fourth third)))
          (funcall load-home 6 lhs)
          (if rhs (funcall load-home 2 rhs) (octets c #x31 #xd2))
          (let ((call (fresh-label)) (after (fresh-label)))
            ;; Two doubles with a finite quotient divide here.
            (when binary (emit-inline-double c 2 call after))
            (mark-label c call)
            (octets c #x4c #x89 #xff #xb9)
            (little c (ecase op (:rational-divide 2) (:rational-numerator 3) (:rational-denominator 4)) 4)
            (octets c #x41 #xff #x57 +exec-arithmetic+ #x49 #x83 #x7f +exec-pending+ 0)
            (funcall branch #x85 (numeric-miss c transfer slot lhs rhs +exec-number-error+))
            (mark-label c after))))
    (funcall store-home dst 0)))

(defun emit-integer-helper (c operation lhs rhs load-home branch transfer)
  ;; Noncollecting Rust helper with the System V host ABI. It returns
  ;; the exact integer result in RAX or leaves a pending type error.
  (funcall load-home 6 lhs)
  (funcall load-home 2 rhs)
  (octets c #x4c #x89 #xff #xb9)
  (little c operation 4)
  (octets c #x41 #xff #x57 +exec-arithmetic+ #x49 #x83 #x7f +exec-pending+ 0)
  (funcall branch #x85 transfer))

(defun emit-arithmetic (c id op operands load-home store-home branch transfer cold-arithmetic)
  (destructuring-bind (dst lhs rhs &optional slot) operands
    (let ((slow (fresh-label)) (done (fresh-label))
          (miss (numeric-miss c nil slot lhs rhs
                              (if (eq op :integer-product) +exec-type-error+ +exec-number-error+))))
      (funcall load-home 0 lhs)
      (funcall load-home 2 rhs)
      (when (or (member *profile-t1* '(t :arithmetic))
                (and (consp *profile-t1*) (member id *profile-t1*)))
        (emit-profile c +profile-tags+ id))
      (octets c #x89 #xc1 #x09 #xd1 #xf6 #xc1 +fixnum-mask+)
      (funcall branch #x85 slow)
      ;; Remove one tag factor. IMUL overflow then tests
      ;; representability of the tagged product itself.
      (if (member op '(:rational-product :integer-product))
          (octets c #x48 #xd1 #xf8 #x48 #x0f #xaf #xc2)
          (octets c #x48 (if (eq op :add) #x01 #x29) #xd0))
      ;; Overflow keeps RDX and reloads LHS, so the helper
      ;; can return the bignum result and execution resumes.
      (funcall branch #x80 slow)
      (push (list slow done lhs op (or miss transfer)) cold-arithmetic)
      (mark-label c done)
      (funcall store-home dst 0)
      cold-arithmetic)))

(defun emit-cold-arithmetic (c cold-arithmetic load-home)
  ;; Keep the fixnum path straight through to the result store.
  ;; Both exits preserve RDX. Reload LHS after possible overflow.
  (loop for (slow done lhs op miss) in (nreverse cold-arithmetic) do
    (mark-label c slow)
    (funcall load-home 6 lhs)
    (unless (eq op :integer-product)
      (let ((call (fresh-label)))
        (emit-inline-double c (ecase op (:add 0) (:sub 1) (:rational-product 5)) call done)
        (mark-label c call)))
    (octets c #x4c #x89 #xff #xb9)
    (little c (ecase op (:add 0) (:sub 1) (:rational-product 5) (:integer-product 11)) 4)
    (octets c #x41 #xff #x57 +exec-arithmetic+
          #x49 #x83 #x7f +exec-pending+ 0)
    (octets c #x0f #x85) (reference c 0 miss)
    (octets c #xe9) (reference c 0 done)))

(defun emit-numeric-failures (c transfer return-roots load-home)
  ;; The helper can overwrite both argument registers, and IMUL
  ;; loses the high product. Reload only on the failure edge.
  (loop for ((label lhs rhs target literal) . more) on (body-code-numeric-inputs c) do
    (mark-label c label)
    (funcall load-home +x64-args-0+ lhs)
    ;; A split entry test may have skipped the literal's frame store.
    (if literal
        (progn (octets c #x48 #xc7 #xc6) (little c (* 2 literal) 4))
        (when rhs (funcall load-home +x64-args-1+ rhs)))
    ;; The last reload can fall through to its own handler.
    (when (or more (not (eq target (second (first (body-code-numeric-errors c))))))
      (octets c #xe9) (reference c 0 target)))
  (loop for (slot label sentinel count) in (body-code-numeric-errors c) do
    (mark-label c label)
    ;; Overflow comes here directly. Consume only the numeric
    ;; sentinel from the host helper, never an allocation failure.
    (let ((invoke (fresh-label)))
      (octets c #x49 #x8b #x47 +exec-pending+ #x48 #x85 #xc0)
      (x64 c (:jcc8 :equal invoke))
      (octets c #x49 #x3b #x47 sentinel)
      (octets c #x0f #x85) (reference c 0 transfer)
      (octets c #x49 #xc7 #x47 +exec-pending+ 0 0 0 0)
      (mark-label c invoke))
    (octets c #xb9 count 0 0 0)
    (emit-named-dispatch c slot transfer)
    ;; Sparse frames have no local handlers. The call never resumes
    ;; and the callee now owns the arguments.
    (when return-roots (push 0 (body-code-site-masks c)))
    (octets c #xf8 #x48 #x8d #x65 0 #x5d #xc3)))

(defun emit-indexed-failures (c transfer return-roots load-home)
  ;; Displacement can overwrite both RAX and R11. Recover the original
  ;; tagged operands only on failure and share dispatch for each link.
  (let ((targets nil))
    (loop for (label slot owner index value) in (body-code-indexed-failures c) do
      (mark-label c label)
      (funcall load-home +x64-args-0+ owner)
      (funcall load-home +x64-args-1+ index)
      (when value (funcall load-home +x64-args-2+ value))
      (let* ((count (if value 3 2))
             (key (cons slot count))
             (target (assoc key targets :test #'equal)))
        (if target
            (progn (octets c #xe9) (reference c 0 (cdr target)))
            (let ((call (fresh-label)))
              (push (cons key call) targets)
              (mark-label c call)
              (octets-5 c #xb9 count 0 0 0)
              (emit-named-dispatch c slot transfer)
              ;; Sparse frames have no local handlers. As for SVREF,
              ;; the error helper owns the arguments and cannot resume.
              (when return-roots (push 0 (body-code-site-masks c)))
              (octets c #xf8 #x48 #x8d #x65 0 #x5d #xc3)))))))

(defun emit-satb-deletion (c displacement indexed)
  ;; A single mutator owns this heap, including across fiber handoffs.
  ;; Cursor zero disables logging. A saturated log forces exact tracing.
  ;; Use only RSI and RCX, preserving the resolved owner, index and value.
  (let ((done (fresh-label)))
    (octets c #x49 #x8b #xb7) (little c +exec-satb+ 4) ; RSI = stable log
    (octets c #x48 #x8b #x0e #x48 #x85 #xc9 #x0f #x84)
    (reference c 0 done)
    (octets c #x48 #x81 #xf9) (little c +satb-limit+ 4)
    (octets c #x0f #x83) (reference c 0 done)
    (octets c #x48 #x8d #x34 #xce) ; RSI = log + cursor * 8
    ;; Inspect the old slot before even a fixnum replacement.
    (if indexed
        (octets c #x4a #x8b #x4c #x98 displacement)
        (progn (octets c #x48 #x8b #x88) (little c displacement 4)))
    (octets c #xf6 #xc1 +fixnum-mask+ #x0f #x84)
    (reference c 0 done)
    (octets c #x48 #x89 #x0e)
    (octets c #x49 #x8b #xb7) (little c +exec-satb+ 4)
    (octets c #x48 #xff #x06)
    (mark-label c done)))

(defun emit-tagged-store (c displacement indexed)
  ;; RAX is the resolved owner, RDX the value, R11 the tagged vector
  ;; subscript. All live inputs have homes. No poll can split mark/store.
  (emit-satb-deletion c displacement indexed)
  (let ((store (fresh-label)))
    (octets c #xf6 #xc2 +fixnum-mask+ #x0f #x84)
    (reference c 0 store)
    ;; LEA RCX, [slot]. Only the low address bits select a card.
    (if indexed
        (octets c #x4a #x8d #x4c #x98 displacement)
        (progn (octets c #x48 #x8d #x88) (little c displacement 4)))
    (octets c #x49 #x8b #xb7) (little c +exec-slot-cards+ 4) ; RSI = table
    (octets c #xc1 #xe9 +slot-card-shift+ #x81 #xe1)
    (little c +slot-card-mask+ 4)
    (octets c #xc6 #x04 #x0e 1) ; MOV byte [RSI+RCX], 1
    (mark-label c store)
    (if indexed
        (octets c #x4a #x89 #x54 #x98 displacement)
        (progn (octets c #x48 #x89 #x90) (little c displacement 4)))))

(defun emit-checked-field-store (c offset fixnum)
  ;; An immediate value needs no card mark. The old value still needs
  ;; the deletion barrier, including on the first store into a field.
  (if fixnum
      (progn (emit-satb-deletion c offset nil)
             (octets c #x48 #x89 #x90) (little c offset 4))
      (emit-tagged-store c offset nil)))

(defun emit-octet-probe (c load-index &optional known-fixnum)
  ;; ELT uses the active length. Only a plain vector has its
  ;; logical length in this header. Leave every descriptor to Lisp.
  (let ((miss (fresh-label)) (done (fresh-label)))
    (check-rax-tag c +heap-tag+ miss)
    (octets c #x83 #x78 (ldb (byte 8 0) (- +heap-tag+)) +octet-vector-layout+
            #x0f #x85)
    (reference c 0 miss)
    (check-array-index c load-index miss known-fixnum)
    (emit-array-payload c +octet-vector-layout+)
    (emit-array-tag c +octet-vector-layout+)
    (octets c #xe9)
    (reference c 0 done)
    (mark-label c miss)
    (octets c #x49 #x8b #x47 +exec-nil+)
    (mark-label c done)))

(defun emit-alist-probe (c mode load-input)
  ;; Look for EQ in one field of a short alist. Return the pair on a
  ;; match, fixnum zero on exhaustion and NIL to retry in Lisp. A retry
  ;; retains the normal polling, type checking and dotted-list behavior.
  (let ((step (fresh-label)) (miss (fresh-label)) (done (fresh-label)) (absent (fresh-label)))
    (flet ((branch (cc to) (octets c (- cc #x10)) (reference-short c to)))
      (funcall load-input 2 0)
      (funcall load-input 6 1)
      (octets c #x49 #x8b #x7f +exec-nil+ #xb9 64 0 0 0)
      (mark-label c step)
      (octets c #x48 #x39 #xfe)
      (branch #x84 absent)
      (octets c #x44 #x8d #x5e (- 256 +list-tag+) #x41 #xf6 #xc3 +tag-mask+)
      (branch #x85 miss)
      (octets c #x48 #x8b #x46 (- (+ 256 +car-offset+) +list-tag+)
                #x48 #x8b #x76 (- +cdr-offset+ +list-tag+)
                #x48 #x39 #xf8)
      (branch #x84 miss)
      (check-rax-tag c +list-tag+ miss)
      (octets c #x48 #x39 #x50 (if (eq mode :try-assoc)
                                     (- (+ 256 +car-offset+) +list-tag+)
                                     (- +cdr-offset+ +list-tag+)))
      (branch #x84 done)
      (octets c #xff #xc9)
      (branch #x85 step)
      (mark-label c miss)
      (octets c #x48 #x89 #xf8 #xeb) (reference-short c done)
      (mark-label c absent)
      (octets c #x31 #xc0)
      (mark-label c done))))

(defun emit-vector-call (c mode inputs homes failure transfer &optional discard-result runtime)
  ;; RUNTIME: report a bad sequence or size through the runtime-error stubs.
  (flet ((load-input (reg h)
           (emit-home-operand c #x8b reg h homes)))
    (ecase mode
      (:exclude-char
       (load-input 6 (first inputs))
       (load-input 2 (second inputs))
       (emit-helper c +exec-exclude-char+))
      ((:try-assoc :try-rassoc)
       (emit-alist-probe c mode (lambda (reg index) (load-input reg (nth index inputs)))))
      ((:slice :uppercase :lowercase)
       (load-input 6 (first inputs))
       (load-input 2 (second inputs))
       (load-input 1 (third inputs))
       (octets c #x41 #xb8)
       (little c (ecase mode (:slice 7) (:uppercase 8) (:lowercase 9)) 4)
       (emit-helper c +exec-string-copy+))
      (:try-octet
       (load-input 0 (first inputs))
       (emit-octet-probe c (lambda () (load-input 11 (second inputs)))))
      (:length
       (load-input 0 (first inputs))
       (emit-vector-access c :array-size nil
                           (if runtime (runtime-failure-label c +runtime-sequence-error+) failure)
                           :logical t))
      (:require
       (load-input 0 (first inputs))
       (octets c #x49 #x3b #x47 +exec-nil+ #x0f #x84)
       (reference c 0 failure))
      (:elements (emit-buffer-call c +exec-vector+ 0 inputs homes transfer))
      (:packed (emit-buffer-call c +exec-vector+ 9 inputs homes transfer))
      (:packed-kind (emit-buffer-call c +exec-vector+ 10 inputs homes transfer))
      ((:fill :octets :u16s :i16s :bits :string :base-string :doubles)
       (assert (= 2 (length inputs)))
       (load-input 0 (first inputs))
       (emit-fixnum-guard c 0 (- #xffffffff 2)
                          (if runtime (runtime-failure-label c +runtime-size-error+) failure))
       (when (member mode '(:octets :u16s :i16s :bits :base-string))
         (load-input 0 (second inputs))
         (emit-fixnum-guard c (if (eq mode :i16s) -32768 0)
                           (ecase mode (:bits 1) ((:octets :base-string) 255) (:u16s 65535) (:i16s 32767)) failure))
       (when (eq mode :doubles)
         (load-input 2 (second inputs))
         (unbox-rdx c failure))
       (when (eq mode :string)
         (load-input 0 (second inputs))
         (check-rax-tag c +character-tag+ failure))
       (emit-buffer-call c +exec-vector+ (ecase mode (:fill 1) (:octets 2) (:string 3) (:bits 4) (:doubles 5) (:u16s 6) (:base-string 7) (:i16s 8))
                         inputs homes transfer))
      ((:store :svstore :char-store :schar-store)
       (destructuring-bind (owner index value) inputs
         (load-input 0 owner)
         (emit-vector-access c mode (lambda () (load-input 11 index)) failure
                             :store-character
                             (lambda ()
                               ;; R11 is twice the physical index after displacement.
                               (load-input 2 value)
                               (octets c #x89 #xd1 #x83 #xe1 +tag-mask+
                                       #x83 #xf9 +character-tag+ #x0f #x85)
                               (reference c 0 failure)
                               (let ((wide (fresh-label)) (done (fresh-label)))
                                 (octets c #xc1 #xea 4   ; character code in EDX
                                         #x83 #x78 (ldb (byte 8 0) (- +heap-tag+)) +string-layout+ #x0f #x84)
                                 (reference c 0 wide)
                                 (octets c #x81 #xfa #xff 0 0 0 #x0f #x87)
                                 (reference c 0 failure)
                                 (octets c #x49 #xd1 #xeb ; untag the byte index
                                         #x42 #x88 #x54 #x18 (- 16 +heap-tag+) #xe9)
                                 (reference c 0 done)
                                 (mark-label c wide)
                                 (octets c #x42 #x89 #x54 #x58 (- 16 +heap-tag+))
                                 (mark-label c done)))
                             :load-byte (lambda () (load-input 2 value))
                             :store-word
                             (lambda ()
                               (load-input 2 value)
                               (emit-tagged-store c (- 16 +heap-tag+) t)))
         (unless discard-result (load-input 0 value)))))))

(defun emit-indexed-store (c op operands homes bad-list transfer store-home discard)
  (destructuring-bind (dst owner index value &optional slot) operands
    (emit-vector-call c op (list owner index value) homes
                      (indexed-miss c bad-list slot owner index value) transfer discard)
    (unless discard (funcall store-home dst 0))))

(defvar *structure-error-link* nil)

(defun check-primary-vector (c size failure)
  (check-rax-tag c +heap-tag+ failure)
  (octets c #x83 #x78 (- 256 +heap-tag+) +simple-vector-layout+ #x0f #x85)
  (reference c 0 failure)
  (octets c #x48 #x83 #x78 (- 8 +heap-tag+) (* 2 size) #x0f #x85)
  (reference c 0 failure))

(defun emit-primary-line (c load-input &optional reader)
  ;; Private live generic entry. Return the immutable line itself so a
  ;; reader cannot mix the validated class with another line's offset.
  (let ((next (fresh-label)) (hit (fresh-label)) (miss (fresh-label)) (done (fresh-label)))
    (flet ((branch (condition label)
             (octets c #x0f condition) (reference c 0 label))
           (field (index) (+ (- 16 +heap-tag+) (* 8 index))))
      (funcall load-input 0 0)
      (check-primary-vector c 16 miss)
      (octets c #x48 #x89 #xc2) ; RDX = profile
      (funcall load-input 6 1)
      (octets c #x49 #x3b #x77 +exec-nil+)
      (branch #x84 miss)
      (funcall load-input 7 2)
      (dotimes (i 2)
        (let ((failure (if (zerop i) next miss)))
          (when (plusp i) (mark-label c next))
          (octets c #x48 #x8b #x42 (field (+ 11 i)))
          (check-primary-vector c 4 failure)
          (octets c #x48 #x39 #x70 (field 0)) ; class
          (branch #x85 failure)
          (octets c #x48 #x39 #x78 (field 3)) ; method list
          (branch #x85 failure)
          (octets c #x48 #x8d #x4a (field (+ 7 i))) ; RCX = count address
          (when (zerop i) (octets c #xe9) (reference c 0 hit))))
      (mark-label c hit)
      ;; An early reader can still decline a hit. Validate the slot
      ;; before either counter changes so the framed retry counts once.
      (when reader (funcall reader miss))
      ;; One heap owner, no poll. Both old and new values must be
      ;; immediates, so neither a deletion nor a card barrier is needed.
      ;; On overflow leave both untouched for %OBSERVE-RECEIVER.
      (octets c #x48 #x8b #x72 (field 1) #x48 #x8b #x39)
      (octets c #x41 #x89 #xf3 #x41 #x09 #xfb #x41 #xf6 #xc3 1)
      (branch #x85 miss)
      (octets c #x48 #x83 #xc6 2)
      (branch #x80 miss)
      (octets c #x48 #x83 #xc7 2)
      (branch #x80 miss)
      (octets c #x48 #x89 #x72 (field 1) #x48 #x89 #x39)
      (if reader
          (octets c #xb9 1 0 0 0 #xf8 #xc9 #xc3)
          (progn (octets c #xe9) (reference c 0 done)))
      (mark-label c miss)
      (if reader
          (octets c #x4c #x89 #xc7 #xb9 1 0 0 0) ; restore RDI and RCX
          (octets c #x49 #x8b #x47 +exec-nil+))
      (mark-label c done))))

(defun emit-writer-entry (c slots layout)
  ;; A generated primary accepting any value can use its cached slot for
  ;; fixnums. Keep RDI, RSI and RCX intact until every guard succeeds.
  (destructuring-bind (profile state unused index) slots
    (declare (ignore unused))
    (assert (member index '(0 1)))
    (let ((miss (fresh-label)))
      (flet ((reject (&optional (condition #x85))
               (octets c #x0f condition) (reference c 0 miss))
             (field (slot) (+ (- 16 +heap-tag+) (* 8 slot))))
        (emit-arity-check c 2)
        (reject)
        (octets c #x40 #xf6 #xc7 +fixnum-mask+) ; test dil,1
        (reject)
        (octets c #x48 #x89 #xf0)
        (check-rax-tag c +instance-tag+ miss)
        (octets c #x81 #x78 (- 256 +instance-tag+)) (little c layout 4)
        (reject)
        ;; RDX holds the profile. Read the immutable writer line once.
        (octets c #x48 #x8b #x15) (reference c 10 profile)
        (octets c #x48 #x89 #xd0)
        (check-primary-vector c 16 miss)
        (octets c #x48 #x8b #x82) (little c (field 15) 4)
        (check-primary-vector c 6 miss)
        (octets c #x48 #x83 #x78 (field 4) (* 2 index))
        (reject)
        ;; Both method list and signature must still match the live state.
        (octets c #x4c #x8b #x05) (reference c 10 state)
        (octets c #x4d #x8b #x48 (- 256 +list-tag+))
        (octets c #x4c #x39 #x48 (field 0))
        (reject)
        (octets c #x4c #x39 #x4a (field 0))
        (reject)
        (octets c #x4d #x8b #x40 (- 8 +list-tag+) #x4d #x8b #x40 (- 256 +list-tag+))
        (octets c #x4c #x39 #x40 (field 5))
        (reject)
        ;; Require the exact class and a NIL %META-LAYOUT token.
        (octets c #x4c #x8b #x4e (- 8 +instance-tag+) #x4c #x39 #x48 (field 2))
        (reject)
        (octets c #x4d #x8b #x47 +exec-nil+ #x4d #x39 #x41 (- (* 14 8) +instance-tag+))
        (reject)
        (octets c #x4c #x8b #x50 (field 3) #x48 #x8b #x46 (- 16 +instance-tag+))
        (check-rax-tag c +heap-tag+ miss)
        (octets c #x83 #x78 (- 256 +heap-tag+) +simple-vector-layout+)
        (reject)
        (check-array-index c (lambda () (octets c #x4d #x89 #xd3)) miss)
        ;; Check both counters before committing either. No poll or
        ;; fallback between profiling, SATB deletion and the fixnum store.
        (octets c #x4c #x8b #x42 (field 1) #x4c #x8b #x4a (field (+ 7 index)))
        (octets c #x41 #xf6 #xc0 +fixnum-mask+)
        (reject)
        (octets c #x41 #xf6 #xc1 +fixnum-mask+)
        (reject)
        (octets c #x49 #x83 #xc0 2)
        (reject #x80)
        (octets c #x49 #x83 #xc1 2)
        (reject #x80)
        (octets c #x4c #x89 #x42 (field 1) #x4c #x89 #x4a (field (+ 7 index)))
        (emit-satb-deletion c (- 16 +heap-tag+) t)
        (octets c #x4a #x89 #x7c #x98 (- 16 +heap-tag+) #x48 #x89 #xf8)
        (octets c #xb9 1 0 0 0 #xf8 #xc9 #xc3)
        (mark-label c miss)))))

(defun emit-optional-primary (c profile state)
  ;; Exactly two incoming register arguments. Keep RDI, RSI and RCX
  ;; unchanged through every miss. The method takes (next a b), so a
  ;; hit can replace the generic frame without hiding any stack inputs.
  (let ((miss (fresh-label)) (classified (fresh-label)) (heap (fresh-label))
        (untracked (fresh-label)) (dispatch (fresh-label)))
    (flet ((field (i) (+ (- 16 +heap-tag+) (* 8 i)))
           (branch (cc target) (octets c #x0f cc) (reference c 0 target))
           (reject (&optional (cc #x85)) (octets c #x0f cc) (reference c 0 miss)))
      (emit-arity-check c 2)
      (reject)
      ;; R8 is the index in %PRIMITIVE-PRECEDENCES. Leave adjustable
      ;; vectors, user instances and callable receivers to Lisp.
      (octets c #x41 #xb8 5 0 0 0 #x40 #xf6 #xc7 1)
      (branch #x84 classified)
      (octets c #x89 #xf8 #x83 #xe0 +tag-mask+ #x3c +heap-tag+)
      (branch #x84 heap)
      (octets c #x41 #xb8 4 0 0 0 #x3c +character-tag+)
      (branch #x84 classified)
      (octets c #x3c +list-tag+) (reject)
      (octets c #x45 #x31 #xc0 #x49 #x3b #x7f +exec-nil+ #x41 #x0f #x95 #xc0 #xe9)
      (reference c 0 classified)
      (mark-label c heap)
      (octets c #x8b #x47 (- 256 +heap-tag+))
      (octets c #x41 #xb8 3 0 0 0 #x83 #xf8 +symbol-layout+)
      (branch #x84 classified)
      (octets c #x41 #xb8 8 0 0 0 #x83 #xf8 +double-layout+)
      (branch #x84 classified)
      (octets c #x41 #xb8 2 0 0 0 #x83 #xe8 +string-layout+ #x83 #xf8 2)
      (reject #x87)
      (mark-label c classified)
      ;; R10 = receiver profile, R9 = live generic state. Both literals
      ;; belong to the caller's pool. The worker receives only indices.
      (octets c #x4c #x8b #x15) (reference c 10 profile)
      (octets c #x4c #x8b #x0d) (reference c 10 state)
      (octets c #x4c #x89 #xd0)
      (check-primary-vector c 16 miss)
      (octets c #x49 #x8b #x52 (field 0) #x49 #x39 #x51 (- 256 +list-tag+))
      (reject)
      ;; The immutable history must belong to this method list and
      ;; contain no EQL exclusions.
      (octets c #x49 #x8b #x42 (field 14))
      (check-rax-tag c +list-tag+ miss)
      (octets c #x48 #x39 #x50 (- 256 +list-tag+)) (reject)
      (octets c #x48 #x8b #x40 (- 8 +list-tag+))
      (check-rax-tag c +list-tag+ miss)
      (octets c #x49 #x8b #x5f +exec-nil+ #x48 #x39 #x58 (- 256 +list-tag+)) (reject)
      (octets c #x48 #x8b #x40 (- 8 +list-tag+))
      (check-rax-tag c +list-tag+ miss)
      (octets c #x48 #x8b #x40 (- 256 +list-tag+))
      (check-primary-vector c 12 miss)
      (octets c #x4a #x8b #x44 #xc0 (field 0))
      (check-primary-vector c 5 miss)
      ;; RDX holds the selected line. Validate the signature and live
      ;; class identity before accepting its cached counter index.
      (octets c #x48 #x89 #xc2 #x49 #x8b #x41 (- 8 +list-tag+))
      (check-rax-tag c +list-tag+ miss)
      (octets c #x48 #x8b #x40 (- 256 +list-tag+) #x48 #x39 #xd8) (reject #x84)
      (octets c #x48 #x39 #x42 (field 3)) (reject)
      (octets c #x48 #x8b #x42 (field 1))
      (check-primary-vector c 12 miss)
      (octets c #x4a #x8b #x44 #xc0 (field 0) #x48 #x39 #xd8) (reject #x84)
      (octets c #x48 #x8b #x5a (field 4) #x4c #x8b #x42 (field 2) #x4d #x3b #x47 +exec-nil+)
      (branch #x84 untracked)
      (octets c #x41 #xf6 #xc0 1) (reject)
      (octets c #x4d #x8d #x58 #xfa #x49 #x83 #xfb 6) (reject #x87)
      (octets c #x4b #x39 #x44 #x82 (field 0)) (reject)
      (octets c #x48 #x8b #x42 (field 0))
      (check-rax-tag c +callable-tag+ miss)
      ;; As in EMIT-PRIMARY-LINE, update both fixnum counters together.
      (octets c #x49 #x8b #x52 (field 1) #x4f #x8b #x4c #x82 (field 4)
                #x41 #x89 #xd3 #x45 #x09 #xcb #x41 #xf6 #xc3 1)
      (reject)
      (octets c #x48 #x83 #xc2 2) (reject #x80)
      (octets c #x49 #x83 #xc1 2) (reject #x80)
      (octets c #x4f #x89 #x4c #x82 (field 4))
      (mark-label c dispatch)
      (octets c #x49 #x89 #x52 (field 1))
      (let ((ordinary (fresh-label)))
        (flet ((skip (cc) (octets c cc) (reference-short c ordinary)))
          (octets c #x49 #x3b #x5f +exec-nil+) (skip #x74)
          (octets c #x41 #x80 #xbf) (little c +exec-poll-requested+ 4)
          (octets c 0) (skip #x75)
          ;; Keep the ordinary primary in RAX until the current symbol
          ;; binding is known to be callable. No poll or call can move
          ;; the symbol between the layout test and link read.
          (octets c #x44 #x8d #x5b (- 256 +heap-tag+) #x41 #xf6 #xc3 +tag-mask+)
          (skip #x75)
          (octets c #x83 #x7b (- 256 +heap-tag+) +symbol-layout+)
          (skip #x75)
          (octets c #x48 #x8b #x53 (- +symbol-link-offset+ +heap-tag+) #x48 #x85 #xd2)
          (skip #x74)
          (octets c #x48 #x8b #x12 #x44 #x8d #x5a (- 256 +callable-tag+)
                    #x41 #xf6 #xc3 +tag-mask+)
          (skip #x75)
          (octets c #x48 #x89 #xd0)
          (emit-tail-invoke c nil)
          (mark-label c ordinary)))
      (octets c #x48 #x89 #xf2 #x48 #x89 #xfe #x49 #x8b #x7f +exec-nil+ #xb9 3 0 0 0)
      (emit-tail-invoke c nil)
      ;; A fifth primitive receiver has a method but no profile bin.
      ;; With all four keys occupied %OBSERVE-CLASS would count only
      ;; the generic call. Keep the live class and signature guards.
      (mark-label c untracked)
      (octets c #x49 #x83 #x7a (field 2) 8) (reject)
      (octets c #x48 #x8b #x42 (field 0))
      (check-rax-tag c +callable-tag+ miss)
      (octets c #x49 #x8b #x52 (field 1) #xf6 #xc2 1) (reject)
      (octets c #x48 #x83 #xc2 2)
      (branch #x81 dispatch)
      (mark-label c miss))))

(defun emit-accessor-entry (c operations)
  ;; COMPILE-GENERIC-ENTRY supplies the pool indices. MARK-ACCESSOR-ENTRY
  ;; appends either :OPTIONAL or the writer's counter index.
  (dolist (op operations)
    (when (and (eq (second op) :structure) (eq (car (fourth op)) :primary-line)
               (second (fourth op)))
      (when (eq (fourth (second (fourth op))) :optional)
        (let ((slots (second (fourth op))))
          (return (emit-optional-primary c (first slots) (second slots)))))
      (when (fourth (second (fourth op)))
        (return (emit-writer-entry c (second (fourth op)) (caar (third (fourth op))))))
      (destructuring-bind (profile state unbound) (second (fourth op))
        (let ((fallback (fresh-label)) (layout (caar (third (fourth op)))))
          (emit-arity-check c 1)
          (octets c #x0f #x85) (reference c 0 fallback)
          (octets c #x48 #x89 #xf8)
          (check-rax-tag c +instance-tag+ fallback)
          (octets c #x81 #x78 (- 256 +instance-tag+)) (little c layout 4)
          (octets c #x0f #x85) (reference c 0 fallback)
          ;; Keep the single argument in R8 across the line probe.
          (octets c #x49 #x89 #xf8)
          (emit-primary-line
           c (lambda (reg index)
               (declare (ignore reg))
               (ecase index
                 ;; Literal relocations target allocatable tagged registers.
                 (0 (octets c #x48 #x8b #x15) (reference c 10 profile)
                    (octets c #x48 #x89 #xd0))
                 (1 (octets c #x49 #x8b #x70 (- 8 +instance-tag+)))
                 (2 (octets c #x48 #x8b #x3d) (reference c 10 state)
                    (octets c #x48 #x8b #x7f (- 256 +list-tag+)))))
           (lambda (miss)
             ;; R10 holds the tagged offset and RAX the instance fields.
             (octets c #x4c #x8b #x50 (- 32 +heap-tag+) #x41 #xf6 #xc2 1 #x0f #x85)
             (reference c 0 miss)
             (octets c #x49 #x8b #x40 (- 16 +instance-tag+))
             (check-rax-tag c +heap-tag+ miss)
             (octets c #x83 #x78 (- 256 +heap-tag+) +simple-vector-layout+ #x0f #x85)
             (reference c 0 miss)
             (octets c #x4c #x3b #x50 (- 8 +heap-tag+) #x0f #x83)
             (reference c 0 miss)
             (octets c #x4a #x8b #x44 #x90 (- 16 +heap-tag+))
             (octets c #x48 #x8b #x35) (reference c 2 unbound)
             (octets c #x48 #x39 #xf0 #x0f #x84) (reference c 0 miss)))
          (mark-label c fallback)
          (return))))))

(defun emit-buffer-character (c descriptor load-input &optional failure success multiple)
  ;; RDX holds the stream, RSI the tagged cursor and RAX the flat
  ;; string. A miss returns NIL with all fields intact. Neither writing
  ;; an unboxed character nor replacing a fixnum needs a GC barrier.
  (destructuring-bind (kind size variants) descriptor
    (let ((out (eq kind :buffer-write))
          (miss (or failure (fresh-label))) (done (or success (fresh-label))))
      (flet ((field (i) (- (* 8 (1+ i)) +instance-tag+))
             (reject (&optional (cc #x85))
               (octets c (- cc #x10))
               (reference-short c miss)))
        (funcall load-input 0 0)
        (check-rax-tag c +instance-tag+ miss)
        (octets c #x81 #x78 (- 256 +instance-tag+))
        (little c (caar variants) 4)
        ;; From the size check onwards the remaining probe fits rel8.
        (octets c #x0f #x85)
        (reference c 0 miss)
        (octets c #x83 #x78 (- (+ 256 4) +instance-tag+) size)
        (reject)
        (octets c #x48 #x89 #xc2 #x49 #x8b #x47 +exec-nil+
                  #x48 #x39 #x42 (field (if out 2 4)))
        (reject)
        (octets c #x48 #x8b #x72 (field (if out 5 2))
                  #x48 #x8b #x4a (field (if out 6 3))
                  #x89 #xf0 #x09 #xc8 #xa8 +fixnum-mask+)
        (reject)
        (octets c #x48 #x39 #xce)
        (reject #x83)
        (octets c #x48 #x8b #x42 (field (if out 4 0)))
        (check-rax-tag c +heap-tag+ miss)
        (if out (check-writable-string c miss)
            (progn
              (octets c #x83 #x78 (- 256 +heap-tag+) +string-layout+)
              (reject)))
        (octets c #x48 #x3b #x70 (- 8 +heap-tag+))
        (reject #x83)
        (if out
            (progn
              (funcall load-input 7 1)
              (octets c #x44 #x8d #x5f (- 256 +character-tag+) #x41 #xf6 #xc3 +tag-mask+)
              (reject)
              (octets c #x89 #xf9 #xc1 #xe9 4 #x89 #x4c #x70 (- 16 +heap-tag+)
                        #x48 #x89 #xf8))
            (progn
              (octets c #x8b #x44 #x70 (- 16 +heap-tag+))
              ;; PEEK-CHAR T can return any code above space immediately.
              ;; Lower codes require the ordinary whitespace and EOF loop.
              (when (eq kind :buffer-nonspace)
                (octets c #x83 #xf8 32)
                (reject #x86))
              (octets c #x48 #xc1 #xe0 4 #x0c +character-tag+)))
        (unless (member kind '(:buffer-peek :buffer-nonspace))
          (octets c #x48 #x83 #xc6 2 #x48 #x89 #x72 (field (if out 5 2))))
        ;; Forwarded and saved calls also consume the value count.
        (when multiple (octets c #xb9 1 0 0 0))
        (octets c #xe9) (reference c 0 done)
        (unless failure
          (mark-label c miss)
          (octets c #x49 #x8b #x47 +exec-nil+)
          (mark-label c done))))))

(defun emit-structure (c descriptor inputs homes failure transfer &optional deopt)
  ;; Both tiers place live inputs in tagged homes before a helper call.
  ;; RAX and R11 are scratch. Every guard precedes the first mutation.
  (destructuring-bind (kind operand variants &optional reader-error) descriptor
    (when (eq kind :layout-id)
      (return-from emit-structure (emit-fixnum-constant c operand)))
    (when (eq kind :layout-of)
      (let ((miss (fresh-label)) (done (fresh-label)))
        (emit-home-operand c #x8b 0 (first inputs) homes)
        (check-rax-tag c +instance-tag+ miss)
        ;; Zero-extend the layout word and tag it as a fixnum.
        (octets c #x8b #x40 (- 256 +instance-tag+) #x48 #xd1 #xe0 #xe9)
        (reference c 0 done)
        (mark-label c miss)
        (octets c #x49 #x8b #x47 +exec-nil+)
        (return-from emit-structure (mark-label c done))))
    (when (eq kind :buffer-open)
      (assert (and (null inputs) (= operand 9)))
      ;; Instance layout IDs are disjoint from the vector fill modes.
      (return-from emit-structure
        (emit-buffer-call c +exec-vector+ (caar variants) nil homes transfer)))
    (when (member kind '(:buffer-read :buffer-write :buffer-peek :buffer-nonspace))
      (return-from emit-structure
        (emit-buffer-character c descriptor (lambda (reg index)
                                              (emit-home-operand c #x8b reg (nth index inputs) homes)))))
    (when (eq kind :primary-line)
      (assert (= 3 (length inputs)))
      (return-from emit-structure
        (emit-primary-line c (lambda (reg index)
                               (emit-home-operand c #x8b reg (nth index inputs) homes)))))
    (let ((done (fresh-label)) (errors nil))
      (labels ((guard-error (home id index)
                 ;; A range check may have subtracted its lower bound.
                 ;; Recover the original value on the cold edge only.
                 ;; Speculative readers resume at the original T1 guard.
                 ;; Only the canonical writer emits linked error stubs.
                 (if (and (not deopt) (or reader-error *structure-error-link*))
                     (let ((label (fresh-label)))
                       (push (list label home (or reader-error (funcall *structure-error-link* id index))) errors)
                       label)
                     failure))
               (load-argument (home)
                 (emit-home-operand c #x8b 0 home homes))
               (check-field (home bounds id index)
                 (when bounds
                   (let ((bad (guard-error home id index)))
                     (load-argument home)
                     (case bounds
                       (:octet-vector (check-octet-vector c bad))
                       (:double
                        (check-rax-tag c +heap-tag+ bad)
                        (octets c #x83 #x78 (- 256 +heap-tag+) +double-layout+ #x0f #x85)
                        (reference c 0 bad))
                       (otherwise (emit-fixnum-guard c (first bounds) (second bounds) bad))))))
               (store-field (index fixnum)
                 (let ((slow (fresh-label)) (stored (fresh-label))
                       (offset (- (* 8 (1+ index)) +instance-tag+)))
                   (load-argument (first inputs))
                   ;; A signed size check also sends mixed layouts to the
                   ;; helper that knows their raw suffix.
                   (octets c #x81 #x78 (ldb (byte 8 0) (- 4 +instance-tag+)))
                   (little c (+ 2 index) 4)
                   (octets c #x0f #x8c) (reference c 0 slow)
                   (emit-home-operand c #x8b 2 (second inputs) homes)
                   (emit-checked-field-store c offset fixnum)
                   (octets c #xe9) (reference c 0 stored)
                   (mark-label c slow)
                   (emit-buffer-call c +exec-store-slot+ index inputs homes transfer)
                   (mark-label c stored)))
               (dispatch (miss)
                 (load-argument (first inputs))
                 (check-rax-tag c +instance-tag+ miss)
                 (octets c #x44 #x8b #x58 (ldb (byte 8 0) (- +instance-tag+)))
                 (let ((handlers nil))
                   (loop for (id payload) in variants
                         for label = (or (cdr (assoc payload handlers :test #'equal))
                                         (cdar (push (cons payload (fresh-label)) handlers)))
                         do (octets c #x41 #x81 #xfb) (little c id 4)
                            (octets c #x0f #x84) (reference c 0 label))
                   (octets c #xe9) (reference c 0 miss)
                   (loop for (payload . label) in handlers do
                     (mark-label c label)
                     (let* ((mixed (and (consp payload) (eq (first payload) :field)))
                            (index (if mixed (second payload) operand))
                            (type (if mixed (third payload) payload)))
                       (ecase kind
                         (:test (load-argument (second inputs)))
                         ((:read :class-or-nil)
                          (octets c #x48 #x8b #x80)
                          (little c (- (* 8 (1+ index)) +instance-tag+) 4)
                          (when (eq type :double) (box-raw-double c transfer)))
                         (:copy
                          ;; Copy the entire actual layout into an aligned
                          ;; stack slice before borrowing the heap for allocation.
                          (let* ((n (if (consp payload) (first payload) payload))
                                 (raw (if (consp payload) (second payload) 0))
                                 (bytes (* 16 (ceiling n 2))))
                            (emit-stack-probes c bytes)
                            (octets c #x48 #x81 #xec) (little c bytes 4)
                            (octets c #x48 #x8d #x70 (- 8 +instance-tag+)
                                    #x48 #x89 #xe7 #xb9)
                            (little c n 4)
                            (octets c #xf3 #x48 #xa5 #x4c #x89 #xff #x44 #x89 #xde
                                    #x48 #x89 #xe2 #xb9)
                            (little c (instance-payload-size n raw) 4)
                            (octets c #x41 #xff #x97) (little c +exec-instance+ 4)
                            (octets c #x48 #x81 #xc4) (little c bytes 4))
                          (octets c #x48 #x85 #xc0 #x0f #x84) (reference c 0 transfer))
                         (:write
                          (if (eq payload :read-only)
                              (progn (octets c #xe9)
                                     (reference c 0 (guard-error (second inputs) nil nil)))
                              (progn
                                (check-field (second inputs) type
                                             (first (find payload variants :key #'second :test #'equal))
                                             operand)
                                (if (eq type :double)
                                    (progn
                                      ;; CHECK-FIELD left the checked box in RAX.
                                      (octets c #x48 #x8b #x50 (- 8 +heap-tag+))
                                      (load-argument (first inputs))
                                      (octets c #x48 #x89 #x90)
                                      (little c (- (* 8 (1+ index)) +instance-tag+) 4))
                                    (store-field index (consp type)))
                                (load-argument (second inputs)))))))
                     (octets c #xe9) (reference c 0 done)))))
        (if (eq kind :allocate)
            (progn
              (assert (= (length inputs) (length variants)))
              (loop for home in inputs for bounds in variants for index from 0
                    do (check-field home bounds operand index))
              (if (member :double variants)
                  (let (tagged raw)
                    (loop for home in inputs for type in variants do
                      (if (eq type :double) (push home raw) (push home tagged)))
                    (emit-buffer-call c +exec-instance+ operand
                                      (append (reverse tagged) (reverse raw)) homes transfer
                                      :raw (length raw)))
                  (emit-buffer-call c +exec-instance+ operand inputs homes transfer)))
            (if (member kind '(:test :class-or-nil))
                (let ((miss (fresh-label)))
                  (dispatch miss)
                  (mark-label c miss)
                  (octets c #x49 #x8b #x47 +exec-nil+))
                (dispatch (guard-error (first inputs) (caar variants) nil))))
        (when errors
          (when (eq kind :allocate) (octets c #xe9) (reference c 0 done))
          (loop for (label home slot) in errors do
            (mark-label c label)
            (load-argument home)
            (octets c #xe9)
            (reference c 0 (unary-failure-label c 0 slot failure))))
        (mark-label c done)))))

(defvar *compact-object-records* nil)

(defun finish-object (c definition revision frame homes arity &optional minimum rest-p)
  ;; Compact fixups and resumes together. Branch labels resolve to PCs
  ;; within the text, but IDs and pool indices can independently be wide.
  (resolve-short-fixups c (lambda () (funcall *covered-layout-failure*)))
  ;; Before-phase resumes are entry points (OSR, inline transfers). With a
  ;; covered frameless prefix they were recorded where the arity stub now
  ;; falls through. Entering the miss exit instead deoptimizes correctly.
  (let ((at (body-code-covered-fallthrough c)))
    (when at
      (let ((miss (or (gethash *covered-miss-label* (body-code-labels c))
                      (funcall *covered-layout-failure*))))
        (dolist (row (body-code-resumes c))
          (when (and (= (third row) at) (eql (second row) 0))
            (setf (third row) miss)))
        ;; Emission order is PC order. Keep it after moving those rows, and
        ;; put the exit's own resume last at the miss, as the loader requires.
        (setf (body-code-resumes c)
              (reverse (stable-sort (reverse (body-code-resumes c)) #'<
                                    :key (lambda (row)
                                           (+ (* 2 (third row))
                                              (if (and (= (third row) miss)
                                                       (eql (first row) *covered-exit-id*))
                                                  1 0)))))))))
  (let* ((fixups (length (body-code-fixups c)))
         (calls (length (body-code-calls c)))
         (resumes (length (body-code-resumes c)))
         (inline-polls (body-code-inline-polls c))
         ;; Only the x86-64 loader reads compact records.
         (small (and *compact-object-records*
                     (or (eql *object-target* +linux-x64+) (eql *object-target* +windows-x64+))
                     (typep (pc c) '(unsigned-byte 16))
                     (loop for row in (body-code-fixups c)
                           always (and (typep (second row) '(unsigned-byte 8))
                                       (or (symbolp (third row))
                                           (typep (third row) '(unsigned-byte 16)))))
                     (loop for row in (body-code-resumes c)
                           always (and (typep (first row) '(unsigned-byte 16))
                                       (typep (second row) '(unsigned-byte 8))))))
         (masks (body-code-site-masks c))
         (wide (and masks (or (some (lambda (pc) (logbitp 31 pc)) (body-code-calls c))
                              (some (lambda (mask) (> mask #xffffffff)) masks))))
         (start (+ 60 (* 12 (length inline-polls)) (* 4 calls) (* (if wide 8 4) (length masks)) (* (if small 5 12) (+ fixups resumes))))
         (obj (make-array (+ start (pc c)) :element-type '(unsigned-byte 8)))
         (pos 0) (high (byte 8 8)))
    (labels ((word32 (x)
             (check-type x (unsigned-byte 32))
             (dotimes (i 4)
               (setf (aref obj pos) (logand x 255))
               (incf pos)
               (unless (eql x 0) (setf x (ash x -8)))))
             (triple (a kind b)
               (if small
                   (progn
                     (check-type a (unsigned-byte 16))
                     (check-type b (unsigned-byte 16))
                     (setf (aref obj pos) (logand a 255)
                           (aref obj (+ pos 1)) (ldb high a)
                           (aref obj (+ pos 2)) kind
                           (aref obj (+ pos 3)) (logand b 255)
                           (aref obj (+ pos 4)) (ldb high b))
                     (incf pos 5))
                   (progn (word32 a) (word32 kind) (word32 b)))))
      (check-type fixups (unsigned-byte 31))
      (check-type calls (unsigned-byte 30))
      (check-type resumes (unsigned-byte 31))
      (mapc #'word32
            (list +object-magic+ *object-target* +abi-version+ +tag-version+
                  +call-version+ +map-version+ +primitive-version+
                  definition revision frame
                  (logior homes (if minimum (logior #x80000000 (if rest-p (ash arity 16) 0))
                                    (ash (if (> arity +stack-argument-limit+)
                                             1 (max 0 (- arity 6))) 16)))
                  (pc c)
                  (if small (logior #x80000000 fixups) fixups)
                  (logior (cond (wide #xc0000000) (masks #x80000000) (t 0)) calls)
                  (if inline-polls (logior #x80000000 resumes) resumes)))
      (loop for (offset kind value) in (reverse (body-code-fixups c))
            do (triple offset kind
                       (if (or (= kind +invoke-guard+) (= kind +profile-sample+) (member kind '(0 3 7 8)))
                           (or (gethash value (body-code-labels c))
                               (error "Undefined label ~S" value))
                           value)))
      (mapc #'word32 (reverse (body-code-calls c)))
      (when masks
        (assert (= calls (length masks)))
        (dolist (mask (reverse masks))
          (word32 (logand mask #xffffffff))
          (when wide (word32 (ash mask -32)))))
      (loop for (id kind offset) in (reverse (body-code-resumes c))
            do (triple id kind offset))
      ;; Only x64 named inlining emits this optional diagnostic table.
      ;; The text size delimits it, independently of compact records.
      (dolist (row (reverse inline-polls)) (mapc #'word32 row))
      (assert (= pos start))
      (copy-code-prefix obj start (body-code-bytes c) (pc c)))))

(defun pad-block (code layout id)
  ;; Bind the branch label and resume PC only after the final padding.
  (let ((request (gethash id layout)))
    (when request
      (destructuring-bind (origin boundary budget) request
        (let ((count (mod (- (+ origin (pc code))) boundary)))
          (when (<= count budget)
            (loop repeat count do (octets code #x90))))))))

(defvar *frameless-returns* t "Allow a verified register-only return before x64 frame setup.")
(defvar *reuse-entry-test* t "Reuse the entry comparison on the framed fixnum path.")
(defvar *defer-entry-literal* t "Materialize a dead comparison literal only on a tag miss.")

;; A tail call has two root maps: its own and that of its poll. Files
;; the second under a key that no operation uses.
(defun tail-poll-key (id) (- -1 id))

(defun record-core-map (c contract operands prior-maps op id return-roots)
  (let ((maps (body-code-calls c)) (point (core-safepoint contract operands)))
    (unless (eq point
                (unless (eq maps prior-maps)
                  (assert (eq (rest maps) prior-maps))
                  (if (logbitp 31 (first maps)) :poll :call)))
      (error "Wrong safepoint map for ~S at ~D" op id))
    (when (and return-roots point)
      (push (or (gethash id return-roots) (error "Missing roots at ~D" id))
            (body-code-site-masks c)))
    (after-call-p contract point)))

(defun bit-operation-code (op)
  (ecase op (:logand 7) (:logior 9) (:logxor 10)))

(defun emit-try-ash (c &optional (known 0) safe-left)
  ;; Tagged RAX shifted by tagged RCX. The Lisp fallback retains both
  ;; inputs, so the probe can use reserved scratch without saving roots.
  (let ((right (fresh-label)) (miss (fresh-label)) (done (fresh-label))
        (shift (when safe-left (fresh-label))))
    (flet ((jump (opcode label)
             (octets c opcode)
             (reference-short c label)))
      (unless (logbitp 0 known)
        (octets c #xa8 1)                       ; test al,1
        (jump #x75 miss))
      (unless (logbitp 1 known)
        (octets c #xf6 #xc1 1)                  ; test cl,1
        (jump #x75 miss))
      (octets c #x48 #xd1 #xf9)                 ; sar rcx,1
      (jump #x78 right)
      ;; A bounded dividend can have enough spare high bits to
      ;; bypass both the count limit and the overflow round trip.
      (when shift
        (assert (<= 1 safe-left 62))
        (octets c #x48 #x83 #xf9 safe-left)
        (jump #x76 shift))
      ;; CL shifts mask the count modulo 64. OF is undefined for
      ;; multi-bit shifts, so check by undoing the shift with SAR.
      (octets c #x48 #x83 #xf9 62)
      (jump #x77 miss)
      (octets c #x49 #x89 #xc3                  ; mov r11,rax
                #x49 #xd3 #xe3                  ; shl r11,cl
                #x49 #xd3 #xfb                  ; sar r11,cl
                #x49 #x39 #xc3)                 ; cmp r11,rax
      (jump #x75 miss)
      (when shift (mark-label c shift))
      (octets c #x48 #xd3 #xe0)                 ; shl rax,cl
      (jump #xeb done)
      (mark-label c right)
      (octets c #x48 #xf7 #xd9                  ; neg rcx after untagging
                #x48 #x83 #xf9 62)
      (jump #x77 miss)
      (octets c #x48 #xd3 #xf8                  ; sar rax,cl
                #x48 #x83 #xe0 #xfe)            ; clear tag bit
      (jump #xeb done)
      (mark-label c miss)
      (octets c #x49 #x8b #x47 +exec-nil+)
      (mark-label c done))))

;;; Fixnum division by a constant 2 <= D < 2^30 without a divide.
;;; The dividend is the tagged word N = 2x, so the high half of a
;;; product with N already carries one bit of the shift. Let L be the
;;; length of D, which is not a power of two in the multiply cases.
;;;
;;; TRUNCATE multiplies by M = floor(2^(62+L)/D)+1 < 2^63. For |x| <=
;;; 2^62 the excess is at most 2^-L < 1/D, so the arithmetic shift gives
;;; floor(x/D) for x >= 0 and ceil(x/D)-1 for x < 0.
;;;
;;; FLOOR maps a negative x to -1-x by XOR with its sign, divides, and
;;; maps back. The XOR also sets the tag bit, which adds 1/2 to the
;;; operand. The unsigned M = floor(2^(63+L)/D)+1 < 2^64 leaves an
;;; excess below 1/(2D), so the extra half cannot reach the next quotient.
(defun divide-multiplier (kind divisor)
  "Return the multiplier and the shift of the product's high word."
  (let ((length (integer-length divisor)))
    (ecase kind
      ((:truncate :rem) (values (1+ (floor (ash 1 (+ 62 length)) divisor)) (1- length)))
      ((:floor :mod) (values (1+ (floor (ash 1 (+ 63 length)) divisor)) length)))))

;;; Divisibility without a remainder (Hacker's Delight 10-17, theorem
;;; ZRS). X divides by D exactly when the tagged word N = 2x divides by
;;; 2D = ODD * 2^K, with K >= 1. Let INV be ODD's inverse modulo 2^64
;;; and A = floor((2^63-1)/ODD) with its low K bits cleared. Then
;;; ROTR(N*INV + A, K) <= 2A/2^K, unsigned, exactly for multiples of 2D.
;;; ODD = 1 breaks the bound, so D must not be a power of two.
(defun divisible-constants (divisor)
  "Return the inverse, the bias, the rotation and the bound for DIVISOR."
  (let* ((k (integer-length (logand divisor (- divisor))))
         (odd (ash divisor (- 1 k)))
         (inverse odd))
    (assert (> odd 1))
    ;; Each Newton step doubles the correct low bits: 3, 6, ..., 96.
    (dotimes (i 5) (setf inverse (ldb (byte 64 0) (* inverse (- 2 (* odd inverse))))))
    (let ((bias (logand (floor (1- (ash 1 63)) odd) (- (ash 1 k)))))
      (values inverse bias k (ash (* 2 bias) (- k))))))

(defun emit-divide-immediate (c kind divisor dst src &optional nonnegative)
  ;; Write only RAX, RCX, R11, the flags and DST. The product needs RDX,
  ;; so R11 holds it. SRC may be RDX and may equal DST, but cannot be
  ;; one of the scratch registers. SRC must hold a tagged fixnum.
  (assert (and (<= 2 divisor #x3fffffff) (not (member src '(0 1 11)))))
  (let* ((power (zerop (logand divisor (1- divisor))))
         (remainder (member kind '(:rem :mod)))
         (doubled (+ divisor divisor)))
    (when (and nonnegative (member kind '(:truncate :rem)))
      ;; Rounding modes agree. Only the unsigned product avoids the
      ;; sign correction.
      (setf kind (if remainder :mod :floor)))
    (labels ((rr (opcode to from)
               (octets-3 c (+ #x48 (if (> from 7) 4 0) (if (> to 7) 1 0))
                         opcode (+ #xc0 (* 8 (mod from 8)) (mod to 8))))
             (subtract-from-source ()
               ;; The remainder is N - RAX.
               (rr #x89 1 src) (rr #x29 1 0) (rr #x89 dst 1))
             (r11 (value)                         ; movabs r11, value
               (octets-2 c #x49 #xbb) (little c (ldb (byte 32 0) value) 4) (little c (ash value -32) 4)))
      (when (eq kind :divisible)
        ;; The tagged result is 0 for a multiple of DIVISOR, else 1.
        (assert (not power))
        (multiple-value-bind (inverse bias k bound) (divisible-constants divisor)
          (octets-2 c #x48 #xb8)                  ; movabs rax, inverse
          (little c (ldb (byte 32 0) inverse) 4)
          (little c (ash inverse -32) 4)
          (octets c (if (> src 7) #x49 #x48) #x0f #xaf (+ #xc0 (mod src 8))) ; imul rax, src
          (r11 bias)
          (octets c #x4c #x01 #xd8                ; add rax, r11
                  #x48 #xc1 #xc8 k)               ; ror rax, k
          (r11 bound)
          (octets c #x4c #x39 #xd8                ; cmp rax, r11
                  #x0f #x97 #xc0                  ; seta al
                  #x0f #xb6 #xc0                  ; movzx eax, al
                  #x01 #xc0)                      ; add eax, eax
          (rr #x89 dst 0))
        (return-from emit-divide-immediate))
      (if power
          (let ((bits (1- (integer-length divisor))))
            (cond
              ((member kind '(:floor :mod))
               (rr #x89 0 src)
               (if remainder
                   (progn (octets-2 c #x48 #x25) (little c (- doubled 2) 4)) ; and rax, mask
                   (octets c #x48 #xc1 #xf8 bits #x48 #x83 #xe0 #xfe))       ; sar rax / and rax,-2
               (rr #x89 dst 0))
              (t
               ;; Bias a negative dividend so that the shift rounds up.
               (rr #x89 0 src)
               (octets c #x48 #xc1 #xf8 63 #x48 #xc1 #xe8 (- 63 bits)) ; sar rax,63 / shr rax
               (rr #x01 0 src)
               (cond (remainder (octets-2 c #x48 #x25) (little c (- doubled) 4)
                                (subtract-from-source))
                     (t (octets c #x48 #xc1 #xf8 bits #x48 #x83 #xe0 #xfe)
                        (rr #x89 dst 0))))))
          (multiple-value-bind (multiplier shift) (divide-multiplier kind divisor)
            (let* ((unsigned (member kind '(:floor :mod)))
                   (flip (and unsigned (not nonnegative)))
                   (factor (if flip 1 src)))
              (flet ((sign ()                    ; rcx = N < 0 ? -1 : 0
                       (rr #x89 1 src) (octets-4 c #x48 #xc1 #xf9 63)))
                (when flip (sign) (rr #x31 1 src))
                (rr #x89 11 2)                   ; mov r11,rdx
                (octets-2 c #x48 #xb8)           ; movabs rax, multiplier
                (little c (ldb (byte 32 0) multiplier) 4)
                (little c (ash multiplier -32) 4)
                (octets-3 c (if (> factor 7) #x49 #x48) #xf7
                          (+ (if unsigned #xe0 #xe8) (mod factor 8))) ; mul / imul
                (rr #x89 0 2)                    ; mov rax,rdx
                (rr #x89 2 11)                   ; mov rdx,r11
                (octets-4 c #x48 #xc1 (if unsigned #xe8 #xf8) shift)
                (when (or flip (not unsigned))
                  (sign)
                  ;; Q ^ -1 undoes the map, Q - -1 rounds up toward zero.
                  (rr (if unsigned #x31 #x29) 0 1)))
              (cond (remainder
                     (octets-3 c #x48 #x69 #xc0) ; imul rax,rax,2D
                     (little c doubled 4)
                     (subtract-from-source))
                    (t (octets-4 c (if (> dst 7) #x4c #x48) #x8d ; lea dst,[rax+rax]
                                 (+ 4 (* 8 (mod dst 8))) 0)))))))))

;;; Compare a value with a short Latin-1 literal, given as octets.
(defconstant +inline-literal-limit+ 16)
(defconstant +inline-wide-limit+ 8)

(defun emit-literal-test (c octets src)
  ;; Leave tagged 1 in RAX when SRC is a simple string with these
  ;; characters, 0 when it is one with others, and 2 when the library
  ;; must decide. Write only RAX, RCX, R11 and the flags.
  (assert (and (not (member src '(0 1 11))) (<= (length octets) +inline-literal-limit+)))
  (let ((length (length octets)) (wide (fresh-label)) (equal (fresh-label))
        (differ (fresh-label)) (undecided (fresh-label)) (done (fresh-label)))
    (labels ((branch (cc label)
               (if cc (octets-2 c #x0f cc) (octets c #xe9))
               (reference c 0 label))
             (memory (rex opcode offset)
               ;; OPCODE rcx or eax or /7, [src - heap-tag + offset]
               (let ((rex (+ rex (if (> src 7) 1 0))))
                 (unless (eql rex #x40) (octets c rex)))
               (dolist (byte opcode) (octets c byte))
               (setf (aref (body-code-bytes c) (1- (pc c)))
                     (+ #x40 (car (last opcode)) (mod src 8)))
               (when (= (mod src 8) 4) (octets c #x24))
               (octets c (ldb (byte 8 0) (- offset +heap-tag+))))
             (value (bytes start width)
               (loop for i below width sum (ash (nth (+ start i) bytes) (* 8 i))))
             (compare (bytes)
               ;; Cover the payload with loads of one width. The last may
               ;; overlap the one before it. XOR leaves zero for a match.
               (let* ((size (length bytes))
                      (width (find size '(8 4 2 1) :test #'>=))
                      (starts (when width
                                (append (loop for i from 0 below (- size width) by width collect i)
                                        (list (- size width)))))
                      (first t))
                 (dolist (start starts)
                   (let ((bits (value bytes start width)) (offset (+ 16 start)))
                     (ecase width                             ; load into rcx
                       (8 (memory #x48 '(#x8b 8) offset))
                       (4 (memory #x40 '(#x8b 8) offset))
                       (2 (memory #x40 '(#x0f #xb7 8) offset))
                       (1 (memory #x40 '(#x0f #xb6 8) offset)))
                     (cond ((= width 8)
                            (octets-2 c #x49 #xbb)            ; movabs r11
                            (little c (ldb (byte 32 0) bits) 4) (little c (ash bits -32) 4)
                            (octets-3 c #x4c #x31 #xd9))      ; xor rcx,r11
                           (t (octets-2 c #x81 #xf1) (little c bits 4)))) ; xor ecx,imm32
                   (if first
                       (octets-3 c #x48 #x89 #xc8)            ; mov rax,rcx
                       (octets-3 c #x48 #x09 #xc8))           ; or rax,rcx
                   (setf first nil))
                 (when starts
                   (octets-3 c #x48 #x85 #xc0)                ; test rax,rax
                   (branch #x85 differ)))))
      ;; Any simple string of another length differs.
      (octets c (if (> src 7) #x45 #x44) #x8d (+ #x58 (mod src 8))) ; lea r11d,[src-tag]
      (when (= (mod src 8) 4) (octets c #x24))
      (octets c (- 256 +heap-tag+) #x41 #xf6 #xc3 +tag-mask+)       ; test r11b,mask
      (branch #x85 undecided)
      (memory #x40 '(#x8b 0) 0)                               ; mov eax,[layout]
      (octets c #x8d #x48 (ldb (byte 8 0) (- +string-layout+))) ; lea ecx,[rax-layout]
      (octets-3 c #x83 #xf9 (- +bmp-string-layout+ +string-layout+))
      (branch #x87 undecided)
      (memory #x48 '(#x83 #x38) 8) (octets c (* 2 length))    ; cmp qword [length],2n
      (branch #x85 differ)
      (when (plusp length)
        (octets-3 c #x83 #xf8 +latin1-string-layout+)
        (branch #x85 wide)
        (compare octets)
        (branch nil equal)
        (mark-label c wide)
        (octets-3 c #x83 #xf8 +string-layout+)
        (branch #x85 undecided)
        (if (<= length +inline-wide-limit+)
            (compare (loop for octet in octets append (list octet 0 0 0)))
            (branch nil undecided)))
      (mark-label c equal)
      (octets c #xb8) (little c 2 4)
      (branch nil done)
      (mark-label c differ)
      (octets-2 c #x31 #xc0)
      (branch nil done)
      (mark-label c undecided)
      (octets c #xb8) (little c 4 4)
      (mark-label c done))))

;;; Fixnum division by a positive fixnum in a register. Dividing two
;;; tagged words gives an untagged quotient and a tagged remainder. A
;;; positive divisor cannot overflow the machine quotient.
(defun emit-fixnum-divide (c kind)
  ;; The dividend is in RAX and the divisor in RCX. Leave the tagged
  ;; result in RAX. Write only RAX, RCX, R11 and the flags.
  (let ((wide (fresh-label)) (done (fresh-label)))
    (octets c #x49 #x89 #xc3 #x49 #x09 #xcb #x49 #xc1 #xeb 32 ; mov r11,rax / or r11,rcx / shr r11,32
              #x49 #x89 #xd3)                                 ; mov r11,rdx keeps RDX and the flags
    (octets c #x75) (reference-short c wide)                  ; jnz
    ;; Two words below 2^32 take the shorter unsigned divide, which is
    ;; several times faster on many processors.
    (octets c #x31 #xd2 #xf7 #xf1)                            ; xor edx,edx / div ecx
    (octets c #xeb) (reference-short c done)
    (mark-label c wide)
    (octets c #x48 #x99 #x48 #xf7 #xf9)                       ; cqo / idiv rcx
    (ecase kind
      ((:truncate :rem))
      ;; A negative remainder means that rounding down needs one more.
      (:floor (octets c #x48 #xc1 #xfa 63 #x48 #x01 #xd0))    ; sar rdx,63 / add rax,rdx
      (:mod (octets c #x48 #x89 #xd0 #x48 #xc1 #xf8 63        ; mov rax,rdx / sar rax,63
                      #x48 #x21 #xc8 #x48 #x01 #xc2)))        ; and rax,rcx / add rdx,rax
    (mark-label c done)
    (if (member kind '(:truncate :floor))
        (octets-3 c #x48 #x01 #xc0)                           ; add rax,rax
        (octets-3 c #x48 #x89 #xd0))                          ; mov rax,rdx
    (octets-3 c #x4c #x89 #xda)))                             ; mov rdx,r11

;;; LOGCOUNT and INTEGER-LENGTH of the tagged fixnum N = 2x. Both are
;;; defined on Y = x for x >= 0 and Y = -1-x otherwise, and N XOR its
;;; sign is 2Y or 2Y+1.
(defun emit-bit-measure (c kind src &optional nonnegative)
  ;; Leave the tagged result in RAX. Write only RAX, RCX, R11 and the
  ;; flags. SRC must hold a tagged fixnum outside those registers.
  (assert (not (member src '(0 1 11))))
  (flet ((copy (to)
           (octets-3 c (if (> src 7) #x4c #x48) #x89 (+ #xc0 (* 8 (mod src 8)) to)))
         (mask (half)                         ; movabs r11, half:half
           (octets-2 c #x49 #xbb) (little c half 4) (little c half 4)))
    (copy 0)
    (unless nonnegative
      (copy 1)
      (octets c #x48 #xc1 #xf9 63 #x48 #x31 #xc8)) ; sar rcx,63 / xor rax,rcx
    (ecase kind
      (:integer-length
       ;; With the low bit set, the index of the top bit is the length
       ;; of Y, including zero.
       (octets c #x48 #x83 #xc8 1 #x48 #x0f #xbd #xc0)) ; or rax,1 / bsr rax,rax
      (:logcount
       ;; Add neighbouring fields in parallel. POPCNT is not part of the
       ;; x86-64 baseline and a saved image can move to another machine.
       (octets c #x48 #xd1 #xe8 #x48 #x89 #xc1 #x48 #xd1 #xe9) ; shr rax,1 / mov rcx,rax / shr rcx,1
       (mask #x55555555)
       (octets c #x4c #x21 #xd9 #x48 #x29 #xc8 #x48 #x89 #xc1) ; and rcx,r11 / sub rax,rcx / mov rcx,rax
       (mask #x33333333)
       (octets c #x48 #xc1 #xe8 2 #x4c #x21 #xd9 #x4c #x21 #xd8 ; shr rax,2 / and rcx,r11 / and rax,r11
                 #x48 #x01 #xc8 #x48 #x89 #xc1                  ; add rax,rcx / mov rcx,rax
                 #x48 #xc1 #xe9 4 #x48 #x01 #xc8)               ; shr rcx,4 / add rax,rcx
       (mask #x0f0f0f0f)
       (octets c #x4c #x21 #xd8)                                ; and rax,r11
       (mask #x01010101)
       (octets c #x49 #x0f #xaf #xc3 #x48 #xc1 #xe8 56)))       ; imul rax,r11 / shr rax,56
    (octets-3 c #x48 #x01 #xc0)))                               ; add rax,rax

(defun emit-integer-bits (c op operands transfer bad-number load-home store-home branch)
  (ecase op
    (:ash-right
     (destructuring-bind (dst value count) operands
       (let ((slow (gensym)) (done (gensym)))
         (funcall load-home 0 value)
         (funcall load-home 1 count)
         (octets c #xf6 #xc1 +fixnum-mask+)
         (funcall branch #x85 bad-number)
         ;; A bignum dividend, or a negative or oversized count
         ;; that SAR would mask, takes the exact helper.
         (octets c #xa8 +fixnum-mask+)
         (funcall branch #x85 slow)
         (octets c #x48 #x83 #xf9 124)
         (funcall branch #x87 slow)
         ;; Shift the tagged dividend and clear the discarded bit.
         (octets c #x48 #xd1 #xe9 #x48 #xd3 #xf8 #x48 #x83 #xe0 #xfe)
         (funcall branch nil done)
         (mark-label c slow)
         (emit-integer-helper c 8 value count load-home branch transfer)
         (mark-label c done)
         (funcall store-home dst 0))))
    ((:logand :logior :logxor)
     (destructuring-bind (dst a b &optional slot) operands
       (let ((slow (gensym)) (done (gensym)))
         (funcall load-home 0 a)
         (funcall load-home 2 b)
         (if (eq op :logior)
             (progn
               ;; The low bit of the result checks both operands. The
               ;; slow path reloads their original values from homes.
               (octets c #x48 #x09 #xd0 #xa8 +fixnum-mask+)
               (funcall branch #x85 slow))
             (progn
               (octets c #x89 #xc1 #x09 #xd1 #xf6 #xc1 +fixnum-mask+)
               (funcall branch #x85 slow)
               (octets c #x48 (if (eq op :logxor) #x31 #x21) #xd0)))
         (funcall branch nil done)
         (mark-label c slow)
         (emit-integer-helper c (bit-operation-code op) a b load-home branch
                              (numeric-miss c transfer slot a b +exec-type-error+))
         (mark-label c done)
         (funcall store-home dst 0))))))

(defun emit-list-access (c op operands bad-list bad-arity branch load-home store-home)
  (ecase op
    (:cons-ref
     ;; Only materialize a derived address inside the final load.
     ;; The byte offset is a tagged fixnum, either 0 or 8.
     (destructuring-bind (dst owner offset) operands
       (funcall load-home 0 owner)
       (octets c #x8d #x50 (- 256 +list-tag+) #xf6 #xc2 +tag-mask+)
       (funcall branch #x85 bad-list)
       (funcall load-home 2 offset)
       (octets c #x48 #xf7 #xc2)
       (little c (lognot (* 2 +cdr-offset+)) 4)
       (funcall branch #x85 bad-list)
       (octets c #x48 #xd1 #xea #x48 #x8b #x44 #x10 (ldb (byte 8 0) (- +list-tag+)))
       (funcall store-home dst 0)))
    (:check-end
     (destructuring-bind (src) operands
       (funcall load-home 0 src)
       (octets-4 c #x49 #x3b #x47 +exec-nil+)
       (funcall branch #x85 bad-arity)))
    ((:car :cdr :require-cons)
     (destructuring-bind (dst src &optional failure) (if (eq op :require-cons) (cons nil operands) operands)
       (funcall load-home 0 src)
       (octets c #x8d #x50 (- 256 +list-tag+) #xf6 #xc2 +tag-mask+)
       (funcall branch #x85 (unary-failure-label c 0 failure bad-list))
       (cond ((eq op :require-cons)
              (octets-4 c #x49 #x3b #x47 +exec-nil+)
              (funcall branch #x84 bad-arity))
             (t
              (octets c #x48 #x8b #x40
                    (ldb (byte 8 0) (- (if (eq op :car) +car-offset+ +cdr-offset+)
                                       +list-tag+)))
              (funcall store-home dst 0)))))))

(defun emit-heap-cons (c id operands exhausted branch poll load-home store-home)
  (destructuring-bind (dst car cdr) operands
    ;; Bump a 16-byte cons span. The cursor and limit are aligned.
    (octets-4 c #x49 #x8b #x47 +exec-cons-next+)
    (octets-4 c #x49 #x3b #x47 +exec-cons-end+)
    (let ((ready (fresh-label)))
      (funcall branch #x85 ready)
      (funcall poll exhausted id)
      ;; Reload the new semispace and all operands after collection.
      (octets-4 c #x49 #x8b #x47 +exec-cons-next+)
      (octets-4 c #x49 #x3b #x47 +exec-cons-end+)
      (funcall branch #x84 exhausted)
      (mark-label c ready))
    (funcall load-home 2 car)
    (octets-3 c #x48 #x89 #x10)
    (funcall load-home 2 cdr)
    (octets-4 c #x48 #x89 #x50 +cdr-offset+)
    (octets-5 c #x49 #x83 #x47 +exec-cons-next+ +alignment+)
    (octets-4 c #x48 #x83 #xc0 +list-tag+)
    (funcall store-home dst 0)))

(defconstant +stack-rest-limit+ 12)

(defun emit-rest-cons (c id operands exhausted branch poll load store homes maximum)
  ;; The packet contains exactly max(0, argc - maximum) rest arguments.
  ;; Decide from the immutable raw count, so the entire spine uses one
  ;; storage class. The first cell is the lowest addressed pair.
  (destructuring-bind (dst item tail) operands
    (let ((heap (fresh-label)) (ready (fresh-label)) (done (fresh-label)))
      (octets c #x48 #x81 #x3c #x24)
      (little c (+ maximum +stack-rest-limit+) 4)
      (funcall branch #x87 heap)
      (funcall load 2 tail)
      (octets c #x48 #x8d #x42 +alignment+) ; lea rax,[rdx+16]
      (octets c #x49 #x3b #x57 +exec-nil+)
      (funcall branch #x85 ready)
      (octets c #x48 #x8d #x85)
      (little c (- +list-tag+ (* homes +word+)) 4)
      (mark-label c ready)
      (octets c #x48 #x89 #x50 (- +cdr-offset+ +list-tag+))
      (funcall load 2 item)
      (octets c #x48 #x89 #x50 (- 256 +list-tag+))
      (funcall store dst 0)
      (funcall branch nil done)
      (mark-label c heap)
      (emit-heap-cons c id operands exhausted branch poll load store)
      (mark-label c done))))

(defun emit-borrowed-buffer (c shape)
  ;; As in the heap constructors, simple mutable strings have 32-bit
  ;; lanes. Round physical storage up to a pair of words. The checked
  ;; reader cannot poll, so raw payload words never enter a root map.
  (destructuring-bind (mode n value) shape
    (let* ((lanes (ecase mode (:string 2) (:octets 8) (:u16s 4) (:bits 64)))
           (layout (ecase mode (:string +string-layout+) (:octets +octet-vector-layout+) (:u16s +u16-vector-layout+)
                               (:bits +bit-vector-layout+)))
           (words (ceiling n lanes)))
      (octets c #x48 #xb8)
      (ecase mode
        (:string (little c value 4) (little c value 4))
        (:octets (dotimes (i 8) (octets c value)))
        (:u16s (dotimes (i 4) (little c value 2)))
        (:bits (little c (- value) 8)))
      (dotimes (i (+ words (mod words 2))) (octets c #x50))
      (octets c #x57 #x48 #xb8) ; tagged length in RDI
      (little c (logior layout (ash (+ words 2) +size-shift+)) 8)
      (octets c #x50 #x48 #x8d #x7c #x24 +heap-tag+))))

(defun emit-borrowed-argument (c kind width args homes)
  ;; The checked reader cannot mutate or retain its argument. RSP is
  ;; restored by the mapped call. Keep 16-byte alignment for odd lengths.
  (ecase (cond ((atom kind) kind) ((member (first kind) '(:instance :capture :rooted-cons)) (first kind)) (t :packed))
    (:packed (emit-borrowed-buffer c kind))
    (:capture
     ;; RDI is the captured value and RSI is NIL. Two mapped pairs
     ;; hold the cell and environment at the bottom of the fixed frame.
     (assert (= width 2))
     (octets c #x48 #x89 #x3c #x24 #x48 #x89 #x74 #x24 8
             #x48 #x8d #x44 #x24 +list-tag+ #x48 #x89 #x44 #x24 16
             #x48 #x89 #x74 #x24 24 #x48 #x8d #x54 #x24 (+ 16 +list-tag+))
     ;; Copy the pinned body's entry and version into a temporary
     ;; callable. Only the proved immediate invoker receives this address.
     (emit-home-operand c #x8b 0 (third kind) homes)
     (octets c #x6a 0 #x50 #xff #x70 (- +callable-version-offset+ +callable-tag+)
             #x52 #xff #x70 (- +entry-offset+ +callable-tag+) #x48 #xb8)
     (little c (logior +callable-layout+ (ash 5 +size-shift+)) 8)
     (octets c #x50 #x48 #x8d #x7c #x24 +callable-tag+))
    (:rooted-cons
     ;; RSP is the aligned bottom of the fixed frame. The walker updates
     ;; the fields in place even while the callee holds the tagged address.
     (when (third kind)
       ;; The guard staged the fields. Only replace borrowed positions.
       (assert (= width (second kind) (length (third kind))))
       (loop for input in (third kind) for reg across args when (eq input :pair) do
         (octets c (if (< reg 8) #x48 #x4c) #x8d (+ #x44 (* 8 (mod reg 8))) #x24 +list-tag+))
       (octets c #xb9 width 0 0 0)
       (return-from emit-borrowed-argument nil))
     (assert (= 2 width))
     (octets c #x48 #x89 #x3c #x24 #x48 #x89 #x74 #x24 8)
     (octets c #x48 #x8d #x7c #x24 +list-tag+)
     ;; Copy the same tagged address from RDI to every other argument.
     (let ((count (second kind)))
       (assert (<= 1 count (length args)))
       (loop for i from 1 below count for reg = (aref args i) do
         (octets c (if (< reg 8) #x48 #x49) #x89 (+ #xf8 (mod reg 8))))
       (octets c #xb9 count 0 0 0)
       (return-from emit-borrowed-argument nil)))
    (:cons
     (assert (= 2 width))
     (octets c #x56 #x57 #x48 #x8d #x7c #x24 +list-tag+))
    ((:vector-call :instance)
     (assert (<= 1 width (length args)))
     (let* ((instance (consp kind)) (words (+ width (if instance 1 2)))
            (layout (if instance (second kind) +simple-vector-layout+)))
       (when (oddp words) (octets c #x6a 0))
       (loop for i downfrom (1- width) to 0 for reg = (aref args i) do
         (when (>= reg 8) (octets c #x41))
         (octets c (+ #x50 (logand 7 reg))))
       (unless instance (octets c #x6a (* 2 width)))
       (octets c #x48 #xb8)
       (little c (logior layout (ash words +size-shift+)) 8)
       (octets c #x50 #x48 #x8d #x7c #x24 (if instance +instance-tag+ +heap-tag+)))))
  (octets c #xb9 1 0 0 0))

(defun emit-x64-checkpoint (c op id operands transfer branch resume)
  ;; A probe can request an in-frame transition at a canonical
  ;; loop header or just after packet publication. No active
  ;; scratch values or register-only roots may cross this call.
  (let ((phase (if (eq op :osr-header) :before (first operands))))
    (when (eq op :osr-header)
      (mark-label c (first operands))
      (funcall resume id 3))
    (let ((done (fresh-label)) (return (fresh-label)))
      (octets c #x49 #x8b #x87) (little c +exec-checkpoint+ 4)
      (octets c #x48 #x85 #xc0)
      (funcall branch #x84 done)
      (octets c #x4c #x89 #xff #x48 #x89 #xee #x48 #x8d #x15)
      (reference c (ecase phase (:before 7) (:after-call 8)) return)
      (octets-2 c #xff #xd0)
      (mark-label c return)
      (push (logior #x80000000 (pc c)) (body-code-calls c))
      (octets c #x48 #x83 #xf8 1)
      (funcall branch #x84 transfer)
      (funcall branch #x82 done)
      (octets c #xff #xe0)
      (mark-label c done)
      (when (eq op :osr-header)
        (octets c #x41 #xbb) (little c (second operands) 4)
        (when (third operands) (mark-label c (third operands)))))))

(defun t1-test-uses (operations homes)
  ;; A label can bypass a definition. Reject a home if it is ever
  ;; read before being written in the current region. Otherwise each
  ;; write starts a distinct lifetime, even if T1 reused the slot.
  (let ((defs (make-array homes :initial-element nil))
        (blocks (make-array homes :initial-element nil))
        (shared (make-array homes :initial-element nil))
        (uses (make-hash-table))
        (block 0))
    (dolist (inst operations)
      (when (eq :label (second inst)) (incf block))
      (multiple-value-bind (reads dst outputs)
          (decode-operands (core-contract (second inst)) (cddr inst) homes)
        (dolist (h reads)
          (if (eql (aref blocks h) block)
              (incf (gethash (aref defs h) uses 0))
              (setf (aref shared h) t)))
        (when dst (setf (aref blocks dst) block (aref defs dst) (first inst)))
        (dolist (h outputs)
          (setf (aref blocks h) block (aref defs h) (first inst)))))
    (values uses shared)))

(defun t1-type-branches (operations homes)
  ;; Core emits NIL separately. An adjacent :SYMBOL supplies a non-NIL
  ;; true result. A language frontend has no symbol pool and supplies
  ;; its truth as a :LITERAL. Neither temporary may be observed after
  ;; the branch.
  (let (pairs uses shared)
    (loop for (truth test branch) on operations
          when (and (member (second truth) '(:symbol :literal))
                    (member (second test) '(:tag-test :fixnum-test))
                    (eq (second branch) :branch-nil)
                    (eql (third truth) (fifth test))
                    (eql (third test) (third branch))) do
      (unless uses
        (multiple-value-bind (counts escaped) (t1-test-uses operations homes)
          (setf uses counts shared escaped)))
      (when (and (not (aref shared (third truth))) (not (aref shared (third test)))
                 (eql (gethash (first truth) uses) 1) (eql (gethash (first test) uses) 1))
        (unless pairs (setf pairs (make-hash-table)))
        ;; A frontend's truth literal is still loaded, so the body links
        ;; it. The T2 body that replaces this one loads it too, and its
        ;; literals are matched to the ones this body linked: a promotion
        ;; whose literal T1 never linked is refused.
        (when (eq (second truth) :symbol)
          (setf (gethash (first truth) pairs) :skip-truth))
        (setf (gethash (first test) pairs) :direct-test
              (gethash (first branch) pairs) :resume-test)))
    pairs))

;;; A frame with dynamic obligations: a landing for a nonlocal exit, or
;;; a special binding that a transfer must undo. Only such a frame pays
;;; for dispatch on transfer. Every port uses this one predicate.
(defun dynamic-frame-p (operations landings)
  (or landings
      (find-if (lambda (op)
                 (member op '(:bind-special :bind-symbol :bind-symbols :bind-current
                              :bind-lists :bind-progv)))
               operations :key #'second)))

(defun emit-baseline (definition revision arity homes operations
                      &optional minimum rest-p selected encoder layout shuffle leaves early-return
                        self-dispatch return-roots result-registers borrow-aggregate stack-rest-site recovery outline-polls inverted-tests
                        (forward-joins (not (or shuffle selected))) wide-named-loads reader-guard
                        unused-store-results packed-loop-encoder tail-calls)
  "Return an installable object. Each operation starts with its stable ID."
  (when *baseline-emitter*
    (return-from emit-baseline
      (funcall *baseline-emitter* definition revision arity homes operations
               minimum rest-p selected encoder layout shuffle leaves)))
  (check-type definition (integer 1 #xffffffff))
  (check-type revision (integer 1 #xffffffff))
  (assert (<= 0 arity +home-limit+))
  (assert (<= arity homes +home-limit+))
  (when stack-rest-site
    (assert (and minimum rest-p (not return-roots)))
    (let ((total (+ homes (mod homes 2) (* 2 +stack-rest-limit+))))
      (if (<= total +home-limit+) (setf homes total) (setf stack-rest-site nil))))
  (let* ((c (make-body-code :runtime-ok (not (or return-roots shuffle))))
         (frame (entry-frame-size homes minimum))
         (environment (environment-home operations arity))
         (exact-rest nil) (return-labels nil)
         (keys (and rest-p minimum (<= arity 128) (keyword-drain-sites operations)))
         ;; Only the canonical emitter can skip the loop outright. An
         ;; assigned body still executes its normal edge and reload moves.
         (keys-done (and keys (not shuffle) (not selected) (fresh-label)))
         (drain (or keys (and rest-p minimum (<= arity 128) (rest-drain-sites operations))))
         (bad-arity (fresh-label)) (transfer (fresh-label)) (symbol-calls nil)
         (bad-list (fresh-label)) (exhausted (fresh-label)) (bad-number (fresh-label))
         (cold-arithmetic nil)
         (rax-home nil) (rax-end nil)
         (direct-tests (and (not (or shuffle selected recovery inverted-tests layout))
                            (not (eq t *profile-t1*))
                            (t1-type-branches operations homes)))
         (cold-tests nil)
         (landings nil) (cold-polls nil) (seen (make-hash-table)) (fast-headers nil) (register-bind nil)
         (value-list-ends (make-hash-table))
         (spread-sites (spread-call-sites operations))
         (spread-entries (let ((table (make-hash-table)))
                           (maphash (lambda (id site)
                                      (declare (ignore id))
                                      (setf (gethash (second site) table) (third site)))
                                    spread-sites)
                           table)))
    (labels ((emit (&rest bytes)
               (declare (dynamic-extent bytes))
               (append-octets c bytes))
             (wide-home (opcode reg home)
               ;; INVOKE guards, relocations and after-call resumes.
               (emit-home-operand c opcode reg home homes t))
             (move-home (opcode reg home)
               (emit-home-operand c opcode reg home homes))
             (load-home (reg home)
               (if (and (eql home rax-home) (= (pc c) rax-end))
                   (unless (zerop reg)
                     (octets-3 c (if (< reg 8) #x48 #x49) #x89 (+ #xc0 (logand reg 7))))
                   (move-home #x8b reg home)))
             (store-home (home reg) (move-home #x89 reg home))
             (branch (condition target)
               (if condition (octets-2 c #x0f condition) (emit #xe9))
               (reference c 0 target))
             (symbol-binding (bad-call unbound-call)
               (emit #x83 #x78 (ldb (byte 8 0) (- +heap-tag+)) +symbol-layout+)
               (branch #x85 bad-call)
               (emit #x48 #x8b #x40 (- +symbol-link-offset+ +heap-tag+) #x48 #x85 #xc0)
               (branch #x84 unbound-call)
               (emit #x48 #x8b #x00 #x48 #x85 #xc0)
               (branch #x84 unbound-call))
             (empty-rest-branch (condition target)
               ;; The untagged incoming count at the frame bottom is
               ;; immutable even after the argument homes are reused.
               (octets c #x48 #x83 #x3c #x24 (1- arity))
               (branch condition target))
             (invoke (target cleanup &optional tail site)
               ;; R11 is scratch even with all six argument registers live.
               ;; INVOKE-GUARD validates this load at a fixed offset.
               (wide-home #x8b 0 target)
               (let ((miss (fresh-label)) (entry (fresh-label)))
                 (check-rax-tag c +callable-tag+ miss +invoke-guard+)
                 (push (cons miss entry) symbol-calls)
                 (mark-label c entry)
                 ;; The symbol resolver also rejoins here with a callable.
                 ;; Only the pinned body's numeric version enters the sample.
                 (when site (emit-profile c +profile-invoke+ site))
                 (when tail (emit-tail-invoke c minimum))
                 (unless (and tail (not minimum))
                   (emit-callable-dispatch c transfer cleanup))))
             (equality-branch (target id)
               (let ((step (and inverted-tests (gethash id inverted-tests))))
                 (if step (emit-loop-backedge c #x85 step) (decision #x84 target id))))
             (decision (cc target id)
               (if (eq t *profile-t1*)
                   (let ((counter (and *profile-trip-tests* (gethash id *profile-trip-tests*))))
                     ;; Encode false/true as nonzero histogram keys 1/2 in R12.
                     (emit #x41 #x0f (+ cc 16) #xc4 #x45 #x0f #xb6 #xe4 #x41 #xff #xc4)
                     (emit-profile c +profile-branch+ id)
                     (emit #x41 #x83 #xfc 2)
                     (if counter
                         (let ((body (unless (and (consp counter) (eq (third counter) :next))
                                       (fresh-label))))
                           ;; Inclusive loops branch to the body. Preserve
                           ;; the branch profile and sample only exhaustion.
                           (if body (branch #x85 body) (branch #x84 target))
                           ;; A generic real comparison may leave a tagged
                           ;; ordering in RAX. Read the actual tested value.
                           (when (consp counter) (load-home 0 (car counter)))
                           (emit-profile c +profile-trips+ id (and (consp counter) (second counter)))
                           (when body
                             (branch nil target)
                             (mark-label c body)))
                         (branch #x84 target)))
                   (branch cc target)))
             (resume (id phase)
               (push (list id phase (pc c)) (body-code-resumes c)))
             (request-test ()
               (octets-3 c #x41 #x80 #xbf)
               (little c +exec-poll-requested+ 4)
               (little c 0 1))
             (poll (disabled id &optional restored requested-only)
               ;; Inline allocation also tests whether a callback is armed.
               (if requested-only (request-test)
                   (octets-5 c #x49 #x83 #x7f +exec-poll+ 0))
               (branch #x84 disabled)
               (service-poll id restored))
             (request-poll (id &optional (outline outline-polls))
               (let ((resume (fresh-label)))
                 ;; Keep the Before PC on the request test. A site with
                 ;; pre-poll shuffles keeps its original inline sequence.
                 (if (and outline (= (pc c) (third (first (body-code-resumes c)))))
                     (let ((slow (fresh-label)))
                       (request-test)
                       (branch #x85 slow)
                       (push (list id slow resume) cold-polls))
                     (poll resume id nil t))
                 (mark-label c resume)))
             (service-poll (id restored)
               (let ((return (fresh-label)))
                 (octets-4 c #x49 #x8b #x47 +exec-poll+)
                 (when (and shuffle (not restored)) (funcall shuffle :save-poll id c #'load-home #'store-home))
                 (octets-3 c #x4c #x89 #xff) ; exec
                 (octets-3 c #x48 #x89 #xee) ; FP
                 (octets-3 c #x48 #x8d #x15) ; exact return PC
                 (reference c 3 return)
                 (octets-2 c #xff #xd0)
                 (mark-label c return)
                 (push (logior #x80000000 (pc c)) (body-code-calls c))
                 (octets-2 c #x85 #xc0)
                 (branch #x85 transfer)
                 ;; A slow allocation resumes before the bump. All tagged
                 ;; inputs are still in their collector-updated homes.
                 (resume id 2)
                 (when (and shuffle (not restored)) (funcall shuffle :after-poll id c #'load-home #'store-home))))
             (helper (offset) (emit-helper c offset))
             (combine-consumer (combine)
               ;; The op that takes COMBINE's results: an adjacent
               ;; BIND-VALUES, or the RETURN-SAVED it falls through to.
               (let ((after (cdr (member combine operations :key #'first))))
                 (if (eq (second (first after)) :bind-values)
                     (values (first (first after)) :bind)
                     (let ((ret (tail-return-id after operations)))
                       (and ret (values ret :return))))))
             (tail-results (combine)
               ;; :RECOVER or :REGISTERS when the results of COMBINE, a
               ;; named call, may stay in registers for their consumer.
               (let ((consumer (and *tail-combine* (combine-consumer combine))))
                 (when consumer
                   (cond (shuffle
                          (and (funcall shuffle :tail-results combine c #'load-home #'store-home
                                        consumer)
                               :registers))
                         ((not selected) :recover)))))
             (control (action &optional key landing (index 0) (literal 0))
               (emit-control-call c action (if landing (length (push landing landings)) index)
                                  (cond (key (lambda () (load-home 8 key)))
                                        ((plusp literal)
                                         (lambda () (emit #x41 #xb8) (little c literal 4))))))
             (capture () (emit-capture c))
             (prepare (tail)
               (emit #xbe)
               (little c tail 4)
               (helper +exec-prepare+)
               (octets-2 c #x85 #xc0)
               (branch #x85 exhausted))
             (epilogue (flag)
               (emit flag #x48 #x8d #x65 0 #x5d #xc3)))
      (let ((args (vector +x64-args-0+ +x64-args-1+ +x64-args-2+
                          +x64-args-3+ +x64-args-4+ +x64-args-5+))
            ;; A NIL prefix size requests the ordinary framed entry.
            (prefix (and (car early-return) *frameless-returns* (not minimum) (<= 1 arity 6)))
            (entry-test nil) (deferred-literal nil) (previous-symbol nil))
        (when prefix
          ;; All three short branches land on the unchanged prologue.
          ;; There are no fixups, safepoints or stack writes in this span.
          (let ((end (+ (pc c) (car early-return))))
            (flet ((miss (cc ignored)
                     (declare (ignore ignored))
                     (emit (- cc 16) (- end (pc c) 2))))
              (emit-arity-check c arity)
              (miss #x85 nil)
              (let ((proof (funcall (cdr early-return) c args #'miss
                                    (lambda (flag) (emit flag #xc3)))))
                (when *reuse-entry-test*
                  (setf entry-test (car proof)
                        deferred-literal (and *defer-entry-literal* (cdr proof)))))
              (assert (= end (pc c))))))
        (emit #x55 #x48 #x89 #xe5)
        (emit-frame-reservation c frame)
        (when (and drain (not keys) (or (not *profile-t1*) *inline-heap-rest*)
                   (not environment) (<= arity 7))
          (setf exact-rest (rest-entry-plan operations minimum (1- arity) drain
                                            stack-rest-site shuffle c #'load-home #'store-home)))
        (if minimum
            (emit-ranged-entry c minimum (1- arity) homes args #'store-home (entry-arity-label c) rest-p transfer environment
                               (when drain (fresh-label)) exact-rest return-roots
                               (and return-roots (not *profile-t1*) (not rest-p)
                                    (<= arity 7) (funcall shuffle :ranged-register-entry nil c nil nil))
                               (and shuffle rest-p (zerop minimum) (not environment) operations))
            (progn
              (emit-arity-check c arity)
              (if *covered-miss-label*
                  ;; The count matches: the framed operation can only miss.
                  ;; Otherwise fall through into the arity stub.
                  (progn (octets c #x74)
                         (reference-short c *covered-miss-label*)
                         (entry-arity-label c)
                         (setf (body-code-covered-fallthrough c) (pc c)))
                  (branch #x85 (entry-arity-label c)))
              (when (and early-return (not prefix))
                (funcall (cdr early-return) c args #'branch #'epilogue))
              (spill-environment c environment #'store-home)
              (unless (and return-roots shuffle (funcall shuffle :register-entry nil c nil nil))
                (dotimes (i (min 6 arity)) (store-home i (aref args i))))
              (emit-incoming c arity #'store-home)
              (when (and (not return-roots) (< arity homes))
                (emit #x31 #xc0)
                (clear-local-homes c (if environment (1+ arity) arity) homes #'store-home nil))))
        (when *profile-t1*
          (emit-profile c +profile-entry+ 0)
          ;; Arguments and the ranged count are saved by now. Sampled
          ;; generic dispatchers also save any rest arguments. Every 16K
          ;; calls let the owner exchange a job without walking the stack.
          ;; R11 points at the counter. Mark it odd to distinguish it from
          ;; an aligned frame pointer at a collecting checkpoint.
          (unless (or selected shuffle (and rest-p (not (sampled-dispatcher-p operations))))
            (let ((done (fresh-label)))
              (emit #xf7 #xc3) (little c #x3fff 4)
              (x64 c (:jcc8 :not-equal done)
                     (:mov :rax (:disp32 :r15 +exec-checkpoint+))
                     (:test :rax :rax)
                     (:jcc8 :equal done)
                     (:mov :rdi :r15)
                     (:lea :rsi (:disp8 :r11 1)))
              (emit #xba) (little c definition 4)
              (x64 c (:call :rax))
              (mark-label c done))))
        (when shuffle (funcall shuffle :entry nil c #'load-home #'store-home))
        (loop for ((id op . operands) . remaining) on operations
              for contract = (core-contract op)
              for replacement = (and selected (gethash id selected))
              for direct = (and direct-tests (gethash id direct-tests))
              for prior-maps = (body-code-calls c)
              for forward = nil for tail-invoke = nil for early-guard = nil
              for tail-call = (and tail-calls (eq op :forward-call) (member id tail-calls))
              ;; T1 replaces this frame for a listed indirect call whose
              ;; results all return through an adjacent RETURN-SAVED.
              ;; T2 takes this path only with sparse root maps. With
              ;; dense ones its forwarding mode already finds the jump.
              for tail-jump = (and tail-calls (eq op :save-invoke) (member id tail-calls)
                                   (not minimum)
                                   (if shuffle return-roots (not selected))
                                   (eq (second (car remaining)) :return-saved)) do
          (check-type id (unsigned-byte 32))
          (assert (not (gethash id seen)))
          (setf (gethash id seen) t)
          ;; Rotation moves the header after the body. Padding before
          ;; that poll would execute on every iteration.
          (when (and layout (eq op :label)
                     (not (and inverted-tests (eq (gethash id inverted-tests) :fallthrough))))
            (pad-block c layout id))
          (when (and (eq op :osr-header) (third operands))
            (push (cons (first operands) (third operands)) fast-headers)
            (branch nil (third operands)))
          ;; Recovery restores only homes. Re-enter at the preceding
          ;; literal load to reconstruct RAX as well. Both operations
          ;; share a Before PC and the literal has no inputs or effects.
          ;; A deferred inline rest list is already in its home. Test
          ;; before the resume PC: a recovery entering here drains a packet.
          (when (and exact-rest (eq (second exact-rest) :heap) (fourth exact-rest)
                     (eql id (first (first operations))))
            (load-home 0 (third exact-rest))
            (emit #x48 #x85 #xc0 #x0f #x85)             ; test rax,rax / jnz
            (reference c 0 (car exact-rest)))
          ;; The standalone branch resume is emitted out of line.
          (cond ((eq direct :resume-test))
                (rax-home (push (list id 0 (third (first (body-code-resumes c)))) (body-code-resumes c)))
                (t (resume id 0)))
          (when shuffle (funcall shuffle :before id c #'load-home #'store-home))
          (ecase (cond (direct) ((and deferred-literal (= id (caar operations))) :deferred)
                       (replacement :selected) ((and leaves (gethash id leaves)) :leaf) (t op))
            (:skip-truth)
            (:direct-test
             (let ((target (fourth (car remaining))))
               (load-home 0 (second operands))
               (if (eq op :tag-test)
                   (emit-tag-branch c (fourth operands) target)
                   (emit-fixnum-branch c (fourth operands) (fifth operands) target))))
            (:resume-test
             (let ((next (fresh-label)))
               (mark-label c next)
               (push (list id (first operands) (second operands) next) cold-tests)))
            (:deferred (assert (eq op :constant)))
            (:leaf
             (cond
               ((eq op :aref)
                (destructuring-bind (dst owner index slot) operands
                  (declare (ignore dst))
                  (funcall shuffle :aref id c #'load-home #'store-home
                           (list (indexed-miss c bad-list slot owner index) owner index transfer
                                 (lambda (load-owner load-index failure box packed-stub)
                                   (funcall load-owner)
                                   (emit-vector-access c :aref load-index failure
                                                       :strings t :box box :packed-stub packed-stub))))))
               ((eq op :function)
                (funcall shuffle :function id c #'load-home #'store-home operands))
               ((eq op :read-special)
                (funcall shuffle :special id c #'load-home #'store-home
                         (list (second operands) transfer)))
               ((eq op :cons)
                ;; Same bump and poll as the template. Operands come from
                ;; their assigned locations and the cell goes to its own.
                (funcall shuffle :cons id c #'load-home #'store-home
                         (lambda (load store)
                           (emit-heap-cons c id '(:dst :car :cdr) exhausted #'branch #'poll
                                           load store))))
               ;; A proven left-shift product is an ordinary leaf.
               ((or (member op '(:add :sub))
                     (and (member op '(:rational-product :integer-product :logand :logior :logxor :ash-right))
                          (funcall shuffle :slow-arithmetic-p id c #'load-home #'store-home)))
                 (funcall shuffle :numeric id c #'load-home #'store-home
                          (list op bad-number transfer
                                (numeric-error-label c (fourth operands)
                                                     (if (member op '(:logand :logior :logxor :integer-product)) +exec-type-error+ +exec-number-error+)))))
               (t
                (funcall shuffle :leaf id c #'load-home #'store-home
                         (list op operands bad-list bad-arity bad-number
                               (and inverted-tests (gethash id inverted-tests)))))))
            ((:double-run :double-reduce :double-map :double-loop :octet-sum)
             (if shuffle
                 (funcall shuffle op id c #'load-home #'store-home operands)
                 (progn
                   (assert (member op '(:double-map :double-reduce :double-loop :octet-sum)))
                   (funcall packed-loop-encoder c operands #'load-home #'store-home))))
            (:inline-keep (assert shuffle))
            (:inline-guard
             (assert (and shuffle (funcall shuffle :inline-guard id c #'load-home #'store-home))))
            (:selected
             (assert (and (not *profile-t1*)
                          (member op '(:add :sub :rational-product :integer-product :logand :logior :logxor :aref :store :svref :copy :constant
                                       :word-inline :field-inline :call :invoke :forward-call))))
             (if (member op '(:call :invoke :forward-call))
                 ;; A plain call encoded by the optimizing tier. The return
                 ;; map and after-call resume follow as for any call. INVOKE
                 ;; also gets the guarded callable load (at the width
                 ;; INVOKE-GUARD checks) and the shared symbol-miss stubs.
                 (destructuring-bind (dst slot &rest inputs) operands
                   (check-type slot (unsigned-byte 32))
                   (let ((*selected-call*
                           (list transfer slot dst inputs
                                 (lambda () (wide-home #x8b 0 slot))
                                 (lambda (miss entry) (push (cons miss entry) symbol-calls))
                                 frame
                                 ;; Self dispatch, under the template's own
                                 ;; conditions. True when it emitted the call.
                                 (lambda ()
                                   (and self-dispatch (eq op :call)
                                        (<= (length inputs) 6) (= arity (length inputs))
                                        (funcall self-dispatch c id slot transfer prefix))))))
                     (funcall encoder replacement c #'load-home #'store-home)))
                 (funcall encoder replacement c #'load-home #'store-home)))
            (:label
             (destructuring-bind (name) operands
               ;; The prefix has set every key and supplied flag to NIL.
               ;; Test once on entry, before the loop's backward target.
               (when (and keys-done (eql (car keys) (caar remaining)))
                 (empty-rest-branch #x86 keys-done))
               (mark-label c name)
               (when (and shuffle (member name landings))
                 (funcall shuffle :landing id c #'load-home #'store-home))))
            (:jump
             (destructuring-bind (name) operands
               (when (and *profile-t1* (gethash name (body-code-labels c)))
                 (emit-profile c +profile-backedge+ id)
                 ;; EBX holds the updated heat. Most trips bypass the
                 ;; mapped checkpoint, including its Rust callback.
                 (let ((fast (cdr (assoc name fast-headers))))
                   (when fast
                     (emit #xf7 #xc3) (little c #x3fff 4)
                     (branch #x85 fast))))
               (branch nil name)
               (let ((step (and inverted-tests (gethash id inverted-tests))))
                 (when step (mark-label c step)))))
            ((:symbol :string :literal)
             (destructuring-bind (dst index) operands
               (emit #x48 #x8b #x05)
               (reference c (ecase op (:symbol 2) (:string 9) (:literal 10)) index)
               (wide-home #x89 0 dst)))
            ((:checkpoint :osr-header)
             (emit-x64-checkpoint c op id operands transfer #'branch #'resume))
            (:poll (request-poll id))
            (:copy
             (destructuring-bind (dst src) operands
               (load-home 0 src)
               (store-home dst 0)))
            (:nil
             (destructuring-bind (dst) operands
               (octets-4 c #x49 #x8b #x47 +exec-nil+)
               (store-home dst 0)))
            (:tag-test
             (destructuring-bind (dst src truth kind) operands
               (load-home 0 src)
               (emit-tag-test c kind (lambda () (load-home 0 truth)))
               (store-home dst 0)))
            (:fixnum-test
             (destructuring-bind (dst src truth low high) operands
               (load-home 0 src)
               (emit-fixnum-test c low high (lambda () (load-home 0 truth)))
               (store-home dst 0)))
            (:branch-eq
             (destructuring-bind (a b target) operands
               ;; A preceding literal leaves its value in RAX. Equality
               ;; is symmetric, so compare the other home in place even
               ;; when the literal is the right operand.
               (cond ((and shuffle (funcall shuffle :compare id c #'load-home #'store-home)))
                     ((and rax-home (= (pc c) rax-end)
                           (or (eql a rax-home) (eql b rax-home)))
                      (move-home #x3b 0 (if (eql a rax-home) b a)))
                     (t
                      (load-home 0 a)
                      (load-home 2 b)
                      (emit #x48 #x39 #xd0)))
               (equality-branch target id)))
            (:branch-nil
             (destructuring-bind (src target) operands
               (load-home 0 src)
               (octets-4 c #x49 #x3b #x47 +exec-nil+)
               (equality-branch target id)))
            ((:cons-ref :check-end :car :cdr :require-cons)
             ;; Argument-list checks run while parsing the lambda list,
             ;; before any landing: the frame is never resumed.
             (emit-list-access c op operands bad-list (entry-arity-label c) #'branch #'load-home #'store-home))
            (:cons
             (if (eql id stack-rest-site)
                 (emit-rest-cons c id operands exhausted #'branch #'poll #'load-home #'store-home
                                 homes (1- arity))
                 (emit-heap-cons c id operands exhausted #'branch #'poll #'load-home #'store-home)))
            (:numeric-failure (branch nil bad-number))
            ((:real-compare :ieee-compare :rational-divide :rational-numerator :rational-denominator)
             (emit-real-result c op operands transfer #'load-home #'store-home #'branch))
            ((:add :sub :rational-product :integer-product)
             (setf cold-arithmetic
                   (emit-arithmetic c id op operands #'load-home #'store-home #'branch
                                    transfer cold-arithmetic)))
            ((:short-group :full-group)
             ;; The dominating signed test proved both tags and I < N.
             ;; Tagged N-I can span the entire unsigned word.
             (destructuring-bind (i n target) operands
               (let ((distance (and shuffle (funcall shuffle :distance id c #'load-home #'store-home))))
                 (unless distance
                   (load-home 0 n)
                   (load-home 2 i)
                   (emit #x48 #x29 #xd0 #x48 #x83 #xf8 8))
                 ;; For I < N, unsigned I-N <= -8 iff N-I >= 8.
                 (branch (if (eq distance :negative)
                             (if (eq op :short-group) #x87 #x86)
                             (if (eq op :short-group) #x82 #x83))
                         target))))
            (:branch-real-ge
             (if (and shuffle (funcall shuffle :compare id c #'load-home #'store-home
                                       (list :real transfer
                                             (numeric-error-label c (fourth operands)
                                                                  +exec-type-error+ 2))))
                 (let ((step (and inverted-tests (gethash id inverted-tests))))
                   (if step (progn (emit-loop-backedge c #x8c step) (branch nil (third operands)))
                       (decision #x8d (third operands) id)))
                 (emit-real-branch c id operands entry-test deferred-literal transfer
                                   #'load-home #'branch #'decision)))
            ((:exit-ge :exit-lt)
             (emit-exit-compare c op operands id shuffle inverted-tests bad-number bad-list
                                #'load-home #'store-home #'branch #'decision))
            (:try-ash
             (destructuring-bind (dst value count) operands
               (load-home 0 value)
               (load-home 1 count)
               (emit-try-ash c)
               (store-home dst 0)))
            (:literal-test
             (destructuring-bind (dst value octets) operands
               (load-home 2 value)
               (emit-literal-test c octets 2)
               (store-home dst 0)))
            (:fixnum-divide
             (destructuring-bind (dst value divisor kind) operands
               (load-home 0 value)
               (load-home 1 divisor)
               (emit-fixnum-divide c kind)
               (store-home dst 0)))
            (:bit-measure
             (destructuring-bind (dst value kind) operands
               (load-home 2 value)
               (emit-bit-measure c kind 2)
               (store-home dst 0)))
            (:divide-immediate
             (destructuring-bind (dst value (kind divisor)) operands
               (load-home 2 value)
               (emit-divide-immediate c kind divisor 0 2)
               (store-home dst 0)))
            ((:ash-right :logand :logior :logxor)
             (emit-integer-bits c op operands transfer bad-number #'load-home #'store-home #'branch))
            (:character
             (destructuring-bind (dst code) operands
               (emit-character c code)
               (store-home dst 0)))
            ((:words-double :make-complex)
             (destructuring-bind (dst a b) operands
               (emit-buffer-call c +exec-instance+
                                 (if (eq op :words-double) +double-layout+ +complex-layout+)
                                 (list a b) homes transfer)
               (store-home dst 0)))
            ((:complex-real :complex-imag)
             (destructuring-bind (dst value) operands
               (load-home 0 value)
               (check-rax-tag c +heap-tag+ bad-list)
               (emit #x83 #x78 (ldb (byte 8 0) (- +heap-tag+)) +complex-layout+)
               (branch #x85 bad-list)
               (emit #x48 #x8b #x40 (- (if (eq op :complex-real) 8 16) +heap-tag+))
               (store-home dst 0)))
            ((:double-low :double-high)
             (destructuring-bind (dst value) operands
               (load-home 0 value)
               (check-rax-tag c +heap-tag+ bad-list)
               (emit #x83 #x78 (ldb (byte 8 0) (- +heap-tag+)) +double-layout+)
               (branch #x85 bad-list)
               ;; Linux x86-64 loads each half with zero extension.
               (emit #x8b #x40 (- (if (eq op :double-low) 8 12) +heap-tag+)
                     #x48 #xd1 #xe0)
               (store-home dst 0)))
            ((:bits-single :single-bits)
             (destructuring-bind (dst value) operands
               (load-home 0 value)
               (emit-single-cast c op bad-list)
               (store-home dst 0)))
            ((:char-code :code-char)
             (destructuring-bind (dst value &optional failure) operands
               (load-home 0 value)
               (let ((miss (unary-failure-label c 0 failure bad-list)))
                 (if (eq op :char-code) (emit-char-code c miss) (emit-code-char c miss)))
               (store-home dst 0)))
            ((:char :schar :aref :svref :array-size)
             (emit-indexed-read c op id operands #'load-home #'store-home bad-list transfer))
            (:u16le
             (destructuring-bind (dst array index) operands
               (let ((miss (fresh-label)) (done (fresh-label)))
                 (load-home 0 array)
                 (check-rax-tag c +heap-tag+ miss)
                 (emit #x83 #x78 (ldb (byte 8 0) (- +heap-tag+)) +octet-vector-layout+)
                 (branch #x85 miss)
                 ;; Reject negative indices before advancing to the second
                 ;; byte. Neither byte may come from allocation padding.
                 (check-array-index c (lambda () (load-home 11 index)) miss)
                 (emit #x49 #x83 #xc3 2 #x4c #x3b #x58 (- 8 +heap-tag+))
                 (branch #x83 miss)
                 (emit #x49 #xd1 #xeb #x42 #x0f #xb7 #x44 #x18 (- 15 +heap-tag+)
                       #x48 #xd1 #xe0)
                 (branch nil done)
                 (mark-label c miss)
                 (emit #x49 #x8b #x47 +exec-nil+)
                 (mark-label c done)
                 (store-home dst 0))))
            (:constant
             (destructuring-bind (dst number) operands
               (check-type number (signed-byte 63))
               (emit-fixnum-constant c number)
               (store-home dst 0)))
            ((:single-add :single-mul)
             (unless (and shuffle (funcall shuffle :single id c #'load-home #'store-home bad-number))
               (destructuring-bind (dst lhs rhs) operands
                 (load-home 0 lhs)
                 (load-home 2 rhs)
                 ;; The entire low word is the immediate single tag.
                 (emit #x83 #xf8 +single-tag+)
                 (branch #x85 bad-number)
                 (emit #x83 #xfa +single-tag+)
                 (branch #x85 bad-number)
                 (emit #x48 #xc1 #xe8 32 #x48 #xc1 #xea 32
                       #x66 #x0f #x6e #xc0   ; MOVD xmm0,eax
                       #x66 #x0f #x6e #xca   ; MOVD xmm1,edx
                       #xf3 #x0f (if (eq op :single-add) #x58 #x59) #xc1
                       #x0f #x2e #xc0        ; UCOMISS xmm0,xmm0
                       #x66 #x0f #x7e #xc0   ; MOVD eax,xmm0
                       #xba)
                 (little c #x7fc00000 4)
                 (emit #x0f #x4a #xc2        ; CMOVP eax,edx for computed NaNs
                       #x48 #xc1 #xe0 32 #x0c +single-tag+)
                 (store-home dst 0))))
            (:fixnum-add
             ;; Both tag failures and overflow branch before committing DST.
             (destructuring-bind (dst lhs rhs slow) operands
               (load-home 0 lhs)
               (load-home 2 rhs)
               (emit #xa8 +fixnum-mask+)
               (branch #x85 slow)
               (emit #xf6 #xc2 +fixnum-mask+)
               (branch #x85 slow)
               (emit #x48 #x01 #xd0)
               (branch #x80 slow)
               (store-home dst 0)))
            ((:store :svstore :char-store :schar-store)
             (when (and (eq op :store) (consp *profile-t1*) (member id *profile-t1*))
               (load-home 0 (second operands))
               (emit-profile c +profile-layout+ id))
             (unless (and shuffle (eq op :svstore)
                          (funcall shuffle :svstore id c #'load-home #'store-home operands))
               (emit-indexed-store c op operands homes bad-list transfer #'store-home
                                   (and unused-store-results (gethash id unused-store-results)))))
            (:vector-call
             (destructuring-bind (dst mode &rest inputs) operands
               ;; T1 can report the offending RAX through its dense runtime
               ;; stub. Assigned frames use the linked unary error call.
               (let* ((runtime (body-code-runtime-ok c))
                      (failure (if (and (consp mode) (not runtime))
                                   (unary-failure-label c 0 (cdr mode) bad-list)
                                   bad-list)))
                 (emit-vector-call c (if (consp mode) (car mode) mode)
                                   inputs homes failure transfer nil runtime))
               (store-home dst 0)))
            (:structure
             (destructuring-bind (dst descriptor &rest inputs) operands
               (emit-structure c descriptor inputs homes bad-list transfer)
               (store-home dst 0)))
            ((:format :key-call :process-env :install-code :symbol-cell)
             (destructuring-bind (dst plan &rest inputs) operands
               (cond
                 ((and (eq op :format) (eql plan 1) (= (length inputs) 2))
                  ;; Unescaped heap symbols already own their name. Image
                  ;; symbols have a shorter header and need the text helper.
                  (let ((slow (fresh-label)) (done (fresh-label)))
                    (load-home 0 (second inputs))
                    (emit #x49 #x3b #x47 +exec-nil+)
                    (branch #x85 slow)
                    (load-home 0 (first inputs))
                    (check-rax-tag c +heap-tag+ slow)
                    (emit #x83 #x78 (ldb (byte 8 0) (- +heap-tag+)) +symbol-layout+)
                    (branch #x85 slow)
                    (emit #x83 #x78 (ldb (byte 8 0) (- 4 +heap-tag+)) 6)
                    (branch #x85 slow)
                    (emit #x48 #x8b #x40 (- 16 +heap-tag+))
                    (branch nil done)
                    (mark-label c slow)
                    (emit-buffer-call c +exec-format+ plan inputs homes transfer)
                    (mark-label c done)))
                 ((and (eq op :key-call) (eql plan 5) (= (length inputs) 2))
                  ;; Dividing tagged fixnums gives an already tagged remainder.
                  ;; The divisor is a nonzero even constant, so even MIN / -1
                  ;; (tagged -2) cannot overflow the machine quotient.
                  (load-home 0 (first inputs))
                  (load-home 1 (second inputs))
                  (emit #x48 #x99 #x48 #xf7 #xf9) ; cqo / idiv rcx
                  ;; MOD rounds down. Add the divisor only for a nonzero
                  ;; remainder of the opposite sign.
                  (emit #x48 #x8d #x04 #x0a       ; lea rax,[rdx+rcx]
                        #x48 #x31 #xd1            ; xor rcx,rdx
                        #x48 #x0f #x49 #xc2       ; cmovns rax,rdx
                        #x48 #x85 #xd2            ; test rdx,rdx
                        #x48 #x0f #x44 #xc2))     ; cmovz rax,rdx
                 ((and (eq op :key-call) (eql plan 0) (= (length inputs) 1))
                  (let ((slow (fresh-label)) (done (fresh-label)))
                    (load-home 0 (first inputs))
                    (emit #xa8 1)
                    (branch #x85 slow)
                    (emit-fixnum-hash c)
                    (branch nil done)
                    (mark-label c slow)
                    (emit-buffer-call c +exec-key+ plan inputs homes transfer)
                    (mark-label c done)))
                 ((and (eq op :symbol-cell)
                        (or (and (eql plan 13) (= (length inputs) 1))
                            (and (eql plan 14) (= (length inputs) 2))))
                   ;; Read the current callable without a poll. A removed
                   ;; prelinked name may already point at an error thunk.
                   (let ((miss (fresh-label)) (done (fresh-label)))
                     (if (eql plan 14)
                         (emit-resolver-probe c (first inputs) (second inputs) miss done
                                              #'load-home #'branch #'symbol-binding)
                         (progn
                           (load-home 0 (first inputs))
                           (check-rax-tag c +heap-tag+ miss)
                           (symbol-binding miss miss)
                           (branch nil done)))
                     (mark-label c miss)
                     (emit #x49 #x8b #x47 +exec-nil+)
                     (mark-label c done)))
                 (t
                  (emit-buffer-call c (ecase op (:format +exec-format+) (:key-call +exec-key+)
                                              (:process-env +exec-process-env+)
                                              (:install-code +exec-install-code+)
                                              (:symbol-cell +exec-symbol-cell+))
                                    plan inputs homes transfer)))
               (store-home dst 0)))
            (:environment (assert (eql id (caar operations))))
            (:cell-store (emit-buffer-call c +exec-store-slot+ 0 operands homes transfer))
            (:closure
             (destructuring-bind (dst body env) operands
               (emit-buffer-call c +exec-instance+ +callable-layout+ (list body env) homes transfer)
               (store-home dst 0)))
            (:function
             (destructuring-bind (dst slot) operands
               (emit #x48 #x8b #x05)
               (reference c +function-slot+ slot)
               (wide-home #x89 0 dst)))
            ((:call :save-call :forward-call :invoke :save-invoke)
             (destructuring-bind (dst slot &rest inputs) operands
               (when (member op '(:save-call :save-invoke))
                 (assert (null dst))
                 ;; Named calls also have inline recovery descriptors.
                 ;; Keep their packet convention unchanged here.
                 (when (and forward-joins (eq op :save-invoke) (not return-roots)
                            (member (second (car remaining)) '(:jump :label)))
                   (unless return-labels
                     (setf return-labels (saved-return-labels operations)))
                   (setf forward (gethash (third (car remaining)) return-labels))
                   (when (and (consp forward)
                              (or (eq forward-joins :tail)
                                  (and shuffle
                                       (not (funcall shuffle :progv-result id c nil nil forward)))))
                     (setf forward nil)))
                 (setf register-bind
                       (if forward
                           (if shuffle :registers :recover)
                           (result-binding-mode remaining shuffle selected id c
                                                #'load-home #'store-home (gethash id spread-sites))))
                 (setf tail-invoke (or (tail-invoke-p op forward-joins register-bind forward remaining inputs)
                                       (and tail-jump
                                            (eq register-bind (if shuffle :registers :recover))
                                            (<= (length inputs) 6))))
                 (when (and tail-invoke tail-jump)
                   ;; As for a named tail call, key the poll's map apart
                   ;; from the call. No return PC exists for this site.
                   (request-poll id (or outline-polls shuffle))
                   (unless (eq prior-maps (body-code-calls c))
                     (record-core-map c (core-contract :poll) nil prior-maps :poll
                                      (tail-poll-key id) return-roots))
                   (setf prior-maps (body-code-calls c)))
                 (when (and tail-invoke (not tail-jump))
                   ;; Even mutually recursive indirect jumps must let a
                   ;; collector stop us before tearing down this frame.
                   (request-poll id)
                   (setf prior-maps (body-code-calls c)))
                 (unless register-bind (prepare 0)))
               (when tail-call
                 ;; A cycle of jumps needs a poll, as for an indirect one.
                 (request-poll id (or outline-polls shuffle))
                 (unless (eq prior-maps (body-code-calls c))
                   (record-core-map c (core-contract :poll) nil prior-maps :poll
                                    (tail-poll-key id) return-roots))
                 (setf prior-maps (body-code-calls c)))
               (check-type slot (unsigned-byte 32))
               ;; SAVE-INVOKE arguments have canonical homes at the poll.
               ;; A small primary can read just its operand there and skip
               ;; preparing the indirect call entirely on a guard hit.
               (when (and reader-guard (eq op :save-invoke) (<= 2 (length inputs) 3))
                 (setf early-guard
                       (funcall reader-guard c id slot (length inputs)
                                (lambda (reg index) (load-home reg (nth index inputs))))))
               (emit-overflow c inputs #'load-home)
               (unless (and shuffle (funcall shuffle :prefix id c #'load-home #'store-home))
                 (loop for src in inputs for reg across args do (load-home reg src)))
               ;; A counted recurrence can inline a named binary helper.
               ;; Keep argument evidence separate from callable identity.
               (when (and (consp *profile-t1*) (eq op :call) (= (length inputs) 2)
                          (member id *profile-t1*)
                          (let* ((next (first remaining))
                                 (adjust (and (member (second next) '(:add :sub))
                                              (eql (fourth next) dst)))
                                 (tail (if adjust (cdr remaining) remaining)))
                            (and (eq (second (first tail)) :copy)
                                 (eql (fourth (first tail)) (if adjust (third next) dst))
                                 (eq (second (second tail)) :constant)
                                 (eq (second (third tail)) :add)
                                 (eq (second (fourth tail)) :jump))))
                 ;; The tag sampler reads RAX and RDX. Preserve the two
                 ;; staged arguments and leave the arity load by the call.
                 (emit #x48 #x89 #xf8 #x48 #x89 #xf2)
                 (emit-profile c +profile-tags+ id))
               (let* ((cleanup (and (> (length inputs) 6) frame))
                      (probe (or early-guard
                                 ;; The resident compiler links special reads
                                 ;; directly to the immutable library helper.
                                 (and (eq op :call) (eql slot *resident-read-slot*)
                                      (= (length inputs) 1) (eql (first inputs) previous-symbol)
                                      (emit-resident-read c))
                                 (and reader-guard (funcall reader-guard c id slot (length inputs)))))
                      ;; A writer returns the stored value directly. A
                      ;; projected callable still needs the CALL below.
                      (writer (and (consp probe) (eq (car probe) :result)))
                      (guard (if writer (cdr probe) probe))
                      ;; A delayed hit joins after the verified result
                      ;; publication and the miss-only reload.
                      (delayed (and guard (= 1 (length inputs)) shuffle
                                    (funcall shuffle :reader-save id c #'load-home #'store-home guard))))
                 (unless borrow-aggregate
                   (emit #xb9)
                   (little c (length inputs) 4))
                 (cond (borrow-aggregate
                        (assert (eq op :forward-call))
                        (emit-borrowed-argument c (cdr borrow-aggregate) (length inputs) args homes)
                        (invoke (car borrow-aggregate) frame))
                       ((member op '(:invoke :save-invoke))
                        (invoke slot cleanup tail-invoke (invoke-sample-site id)))
                       ((and self-dispatch (not guard) (eq op :call) (not cleanup)
                             (= arity (length inputs))
                             (funcall self-dispatch c id slot transfer prefix)))
                       (t
                        ;; A promoted resident caller can be more than 2 GiB
                        ;; from the primary binding. Reserve a ten-byte load
                        ;; without moving the CALL or its return map at link time.
                        (when (and wide-named-loads (not *profile-t1*))
                          (emit #x0f #x1f #x00))
                        ;; A projected callable joins just before CALL, so
                        ;; both paths use one return PC and one root map.
                        (emit-named-dispatch c slot transfer cleanup (invoke-sample-site id)
                                             (and (not writer) (/= 1 (length inputs)) guard)
                                             (and tail-call (if minimum :ranged :fixed)))))
                 (when (and guard (or writer (member op '(:invoke :save-invoke)) (= 1 (length inputs)))
                            (not delayed))
                   (mark-label c guard)))
               (ecase op
                 (:forward-call
                  (assert (null dst))
                  ;; A rebuilt inline parent replays CALL and returns the
                  ;; child's registers unchanged. Name its verified epilogue.
                  (when (and (consp *profile-t1*) (member id *profile-t1*))
                    (resume id 32))
                  (epilogue #xf8))
                 ((:save-call :save-invoke)
                  (emit-call-capture c register-bind #'capture))
                 ((:call :invoke)
                  (unless (and shuffle (funcall shuffle :result id c #'load-home #'store-home))
                    (wide-home #x89 +x64-results-0+ dst))))))
            ((:bind-special :write-special :read-special)
             (destructuring-bind (home index) operands
               (emit-special c op index (lambda () (load-home 8 home)) transfer)
               (when (eq op :read-special) (store-home home 0))))
            (:bind-symbols (emit-binding-group c +ctrl-bind-symbols+ operands homes transfer))
            (:bind-current
             (destructuring-bind (dst &rest symbols) operands
               (emit-binding-group c +ctrl-bind-current+ symbols homes transfer)
               (store-home dst 0)))
            (:try-rebind
             (destructuring-bind (dst vals names) operands
               (emit-control-call c +ctrl-try-rebind+ nil
                                  (lambda () (load-home 1 vals) (load-home 8 names)))
               (emit #x49 #x83 #x7f +exec-pending+ 0)
               (branch #x85 transfer)
               (store-home dst 0)))
            ((:bind-symbol :bind-lists :bind-progv)
             (if (not (eq op :bind-progv))
                 ;; RCX carries a symbol or the PROGV value list.
                 (emit-control-call c (if (eq op :bind-symbol) +ctrl-bind-symbol+ +ctrl-progv-lists+) nil
                                    (lambda ()
                                      (load-home 1 (first operands))
                                      (load-home 8 (second operands))))
                 (control +ctrl-progv+ (first operands)))
             (emit #x49 #x83 #x7f +exec-pending+ 0)
             (branch #x85 transfer))
            (:end-progv (control +ctrl-end-progv+))
            (:unbind-special (control +ctrl-unbind+))
            (:unbind-specials (control +ctrl-unbind-specials+ nil nil (first operands)))
            ((:push-block :push-tags)
             (destructuring-bind (dst &rest targets) operands
               (assert (and targets (or (eq op :push-tags) (null (cdr targets)))))
               (let ((base (1+ (length landings))))
                 (dolist (target targets) (push target landings))
                 (control +ctrl-target+ nil nil base (if (eq op :push-tags) (length targets) 0)))
               (emit #x48 #x85 #xc0) (branch #x84 transfer)
               (store-home dst 0)))
            (:return-from
             (destructuring-bind (key) operands
               (control +ctrl-return+ key)
               (branch nil transfer)))
            (:go
             (destructuring-bind (key index) operands
               (check-type index (unsigned-byte 31))
               (control +ctrl-go+ key nil index)
               (branch nil transfer)))
            (:push-catch
             (destructuring-bind (tag landing) operands
               (control +ctrl-catch+ tag landing)
               (octets-2 c #x85 #xc0) (branch #x85 transfer)))
            ((:pop-catch :pop-target) (control +ctrl-pop+))
            (:push-cleanup
             (destructuring-bind (landing) operands
               (control +ctrl-protect+ nil landing)
               (octets-2 c #x85 #xc0) (branch #x85 transfer)))
            (:begin-cleanup (control +ctrl-begin+))
            (:end-cleanup
             (control +ctrl-end+)
             (octets-2 c #x85 #xc0) (branch #x85 transfer))
            (:throw
             (destructuring-bind (tag) operands
               (control +ctrl-throw+ tag)
               (branch nil transfer)))
            (:pack-arguments
             (destructuring-bind (dst groups) operands
               (emit-pack-arguments c groups transfer)
               (store-home dst 0)))
            (:invoke-packet
             (destructuring-bind (groups target) operands
               (emit-combine-values c groups nil transfer frame nil (lambda () (invoke target frame)))))
            (:combine-values
             (destructuring-bind (groups slot) operands
               (let ((results (and slot (tail-results id))))
                 (when results
                   ;; Hand the callee's registers to an adjacent binder,
                   ;; or return them as RETURN-SAVED would, without the
                   ;; packet round trip.
                   (multiple-value-bind (consumer kind) (combine-consumer id)
                     (when shuffle
                       (funcall shuffle :bind-results id c #'load-home #'store-home consumer))
                     (setf register-bind results)
                     (when (eq kind :return) (setf forward t))))
                 (emit-combine-values c groups slot transfer frame (and (eq t *profile-t1*) id)
                                      nil (gethash id spread-entries) results))))
            ((:nth-value :extend-values :peek-primary :take-primary)
             (emit-packet-result c op operands bad-list transfer #'load-home #'store-home))
            (:pop-value
             (if (and (not keys-done) (eql id (car drain)))
                 (let ((nonempty (fresh-label)) (ready (fresh-label)))
                   (empty-rest-branch #x87 nonempty)
                   (emit #x49 #x8b #x47 +exec-nil+ #x48 #x89 #xc2)
                   (branch nil ready)
                   (mark-label c nonempty)
                   (emit-helper c +exec-pop-value+)
                   (mark-label c ready)
                   (store-home (first operands) 0)
                   (store-home (second operands) 2))
                 (emit-pop-value c operands #'store-home)))
            (:bind-values
             (cond (register-bind
                    (emit-register-bind c operands #'store-home (eq register-bind :recover))
                    (setf register-bind nil))
                   ((and keys-done (eql id (cdr keys)))
                    (emit-bind-values c operands #'store-home)
                    (mark-label c keys-done))
                   ((eql id (cdr drain))
                    (assert (null operands))
                    (let ((done (fresh-label)))
                      (empty-rest-branch #x86 done)
                      (emit-bind-values c operands #'store-home)
                      (mark-label c done)
                      (when exact-rest (mark-label c (car exact-rest)))))
                   (t (emit-bind-values c operands #'store-home)))
             (let ((done (gethash id value-list-ends)))
               (when done (mark-label c done))))
            ((:return :save-values :inline-publish)
             (when (eq op :inline-publish) (assert shuffle))
             (assert (< (length operands) +count-limit+))
             (let ((site (and (eq op :save-values) (gethash id spread-sites))))
               (when site
                 (let ((slow (fresh-label)))
                   (emit-spread-apply c operands (first site) (third site) slow
                                      #'load-home #'helper #'branch exhausted
                                      (tail-results (second site)))
                   (mark-label c slow))))
             (when (eq op :save-values) (prepare 0))
             (unless operands (octets-4 c #x49 #x8b #x47 +exec-nil+))
             (emit-result-tail c (cdddr operands) #'prepare #'load-home)
             (unless (and shuffle (funcall shuffle :prefix id c #'load-home #'store-home))
               (loop for src in operands
                     for reg in (list +x64-results-0+ +x64-results-1+ +x64-results-2+)
                     do (load-home reg src)))
             (emit #xb9)
             (little c (length operands) 4)
             (if (eq op :return) (epilogue #xf8) (capture)))
            (:return-saved
             (assert (null operands))
             ;; An adjacent call already filled the ABI registers and tail.
             ;; Keep T1's packet entry for a resumed call.
             (if register-bind
                 (emit-register-bind c nil #'store-home (eq register-bind :recover))
                 (emit-saved-results c))
             (setf register-bind nil)
             (epilogue #xf8)))
          (when (and (or tail-call (record-site-p tail-invoke minimum id cold-polls))
                     (record-core-map c contract operands prior-maps op id return-roots))
            (let ((reg (and result-registers (gethash id result-registers))))
              (resume id (cond (reg (+ 16 reg))
                               ((member register-bind '(:registers :register-list :register-spread)) 32)
                               (t 1)))))
          (when (member register-bind '(:spread :register-spread))
            ;; The values are in registers on both entries, as for :LIST.
            ;; Reserve one packet with them saved: the callee's result
            ;; packet when at most three values go straight into argument
            ;; registers, or else the packet that the unchanged PACK loop
            ;; and COMBINE-VALUES consume.
            (let* ((site (gethash id spread-sites))
                   (entry (third site)) (slow (fresh-label))
                   (tail (tail-results (second site))))
              (flet ((reserve ()
                       (emit #x50 #x52 #x41 #x50 #x51 #xbe 0 0 0 0)
                       (helper +exec-prepare+)
                       (emit #x85 #xc0 #x59 #x41 #x58 #x5a #x58)
                       (branch #x85 exhausted)))
                (emit-register-bind c nil #'store-home (eq register-bind :spread))
                ;; A tail call needs no result packet; only the slow path
                ;; reserves one, for the values it captures.
                (unless tail (reserve))
                (emit #x48 #x83 #xf9 3 #x0f #x87)             ; cmp rcx,3 / ja slow
                (reference c 0 slow)
                (emit #x48 #x89 #xc7 #x48 #x89 #xd6 #x4c #x89 #xc2 ; rdi,rsi,rdx = rax,rdx,r8
                      #xe9)
                (reference c 0 entry)
                (mark-label c slow)
                (when tail (reserve))
                (capture)))
            (setf register-bind nil))
          (when (member register-bind '(:list :register-list))
            ;; In T1 the after-call resume consumes a recovered packet,
            ;; as for :RECOVER. T2 resumes with live results. Both arrive
            ;; here with the values in registers.
            (destructuring-bind (root . bind) (value-list-drain remaining)
              (let ((done (fresh-label)))
                (emit-register-bind c nil #'store-home (eq register-bind :list))
                (setf (gethash bind value-list-ends) done)
                (mark-label c (emit-value-list c root done #'store-home))
                ;; Fallback: keep every value across PREPARE, then
                ;; capture the packet the unchanged drain consumes.
                (emit #x50 #x52 #x41 #x50 #x51 #xbe 0 0 0 0)
                (helper +exec-prepare+)
                (emit #x85 #xc0 #x59 #x41 #x58 #x5a #x58)
                (branch #x85 exhausted)
                (capture)))
            (setf register-bind nil))
          (when forward
            ;; As for an adjacent RETURN-SAVED, the T1 after-call entry
            ;; consumes a recovered packet. Normal returns skip the load.
            (emit-register-bind c nil #'store-home (not shuffle))
            (when (consp forward) (emit-progv-result c forward #'load-home))
            (unless (and tail-invoke (not minimum)) (epilogue #xf8))
            (setf register-bind nil))
          ;; These T1 producers end in a store from RAX. Keep the home
          ;; for GC and recovery. Only forward to the very next instruction
          ;; before any code, label or alternate entry can intervene.
          (setf rax-home
                (and (not shuffle) (not direct) (or (not selected) (zerop (hash-table-count selected)))
                     (not deferred-literal)
                     (or (member op '(:symbol :literal :string :constant :nil))
                         (and (eq op :character) (eq (second (car remaining)) :branch-eq)))
                     (member (second (car remaining))
                             '(:copy :branch-nil :branch-eq :call :tag-test :fixnum-test :return :add :sub))
                     (first operands)))
          (when rax-home (setf rax-end (pc c)))
          (when *resident-read-slot*
            (setf previous-symbol (and (eq op :symbol) (first operands))))
          (when shuffle (funcall shuffle :after id c #'load-home #'store-home))))
      ;; Assigned layout can end in an outlined jump, and a guard covered
      ;; by a frameless prefix ends the body with a jump. No path may
      ;; fall through into the slow paths below.
      (let ((end (car (last operations))))
        (assert (or (core-leaves-body-p (second end))
                    (eql (first end) *terminal-jump-site*)
                    (and shuffle (eq (second end) :jump)))))
      ;; Keep call maps and AfterPoll records in physical PC order.
      ;; Rejoin before the normal successor's edge moves.
      (loop for (id slow resume) in (nreverse cold-polls)
            for prior = (body-code-calls c) do
        (mark-label c slow)
        (service-poll id nil)
        (record-core-map c (core-contract :poll) nil prior :poll
                         (if (member id tail-calls) (tail-poll-key id) id) return-roots)
        (branch nil resume))
      ;; A client resuming before a branch supplies the boolean in
      ;; its home. Neither original input is live at that point.
      (loop for (id src target next) in cold-tests do
        (resume id 0)
        (load-home 0 src)
        (octets-4 c #x49 #x3b #x47 +exec-nil+)
        (branch #x84 target)
        (branch nil next))
      (emit-cold-arithmetic c cold-arithmetic #'load-home)
      (emit-numeric-failures c transfer return-roots #'load-home)
      (emit-unary-failures c transfer return-roots)
      (emit-svref-failures c transfer return-roots)
      (emit-indexed-failures c transfer return-roots #'load-home)
      (emit-symbol-failures c symbol-calls frame transfer bad-list #'branch #'symbol-binding)
      ;; Cold materialization starts with all sources restored to tagged
      ;; homes. Polling must not spill the now obsolete register assignment.
      (when recovery
        (assert (not (or return-roots minimum)))
        (flet ((cold-poll (disabled id) (poll disabled id t)))
          (funcall recovery c #'load-home #'store-home
                   (lambda (op)
                     (destructuring-bind (id kind &rest operands) op
                       (resume id 0)
                       (ecase kind
                         (:cons (emit-heap-cons c id operands exhausted #'branch #'cold-poll
                                               #'load-home #'store-home))
                         (:copy (load-home 0 (second operands)) (store-home (first operands) 0))
                         (:poll (let ((done (fresh-label)))
                                  (poll done id t t)
                                  (mark-label c done)))
                         (:words-double
                          (emit-buffer-call c +exec-instance+ +double-layout+ (cdr operands) homes transfer)
                          (store-home (first operands) 0))
                         (:vector-call
                          (assert (eq (second operands) :elements))
                          (emit-vector-call c :elements (cddr operands) homes bad-list transfer)
                          (store-home (first operands) 0))
                         (:resume nil)))))))
      ;; The entry arity stub goes last and falls through into TRANSFER,
      ;; which saves a jump to the next instruction.
      (emit-entry-arity-stub c #'branch transfer t)
      (loop for label in (list bad-number bad-list exhausted bad-arity)
            for offset in (list +exec-number-error+ +exec-type-error+
                                +exec-storage-error+ +exec-arity-error+)
            when (find label (body-code-fixups c) :key #'third)
              do (mark-label c label)
                 (emit #x49 #x8b #x47 offset #x49 #x89 #x47 +exec-pending+)
                 (unless (and (eq label bad-arity) (not (body-code-entry-arity c)))
                   (branch nil transfer)))
      (when (body-code-entry-arity c)
        (when (and (body-code-covered-fallthrough c)
                   (/= (body-code-covered-fallthrough c) (pc c)))
          (funcall *covered-layout-failure*))
        (mark-label c (body-code-entry-arity c))
        (if (dynamic-frame-p operations landings)
            (emit-arity-signal c)
            ;; No dynamic obligations: TRANSFER is the plain epilogue, which
            ;; the shared exit repeats. JMP [R15+EXEC-ARITY-STUB].
            (octets c #x41 #xff #x67 +exec-arity-stub+)))
      (let* ((dynamic (dynamic-frame-p operations landings))
             ;; A body with no call, poll or other transfer branch needs
             ;; no transfer epilogue. Stubs below may still branch to it.
             (early (or dynamic (label-referenced-p c transfer))))
        (when early
          (mark-label c transfer)
          ;; Only frames with dynamic obligations pay for dispatch, and only
          ;; on transfer. Landing numbers never escape their owning body.
          (when dynamic
            (emit-pending-conversion c #'branch transfer return-roots)
            (control +ctrl-unwind+)
            (loop for target in (reverse landings) for i from 1
                  do (emit #x3d) (little c i 4) (branch #x84 target)))
          (epilogue #xf9))
        (when shuffle (funcall shuffle :stubs nil c #'load-home #'store-home))
        (emit-profile-stubs c)
        (when (and (not early) (label-referenced-p c transfer))
          (mark-label c transfer)
          (epilogue #xf9)))
      (finish-object c definition revision frame homes arity minimum rest-p))))
