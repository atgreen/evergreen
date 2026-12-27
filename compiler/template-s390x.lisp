;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; Bootstrap T1 emitter for Linux s390x. Load after template.lisp.
;;;
;;; The frame contract matches the other targets: R11 holds FP, the
;;; caller's FP is at 0(FP), the return address at 8(FP), home I at
;;; -8(I+1)(FP), and incoming stack arguments start at 16(FP). R2 is
;;; the scratch result, R3 the second operand and R8 the transition
;;; scratch. R13 holds the execution, R0 the count and R9 the status.
;;; Instructions are big-endian. A fixup names the 32-bit immediate of
;;; a RIL instruction, two bytes after the instruction start.
(in-package #:egcl.abi)

(defun big (code value width)
  ;; Big-endian immediates through the shared code buffer.
  (append-octets code (loop for i from (1- width) downto 0
                            collect (ldb (byte 8 (* 8 i)) value))))

;;; Instruction formats from the z/Architecture Principles of Operation.

(defun s390-rr (c op r1 r2) (octets c op (logior (ash r1 4) r2)))

(defun s390-rre (c op r1 r2)
  (big c op 2)
  (octets c 0 (logior (ash r1 4) r2)))

(defun s390-ri (c op r1 imm)
  ;; OP is the 12-bit opcode, such as #xa7b for AGHI.
  (check-type imm (signed-byte 16))
  (octets c (ash op -4) (logior (ash r1 4) (logand op 15)))
  (big c (ldb (byte 16 0) imm) 2))

(defun s390-ril (c op r1 imm)
  (octets c (ash op -4) (logior (ash r1 4) (logand op 15)))
  (big c (ldb (byte 32 0) imm) 4))

(defun s390-rxy (c op r1 disp base &optional (index 0))
  ;; OP is the 16-bit opcode, such as #xe304 for LG.
  (check-type disp (signed-byte 20))
  (let ((d (ldb (byte 20 0) disp)))
    (octets c (ash op -8) (logior (ash r1 4) index)
            (logior (ash base 4) (ldb (byte 4 8) d)) (ldb (byte 8 0) d)
            (ldb (byte 8 12) d) (logand op #xff))))

(defun s390-sil (c op disp base imm)
  (check-type disp (integer 0 4095))
  (check-type imm (signed-byte 16))
  (big c op 2)
  (octets c (logior (ash base 4) (ldb (byte 4 8) disp)) (ldb (byte 8 0) disp))
  (big c (ldb (byte 16 0) imm) 2))

(defconstant +s390-fp+ 11)
(defconstant +s390-sp+ 15)
(defconstant +s390-link+ 14)

(defun s390-lg (c r disp base) (s390-rxy c #xe304 r disp base))
(defun s390-stg (c r disp base) (s390-rxy c #xe324 r disp base))
(defun s390-lgr (c r1 r2) (s390-rre c #xb904 r1 r2))
(defun s390-lghi (c r imm) (s390-ri c #xa79 r imm))
(defun s390-aghi (c r imm) (s390-ri c #xa7b r imm))

(defun s390-load-constant (c r value)
  (if (typep value '(signed-byte 32))
      (s390-ril c #xc01 r value)                       ; LGFI
      (progn (s390-ril c #xc0e r (ldb (byte 32 32) value)) ; LLIHF
             (s390-ril c #xc09 r (ldb (byte 32 0) value))))) ; IILF

;;; Load 2*(VALUE-BASE) modulo 2^64, as LITTLE-TAGGED-DIFFERENCE does
;;; on x86-64. Each half fits a target fixnum, though the tagged value
;;; and the unsigned span in general do not.
(defun s390-load-tagged-difference (c r value &optional (base 0))
  (let* ((lo (- (ldb (byte 31 0) value) (ldb (byte 31 0) base)))
         (hi (- (- (ash value -31) (ash base -31)) (if (minusp lo) 1 0))))
    (s390-ril c #xc0e r (ldb (byte 32 0) hi))           ; LLIHF
    (s390-ril c #xc09 r (ldb (byte 32 0) (+ lo lo)))))  ; IILF

(defun s390-branch (c mask label)
  ;; BRCL with a relative fixup. Mask 15 always branches.
  (octets c #xc0 (logior (ash mask 4) 4))
  (reference c 0 label))

(defun s390-call-helper (c offset)
  ;; The ELF ABI requires a 160-byte register save area at the stack
  ;; pointer of every C call. R1 holds the helper address.
  (s390-lg c 1 offset 13)
  (s390-aghi c +s390-sp+ -160)
  (s390-rr c #x0d +s390-link+ 1)                       ; BASR R14,R1
  (s390-aghi c +s390-sp+ 160))

;;; T1 profiling. R8 points into the body's non-executable profile page
;;; and R9 holds the heat. Aligned load, add and store deliberately
;;; permit lost increments but never wrap a saturated counter. Sampled
;;; kinds call a private stub when the heat reaches the next threshold.
;;; Stubs preserve R0-R7, so operands, arguments and the count survive.

(defun s390-profile (c kind site)
  (let ((sample (or (= kind +profile-call+) (= kind +profile-branch+) (= kind +profile-tags+)
                    (= kind +profile-layout+) (= kind +profile-trips+))))
    (octets c #xc0 #x80)                                 ; LARL R8,site
    (reference c kind site)
    (octets c #x58 #x90 #x80 0)                          ; L R9,0(R8)
    (s390-ril c #xc2f 9 -1)                              ; CLFI R9,X'FFFFFFFF'
    (s390-ri c #xa74 8 (if sample 13 6))                 ; BRC 8 over the update
    (s390-ri c #xa7a 9 1)                                ; AHI R9,1
    (octets c #x50 #x90 #x80 0)                          ; ST R9,0(R8)
    (when sample
      (let ((stub (or (assoc kind (body-code-profile-stubs c))
                      (first (push (cons kind (gensym)) (body-code-profile-stubs c))))))
        (octets c #x55 #x90 #x80 4)                      ; CL R9,4(R8)
        (s390-ri c #xa74 4 5)                            ; BRC 4 over the call
        (octets c #xc0 #xe5)                             ; BRASL R14,stub
        (reference c +profile-sample+ (cdr stub))))))

(defun s390-profile-stubs (c)
  ;; Private, non-collecting leaf entries reached with BRASL R14. Keys
  ;; go in R10. No pointer escapes into the profile page.
  (when (body-code-profile-stubs c)
    (let ((record (gensym)) (histogram (gensym)) (done (gensym)) (hits nil))
      (flet ((jump (mask label) (s390-branch c mask label))
             (advance (warm)
               ;; The same 32-bit LCG and interval as x86-64.
               (multiple-value-bind (shift minimum) (sample-spacing warm)
                 (octets c #x58 #xc0 #x80 +profile-seed+)        ; L R12,seed
                 (s390-ril c #xc21 12 +sample-multiplier+)        ; MSFI
                 (s390-ril c #xc29 12 +sample-increment+)         ; AFI
                 (octets c #x50 #xc0 #x80 +profile-seed+)         ; ST R12,seed
                 (octets c #x88 #xc0 0 shift)                     ; SRL R12,shift
                 (octets c #x1a #xc9)                             ; AR R12,R9
                 (s390-ri c #xa7a 12 minimum)                     ; AHI R12,minimum
                 (octets c #x50 #xc0 #x80 4)))                    ; ST R12,4(R8)
             (bump (offset)
               (octets c #xeb 1 #x80 offset 0 #x6a)))             ; ASI offset(R8),1
        (loop for (kind . label) in (body-code-profile-stubs c) do
          (mark-label c label)
          (cond
            ((= kind +profile-call+)
             ;; The callable is in R1 between its slot load and the call.
             (s390-lg c 10 (- +callable-version-offset+ +callable-tag+) 1))
            ((= kind +profile-layout+)
             ;; Token one denotes a non-heap operand. Read only the layout
             ;; half of the header after checking the tag.
             (s390-lghi c 10 1)
             (s390-lghi c 12 +tag-mask+)
             (s390-rre c #xb980 12 2)                            ; NGR R12,R2
             (s390-ri c #xa7f 12 +heap-tag+)                     ; CGHI
             (jump 7 record)
             (s390-rxy c #xe316 10 (- 4 +heap-tag+) 2)           ; LLGF R10
             (s390-aghi c 10 1))
            ((= kind +profile-trips+)
             ;; R2 is the tagged completed count at the taken exit. Keys
             ;; are 1 (zero), 2 (1..3), 3 (4..15) and 4 (16 or more).
             (s390-lghi c 10 4)
             (dolist (threshold (trip-thresholds))
               (let ((reached (gensym)))
                 (s390-ril c #xc2e 2 (* 2 threshold))            ; CLGFI
                 (jump 10 reached)
                 (s390-aghi c 10 -1)
                 (mark-label c reached))))
            ((= kind +profile-tags+)
             ;; Normalize every even low nibble to fixnum tag zero.
             (flet ((nibble (reg from)
                      (let ((odd (gensym)))
                        (s390-lghi c reg +tag-mask+)
                        (s390-rre c #xb980 reg from)             ; NGR
                        (s390-ri c #xa71 reg 1)                  ; TMLL
                        (jump 7 odd)
                        (s390-lghi c reg 0)
                        (mark-label c odd))))
               (nibble 10 2)
               (nibble 12 3)
               (octets c #xeb #xaa 0 4 0 #x0d)                   ; SLLG R10,R10,4
               (s390-rre c #xb981 10 12)                         ; OGR
               (s390-aghi c 10 1)))
            (t
             (assert (= kind +profile-branch+))
             ;; Only the branch sampler pays for the warmup test.
             (s390-ril c #xc2f 9 +branch-warm-visits+)           ; CLFI R9
             (jump 10 record)
             (advance t)
             (jump 15 histogram)))
          (unless (= kind +profile-branch+) (jump 15 record)))
        (mark-label c record)
        (advance nil)
        (mark-label c histogram)
        (dotimes (i 4)
          (let ((hit (gensym)) (next (gensym)) (key (+ +profile-keys+ (* i 8))))
            (push (cons hit (+ +profile-counts+ (* i 4))) hits)
            (s390-lg c 12 key 8)
            (s390-rre c #xb920 12 10)                            ; CGR
            (jump 8 hit)
            (s390-rre c #xb902 12 12)                            ; LTGR
            (jump 7 next)
            ;; Only a first observation competes to claim a zero key.
            (octets c #xeb #xca #x80 key 0 #x30)                 ; CSG R12,R10,key(R8)
            (jump 8 hit)
            (s390-rre c #xb920 12 10)
            (jump 8 hit)
            (mark-label c next)))
        (bump +profile-other+)
        (jump 15 done)
        (loop for (label . count) in hits do
          (mark-label c label)
          (bump count)
          (jump 15 done))
        (mark-label c done)
        (s390-rr c #x07 15 +s390-link+)))))                     ; BR R14

(defun s390-capture (c)
  ;; capture(exec, a, b, n, c) publishes the results in R2, R3 and R4
  ;; and the count in R0. Move them into C argument order first.
  (s390-lgr c 6 4)
  (s390-lgr c 4 3)
  (s390-lgr c 3 2)
  (s390-lgr c 5 0)
  (s390-lgr c 2 13)
  (s390-call-helper c +exec-capture+))

(defun s390-peek-primary (c)
  (s390-lgr c 2 13)
  (s390-call-helper c +exec-peek-primary+))

(defun s390-restore (c)
  ;; restore(exec) returns the saved prefix: count, then three results.
  (s390-lgr c 2 13)
  (s390-call-helper c +exec-restore+))

(defun s390-saved-results (c)
  (s390-restore c)
  (s390-lg c 0 0 2)
  (s390-lg c 3 16 2)
  (s390-lg c 4 24 2)
  (s390-lg c 2 8 2))

(defun s390-epilogue (c status)
  (s390-lghi c 9 status)
  (s390-lgr c +s390-sp+ +s390-fp+)
  (s390-lg c +s390-link+ 8 +s390-sp+)
  (s390-lg c +s390-fp+ 0 +s390-sp+)
  (s390-aghi c +s390-sp+ 16)
  (s390-rr c #x07 15 +s390-link+))                     ; BR R14

;;; A body entered with the wrong number of arguments. The key helper's
;;; arity mode, key(exec, 4, words, 2), runs the Lisp signaller nested at
;;; the caller's call site, given the caller's frame and return PC from
;;; this frame's link. It leaves the handler's transfer or the arity code
;;; pending, as on x86-64 (EMIT-ARITY-SIGNAL).
(defun s390-arity-signal (c)
  (s390-aghi c +s390-sp+ -16)
  (s390-lg c 1 0 +s390-fp+)
  (s390-stg c 1 0 +s390-sp+)
  (s390-lg c 1 +word+ +s390-fp+)
  (s390-stg c 1 +word+ +s390-sp+)
  (s390-lgr c 4 +s390-sp+)
  (s390-lghi c 3 4)
  (s390-lghi c 5 2)
  (s390-lgr c 2 13)
  (s390-call-helper c +exec-key+)
  (s390-aghi c +s390-sp+ 16))

;;; R2 holds the counter and R3 the limit of a counted loop that failed
;;; the fixnum test. A fixnum limit means the counter overflowed. A
;;; bignum limit is beyond every fixnum, so its sign decides. Anything
;;; else is not an integer, as with EMIT-LIMIT-STUBS on x86-64.
(defun s390-limit-stubs (c)
  ;; REG holds the limit. Only R2 and R8 are free in assigned code.
  (loop for (label op done resume bad-number bad-type reg) in (reverse (body-code-limit-stubs c)) do
    (let ((negative (gensym)) (other (gensym)))
      (mark-label c label)
      (s390-ri c #xa71 reg +fixnum-mask+)                ; TMLL
      (s390-branch c 8 bad-number)
      (unless (= reg 2) (s390-lgr c 2 reg))
      (s390-check-tag c +heap-tag+ other)
      (s390-layout c 2 +heap-tag+)
      (s390-ril c #xc2f 8 +bignum-layout+)               ; CLFI
      (s390-branch c 7 other)
      ;; The tagged signed limb count.
      (s390-lg c 8 (- 8 +heap-tag+) 2)
      (s390-rre c #xb902 8 8)                            ; LTGR
      (s390-branch c 4 negative)
      (s390-branch c 15 (if (eq op :exit-ge) resume done))
      (mark-label c negative)
      (s390-branch c 15 (if (eq op :exit-ge) done resume))
      (mark-label c other)
      (s390-branch c 15 (if (body-code-runtime-ok c)
                            (runtime-failure-label c +runtime-integer-error+)
                            bad-type)))))

;;; R2 failed a type check. Run the Lisp signaller nested at this frame
;;; through runtime_error(exec, fp, pc, kind, datum), a poll-shaped site
;;; whose map covers every home: only dense T1 frames use it. A handler's
;;; transfer leaves its token pending, otherwise the type error code
;;; does, as with EMIT-RUNTIME-FAILURE-STUBS on x86-64.
(defun s390-runtime-failure-stubs (c transfer)
  (loop for (kind . label) in (reverse (body-code-runtime-failures c)) do
    (let ((return (gensym)))
      (mark-label c label)
      (s390-lgr c 6 2)
      (s390-lghi c 5 (* 2 kind))
      (s390-lg c 1 +exec-runtime-error+ 13)
      (s390-lgr c 2 13)
      (s390-lgr c 3 +s390-fp+)
      (octets c #xc0 (logior (ash 4 4) 0))               ; LARL R4
      (reference c 3 return)
      (s390-aghi c +s390-sp+ -160)
      (s390-rr c #x0d +s390-link+ 1)                     ; BASR R14,R1
      (mark-label c return)
      (push (logior #x80000000 (pc c)) (body-code-calls c))
      (s390-aghi c +s390-sp+ 160)
      ;; The loader expects the poll status test after every such site.
      (s390-rre c #xb902 2 2)                            ; LTGR
      (s390-branch c 7 transfer)
      (s390-branch c 15 transfer))))

;;; At the transfer label of a frame with handlers or bindings: an error
;;; code still pending from a failed check or helper becomes its Lisp
;;; condition here, in this frame's dynamic context, through a
;;; poll-shaped runtime_error(exec, fp, pc, 16 + code, nil) site whose map
;;; covers every home. A handler's transfer comes back to TRANSFER; an
;;; unhandled signal leaves the code, as on x86-64 (EMIT-PENDING-CONVERSION).
(defun s390-pending-conversion (c transfer)
  (let ((skip (gensym)) (return (gensym)))
    (s390-lg c 5 +exec-pending+ 13)
    (s390-rre c #xb902 5 5)                              ; LTGR R5,R5
    (s390-branch c 8 skip)
    (s390-ril c #xc2e 5 9)                               ; CLGFI R5,9: the largest code
    (s390-branch c 2 skip)
    (s390-ri c #xa7f 5 6)                                ; CGHI R5,6: DELIVER is a transfer
    (s390-branch c 8 skip)
    (s390-aghi c 5 16)
    (s390-rre c #xb908 5 5)                              ; AGR R5,R5: fixnum 16+code
    (s390-lg c 6 +exec-nil+ 13)
    (s390-lg c 1 +exec-runtime-error+ 13)
    (s390-lgr c 2 13)
    (s390-lgr c 3 +s390-fp+)
    (octets c #xc0 (logior (ash 4 4) 0))                 ; LARL R4
    (reference c 3 return)
    (s390-aghi c +s390-sp+ -160)
    (s390-rr c #x0d +s390-link+ 1)                       ; BASR R14,R1
    (mark-label c return)
    (push (logior #x80000000 (pc c)) (body-code-calls c))
    (s390-aghi c +s390-sp+ 160)
    (s390-rre c #xb902 2 2)                              ; LTGR
    (s390-branch c 7 transfer)
    (mark-label c skip)))

;;; Execution fields the inline float checks read. Asserted in code.rs.
(defconstant +s390x-exec-fp-traps+ 664)
(defconstant +s390x-exec-fp-fault+ 668)

(defun s390-tceb (c fpr classes)
  ;; TCEB FPR,CLASSES: CC1 when the short BFP value is in a class.
  (octets c #xed (ash fpr 4) (ldb (byte 4 8) classes) (ldb (byte 8 0) classes) 0 #x10))

;;; FPR R holds a single-float sum or product of A and B. s390x runs with
;;; FPC traps masked, so derive the IEEE exception as x86-64 hardware
;;; would raise it: a NaN from non-NaN operands is invalid (1) and an
;;; infinity from finite operands is overflow (8). When that trap is
;;; enabled, record the fault for %SIGNAL-RUNTIME-ERROR and branch to
;;; FAILURE. Otherwise keep the IEEE result. R2 is scratch.
(defun s390-single-fault-check (c r a b failure)
  (let ((done (gensym)) (nan (gensym)))
    (labels ((skip-if (fpr classes) (s390-tceb c fpr classes) (s390-branch c 4 done))
             (field (offset)
               (list (logior #xd0 (ldb (byte 4 8) offset)) (ldb (byte 8 0) offset)))
             (trap (code)
               ;; TM traps+3,CODE sets CC0 when the trap is masked.
               (apply #'octets c #x91 code (field (+ 3 +s390x-exec-fp-traps+)))
               (s390-branch c 8 done)
               (s390-lghi c 2 code)
               (apply #'octets c #x50 #x20 (field +s390x-exec-fp-fault+)) ; ST R2,fault
               (s390-branch c 15 failure)))
      (s390-tceb c r #x3f)                               ; infinity or NaN
      (s390-branch c 8 done)
      (s390-tceb c r #x0f)                               ; NaN
      (s390-branch c 4 nan)
      (skip-if a #x3f)
      (skip-if b #x3f)
      (trap 8)
      (mark-label c nan)
      (skip-if a #x0f)
      (skip-if b #x0f)
      (trap 1))
    (mark-label c done)))

(defun s390-check-tag (c tag failure)
  ;; R8 = R2 & tag mask. Branch to FAILURE unless it equals TAG.
  (s390-lghi c 8 +tag-mask+)
  (s390-rre c #xb980 8 2)                                ; NGR
  (s390-ri c #xa7f 8 tag)                                ; CGHI
  (s390-branch c 7 failure))

(defun s390-layout (c reg tag)
  ;; Headers are WORDS<<32 | LAYOUT. On big-endian the layout half is
  ;; the second word of the header, four bytes in.
  (s390-rxy c #xe316 8 (- 4 tag) reg))                   ; LLGF R8

(defun s390-compare-nil (c reg)
  (s390-rxy c #xe321 reg +exec-nil+ 13))                 ; CLG

;; RISBG R1,R2,I3,I4|zero,I5: rotate R2 left I5 and insert bits I3..I4,
;; clearing the rest. It keeps every other register intact.
(defun s390-risbg (c r1 r2 start end rotate)
  (octets c #xec (logior (ash r1 4) r2) start (logior #x80 end) rotate #x55))

(defun s390-single-cast (c op failure)
  ;; R2 holds the operand. A tagged unsigned word is in [0, 2^33) and
  ;; even. Integer shifts preserve every NaN payload, signaling ones too.
  (ecase op
    (:bits-single
     (s390-ri c #xa71 2 +fixnum-mask+)                   ; TMLL
     (s390-branch c 7 failure)
     (octets c #xeb #x82 0 33 0 #x0c)                    ; SRLG R8,R2,33
     (s390-rre c #xb902 8 8)                             ; LTGR
     (s390-branch c 7 failure)
     (octets c #xeb #x22 0 31 0 #x0d)                    ; SLLG R2,R2,31
     (s390-ril c #xc09 2 +single-tag+))                  ; IILF
    (:single-bits
     (s390-ril c #xc2f 2 +single-tag+)                   ; CLFI low word
     (s390-branch c 7 failure)
     (octets c #xeb #x22 0 31 0 #x0c))))                 ; SRLG R2,R2,31

(defun s390-bit-address (c)
  ;; R8 holds the tagged index 2I. Leave the byte offset I/8 in R8 and
  ;; the bit number I mod 8 in R0. Bit I is bit I mod 8 of byte I/8,
  ;; counting from the least significant bit, as on x86-64.
  (octets c #xeb #x88 0 1 0 #x0c)                        ; SRLG R8,R8,1
  (s390-risbg c 0 8 61 63 0)                             ; R0 = I & 7
  (octets c #xeb #x88 0 3 0 #x0c))                       ; SRLG R8,R8,3

(defun s390-check-simple-string (c failure)
  (s390-check-tag c +heap-tag+ failure)
  (assert (= (1+ +string-layout+) +latin1-string-layout+ (1- +bmp-string-layout+)))
  (s390-layout c 2 +heap-tag+)
  (s390-ril c #xc2b 8 (- +string-layout+))               ; ALFI
  (s390-ril c #xc2f 8 3)                                 ; CLFI
  (s390-branch c 10 failure))                            ; not low

(defun s390-integer-helper (c operation transfer)
  ;; Noncollecting arithmetic(exec, R2, R3, OPERATION) with the original
  ;; tagged operands. It returns the exact integer in R2 or leaves a
  ;; pending type error.
  (s390-lgr c 4 3)
  (s390-lgr c 3 2)
  (s390-lgr c 2 13)
  (s390-lghi c 5 operation)
  (s390-call-helper c +exec-arithmetic+)
  (s390-sil c #xe558 +exec-pending+ 13 0)                ; CGHSI
  (s390-branch c 7 transfer))

(defun s390-fixnum-pair (c failure)
  ;; Both R2 and R3 are fixnums when neither low tag bit is set.
  (s390-lgr c 8 2)
  (s390-rre c #xb981 8 3)                                ; OGR
  (s390-ri c #xa71 8 +fixnum-mask+)                      ; TMLL
  (s390-branch c 7 failure))

;;; Arrays and structures. R2 carries the object and result, R8 the
;;; tagged index and R3 a second value, like RAX, R11 and RDX on
;;; x86-64. Payloads start 16 bytes into the object. Elements load at
;;; their natural width, which matches the memory-order string packing.

(defun s390-home-disp (home homes)
  (assert (<= 0 home (1- homes)))
  (- (* +word+ (1+ home))))

(defun s390-fixnum-guard (c low high miss)
  ;; R2 carries the operand. After the tag check an unsigned range
  ;; test of the offset value also rejects values below LOW.
  (check-type low (signed-byte 63))
  (check-type high (signed-byte 63))
  (assert (<= low high))
  (s390-ri c #xa71 2 +fixnum-mask+)                      ; TMLL
  (s390-branch c 7 miss)
  (unless (and (= low -4611686018427387904) (= high 4611686018427387903))
    (unless (zerop low)
      (s390-load-tagged-difference c 8 low)
      (s390-rre c #xb909 2 8))                           ; SGR
    (s390-load-tagged-difference c 8 high low)
    (s390-rre c #xb921 8 2)                              ; CLGR
    (s390-branch c 4 miss)))

(defun s390-unwrap-vector (c &optional size-done logical)
  ;; Type predicates follow the entire descriptor chain. Size queries
  ;; stop at the first descriptor: its fill pointer when LOGICAL and
  ;; active, otherwise its size, regardless of any parent's fill.
  (let ((again (gensym)) (plain (gensym)) (capacity (gensym)))
    (mark-label c again)
    (s390-check-tag c +instance-tag+ plain)
    (s390-layout c 2 +instance-tag+)
    (s390-ril c #xc2f 8 +adjustable-vector-layout+)      ; CLFI
    (s390-branch c 7 plain)
    (cond (size-done
           (when logical
             (s390-lg c 8 (- 16 +instance-tag+) 2)
             (s390-compare-nil c 8)
             (s390-branch c 8 capacity)
             (s390-lgr c 2 8)
             (s390-branch c 15 size-done)
             (mark-label c capacity))
           (s390-lg c 2 (- 32 +instance-tag+) 2)
           (s390-branch c 15 size-done))
          (t (s390-lg c 2 (- 8 +instance-tag+) 2)
             (s390-branch c 15 again)))
    (mark-label c plain)))

(defun s390-resolve-array-index (c load-index failure)
  ;; Leave the physical owner in R2 and a tagged index in R8. Each
  ;; descriptor bounds the index by its size and may add a displaced
  ;; fixnum offset. R0 is scratch, so the index in R8 survives.
  (let ((wrapper (gensym)) (again (gensym)) (owned (gensym)) (done (gensym)))
    (s390-check-tag c +heap-tag+ wrapper)               ; R8 = low tag
    (funcall load-index)
    (s390-branch c 15 done)
    (mark-label c wrapper)
    (s390-ri c #xa7f 8 +instance-tag+)                   ; CGHI R8,instance
    (s390-branch c 7 failure)
    (funcall load-index)
    (mark-label c again)
    (s390-rxy c #xe316 0 (- 4 +instance-tag+) 2)         ; LLGF R0,layout
    (s390-ril c #xc2f 0 +adjustable-vector-layout+)      ; CLFI
    (s390-branch c 7 failure)
    (s390-rxy c #xe321 8 (- 32 +instance-tag+) 2)        ; CLG R8,size
    (s390-branch c 10 failure)                           ; not low
    ;; NIL is odd. Only displaced descriptors hold a fixnum offset, whose
    ;; low byte is the last of its big-endian word.
    (let ((d (- 47 +instance-tag+)))                     ; TM D(R2),1
      (octets c #x91 +fixnum-mask+ (logior #x20 (ldb (byte 4 8) d)) (ldb (byte 8 0) d)))
    (s390-branch c 7 owned)
    (s390-rxy c #xe308 8 (- 40 +instance-tag+) 2)        ; AG R8,offset
    (mark-label c owned)
    (assert (and (= 0 (logand 2 +instance-tag+)) (= 2 (logand 2 +heap-tag+))))
    (s390-lg c 2 (- 8 +instance-tag+) 2)                 ; storage link
    (s390-ri c #xa71 2 2)                                ; TMLL R2,2
    (s390-branch c 8 again)                              ; another descriptor
    (mark-label c done)))

(defun s390-check-string-layout (c failure)
  ;; The heap tag is already checked. R0 is scratch; R8 keeps the index.
  (s390-rxy c #xe316 0 (- 4 +heap-tag+) 2)               ; LLGF R0,layout
  (s390-ril c #xc2f 0 +string-layout+)                   ; CLFI
  (s390-branch c 4 failure)                              ; below
  (s390-ril c #xc2f 0 +bmp-string-layout+)               ; CLFI
  (s390-branch c 2 failure))                             ; above

(defun s390-check-octet-vector (c failure)
  (s390-unwrap-vector c)
  (s390-check-tag c +heap-tag+ failure)
  (s390-layout c 2 +heap-tag+)
  (s390-ril c #xc2f 8 +octet-vector-layout+)
  (s390-branch c 7 failure))

(defun s390-check-array-index (c load-index failure)
  (funcall load-index)                                   ; R8 = tagged index
  (s390-ri c #xa71 8 +fixnum-mask+)                      ; TMLL
  (s390-branch c 7 failure)
  ;; Unsigned comparison with the tagged length rejects negatives too.
  (s390-rxy c #xe321 8 (- 8 +heap-tag+) 2)               ; CLG
  (s390-branch c 10 failure))

(defun s390-array-payload (c layout)
  ;; R2 is the checked owner and R8 the tagged index 2I. The element
  ;; replaces R2 before any safepoint can see an interior address.
  (let ((disp (- 16 +heap-tag+)))
    (cond ((= layout +simple-vector-layout+)
           (octets c #xeb #x88 0 2 0 #x0d)                ; SLLG R8,R8,2
           (s390-rxy c #xe304 2 disp 2 8))                ; LG
          ((= layout +string-layout+)
           (octets c #xeb #x88 0 1 0 #x0d)                ; SLLG R8,R8,1
           (s390-rxy c #xe316 2 disp 2 8))                ; LLGF
          ((= layout +i16-vector-layout+) (s390-rxy c #xe315 2 disp 2 8)) ; LGH
        ((or (= layout +bmp-string-layout+) (= layout +u16-vector-layout+))
           (s390-rxy c #xe391 2 disp 2 8))                ; LLGH
          ((= layout +bit-vector-layout+)
           (s390-bit-address c)
           (s390-rxy c #xe390 2 disp 2 8)                 ; LLGC
           (s390-lgr c 8 0)
           (octets c #xeb #x22 #x80 0 0 #x0c)             ; SRLG R2,R2,0(R8)
           (s390-risbg c 2 2 63 63 0))                    ; R2 &= 1
          (t (assert (or (= layout +latin1-string-layout+) (= layout +octet-vector-layout+)))
             (octets c #xeb #x88 0 1 0 #x0c)              ; SRLG R8,R8,1
             (s390-rxy c #xe390 2 disp 2 8)))))           ; LLGC

(defun s390-array-tag (c layout)
  (cond ((or (= layout +octet-vector-layout+) (= layout +u16-vector-layout+) (= layout +i16-vector-layout+) (= layout +bit-vector-layout+))
         (octets c #xeb #x22 0 1 0 #x0d))                 ; SLLG R2,R2,1
        ((/= layout +simple-vector-layout+)
         (octets c #xeb #x22 0 4 0 #x0d)                  ; SLLG R2,R2,4
         (s390-ri c #xa5b 2 +character-tag+))))           ; OILL

(defun s390-string-ref (c load-index failure &optional unwrapped)
  (unless unwrapped (s390-resolve-array-index c load-index failure))
  (let ((narrow (gensym)) (medium (gensym)) (tag (gensym)))
    (flet ((if-layout (layout label)
             (s390-layout c 2 +heap-tag+)
             (s390-ril c #xc2f 8 layout)
             (s390-branch c 8 label)))
      (s390-check-string-layout c failure)
      (s390-check-array-index c (lambda ()) failure)
      ;; The layout tests reuse R8, so park the index in R0. R0 is outside
      ;; the register bank, so specialized code keeps its allocated values.
      (s390-lgr c 0 8)
      (if-layout +latin1-string-layout+ narrow)
      (if-layout +bmp-string-layout+ medium)
      (s390-lgr c 8 0)
      (s390-array-payload c +string-layout+)
      (s390-branch c 15 tag)
      (mark-label c medium)
      (s390-lgr c 8 0)
      (s390-array-payload c +bmp-string-layout+)
      (s390-branch c 15 tag)
      (mark-label c narrow)
      (s390-lgr c 8 0)
      (s390-array-payload c +latin1-string-layout+)
      (mark-label c tag)
      (s390-array-tag c +string-layout+))))

(defun s390-buffer-call (c helper plan inputs homes transfer &key owner-in-r2)
  ;; Noncollecting helper(exec, plan, words, count). Live words are in
  ;; their homes. The words form a temporary slice at SP in source order.
  (let* ((n (length inputs)) (reserve (* 16 (ceiling n 2))))
    (when (plusp reserve) (s390-aghi c +s390-sp+ (- reserve)))
    ;; The resolved physical owner and tagged index replace the first two.
    (when owner-in-r2
      (s390-stg c 2 0 +s390-sp+)
      (s390-stg c 8 +word+ +s390-sp+))
    (loop for h in (if owner-in-r2 (cddr inputs) inputs)
          for offset from (if owner-in-r2 (* 2 +word+) 0) by +word+
          do (s390-lg c 3 (s390-home-disp h homes) +s390-fp+)
             (s390-stg c 3 offset +s390-sp+))
    (s390-lgr c 4 +s390-sp+)
    (s390-load-constant c 3 plan)
    (s390-lghi c 5 n)
    (s390-lgr c 2 13)
    (s390-call-helper c helper)
    (when (plusp reserve) (s390-aghi c +s390-sp+ reserve))
    (if (or (= helper +exec-symbol-cell+) (= helper +exec-process-env+) (= helper +exec-key+))
        ;; Symbol cells, file offsets, bytes and integer kernels can
        ;; return tagged zero.
        (progn (s390-sil c #xe558 +exec-pending+ 13 0)  ; CGHSI
               (s390-branch c 7 transfer))
        (progn (s390-rre c #xb902 2 2)                   ; LTGR
               (s390-branch c 8 transfer)))))            ; zero means transfer

(defun s390-check-double (c reg failure)
  ;; REG holds a boxed double-float, or branch to FAILURE. R1 is scratch.
  (s390-lghi c 1 +tag-mask+)
  (s390-rre c #xb980 1 reg)                              ; NGR R1,REG
  (s390-ri c #xa7f 1 +heap-tag+)                         ; CGHI
  (s390-branch c 7 failure)
  (s390-rxy c #xe316 1 (- 4 +heap-tag+) reg)             ; LLGF R1: layout
  (s390-ril c #xc2f 1 +double-layout+)                   ; CLFI
  (s390-branch c 7 failure))

(defun s390-box-raw-double (c transfer)
  ;; R0 holds the raw binary64 payload. Pass its two halves as tagged
  ;; words to the noncollecting constructor. No interior pointer
  ;; survives the call.
  (s390-aghi c +s390-sp+ -16)
  (s390-rre c #xb916 4 0)                                ; LLGFR R4,R0 (low half)
  (octets c #xeb #x44 0 1 0 #x0d)                        ; SLLG R4,R4,1
  (s390-stg c 4 0 +s390-sp+)
  (octets c #xeb #x40 0 #x20 0 #x0c)                     ; SRLG R4,R0,32
  (octets c #xeb #x44 0 1 0 #x0d)                        ; SLLG R4,R4,1
  (s390-stg c 4 +word+ +s390-sp+)
  ;; instance(exec, layout, words, count)
  (s390-lghi c 3 +double-layout+)
  (s390-lgr c 4 +s390-sp+)
  (s390-lghi c 5 2)
  (s390-lgr c 2 13)
  (s390-call-helper c +exec-instance+)
  (s390-aghi c +s390-sp+ 16)
  (s390-rre c #xb902 2 2)                                ; LTGR
  (s390-branch c 8 transfer))                            ; zero means transfer

(defun s390-vector-access (c op load-index failure
                           &key strings store-word store-character load-byte logical transfer)
  ;; Both vector layouts have a tagged length. No interior address
  ;; survives a poll. Only tagged writes need the remembered-set helper.
  (let ((words (gensym)) (done (gensym)))
    (labels ((if-layout (layout label)
               ;; R8 holds the resolved index; test the layout in R0.
               (s390-rxy c #xe316 0 (- 4 +heap-tag+) 2) ; LLGF R0
               (s390-ril c #xc2f 0 layout)
               (s390-branch c 8 label))
             (index () (s390-check-array-index c (lambda ()) failure)))
      (case op
        (:array-size (s390-unwrap-vector c done logical) (s390-check-tag c +heap-tag+ failure))
        ((:svref :svstore) (s390-check-tag c +heap-tag+ failure) (funcall load-index))
        (otherwise (s390-resolve-array-index c load-index failure)))
      (when (eq op :char-store) (s390-check-string-layout c failure))
      (if-layout +simple-vector-layout+ words)
      (case op
        (:array-size
         (if-layout +bit-vector-layout+ words)
         (if-layout +octet-vector-layout+ words)
         (if-layout +u16-vector-layout+ words)
         (if-layout +i16-vector-layout+ words)
         (if-layout +packed-vector-layout+ words)
         (if-layout +double-vector-layout+ words)
         (s390-check-simple-string c failure))
        ((:svref :svstore) (s390-branch c 15 failure))
        (otherwise
         (let ((octets (gensym)) (u16s (gensym)) (i16s (gensym)) (packed (gensym)) (bits (gensym)) (doubles (gensym)))
           (if-layout +double-vector-layout+ doubles)
           (if-layout +bit-vector-layout+ bits)
           (if-layout +octet-vector-layout+ octets)
           (if-layout +u16-vector-layout+ u16s)
           (if-layout +i16-vector-layout+ i16s)
           (when (member op '(:aref :store))
             (if-layout +packed-vector-layout+ packed))
           (cond (strings (s390-string-ref c load-index failure t) (s390-branch c 15 done))
                 (store-character
                  (s390-check-string-layout c failure)
                  (index)
                  (funcall store-character)
                  (s390-branch c 15 done))
                 (t (s390-branch c 15 failure)))
           (mark-label c packed)
           (index)
           (cond
             ((or load-byte transfer)
                (if load-byte
                    (progn (funcall load-byte) (s390-lgr c 5 3))
                    (s390-lghi c 5 +reserved-tag+))
                (s390-lgr c 4 8)
                (s390-lgr c 3 2)
                (s390-lgr c 2 13)
                (s390-call-helper c +exec-packed+)
                (if load-byte
                    (progn (s390-rre c #xb902 2 2) (s390-branch c 8 failure))
                    (progn (s390-sil c #xe558 +exec-pending+ 13 0)
                           (s390-branch c 7 transfer)))
                (s390-branch c 15 done))
             (t (s390-branch c 15 failure)))
           (mark-label c bits)
           (index)
           (if load-byte
               (let ((clear (gensym)) (write (gensym)))
                 ;; Store only tagged 0 or 1. R0, R1 and R3-R5 are free:
                 ;; stores happen only in templates, with values in homes.
                 (funcall load-byte)                      ; R3 = tagged value
                 (s390-ri c #xa7f 3 2)                    ; CGHI R3,2
                 (s390-branch c 8 write)
                 (s390-rre c #xb902 3 3)                  ; LTGR
                 (s390-branch c 7 failure)
                 (mark-label c write)
                 (s390-bit-address c)
                 (s390-rxy c #xe390 5 (- 16 +heap-tag+) 2 8) ; LLGC R5
                 (s390-lgr c 4 0)
                 (s390-lghi c 1 1)
                 (octets c #xeb #x11 #x40 0 0 #x0d)       ; SLLG R1,R1,0(R4)
                 (s390-rre c #xb902 3 3)                  ; LTGR R3
                 (s390-branch c 8 clear)
                 (s390-rre c #xb981 5 1)                  ; OGR R5,R1
                 (s390-rxy c #xe372 5 (- 16 +heap-tag+) 2 8) ; STCY
                 (s390-branch c 15 done)
                 (mark-label c clear)
                 (s390-ril c #xc07 1 -1)                  ; XILF: invert low word
                 (s390-rre c #xb980 5 1)                  ; NGR R5,R1
                 (s390-rxy c #xe372 5 (- 16 +heap-tag+) 2 8)) ; STCY
               (progn
                 (s390-array-payload c +bit-vector-layout+)
                 (s390-array-tag c +bit-vector-layout+)))
           (s390-branch c 15 done)
           (dolist (layout (list +u16-vector-layout+ +i16-vector-layout+))
             (let ((signed (= layout +i16-vector-layout+)))
               (mark-label c (if signed i16s u16s))
               (index)
               (if load-byte
                   (progn
                     (funcall load-byte)                      ; R3 = tagged value
                     ;; Bias only for the unsigned range check.
                     (when signed
                       (s390-ril c #xc28 3 65536)) ; AGFI R3,65536
                     (s390-ri c #xa71 3 +fixnum-mask+)
                     (s390-branch c 7 failure)
                     (s390-ril c #xc2e 3 131070)                 ; CLGFI
                     (s390-branch c 2 failure)
                     (when signed (s390-ril c #xc28 3 -65536))
                     (octets c #xeb #x33 0 1 0 #x0c)          ; SRLG R3,R3,1
                     (s390-rxy c #xe370 3 (- 16 +heap-tag+) 2 8)) ; STHY
                   (progn
                     (s390-array-payload c layout)
                     (s390-array-tag c layout)))
               (s390-branch c 15 done)))
           (mark-label c octets)
           (index)
           (if load-byte
               (progn
                 (octets c #xeb #x88 0 1 0 #x0c)          ; SRLG R8,R8,1
                 (funcall load-byte)                      ; R3 = tagged value
                 (s390-ri c #xa71 3 +fixnum-mask+)
                 (s390-branch c 7 failure)
                 (s390-ril c #xc2e 3 510)                 ; CLGFI
                 (s390-branch c 2 failure)
                 (octets c #xeb #x33 0 1 0 #x0c)          ; SRLG R3,R3,1
                 (s390-rxy c #xe372 3 (- 16 +heap-tag+) 2 8)) ; STCY
               (progn
                 (s390-array-payload c +octet-vector-layout+)
                 (s390-array-tag c +octet-vector-layout+)))
           (s390-branch c 15 done)
           ;; Packed binary64 elements, eight bytes each, stored as
           ;; native big-endian words. R8 is the tagged index 2I, so the
           ;; byte offset is R8*4.
           (mark-label c doubles)
           (index)
           (if load-byte
               (progn
                 (funcall load-byte)                      ; R3 = boxed double
                 (s390-check-double c 3 failure)
                 (s390-lg c 3 (- 8 +heap-tag+) 3)
                 (octets c #xeb #x18 0 2 0 #x0d)          ; SLLG R1,R8,2
                 (s390-rxy c #xe324 3 (- 16 +heap-tag+) 2 1)) ; STG R3
               (progn
                 (octets c #xeb #x18 0 2 0 #x0d)          ; SLLG R1,R8,2
                 (s390-rxy c #xe304 0 (- 16 +heap-tag+) 2 1) ; LG R0
                 (if transfer (s390-box-raw-double c transfer) (s390-branch c 15 failure))))
           (s390-branch c 15 done))))
      (mark-label c words)
      (if (eq op :array-size)
          (s390-lg c 2 (- 8 +heap-tag+) 2)
          (progn
            (index)
            (if store-word
                (funcall store-word)
                (s390-array-payload c +simple-vector-layout+))))
      (mark-label c done))))

(defun s390-vector-call (c mode inputs homes failure transfer)
  ;; A dense T1 frame reports a bad sequence or size with the object in
  ;; R2 through the runtime-error stubs, as template.lisp does.
  (flet ((load-input (reg h) (s390-lg c reg (s390-home-disp h homes) +s390-fp+))
         (reported (kind) (if (body-code-runtime-ok c) (runtime-failure-label c kind) failure)))
    (ecase mode
      (:length
       (load-input 2 (first inputs))
       (s390-vector-access c :array-size nil (reported +runtime-sequence-error+) :logical t))
      (:require
       (load-input 2 (first inputs))
       (s390-compare-nil c 2)
       (s390-branch c 8 failure))
      (:elements (s390-buffer-call c +exec-vector+ 0 inputs homes transfer))
      (:packed (s390-buffer-call c +exec-vector+ 9 inputs homes transfer))
      (:packed-kind (s390-buffer-call c +exec-vector+ 10 inputs homes transfer))
      ((:fill :octets :u16s :i16s :bits :string :base-string :doubles)
       (assert (= 2 (length inputs)))
       (load-input 2 (first inputs))
       (s390-fixnum-guard c 0 (- #xffffffff 2) (reported +runtime-size-error+))
       (when (eq mode :doubles)
         (load-input 3 (second inputs))
         (s390-check-double c 3 failure))
       (when (member mode '(:octets :u16s :i16s :bits :base-string))
         (load-input 2 (second inputs))
         (s390-fixnum-guard c (if (eq mode :i16s) -32768 0)
                           (ecase mode (:bits 1) ((:octets :base-string) 255) (:u16s 65535) (:i16s 32767)) failure))
       (when (eq mode :string)
         (load-input 2 (second inputs))
         (s390-check-tag c +character-tag+ failure))
       (s390-buffer-call c +exec-vector+ (ecase mode (:fill 1) (:octets 2) (:string 3) (:bits 4) (:doubles 5) (:u16s 6) (:base-string 7) (:i16s 8))
                         inputs homes transfer))
      ((:store :svstore :char-store :schar-store)
       (destructuring-bind (owner index value) inputs
         (load-input 2 owner)
         (when (eq mode :schar-store)
           (s390-check-simple-string c failure)
           (setf mode :char-store))
         (s390-vector-access
          c mode (lambda () (load-input 8 index)) failure
          :store-character
          (lambda ()
            ;; Preserve the resolved owner in R2 and index in R8.
            (load-input 3 value)
            (s390-lghi c 0 +tag-mask+)
            (s390-rre c #xb980 0 3)                      ; NGR
            (s390-ri c #xa7f 0 +character-tag+)          ; CGHI
            (s390-branch c 7 failure)
            (s390-buffer-call c +exec-store-slot+ 1 inputs homes transfer :owner-in-r2 t))
          :load-byte (lambda () (load-input 3 value))
          :store-word (lambda ()
                        (s390-buffer-call c +exec-store-slot+ 0 inputs homes transfer
                                          :owner-in-r2 t)))
         (load-input 2 value))))))

(defun s390-structure (c descriptor inputs homes failure transfer)
  ;; Live inputs are in tagged homes before any helper call. R2 and R8
  ;; are scratch. Every guard precedes the first mutation.
  (destructuring-bind (kind operand variants) descriptor
    (let ((done (gensym)) (miss (if (eq kind :test) (gensym) failure)))
      (labels ((load-argument (home) (s390-lg c 2 (s390-home-disp home homes) +s390-fp+))
               (check-field (home bounds)
                 (when bounds
                   (load-argument home)
                   (case bounds
                     (:octet-vector (s390-check-octet-vector c failure))
                     (:boxed-double (s390-check-double c 2 failure))
                     (otherwise (s390-fixnum-guard c (first bounds) (second bounds) failure)))))
               (dispatch ()
                 (load-argument (first inputs))
                 (s390-check-tag c +instance-tag+ miss)
                 (s390-layout c 2 +instance-tag+)        ; R8 = layout id
                 (let ((handlers nil))
                   (loop for (id payload) in variants
                         for label = (or (cdr (assoc payload handlers :test #'equal))
                                         (cdar (push (cons payload (gensym)) handlers)))
                         do (s390-ril c #xc2f 8 id)       ; CLFI
                            (s390-branch c 8 label))
                   (s390-branch c 15 miss)
                   (loop for (payload . label) in handlers do
                     (mark-label c label)
                     (ecase kind
                       (:test (load-argument (second inputs)))
                       (:read (s390-lg c 2 (- (* +word+ (1+ operand)) +instance-tag+) 2))
                       (:copy
                        ;; Copy the actual layout into an aligned stack
                        ;; slice before borrowing the heap for allocation.
                        (let ((bytes (* 16 (ceiling payload 2))) (copy (gensym)))
                          (s390-aghi c +s390-sp+ (- bytes))
                          ;; BRCTG tests after the body, so an empty layout
                          ;; must not enter the loop.
                          (when (plusp payload)
                            (s390-rxy c #xe371 5 (- 8 +instance-tag+) 2) ; LAY R5
                            (s390-lgr c 6 +s390-sp+)
                            (s390-lghi c 4 payload)
                            (mark-label c copy)
                            (s390-lg c 7 0 5)
                            (s390-stg c 7 0 6)
                            (s390-aghi c 5 +word+)
                            (s390-aghi c 6 +word+)
                            (octets c #xa7 #x47)          ; BRCTG R4,copy
                            (big c (ash (- (gethash copy (body-code-labels c)) (- (pc c) 2)) -1)
                                 2))
                          ;; instance(exec, layout, words, count)
                          (s390-lgr c 3 8)
                          (s390-lgr c 4 +s390-sp+)
                          (s390-lghi c 5 payload)
                          (s390-lgr c 2 13)
                          (s390-call-helper c +exec-instance+)
                          (s390-aghi c +s390-sp+ bytes))
                        (s390-rre c #xb902 2 2)
                        (s390-branch c 8 transfer))
                       (:write
                        (if (eq payload :read-only)
                            (s390-branch c 15 failure)
                            (progn
                              (check-field (second inputs) payload)
                              (s390-buffer-call c +exec-store-slot+ operand inputs homes transfer)
                              (load-argument (second inputs))))))
                     (s390-branch c 15 done)))))
        (if (eq kind :allocate)
            (progn
              (assert (= (length inputs) (length variants)))
              (mapc #'check-field inputs variants)
              (s390-buffer-call c +exec-instance+ operand inputs homes transfer))
            (dispatch))
        (when (eq kind :test)
          (mark-label c miss)
          (s390-lg c 2 +exec-nil+ 13))
        (mark-label c done)))))

;;; Templates shared by T1 and specialized T2. R2 carries the operand
;;; and result unless a lambda list says otherwise. LOAD-SOURCE and
;;; LOAD-KEY style arguments load a value into the register they name.

(defun s390-control (c action index load-key)
  ;; control(exec, owner, action, index, key), owner = FP.
  (s390-lgr c 3 +s390-fp+)
  (s390-load-constant c 4 action)
  (s390-load-constant c 5 index)
  (if load-key (funcall load-key) (s390-load-constant c 6 0))
  (s390-lgr c 2 13)
  (s390-call-helper c +exec-control+))

(defun s390-special (c op index load-key transfer)
  (check-type index (unsigned-byte 32))
  (s390-control c (ecase op (:bind-special +ctrl-bind+) (:write-special +ctrl-write+)
                            (:read-special +ctrl-read+))
                index (unless (eq op :read-special) load-key))
  (s390-sil c #xe558 +exec-pending+ 13 0)                ; CGHSI
  (s390-branch c 7 transfer))

(defun s390-tag-test (c kind load-truth)
  ;; R2 holds the operand. Leave TRUTH or NIL in R2.
  (let ((hit (gensym)) (miss (gensym)) (done (gensym)))
    (flet ((if-nil (label)
             (s390-compare-nil c 2)
             (s390-branch c 8 label)))
      (ecase kind
        (:null (if-nil hit) (s390-branch c 15 miss))
        (:list (s390-check-tag c +list-tag+ miss))
        (:cons (if-nil miss) (s390-check-tag c +list-tag+ miss))
        (:atom (if-nil hit)
               (s390-check-tag c +list-tag+ hit)
               (s390-branch c 15 miss))
        (:character (s390-check-tag c +character-tag+ miss))
        (:function (s390-check-tag c +callable-tag+ miss))
        (:heap (s390-check-tag c +heap-tag+ miss))
        (:single-float (s390-ril c #xc2f 2 +single-tag+) ; CLFI low word
                       (s390-branch c 7 miss))
        (:octet-vector (s390-check-octet-vector c miss))
        (:string (s390-unwrap-vector c) (s390-check-simple-string c miss))
        (:simple-string
         ;; Only a simple NIL vector has a zero adjustable flag.
         (let ((descriptor (gensym)))
           (s390-check-simple-string c descriptor)
           (s390-branch c 15 hit)
           (mark-label c descriptor)
           (s390-check-tag c +instance-tag+ miss)
           (s390-layout c 2 +instance-tag+)
           (s390-ril c #xc2f 8 +adjustable-vector-layout+)
           (s390-branch c 7 miss)
           (s390-sil c #xe558 (- 24 +instance-tag+) 2 0)
           (s390-branch c 7 miss)))
        ((:symbol :simple-vector :ratio :bignum :double-float :complex :bit-vector :simple-bit-vector
          :u16-vector :i16-vector :double-vector)
         (when (member kind '(:bit-vector :u16-vector :i16-vector :double-vector)) (s390-unwrap-vector c))
         (when (eq kind :symbol) (if-nil hit))
         (s390-check-tag c +heap-tag+ miss)
         (s390-layout c 2 +heap-tag+)
         (s390-ril c #xc2f 8 (ecase kind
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
         (s390-branch c 7 miss))))
    (mark-label c hit)
    (funcall load-truth)
    (s390-branch c 15 done)
    (mark-label c miss)
    (s390-lg c 2 +exec-nil+ 13)
    (mark-label c done)))

(defun s390-fixnum-test (c low high load-truth)
  (let ((miss (gensym)) (done (gensym)))
    (s390-fixnum-guard c low high miss)
    (funcall load-truth)
    (s390-branch c 15 done)
    (mark-label c miss)
    (s390-lg c 2 +exec-nil+ 13)
    (mark-label c done)))

(defun s390-code-char (c failure)
  ;; R2 holds a tagged fixnum. Leave its character, or NIL for a
  ;; surrogate, in R2. R8 is scratch.
  (let ((scalar (gensym)) (done (gensym)))
    (s390-fixnum-guard c 0 #x10ffff failure)
    ;; All surrogate code points share the same high bits.
    (octets c #xeb #x82 0 12 0 #x0c)                     ; SRLG R8,R2,12
    (s390-ri c #xa7f 8 27)                               ; CGHI R8,27
    (s390-branch c 7 scalar)
    (s390-lg c 2 +exec-nil+ 13)
    (s390-branch c 15 done)
    (mark-label c scalar)
    (octets c #xeb #x22 0 3 0 #x0d)                      ; SLLG R2,R2,3
    (s390-ri c #xa5b 2 +character-tag+)                  ; OILL
    (mark-label c done)))

(defun s390-char-code (c failure)
  (s390-check-tag c +character-tag+ failure)
  ;; Remove the low tag and leave the scalar shifted once.
  (s390-ril c #xc07 2 +character-tag+)                   ; XILF
  (octets c #xeb #x22 0 3 0 #x0c))                       ; SRLG R2,R2,3

(defun s390-prepare (c tail exhausted)
  ;; prepare(exec, tail) is zero once the packet can hold TAIL.
  (s390-load-constant c 3 tail)
  (s390-lgr c 2 13)
  (s390-call-helper c +exec-prepare+)
  (s390-rre c #xb902 2 2)                                ; LTGR
  (s390-branch c 7 exhausted))

(defun s390-result-tail (c sources grow load-source)
  ;; GROW may call out while every operand is still rooted. Once the
  ;; first tail word is written there is no poll before the return or
  ;; capture.
  (when sources
    (let ((ready (gensym)) (tail (length sources)))
      (assert (< (+ 3 tail) +count-limit+))
      (s390-lg c 8 +exec-capacity+ 13)
      (s390-ril c #xc2e 8 tail)                          ; CLGFI
      (s390-branch c 10 ready)                           ; not low
      (funcall grow tail)
      (mark-label c ready)
      (s390-lg c 8 +exec-scratch+ 13)
      (loop for src in sources for offset from 0 by +word+
            do (funcall load-source 2 src)
               (s390-stg c 2 offset 8)))))

(defun s390-overflow (c inputs load-source)
  ;; Overflow words go below SP in source order, so the callee reads
  ;; argument 6 at 16(FP). Padding sits above. Returns T if any.
  (let* ((tail (nthcdr 6 inputs))
         (reserve (* +word+ (+ (length tail) (if (oddp (length tail)) 1 0)))))
    (assert (<= (length inputs) +stack-argument-limit+))
    (when tail
      (s390-aghi c +s390-sp+ (- reserve))
      (loop for src in tail for k from 0
            do (funcall load-source 2 src)
               (s390-stg c 2 (* +word+ k) +s390-sp+))
      t)))

(defun s390-named-dispatch (c slot transfer frame &optional site)
  ;; A sampled call profiles the callable between its load and the call.
  (octets c #xc4 (logior (ash 1 4) 8))                   ; LGRL R1,slot
  (reference c (if site +profile-slot+ 1) slot)
  (when site (s390-profile c +profile-call+ site))
  (s390-callable-dispatch c transfer frame))

(defun s390-callable-dispatch (c transfer frame)
  ;; R1 holds the callable, R0 the count and R2-R7 the arguments. The
  ;; return map is the instruction after BASR, the address the callee
  ;; saves at 8(FP).
  (s390-lg c 8 (- +entry-offset+ +callable-tag+) 1)
  (s390-rr c #x0d +s390-link+ 8)                         ; BASR R14,R8
  (push (pc c) (body-code-calls c))
  (when frame
    ;; LAY restores the fixed frame without touching CC.
    (s390-rxy c #xe371 +s390-sp+ (- frame) +s390-fp+))
  (s390-rre c #xb902 9 9)                                ; LTGR R9,R9
  (s390-branch c 7 transfer))

(defun s390-count (c n)
  (if (< n #x8000) (s390-lghi c 0 n) (s390-load-constant c 0 n)))

(defun s390-nth-value (c load-index invalid)
  ;; Guard before consuming the packet, so T2 can resume in T1.
  (let ((prefix (gensym)) (missing (gensym)) (done (gensym)))
    (funcall load-index 3)
    (s390-rre c #xb902 3 3)                              ; LTGR
    (s390-branch c 4 invalid)                            ; negative
    (s390-ri c #xa71 3 +fixnum-mask+)                    ; TMLL
    (s390-branch c 7 invalid)
    (s390-restore c)
    (funcall load-index 3)
    (octets c #xeb #x33 0 1 0 #x0c)                      ; SRLG R3,R3,1
    (s390-rxy c #xe321 3 0 2)                            ; CLG R3,0(R2)
    (s390-branch c 10 missing)                           ; index >= count
    (s390-ril c #xc2e 3 3)                               ; CLGFI
    (octets c #xeb #x33 0 3 0 #x0d)                      ; SLLG R3,R3,3
    (s390-branch c 4 prefix)
    (s390-lg c 8 +exec-scratch+ 13)
    (s390-rxy c #xe304 2 (- (* 3 +word+)) 8 3)           ; LG R2,-24(R3,R8)
    (s390-branch c 15 done)
    (mark-label c prefix)
    (s390-rxy c #xe304 2 +word+ 2 3)                     ; LG R2,8(R3,R2)
    (s390-branch c 15 done)
    (mark-label c missing)
    (s390-lg c 2 +exec-nil+ 13)
    (mark-label c done)))

(defun s390-pop-value (c item present store)
  ;; pop_value returns a 16-byte pair. The s390x ELF ABI returns it
  ;; through a buffer the caller passes in R2.
  (s390-lg c 1 +exec-pop-value+ 13)
  (s390-aghi c +s390-sp+ -176)
  (s390-rxy c #xe371 2 160 +s390-sp+)                    ; LAY R2,160(R15)
  (s390-lgr c 3 13)
  (s390-rr c #x0d +s390-link+ 1)
  (s390-lg c 2 160 +s390-sp+)
  (s390-lg c 3 168 +s390-sp+)
  (s390-aghi c +s390-sp+ 176)
  (funcall store item 2)
  (funcall store present 3))

(defun s390-bind-values (c destinations store)
  ;; The restored tail is untraced until every home is filled.
  (s390-restore c)
  (s390-lg c 0 0 2)
  (s390-lg c 8 +exec-scratch+ 13)
  (loop for dst in destinations for i from 0 for ready = (gensym)
        do (s390-lg c 3 +exec-nil+ 13)
           (s390-ril c #xc2e 0 (1+ i))                   ; CLGFI R0
           (s390-branch c 4 ready)                       ; count <= i
           (if (< i 3)
               (s390-lg c 3 (* +word+ (1+ i)) 2)
               (s390-lg c 3 (* +word+ (- i 3)) 8))
           (mark-label c ready)
           (funcall store dst 3)))

(defun s390-combine-values (c groups slot transfer frame &optional site invoke)
  (check-type groups (unsigned-byte 32))
  (check-type slot (or null (unsigned-byte 32)))
  ;; combine(exec, groups, call) returns the spread prefix COUNT,
  ;; A0..A5, then the tail, or zero on transfer.
  (s390-load-constant c 3 groups)
  (s390-lghi c 4 (if (or slot invoke) 1 0))
  (s390-lgr c 2 13)
  (s390-call-helper c +exec-combine+)
  (s390-rre c #xb902 2 2)                                ; LTGR
  (s390-branch c 8 transfer)
  (when (or slot invoke)
    ;; No poll until the callee owns the arguments.
    (let ((ready (gensym)) (stack (gensym)) (copy (gensym)))
      (s390-lgr c 8 2)
      (s390-lg c 0 0 8)
      (s390-ril c #xc2e 0 7)                             ; CLGFI R0,7
      (s390-branch c 4 ready)
      (s390-ril c #xc2e 0 (1+ +stack-argument-limit+))
      (s390-branch c 4 stack)
      ;; Beyond the limit the callee receives the packed vector.
      (s390-aghi c +s390-sp+ -16)
      (s390-lg c 2 (* 7 +word+) 8)
      (s390-stg c 2 0 +s390-sp+)
      (s390-branch c 15 ready)
      (mark-label c stack)
      ;; Reserve COUNT-6 words rounded up to 16 bytes, then copy them
      ;; in order from the lowest address.
      (s390-lgr c 4 0)
      (s390-aghi c 4 -6)
      (octets c #xeb #x34 0 3 0 #x0d)                    ; SLLG R3,R4,3
      (s390-aghi c 3 15)
      (s390-ri c #xa57 3 -16)                            ; NILL R3,0xFFF0
      (s390-rre c #xb909 +s390-sp+ 3)                    ; SGR R15,R3
      (s390-rxy c #xe371 5 (* 7 +word+) 8)               ; LAY R5,56(R8)
      (s390-lgr c 6 +s390-sp+)
      (mark-label c copy)
      (s390-lg c 7 0 5)
      (s390-stg c 7 0 6)
      (s390-aghi c 5 +word+)
      (s390-aghi c 6 +word+)
      (octets c #xa7 #x47)                               ; BRCTG R4,copy
      (big c (ash (- (gethash copy (body-code-labels c)) (- (pc c) 2)) -1) 2)
      (mark-label c ready))
    (loop for reg in (list +s390x-args-0+ +s390x-args-1+ +s390x-args-2+
                           +s390x-args-3+ +s390x-args-4+ +s390x-args-5+)
          for offset from +word+ by +word+
          do (s390-lg c reg offset 8))
    (s390-lg c 0 0 8)
    (if invoke (funcall invoke) (s390-named-dispatch c slot transfer frame site))
    (s390-capture c)))

;; The count is checked before the first load. Beyond the stack argument
;; limit the single incoming word is the tagged packed vector. Every
;; register argument is already in its home, so R2 is free.
(defun s390-incoming (c arity store)
  (let ((packed (> arity +stack-argument-limit+)))
    (when packed (s390-lg c 8 +incoming+ +s390-fp+))
    (loop for i from 6 below arity do
      (if packed
          (s390-lg c 2 (+ (- (* 2 +word+) +heap-tag+) (* +word+ (- i 6))) 8)
          (s390-lg c 2 (+ +incoming+ (* +word+ (- i 6))) +s390-fp+))
      (funcall store i 2))))

(defun s390-spill-environment (c home store)
  ;; R1 still holds the callable. R2-R7 hold arguments, so stage in R8.
  (when home
    (s390-lg c 8 (- +environment-offset+ +callable-tag+) 1)
    (funcall store home 8)))

(defun emit-ranged-entry-s390x (c minimum maximum homes registers store failure rest-p transfer
                                &optional environment)
  ;; Keep the raw count at the frame bottom for the walker. The tagged
  ;; copy is an ordinary input and may die before the first poll.
  (assert (<= 0 minimum (if rest-p maximum (1- maximum))))
  (flet ((compare-count (count mask label)
           (s390-ril c #xc2e 0 count)                   ; CLGFI R0
           (s390-branch c mask label)))
    (compare-count minimum 4 failure)                    ; below MINIMUM
    (compare-count (if rest-p (1- +count-limit+) maximum) 2 failure) ; above
    (s390-stg c 0 0 +s390-sp+)
    (s390-spill-environment c environment store)
    ;; R2-R7 still hold arguments, so stage the count and zeros in R8.
    (s390-lgr c 8 0)
    (s390-rre c #xb908 8 0)                              ; AGR: tagged count
    (funcall store maximum 8)
    (s390-lghi c 8 0)
    (loop for i from minimum below homes
          unless (or (= i maximum) (eql i environment)) do (funcall store i 8))
    (let ((done (gensym)))
      (dotimes (i maximum)
        ;; An omitted register may hold arbitrary bits. No unprovided
        ;; argument, including a stack word, may be read as a Lisp value.
        (when (>= i minimum) (compare-count i 8 done))
        (cond ((< i 6) (funcall store i (elt registers i)))
              (t
               (when (= i 6)
                 (s390-rxy c #xe371 8 +incoming+ +s390-fp+) ; LAY R8,16(R11)
                 (when (or rest-p (> maximum +stack-argument-limit+))
                   (let ((ready (gensym)))
                     (compare-count +stack-argument-limit+ 12 ready) ; not above
                     (s390-lg c 8 0 8)
                     (s390-aghi c 8 (- (* 2 +word+) +heap-tag+))
                     (mark-label c ready))))
               (s390-lg c 2 (* +word+ (- i 6)) 8)
               (funcall store i 2))))
      (mark-label c done))
    (when rest-p
      ;; Spill the register prefix below the frame in source order.
      ;; save_rest(exec, prefix, incoming, count, maximum) reads only
      ;; supplied positions and cannot poll.
      (s390-aghi c +s390-sp+ -48)
      (octets c #xeb #x27 #xf0 0 0 #x24)                ; STMG R2,R7,0(R15)
      (s390-lgr c 3 +s390-sp+)
      (s390-rxy c #xe371 4 +incoming+ +s390-fp+)          ; LAY R4,16(R11)
      (s390-lgr c 5 0)
      (s390-load-constant c 6 maximum)
      (s390-lgr c 2 13)
      (s390-call-helper c +exec-save-rest+)
      (s390-aghi c +s390-sp+ 48)
      (s390-rre c #xb902 2 2)                            ; LTGR
      (s390-branch c 7 transfer))))

;;; One bounded chunk of a double-vector loop the front end recognized
;;; (LOWER-DOUBLE-REDUCTION, LOWER-DOUBLE-MAP), between two polls. The
;;; original loop follows as the fallback. It resumes at the first
;;; uncommitted element, which R6 holds as a tagged index throughout.
;;; F0 is the last committed sum. No raw value or address survives the
;;; poll. FPC traps are masked, so an exceptional operation shows as an
;;; infinity or NaN: leave that element to Lisp, which applies the
;;; configured traps. Element addresses are 9(R8,BASE) with R8 = 8 * I.
(defun s390-double-chunk (c operands load store map-p)
  (destructuring-bind (operation (flag next &optional low high) &rest inputs) operands
    (let* ((kind (if (consp operation) (first operation) operation))
           (out (and map-p (first inputs)))
           (a (if map-p (second inputs) (first inputs)))
           (b (if map-p (third inputs) (sixth inputs)))
           (i (if map-p (fourth inputs) (second inputs)))
           (limit (if map-p (fifth inputs) (third inputs)))
           (scale (and map-p (sixth inputs)))
           (data (- 16 +heap-tag+))
           (slow (gensym)) (step (gensym)) (bounded (gensym)) (save (gensym)))
      (assert (member kind '(:add :sub)))
      (labels ((object (home layout)
                 ;; R2 = the object, or the original loop.
                 (funcall load 2 home)
                 (s390-check-tag c +heap-tag+ slow)
                 (s390-layout c 2 +heap-tag+)
                 (s390-ril c #xc2f 8 layout)               ; CLFI
                 (s390-branch c 7 slow))
               (base (reg home)
                 (object home +double-vector-layout+)
                 (s390-rxy c #xe321 7 (- 8 +heap-tag+) 2)  ; CLG R7,length
                 (s390-branch c 2 slow)
                 (s390-lgr c reg 2))
               (fp-storage (op fpr disp index base)
                 (octets c op (logior (ash fpr 4) index) (logior (ash base 4) (ldb (byte 4 8) disp))
                         (ldb (byte 8 0) disp))))
        (funcall load 6 i)
        (unless map-p
          ;; The sum arrives and leaves as two tagged 32-bit halves.
          (funcall load 1 (fourth inputs))
          (funcall load 2 (fifth inputs))
          (octets c #xeb #x11 0 1 0 #x0c)                  ; SRLG R1,R1,1
          (octets c #xeb #x22 0 31 0 #x0d)                 ; SLLG R2,R2,31
          (s390-rre c #xb981 1 2)                          ; OGR
          (s390-rre c #xb3c1 0 1))                         ; LDGR F0,R1
        (funcall load 7 limit)
        (s390-ri c #xa71 7 +fixnum-mask+)                  ; TMLL
        (s390-branch c 7 slow)
        (s390-rre c #xb920 6 7)                            ; CGR
        (s390-branch c 10 slow)
        (base 3 a)
        (when b (base 4 b))
        (when out (base 5 out))
        (when scale
          (object scale +double-layout+)
          (fp-storage #x68 4 (- 8 +heap-tag+) 0 2))        ; LD F4
        ;; At most 256 elements before the next poll.
        (s390-lgr c 1 6)
        (s390-aghi c 1 512)
        (s390-rre c #xb921 1 7)                            ; CLGR
        (s390-branch c 10 bounded)
        (s390-lgr c 7 1)
        (mark-label c bounded)
        (mark-label c step)
        (octets c #xeb #x86 0 2 0 #x0d)                    ; SLLG R8,R6,2
        (fp-storage #x68 2 data 8 3)                       ; LD F2,A[I]
        (when b (fp-storage #x68 6 data 8 4))              ; LD F6,B[I]
        ;; Round the product before the separate add or subtract.
        (cond (scale (s390-rre c #xb31c 2 4))              ; MDBR F2,F4
              ((and b (not map-p)) (s390-rre c #xb31c 2 6)))
        ;; F1 = A op B for a map, or SUM op term for a reduction.
        (s390-rr c #x28 1 (if map-p 2 0))                  ; LDR F1
        (s390-rre c (ecase kind (:add #xb31a) (:sub #xb31b)) 1 (if map-p 6 2)) ; ADBR/SDBR
        (octets c #xed #x10 0 #x3f 0 #x11)                 ; TCDB F1: infinity or NaN
        (s390-branch c 4 slow)
        (if map-p
            (fp-storage #x60 1 data 8 5)                   ; STD F1,OUT[I]
            (s390-rr c #x28 0 1))                          ; LDR F0,F1
        (s390-aghi c 6 2)
        (s390-rre c #xb921 6 7)                            ; CLGR
        (s390-branch c 4 step)
        (s390-lghi c 2 0)                                  ; success is not NIL
        (s390-branch c 15 save)
        (mark-label c slow)
        (s390-lg c 2 +exec-nil+ 13)
        (mark-label c save)
        (funcall store flag 2)
        (funcall store next 6)
        (unless map-p
          (s390-rre c #xb3cd 1 0)                          ; LGDR R1,F0
          (s390-rre c #xb916 2 1)                          ; LLGFR R2,R1
          (octets c #xeb #x22 0 1 0 #x0d)                  ; SLLG R2,R2,1
          (octets c #xeb #x11 0 32 0 #x0c)                 ; SRLG R1,R1,32
          (octets c #xeb #x11 0 1 0 #x0d)                  ; SLLG R1,R1,1
          (funcall store low 2)
          (funcall store high 1))))))

(defun emit-baseline-s390x (definition revision arity homes operations
                            &optional minimum rest-p selected encoder layout shuffle leaves)
  "Return an installable s390x object for the supported T1 subset."
  (declare (ignore layout))
  (check-type definition (integer 1 #xffffffff))
  (check-type revision (integer 1 #xffffffff))
  (assert (<= 0 arity +home-limit+))
  (assert (<= arity homes +home-limit+))
  (let ((c (make-body-code :runtime-ok (not shuffle)))
        (frame (entry-frame-size homes minimum))
        (environment (environment-home operations arity))
        (bad-arity (gensym)) (transfer (gensym)) (bad-number (gensym))
        (bad-call (gensym)) (unbound-call (gensym)) (symbol-calls nil)
        (bad-list (gensym)) (exhausted (gensym)) (landings nil)
        ;; (LOOP-LABEL . PAST-CHECKPOINT) for each live OSR header.
        (fast-headers nil)
        ;; Branch ID to the target of its folded jump, and jump ID to :GONE.
        (inverted (make-hash-table))
        (seen (make-hash-table))
        (args (vector +s390x-args-0+ +s390x-args-1+ +s390x-args-2+
                      +s390x-args-3+ +s390x-args-4+ +s390x-args-5+)))
    (labels ((home (index)
               (assert (< -1 index homes))
               (- (* +word+ (1+ index))))
             (load-home (reg index) (s390-lg c reg (home index) +s390-fp+))
             (store-home (index reg) (s390-stg c reg (home index) +s390-fp+))
             (resume (id phase)
               (push (list id phase (pc c)) (body-code-resumes c)))
             (control (action &optional key landing (index 0) (literal 0))
               ;; Landing numbers never escape their owning body.
               (s390-control c action (if landing (length (push landing landings)) index)
                             (cond (key (lambda () (load-home 6 key)))
                                   ((plusp literal) (lambda () (s390-load-constant c 6 literal))))))
             (decision (mask target id)
               (if (eq t *profile-t1*)
                   (progn
                     ;; Encode false/true as nonzero histogram keys 1/2 in R10.
                     (s390-lghi c 10 2)
                     (s390-ri c #xa74 mask 4)             ; BRC over the false key
                     (s390-lghi c 10 1)
                     (s390-profile c +profile-branch+ id)
                     (s390-ri c #xa7f 10 2)               ; CGHI R10,2
                     (if (and *profile-trip-tests* (gethash id *profile-trip-tests*))
                         (let ((body (gensym)))
                           (s390-branch c 7 body)
                           (s390-profile c +profile-trips+ id)
                           (s390-branch c 15 target)
                           (mark-label c body))
                         (s390-branch c 8 target)))
                   (s390-branch c mask target)))
             (control-status (mask)
               ;; Branch to the transfer exit on the helper's result.
               (s390-rre c #xb902 2 2)                    ; LTGR
               (s390-branch c mask transfer))
             (prepare (tail) (s390-prepare c tail exhausted))
             (invoke (target cleanup)
               ;; R1 is the callable register and R8 scratch, so R0 and
               ;; R2-R7 survive the guard and any symbol resolution.
               (let ((miss (gensym)) (entry (gensym)))
                 (load-home 1 target)
                 (s390-lghi c 8 +tag-mask+)
                 (s390-rre c #xb980 8 1)                   ; NGR R8,R1
                 (s390-ri c #xa7f 8 +callable-tag+)        ; CGHI
                 (octets c #xc0 #x74)                      ; BRCL 7,miss
                 (reference c +invoke-guard+ miss)
                 (push (cons miss entry) symbol-calls)
                 (mark-label c entry)
                 (s390-callable-dispatch c transfer cleanup)))
             (result-tail (sources)
               (s390-result-tail c sources #'prepare #'load-home))
             (poll (disabled id &optional requested-only)
               ;; poll(exec, fp, pc) with the exact return address. The
               ;; map covers the homes, which are the only roots here.
               ;; The callback can stay armed for inline allocation, so a
               ;; loop tests only the request flag. Testing the callback
               ;; there would call the runtime on every iteration.
               (let ((return (gensym)))
                 (if requested-only
                     (octets c #x95 0                     ; CLI requested,0
                             (logior #xd0 (ldb (byte 4 8) +exec-poll-requested+))
                             (ldb (byte 8 0) +exec-poll-requested+))
                     (s390-sil c #xe558 +exec-poll+ 13 0)) ; CGHSI
                 (s390-branch c 8 disabled)
                 ;; Assigned T2 publishes register roots only on this slow
                 ;; edge. R1 is allocatable on s390x, so save before the
                 ;; helper address overwrites it.
                 (when shuffle (funcall shuffle :save-poll id c #'load-home #'store-home))
                 (s390-lg c 1 +exec-poll+ 13)
                 (s390-lgr c 2 13)
                 (s390-lgr c 3 +s390-fp+)
                 (octets c #xc0 (logior (ash 4 4) 0))     ; LARL R4
                 (reference c 3 return)
                 (s390-aghi c +s390-sp+ -160)
                 (s390-rr c #x0d +s390-link+ 1)           ; BASR R14,R1
                 (mark-label c return)
                 (push (logior #x80000000 (pc c)) (body-code-calls c))
                 (s390-aghi c +s390-sp+ 160)
                 (s390-rre c #xb902 2 2)                  ; LTGR
                 (s390-branch c 7 transfer)
                 ;; A slow allocation resumes before the bump. All tagged
                 ;; inputs are still in their collector-updated homes.
                 (resume id 2)
                 (when shuffle (funcall shuffle :after-poll id c #'load-home #'store-home)))))
      ;; Prologue: link the frame, then reserve the homes.
      (s390-aghi c +s390-sp+ -16)
      (s390-stg c +s390-fp+ 0 +s390-sp+)
      (s390-stg c +s390-link+ 8 +s390-sp+)
      (s390-lgr c +s390-fp+ +s390-sp+)
      (s390-ril c #xc28 +s390-sp+ (- frame))            ; AGFI
      (if minimum
          (emit-ranged-entry-s390x c minimum (1- arity) homes args #'store-home
                                   bad-arity rest-p transfer environment)
          (progn
            (if (< arity #x8000)
                (s390-ri c #xa7f 0 arity)               ; CGHI R0
                (s390-ril c #xc2c 0 arity))             ; CGFI R0
            (s390-branch c 7 bad-arity)
            (s390-spill-environment c environment #'store-home)
            (dotimes (i (min 6 arity)) (store-home i (aref args i)))
            (s390-incoming c arity #'store-home)
            (when (< arity homes)
              (s390-lghi c 2 0)
              (loop for i from arity below homes
                    unless (eql i environment) do (store-home i 2)))))
      (when *profile-t1*
        (s390-profile c +profile-entry+ 0)
        ;; Every 16K calls let the owner exchange a job without walking
        ;; the stack: checkpoint(exec, counter | 1, definition), as on
        ;; x86-64. R8 points at the counter and R9 holds its new value.
        ;; Arguments and the ranged count are already in their homes.
        (unless (or selected shuffle
                    (and rest-p
                         (not (and (consp *profile-t1*)
                                   (loop for op in operations
                                         thereis (and (eq (second op) :save-invoke)
                                                      (member (first op) *profile-t1*)))))))
          (let ((done (gensym)))
            (s390-ri c #xa71 9 #x3fff)                    ; TMLL R9,X'3FFF'
            (s390-branch c 7 done)
            (s390-lg c 1 +exec-checkpoint+ 13)
            (s390-rre c #xb902 1 1)                       ; LTGR
            (s390-branch c 8 done)
            (s390-lgr c 2 13)
            (octets c #x41 #x38 #x00 #x01)                ; LA R3,1(R8)
            (s390-load-constant c 4 definition)
            (s390-aghi c +s390-sp+ -160)
            (s390-rr c #x0d +s390-link+ 1)                ; BASR R14,R1
            (s390-aghi c +s390-sp+ 160)
            (mark-label c done))))
      (when shuffle (funcall shuffle :entry nil c #'load-home #'store-home))
      ;; In assigned code, BRANCH L1; JUMP L2; L1: is one inverted branch
      ;; to L2. Only T1 bodies are resumed, so the jump may vanish. No
      ;; move may depend on which of the three edges was taken.
      (when shuffle
        (loop for (test jump label) on operations
              when (and label (member (second test) '(:branch-eq :branch-nil))
                        (eq (second jump) :jump) (eq (second label) :label)
                        (eq (car (last test)) (third label))
                        (not (member (third label) landings))
                        (funcall shuffle :unmoved (list (first test) (first jump) (first label)) c nil nil))
                do (setf (gethash (first test) inverted) (third jump)
                         (gethash (first jump) inverted) :gone)))
      (loop for (id op . operands) in operations
            for contract = (core-contract op)
            for replacement = (and selected (gethash id selected))
            for prior-maps = (body-code-calls c) do
        (check-type id (unsigned-byte 32))
        (assert (not (gethash id seen)))
        (setf (gethash id seen) t)
        ;; Enter a loop past its checkpoint. Jump before the Before PC,
        ;; which the header and its OSR source share.
        (when (and (eq op :osr-header) (third operands))
          (push (cons (first operands) (third operands)) fast-headers)
          (s390-branch c 15 (third operands)))
        (resume id 0)
        (when shuffle (funcall shuffle :before id c #'load-home #'store-home))
        (case (cond (replacement :selected) ((and leaves (gethash id leaves)) :leaf) (t op))
          (:leaf
           (if (member op '(:add :sub :rational-product :logand :logior :logxor :ash-right))
               (funcall shuffle :numeric id c #'load-home #'store-home
                        (list op bad-number transfer
                              (numeric-error-label c (fourth operands)
                                                   (if (member op '(:add :sub :rational-product))
                                                       +exec-number-error+ +exec-type-error+))))
               (funcall shuffle :leaf id c #'load-home #'store-home
                        (list op operands bad-list bad-arity bad-number (gethash id inverted)))))
          (:inline-keep (assert shuffle))
          (:inline-guard
           (assert (and shuffle (funcall shuffle :inline-guard id c #'load-home #'store-home))))
          (:selected
           ;; Instruction selection proved these operations need no
           ;; guard. The encoder reads and writes the same homes.
           (assert (and (not *profile-t1*) (member op '(:add :sub :rational-product :logand :logior :logxor :aref :svref
                                                          :copy :constant))))
           (funcall encoder replacement c #'load-home #'store-home))
          (:label
           (destructuring-bind (name) operands
             (mark-label c name)
             (when (and shuffle (member name landings))
               (funcall shuffle :landing id c #'load-home #'store-home))))
          (:jump
           (destructuring-bind (name) operands
             (when (and *profile-t1* (gethash name (body-code-labels c)))
               (s390-profile c +profile-backedge+ id)
               ;; R9 holds the updated heat. All but one trip in 16K
               ;; bypass the mapped checkpoint and its Rust callback.
               (let ((fast (cdr (assoc name fast-headers))))
                 (when fast
                   (s390-ri c #xa71 9 #x3fff)             ; TMLL R9,X'3FFF'
                   (s390-branch c 7 fast))))
             (unless (gethash id inverted) (s390-branch c 15 name))))
          (:constant
           (destructuring-bind (dst number) operands
             (check-type number (signed-byte 63))
             (if (typep number '(signed-byte 31))
                 (s390-load-constant c 2 (ash number 1))
                 (s390-load-tagged-difference c 2 number))
             (store-home dst 2)))
          (:copy
           (destructuring-bind (dst src) operands
             (load-home 2 src)
             (store-home dst 2)))
          (:nil
           (destructuring-bind (dst) operands
             (s390-lg c 2 +exec-nil+ 13)
             (store-home dst 2)))
          ((:symbol :string :literal)
           ;; LGRL from the window's pinned roots, then the home store.
           (destructuring-bind (dst index) operands
             (octets c #xc4 (logior (ash 2 4) 8))
             (reference c (ecase op (:symbol 2) (:string 9) (:literal 10)) index)
             (store-home dst 2)))
          ((:checkpoint :osr-header)
           ;; A probe can request an in-frame transition at a canonical
           ;; loop header or just after packet publication. No scratch
           ;; values or register-only roots may cross this call.
           (let ((phase (if (eq op :osr-header) :before (first operands)))
                 (done (gensym)) (return (gensym)))
             (when (eq op :osr-header)
               (mark-label c (first operands))
               (resume id 3))
             (s390-lg c 1 +exec-checkpoint+ 13)
             (s390-rre c #xb902 1 1)                      ; LTGR
             (s390-branch c 8 done)
             (s390-lgr c 2 13)
             (s390-lgr c 3 +s390-fp+)
             (octets c #xc0 (logior (ash 4 4) 0))         ; LARL R4,return
             (reference c (ecase phase (:before 7) (:after-call 8)) return)
             (s390-aghi c +s390-sp+ -160)
             (s390-rr c #x0d +s390-link+ 1)               ; BASR R14,R1
             (mark-label c return)
             (push (logior #x80000000 (pc c)) (body-code-calls c))
             (s390-aghi c +s390-sp+ 160)
             ;; Zero stays, one transfers, anything else is a landing.
             (s390-ril c #xc2e 2 1)                       ; CLGFI R2,1
             (s390-branch c 8 transfer)
             (s390-branch c 4 done)
             (s390-rr c #x07 15 2)                        ; BR R2
             (mark-label c done)
             (when (eq op :osr-header)
               (s390-ril c #xc01 8 (second operands))     ; LGFI R8,depth
               (when (third operands) (mark-label c (third operands))))))
          (:numeric-failure (s390-branch c 15 bad-number))
          (:poll
           (let ((resume (gensym)))
             (poll resume id t)
             (mark-label c resume)))
          (:fixnum-test
           (destructuring-bind (dst src truth low high) operands
             (check-type low (signed-byte 63))
             (check-type high (signed-byte 63))
             (assert (<= low high))
             (load-home 2 src)
             (s390-fixnum-test c low high (lambda () (load-home 2 truth)))
             (store-home dst 2)))
          (:tag-test
           (destructuring-bind (dst src truth kind) operands
             (load-home 2 src)
             (s390-tag-test c kind (lambda () (load-home 2 truth)))
             (store-home dst 2)))
          (:branch-eq
           (destructuring-bind (a b target) operands
             (unless (and shuffle (funcall shuffle :compare id c #'load-home #'store-home))
               (load-home 2 a)
               (load-home 3 b)
               (s390-rre c #xb920 2 3))                   ; CGR
             (let ((past (gethash id inverted)))
               (if past (s390-branch c 7 past) (decision 8 target id)))))
          (:branch-nil
           (destructuring-bind (src target) operands
             (load-home 2 src)
             (s390-compare-nil c 2)
             (let ((past (gethash id inverted)))
               (if past (s390-branch c 7 past) (decision 8 target id)))))
          (:check-end
           (destructuring-bind (src) operands
             (load-home 2 src)
             (s390-compare-nil c 2)
             (s390-branch c 7 bad-arity)))
          ((:car :cdr :require-cons)
           (destructuring-bind (dst src &optional failure) (if (eq op :require-cons) (cons nil operands) operands)
             (load-home 2 src)
             (s390-check-tag c +list-tag+ (unary-failure-label c 2 failure bad-list))
             (cond ((eq op :require-cons)
                    (s390-compare-nil c 2)
                    (s390-branch c 8 bad-arity))
                   (t
                    (s390-lg c 2 (- (if (eq op :car) +car-offset+ +cdr-offset+) +list-tag+) 2)
                    (store-home dst 2)))))
          (:cons
           (destructuring-bind (dst car cdr) operands
             ;; Bump a 16-byte cons span. The cursor and limit are aligned.
             (let ((ready (gensym)))
               (s390-lg c 2 +exec-cons-next+ 13)
               (s390-rxy c #xe321 2 +exec-cons-end+ 13)   ; CLG
               (s390-branch c 7 ready)
               (poll exhausted id)
               ;; Reload the new semispace and all operands after collection.
               (s390-lg c 2 +exec-cons-next+ 13)
               (s390-rxy c #xe321 2 +exec-cons-end+ 13)
               (s390-branch c 8 exhausted)
               (mark-label c ready))
             (load-home 3 car)
             (s390-stg c 3 +car-offset+ 2)
             (load-home 3 cdr)
             (s390-stg c 3 +cdr-offset+ 2)
             ;; AGSI advances the cursor in place.
             (octets c #xeb +alignment+ (logior (ash 13 4) (ldb (byte 4 8) +exec-cons-next+))
                     (ldb (byte 8 0) +exec-cons-next+) 0 #x7a)
             (s390-aghi c 2 +list-tag+)
             (store-home dst 2)))
          ((:short-group :full-group)
           ;; The dominating signed test proved both tags and I < N.
           ;; Tagged N-I can span the entire unsigned word.
           (destructuring-bind (i n target) operands
             (unless (and shuffle (funcall shuffle :distance id c #'load-home #'store-home))
               (load-home 2 n)
               (load-home 3 i)
               (s390-rre c #xb909 2 3)                    ; SGR
               (s390-ril c #xc2e 2 8))                    ; CLGFI
             (s390-branch c (if (eq op :short-group) 4 10) target)))
          (:branch-real-ge
           (destructuring-bind (a b done &optional slot) operands
             (unless (and shuffle
                          (funcall shuffle :real-compare id c #'load-home #'store-home
                                   (list op nil transfer
                                         (numeric-error-label c slot +exec-type-error+))))
               (let ((slow (gensym)) (decide (gensym)))
                 (load-home 2 a)
                 (load-home 3 b)
                 (s390-fixnum-pair c slow)
                 (s390-rre c #xb920 2 3)                      ; CGR
                 (s390-branch c 15 decide)
                 (mark-label c slow)
                 (s390-lgr c 4 3)
                 (s390-lgr c 3 2)
                 (s390-lgr c 2 13)
                 (s390-lghi c 5 6)
                 (s390-call-helper c +exec-arithmetic+)
                 (s390-sil c #xe558 +exec-pending+ 13 0)
                 (s390-branch c 7 (numeric-miss c transfer slot a b +exec-type-error+))
                 (s390-rre c #xb902 2 2)                      ; LTGR
                 (mark-label c decide)))
             (decision 10 done id)))
          ((:exit-ge :exit-lt)
           (destructuring-bind (a b done) operands
             ;; Assigned code reports the register holding the limit, or T
             ;; when it is proven or literal.
             (let* ((limit (gensym))
                    (reg (and shuffle (funcall shuffle :compare id c #'load-home #'store-home
                                               (cons bad-number limit)))))
               (unless reg
                 (setf reg 3)
                 (load-home 2 a)
                 (load-home 3 b)
                 (s390-fixnum-pair c limit)
                 (s390-rre c #xb920 2 3))                 ; CGR
               (decision (if (eq op :exit-ge) 10 4) done id)
               ;; A limit that is not a fixnum goes to an out-of-line stub
               ;; (CLHS DOTIMES: a negative count runs no iterations).
               (when (integerp reg)
                 (let ((resume (gensym)))
                   (mark-label c resume)
                   (push (list limit op done resume bad-number bad-list reg)
                         (body-code-limit-stubs c)))))))
          ((:logand :logior :logxor)
           (destructuring-bind (dst a b &optional slot) operands
             (let ((slow (gensym)) (done (gensym)))
               (load-home 2 a)
               (load-home 3 b)
               (s390-fixnum-pair c slow)
               (s390-rre c (ecase op (:logand #xb980) (:logior #xb981) (:logxor #xb982)) 2 3) ; NGR / OGR / XGR
               (s390-branch c 15 done)
               (mark-label c slow)
               (s390-integer-helper c (bit-operation-code op)
                                    (numeric-miss c transfer slot a b +exec-type-error+))
               (mark-label c done)
               (store-home dst 2))))
          (:character
           (destructuring-bind (dst code) operands
             (assert (and (<= 0 code #x10ffff) (not (<= #xd800 code #xdfff))))
             (s390-load-constant c 2 (logior (ash code 4) +character-tag+))
             (store-home dst 2)))
          (:char-code
           (destructuring-bind (dst value &optional failure) operands
             (load-home 2 value)
             (s390-char-code c (unary-failure-label c 2 failure bad-list))
             (store-home dst 2)))
          (:cons-ref
           ;; Only materialize a derived address inside the final load.
           ;; The byte offset is a tagged fixnum, either 0 or 8.
           (destructuring-bind (dst owner offset) operands
             (load-home 2 owner)
             (s390-check-tag c +list-tag+ bad-list)
             (load-home 8 offset)
             (s390-ril c #xc2e 8 (* 2 +cdr-offset+))       ; CLGFI R8,16
             (s390-branch c 2 bad-list)
             (s390-ri c #xa71 8 (1- (* 2 +cdr-offset+)))   ; TMLL R8,15
             (s390-branch c 7 bad-list)
             (octets c #xeb #x88 0 1 0 #x0c)               ; SRLG R8,R8,1
             (s390-rxy c #xe304 2 (- +list-tag+) 2 8)      ; LG R2,-1(R8,R2)
             (store-home dst 2)))
          (:fixnum-add
           ;; Both tag failures and overflow branch before committing DST.
           (destructuring-bind (dst lhs rhs slow) operands
             (load-home 2 lhs)
             (load-home 3 rhs)
             (s390-ri c #xa71 2 +fixnum-mask+)
             (s390-branch c 7 slow)
             (s390-ri c #xa71 3 +fixnum-mask+)
             (s390-branch c 7 slow)
             (s390-rre c #xb908 2 3)                       ; AGR
             (s390-branch c 1 slow)
             (store-home dst 2)))
          ((:single-add :single-mul)
           (unless (and shuffle (funcall shuffle :single id c #'load-home #'store-home bad-number))
             (destructuring-bind (dst lhs rhs) operands
               (load-home 2 lhs)
               (load-home 3 rhs)
               ;; The entire low word is the immediate single tag.
               (s390-ril c #xc2f 2 +single-tag+)            ; CLFI
               (s390-branch c 7 bad-number)
               (s390-ril c #xc2f 3 +single-tag+)
               (s390-branch c 7 bad-number)
               ;; A short BFP operand is the high word of its FPR, which
               ;; is where the tagged word keeps the float bits.
               (s390-rre c #xb3c1 0 2)                      ; LDGR F0,R2
               (s390-rre c #xb3c1 2 3)                      ; LDGR F2,R3
               (s390-rre c (if (eq op :single-add) #xb30a #xb317) 0 2) ; AEBR/MEEBR
               ;; F0 now holds the result. R2 still holds LHS.
               (s390-rre c #xb3c1 4 2)                      ; LDGR F4,R2
               (s390-single-fault-check c 0 4 2 bad-number)
               (s390-rre c #xb302 0 0)                      ; LTEBR: CC3 for NaN
               (s390-rre c #xb3cd 2 0)                      ; LGDR R2,F0
               (s390-ri c #xa74 14 5)                       ; BRC over the NaN
               (s390-ril c #xc08 2 #x7fc00000)              ; IIHF: canonical NaN
               (s390-ril c #xc09 2 +single-tag+)            ; IILF: retag
               (store-home dst 2))))
          ((:add :sub :rational-product)
           (destructuring-bind (dst lhs rhs &optional slot) operands
             (let ((slow (gensym)) (done (gensym)) (overflow (gensym))
                   (miss (numeric-miss c transfer slot lhs rhs +exec-number-error+)))
               (load-home 2 lhs)
               (load-home 3 rhs)
               (when (or (eq t *profile-t1*) (and (consp *profile-t1*) (member id *profile-t1*)))
                 (s390-profile c +profile-tags+ id))
               ;; Both tags clear in the low bit means two fixnums.
               (s390-lgr c 8 2)
               (s390-rre c #xb981 8 3)                  ; OGR
               (s390-ri c #xa71 8 +fixnum-mask+)        ; TMLL
               (s390-branch c 7 slow)
               (if (eq op :rational-product)
                   (progn
                     ;; Remove one tag factor, then form the signed 128-bit
                     ;; product from MLGR's unsigned one: subtract each
                     ;; operand from the high half when the other is
                     ;; negative. The tagged product is representable
                     ;; exactly when the high half is its low half's sign.
                     (octets c #xeb #x22 0 1 0 #x0a)        ; SRAG R2,R2,1
                     (s390-lgr c 1 2)
                     (s390-rre c #xb986 0 3)                ; MLGR R0,R3
                     (s390-rre c #xb902 2 2)                ; LTGR R2
                     (s390-ri c #xa74 10 4)                 ; BRC not minus
                     (s390-rre c #xb909 0 3)                ; SGR R0,R3
                     (s390-rre c #xb902 3 3)                ; LTGR R3
                     (s390-ri c #xa74 10 4)                 ; BRC not minus
                     (s390-rre c #xb909 0 2)                ; SGR R0,R2
                     (octets c #xeb #x81 0 63 0 #x0a)       ; SRAG R8,R1,63
                     (s390-rre c #xb920 0 8)                ; CGR R0,R8
                     (s390-branch c 7 overflow)
                     (s390-lgr c 2 1))
                   (progn
                     (s390-rre c (if (eq op :add) #xb908 #xb909) 2 3) ; AGR/SGR
                     (s390-branch c 1 overflow)))           ; overflow
               (s390-branch c 15 done)
               ;; R3 still holds RHS. Reload LHS, and the exact helper
               ;; returns the bignum result so execution resumes.
               (mark-label c overflow)
               (load-home 2 lhs)
               (mark-label c slow)
               ;; Noncollecting helper: arithmetic(exec, lhs, rhs, op).
               (s390-lgr c 4 3)
               (s390-lgr c 3 2)
               (s390-lgr c 2 13)
               (s390-lghi c 5 (ecase op (:add 0) (:sub 1) (:rational-product 5)))
               (s390-call-helper c +exec-arithmetic+)
               (s390-sil c #xe558 +exec-pending+ 13 0)  ; CGHSI
               (s390-branch c 7 miss)
               (mark-label c done)
               (store-home dst 2))))
          (:ash-right
           (destructuring-bind (dst value count) operands
             (let ((slow (gensym)) (done (gensym)))
               (load-home 2 value)
               (load-home 3 count)
               ;; A bignum dividend, or a negative or oversized count,
               ;; takes the exact helper.
               (s390-fixnum-pair c slow)
               (s390-ril c #xc2e 3 124)                   ; CLGFI
               (s390-branch c 2 slow)
               ;; Shift the tagged dividend and clear the discarded bit.
               (octets c #xeb #x33 0 1 0 #x0c)            ; SRLG R3,R3,1
               (octets c #xeb #x22 #x30 0 0 #x0a)         ; SRAG R2,R2,0(R3)
               (s390-ri c #xa57 2 -2)                     ; NILL R2,0xFFFE
               (s390-branch c 15 done)
               (mark-label c slow)
               (s390-integer-helper c 8 transfer)
               (mark-label c done)
               (store-home dst 2))))
          (:u16le
           (destructuring-bind (dst array index) operands
             (let ((miss (gensym)) (done (gensym)))
               (load-home 2 array)
               (s390-check-tag c +heap-tag+ miss)
               (s390-layout c 2 +heap-tag+)
               (s390-ril c #xc2f 8 +octet-vector-layout+) ; CLFI
               (s390-branch c 7 miss)
               ;; Reject negative indices before advancing to the second
               ;; byte. Neither byte may come from allocation padding.
               (s390-check-array-index c (lambda () (load-home 8 index)) miss)
               (s390-aghi c 8 2)
               (s390-rxy c #xe321 8 (- 8 +heap-tag+) 2)    ; CLG
               (s390-branch c 10 miss)                    ; not low
               (octets c #xeb #x88 0 1 0 #x0c)            ; SRLG R8,R8,1
               ;; Little-endian halfword: load reversed into zeroed R3.
               (s390-lghi c 3 0)
               (s390-rxy c #xe31f 3 (- 15 +heap-tag+) 2 8) ; LRVH
               (octets c #xeb #x23 0 1 0 #x0d)            ; SLLG R2,R3,1
               (s390-branch c 15 done)
               (mark-label c miss)
               (s390-lg c 2 +exec-nil+ 13)
               (mark-label c done)
               (store-home dst 2))))
          (:function
           (destructuring-bind (dst slot) operands
             (octets c #xc4 (logior (ash 2 4) 8))         ; LGRL R2,slot
             (reference c +function-slot+ slot)
             (store-home dst 2)))
          ((:call :save-call :forward-call :invoke :save-invoke)
           (destructuring-bind (dst slot &rest inputs) operands
             (when (member op '(:save-call :save-invoke))
               (assert (null dst))
               (prepare 0))
             (check-type slot (unsigned-byte 32))
             (let ((tail (s390-overflow c inputs #'load-home)))
               (unless (and shuffle (funcall shuffle :prefix id c #'load-home #'store-home))
                 (loop for src in inputs for reg across args do (load-home reg src)))
               (s390-count c (length inputs))
               (let ((cleanup (and tail frame)))
                 (if (member op '(:invoke :save-invoke))
                     (invoke slot cleanup)
                     (s390-named-dispatch c slot transfer cleanup
                                          (and (eq t *profile-t1*) id))))
               (ecase op
                 (:forward-call (assert (null dst)) (s390-epilogue c +status-normal+))
                 ((:save-call :save-invoke) (s390-capture c))
                 ((:call :invoke)
                  (unless (and shuffle (funcall shuffle :result id c #'load-home #'store-home))
                    (store-home dst +s390x-results-0+)))))))
          ((:return :save-values :inline-publish)
           (when (eq op :inline-publish) (assert shuffle))
           (assert (< (length operands) +count-limit+))
           (when (eq op :save-values) (prepare 0))
           (unless operands (s390-lg c 2 +exec-nil+ 13))
           (result-tail (cdddr operands))
           (unless (and shuffle (funcall shuffle :prefix id c #'load-home #'store-home))
             (loop for src in operands
                   for reg in (list +s390x-results-0+ +s390x-results-1+ +s390x-results-2+)
                   do (load-home reg src)))
           (s390-load-constant c 0 (length operands))
           (if (eq op :return)
               (s390-epilogue c +status-normal+)
               (s390-capture c)))
          (:return-saved
           (assert (null operands))
           (s390-saved-results c)
           (s390-epilogue c +status-normal+))
          (:peek-primary
           (s390-peek-primary c)
           (store-home (first operands) 2))
          (:take-primary
           (destructuring-bind (dst) operands
             (s390-restore c)
             (s390-lg c 2 8 2)
             (store-home dst 2)))
          (:bind-values (s390-bind-values c operands #'store-home))
          ((:pack-arguments :extend-values)
           ;; pack(exec, groups) and extend_values(exec, cursor) return
           ;; zero when they leave a pending transfer.
           (destructuring-bind (dst arg) operands
             (if (eq op :pack-arguments)
                 (s390-load-constant c 3 arg)
                 (load-home 3 arg))
             (s390-lgr c 2 13)
             (s390-call-helper c (if (eq op :pack-arguments) +exec-pack+ +exec-extend-values+))
             (s390-rre c #xb902 2 2)                      ; LTGR
             (s390-branch c 8 transfer)
             (store-home dst 2)))
          (:nth-value
           (destructuring-bind (dst index) operands
             (s390-nth-value c (lambda (r) (load-home r index)) bad-list)
             (store-home dst 2)))
          (:invoke-packet
           (destructuring-bind (groups target) operands
             (s390-combine-values c groups nil transfer frame nil
                                  (lambda () (invoke target frame)))))
          (:combine-values
           (destructuring-bind (groups slot) operands
             (s390-combine-values c groups slot transfer frame (and (eq t *profile-t1*) id))))
          ((:bind-special :write-special :read-special)
           (destructuring-bind (home index) operands
             (s390-special c op index (lambda () (load-home 6 home)) transfer)
             (when (eq op :read-special) (store-home home 2))))
          (:bind-progv
           (control +ctrl-progv+ (first operands))
           (s390-sil c #xe558 +exec-pending+ 13 0)        ; CGHSI
           (s390-branch c 7 transfer))
          (:end-progv (control +ctrl-end-progv+))
          (:unbind-special (control +ctrl-unbind+))
          ((:push-block :push-tags)
           (destructuring-bind (dst &rest targets) operands
             (assert (and targets (or (eq op :push-tags) (null (cdr targets)))))
             (let ((base (1+ (length landings))))
               (dolist (target targets) (push target landings))
               (control +ctrl-target+ nil nil base (if (eq op :push-tags) (length targets) 0)))
             (control-status 8)
             (store-home dst 2)))
          (:return-from
           (destructuring-bind (key) operands
             (control +ctrl-return+ key)
             (s390-branch c 15 transfer)))
          (:go
           (destructuring-bind (key index) operands
             (check-type index (unsigned-byte 31))
             (control +ctrl-go+ key nil index)
             (s390-branch c 15 transfer)))
          (:push-catch
           (destructuring-bind (tag landing) operands
             (control +ctrl-catch+ tag landing)
             (control-status 7)))
          ((:pop-catch :pop-target) (control +ctrl-pop+))
          (:push-cleanup
           (destructuring-bind (landing) operands
             (control +ctrl-protect+ nil landing)
             (control-status 7)))
          (:begin-cleanup (control +ctrl-begin+))
          (:end-cleanup
           (control +ctrl-end+)
           (control-status 7))
          (:throw
           (destructuring-bind (tag) operands
             (control +ctrl-throw+ tag)
             (s390-branch c 15 transfer)))
          (:aref
           (destructuring-bind (dst array index &optional failure) operands
             (load-home 2 array)
             (when (or (eq t *profile-t1*) (and (consp *profile-t1*) (member id *profile-t1*)))
               (s390-profile c +profile-layout+ id))
             (s390-vector-access c :aref (lambda () (load-home 8 index))
                                 (indexed-miss c bad-list failure array index)
                                 :strings t :transfer transfer)
             (store-home dst 2)))
          ((:char :schar)
           ;; A linked failure slot reports the owner and index.
           (destructuring-bind (dst owner index &optional failure) operands
             (let ((miss (indexed-miss c bad-list failure owner index)))
               (load-home 2 owner)
               (when (eq op :schar) (s390-check-simple-string c miss))
               (s390-string-ref c (lambda () (load-home 8 index)) miss)
               (store-home dst 2))))
          ((:array-size :svref)
           (destructuring-bind (dst owner &optional index failure) operands
             (load-home 2 owner)
             (s390-vector-access c op (lambda () (load-home 8 index))
                                 (if (eq op :svref) (indexed-miss c bad-list failure owner index) bad-list))
             (store-home dst 2)))
          ((:store :svstore :char-store :schar-store)
           (destructuring-bind (dst owner index value &optional failure) operands
             (s390-vector-call c op (list owner index value) homes
                              (indexed-miss c bad-list failure owner index value) transfer)
             (store-home dst 2)))
          (:vector-call
           ;; (:LENGTH . SLOT) links the sequence error. A dense T1 frame
           ;; reports through its runtime stub; others call SLOT with R2.
           (destructuring-bind (dst mode &rest inputs) operands
             (s390-vector-call c (if (consp mode) (car mode) mode) inputs homes
                               (if (and (consp mode) (not (body-code-runtime-ok c)))
                                   (unary-failure-label c 2 (cdr mode) bad-list)
                                   bad-list)
                               transfer)
             (store-home dst 2)))
          (:structure
           (destructuring-bind (dst descriptor &rest inputs) operands
             (s390-structure c descriptor inputs homes bad-list transfer)
             (store-home dst 2)))
          ((:format :key-call :process-env :install-code :symbol-cell)
           (destructuring-bind (dst plan &rest inputs) operands
             (s390-buffer-call c (ecase op (:format +exec-format+) (:key-call +exec-key+)
                                   (:process-env +exec-process-env+)
                                   (:install-code +exec-install-code+)
                                   (:symbol-cell +exec-symbol-cell+))
                               plan inputs homes transfer)
             (store-home dst 2)))
          (:environment (assert (eql id (caar operations))))
          ((:real-compare :rational-divide :rational-numerator :rational-denominator)
           (destructuring-bind (dst lhs &optional third fourth) operands
             ;; Binary operations carry RHS then the error slot, unary
             ;; ones only the slot. A linked slot reports the operands.
             (let* ((binary (member op '(:real-compare :rational-divide)))
                    (rhs (and binary third))
                    (slot (if binary fourth third)))
               ;; Noncollecting helper: arithmetic(exec, lhs, rhs, op).
               (load-home 3 lhs)
               (if rhs (load-home 4 rhs) (s390-lghi c 4 0))
               (s390-lgr c 2 13)
               (s390-lghi c 5 (ecase op (:real-compare 6) (:rational-divide 2) (:rational-numerator 3)
                                (:rational-denominator 4)))
               (s390-call-helper c +exec-arithmetic+)
               (s390-sil c #xe558 +exec-pending+ 13 0)    ; CGHSI
               (s390-branch c 7 (numeric-miss c transfer slot lhs rhs
                                              (if (eq op :real-compare) +exec-type-error+ +exec-number-error+)))
               (store-home dst 2))))
          ((:double-map :double-reduce)
           (assert (not shuffle))
           (s390-double-chunk c operands #'load-home #'store-home (eq op :double-map)))
          ((:words-double :make-complex)
           (destructuring-bind (dst a b) operands
             (s390-buffer-call c +exec-instance+
                               (if (eq op :words-double) +double-layout+ +complex-layout+)
                               (list a b) homes transfer)
             (store-home dst 2)))
          ((:complex-real :complex-imag :double-low :double-high)
           (destructuring-bind (dst value) operands
             (load-home 2 value)
             (s390-check-tag c +heap-tag+ bad-list)
             (s390-layout c 2 +heap-tag+)
             (s390-ril c #xc2f 8 (if (member op '(:complex-real :complex-imag))
                                    +complex-layout+ +double-layout+))
             (s390-branch c 7 bad-list)
             (ecase op
               (:complex-real (s390-lg c 2 (- 8 +heap-tag+) 2))
               (:complex-imag (s390-lg c 2 (- 16 +heap-tag+) 2))
               ;; The binary64 word is big-endian: high half first.
               ((:double-low :double-high)
                (s390-rxy c #xe316 2 (- (if (eq op :double-low) 12 8) +heap-tag+) 2) ; LLGF
                (octets c #xeb #x22 0 1 0 #x0d)))            ; SLLG R2,R2,1
             (store-home dst 2)))
          ((:bits-single :single-bits)
           (destructuring-bind (dst value) operands
             (load-home 2 value)
             (s390-single-cast c op bad-list)
             (store-home dst 2)))
          (:code-char
           (destructuring-bind (dst value &optional failure) operands
             (load-home 2 value)
             (s390-code-char c (unary-failure-label c 2 failure bad-list))
             (store-home dst 2)))
          (:cell-store (s390-buffer-call c +exec-store-slot+ 0 operands homes transfer))
          (:closure
           (destructuring-bind (dst body env) operands
             (s390-buffer-call c +exec-instance+ +callable-layout+ (list body env) homes transfer)
             (store-home dst 2)))
          (:pop-value
           (destructuring-bind (item present) operands
             (s390-pop-value c item present #'store-home)))
          (t (error "The s390x T1 emitter does not support ~S yet" op)))
        (let ((maps (body-code-calls c)) (point (core-safepoint contract operands)))
          (unless (eq point (unless (eq maps prior-maps)
                              (assert (eq (rest maps) prior-maps))
                              (if (logbitp 31 (first maps)) :poll :call)))
            (error "Wrong safepoint map for ~S at ~D" op id))
          (when (after-call-p contract point) (resume id 1)))
        (when shuffle (funcall shuffle :after id c #'load-home #'store-home)))
      (assert (member (second (car (last operations)))
                      '(:return :return-saved :forward-call :numeric-failure)))
      ;; CAR and CDR leave the offending value in the first argument register.
      (loop for ((reg . slot) . label) in (body-code-unary-failures c) do
        (assert (= reg 2))
        (mark-label c label)
        (s390-count c 1)
        (s390-named-dispatch c slot transfer nil)
        (s390-epilogue c +status-normal+))
      ;; The arithmetic helper clobbers the argument registers. Reload
      ;; the original operands from their homes only on the error path.
      (loop for (label lhs rhs target) in (body-code-numeric-inputs c) do
        (mark-label c label)
        (load-home 2 lhs)
        (when rhs (load-home 3 rhs))
        (s390-branch c 15 target))
      (loop for (slot label sentinel count) in (body-code-numeric-errors c) do
        (mark-label c label)
        ;; Consume only a numeric error. Allocation failures propagate.
        (s390-lg c 8 +exec-pending+ 13)
        (s390-lg c 1 sentinel 13)
        (s390-rre c #xb920 8 1)                         ; CGR
        (s390-branch c 7 transfer)
        (s390-lghi c 8 0)
        (s390-stg c 8 +exec-pending+ 13)
        (s390-count c count)
        (s390-named-dispatch c slot transfer nil)
        (s390-epilogue c +status-normal+))
      ;; Resolve symbols only after argument evaluation and packing. R1
      ;; holds the designator and R8 its low tag. R0 and R2-R7 survive.
      (loop for (miss . entry) in symbol-calls do
        (mark-label c miss)
        (s390-compare-nil c 1)
        (s390-branch c 8 unbound-call)
        (s390-ri c #xa7f 8 +heap-tag+)                    ; CGHI R8,heap
        (s390-branch c 7 bad-call)
        (s390-layout c 1 +heap-tag+)
        (s390-ril c #xc2f 8 +symbol-layout+)              ; CLFI
        (s390-branch c 7 bad-call)
        (s390-lg c 1 (- +symbol-link-offset+ +heap-tag+) 1)
        (s390-rre c #xb902 1 1)                           ; LTGR
        (s390-branch c 8 unbound-call)
        (s390-lg c 1 0 1)
        (s390-rre c #xb902 1 1)                           ; LTGR
        (s390-branch c 8 unbound-call)
        (s390-branch c 15 entry))
      (when symbol-calls
        ;; Failed checks can still have outgoing arguments on the stack.
        (mark-label c unbound-call)
        (s390-rxy c #xe371 +s390-sp+ (- frame) +s390-fp+)  ; LAY
        (s390-lg c 2 +exec-undefined-function+ 13)
        (s390-stg c 2 +exec-pending+ 13)
        (s390-branch c 15 transfer)
        (mark-label c bad-call)
        (s390-rxy c #xe371 +s390-sp+ (- frame) +s390-fp+)  ; LAY
        (s390-branch c 15 bad-list))
      ;; Reload the original arguments after displacement and range checks.
      ;; The Lisp failure entry signals a condition in the caller's handlers.
      (loop for (label slot owner index value) in (body-code-indexed-failures c) do
        (mark-label c label)
        (load-home 2 owner)
        (load-home 3 index)
        (when value (load-home 4 value))
        (s390-count c (if value 3 2))
        (s390-named-dispatch c slot transfer nil)
        (s390-epilogue c +status-normal+))
      (s390-limit-stubs c)
      (s390-runtime-failure-stubs c transfer)
      (when (find bad-arity (body-code-fixups c) :key #'third)
        ;; This frame's homes are not initialized, so leave it by the
        ;; plain epilogue: the signal ran nested at the caller.
        (mark-label c bad-arity)
        (s390-arity-signal c)
        (s390-epilogue c +status-transfer+))
      (loop for label in (list bad-number bad-list exhausted)
            for offset in (list +exec-number-error+ +exec-type-error+
                                +exec-storage-error+)
            when (find label (body-code-fixups c) :key #'third)
              do (mark-label c label)
                 (s390-lg c 2 offset 13)
                 (s390-stg c 2 +exec-pending+ 13)
                 (s390-branch c 15 transfer))
      (mark-label c transfer)
      ;; Only frames with dynamic obligations pay for dispatch, and only
      ;; on transfer. The unwinder has installed the target's dynamic
      ;; state and packet before it returns a landing number.
      (when (or landings (find :bind-special operations :key #'second)
                (find :bind-progv operations :key #'second))
        (s390-pending-conversion c transfer)
        (control +ctrl-unwind+)
        (loop for target in (reverse landings) for i from 1
              do (s390-ril c #xc2c 2 i)                   ; CGFI R2,I
                 (s390-branch c 8 target)))
      (s390-epilogue c +status-transfer+)
      (when shuffle (funcall shuffle :stubs nil c #'load-home #'store-home))
      (s390-profile-stubs c)
      (finish-object c definition revision frame homes arity minimum rest-p))))

(setf *object-target* +linux-s390x+
      *target-feature* :s390x
      *target-byte-order* :big-endian
      *machine-target* :s390x
      *baseline-emitter* #'emit-baseline-s390x)
