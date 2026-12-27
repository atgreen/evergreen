;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; Bootstrap T1 emitter for Linux ppc64le (ELFv2). Load after
;;; template.lisp. Ported from template-arm64.lisp, operation for
;;; operation. Instruction encodings were checked against Evergreen
;;; c0926876 crates/egcl-rt/src/asm_ppc64le.rs and LLVM's assembler.
;;;
;;; The frame contract matches the other targets: r31 holds FP, the
;;; caller's FP is at 0(FP), the return address at 8(FP), home I at
;;; -8(I+1)(FP), and incoming stack arguments start at 16(FP). r3 is the
;;; scratch result, r4 the second operand and r12 the transition
;;; scratch. r30 holds the execution, r9 the count, r10 the callable and
;;; r11 the status. r14 and r15 are private to a single template step,
;;; and r0 holds only values that no address uses. r2 (the TOC) and r13
;;; (the thread pointer) are never touched.
;;;
;;; ELFv2 functions save LR and CR in their caller's frame at 16(r1) and
;;; 8(r1). Every frame therefore ends with a 32-byte link area below its
;;; homes, and any temporary slice for a helper starts 32 bytes above SP.
;;; The ranged count lives at 0(SP), which no callee writes.
;;;
;;; Tagged displacements are rarely multiples of four, which LD and STD
;;; need, so most tagged loads form the address with ADDI first.
;;;
;;; PowerPC has no PC-relative load before Power10. BCL 20,31 leaves the
;;; next address in LR, which the prologue has already saved.
;;;
;;; Instructions are little-endian words. A fixup names a whole word
;;; whose immediate field is zero: a B for a local label, an ADDI after
;;; BCL and MFLR for a return address, or an ADDIS after BCL and MFLR
;;; whose following LD completes a window root load. Conditional
;;; branches skip over a B, so no body outgrows a 16-bit displacement.
(in-package #:egcl.abi)

(defconstant +ppc-sp+ 1)
(defconstant +ppc-exec+ 30)
(defconstant +ppc-fp+ 31)
(defconstant +ppc-frame-link+ 32)

(defun ppc (c word)
  (check-type word (unsigned-byte 32))
  (little c word 4))

(defun ppc-s16 (value)
  (unless (typep value '(signed-byte 16))
    (error "ppc64le immediate ~D does not fit 16 bits" value))
  (ldb (byte 16 0) value))

(defun ppc-u16 (value)
  (check-type value (unsigned-byte 16))
  value)

;;; Encodings.

(defun ppc-d-form (op rt ra imm) (logior (ash op 26) (ash rt 21) (ash ra 16) imm))
(defun ppc-x-form (rt ra rb xo &optional (rc 0))
  (logior (ash 31 26) (ash rt 21) (ash ra 16) (ash rb 11) (ash xo 1) rc))
(defun ppc-md-form (rs ra sh m xo)
  ;; rldicl/rldicr: the six-bit SH and MB/ME fields are split.
  (logior (ash 30 26) (ash rs 21) (ash ra 16) (ash (ldb (byte 5 0) sh) 11)
          (ash (logior (ash (ldb (byte 5 0) m) 1) (ash m -5)) 5)
          (ash xo 2) (ash (ash sh -5) 1)))

(defun ppc-addi (c rt ra imm)
  (assert (/= ra 0))
  (ppc c (ppc-d-form 14 rt ra (ppc-s16 imm))))
(defun ppc-li (c rt imm) (ppc c (ppc-d-form 14 rt 0 (ppc-s16 imm))))
(defun ppc-lis (c rt imm) (ppc c (ppc-d-form 15 rt 0 (ppc-u16 imm))))
(defun ppc-ori (c ra rs imm) (ppc c (ppc-d-form 24 rs ra (ppc-u16 imm))))
(defun ppc-oris (c ra rs imm) (ppc c (ppc-d-form 25 rs ra (ppc-u16 imm))))
(defun ppc-andi. (c ra rs imm) (ppc c (ppc-d-form 28 rs ra (ppc-u16 imm))))

(defun ppc-mr (c ra rs) (ppc c (ppc-x-form rs ra rs 444)))
(defun ppc-or (c ra rs rb) (ppc c (ppc-x-form rs ra rb 444)))
(defun ppc-and (c ra rs rb) (ppc c (ppc-x-form rs ra rb 28)))
(defun ppc-and. (c ra rs rb) (ppc c (ppc-x-form rs ra rb 28 1)))
(defun ppc-andc (c ra rs rb) (ppc c (ppc-x-form rs ra rb 60)))
(defun ppc-xor (c ra rs rb) (ppc c (ppc-x-form rs ra rb 316)))
(defun ppc-add (c rt ra rb) (ppc c (ppc-x-form rt ra rb 266)))
(defun ppc-subf (c rt ra rb) (ppc c (ppc-x-form rt ra rb 40)))   ; RT = RB - RA
(defun ppc-neg (c rt ra) (ppc c (ppc-x-form rt ra 0 104)))
(defun ppc-mulld (c rt ra rb) (ppc c (ppc-x-form rt ra rb 233)))
(defun ppc-mulhd (c rt ra rb) (ppc c (ppc-x-form rt ra rb 73)))
(defun ppc-sld (c ra rs rb) (ppc c (ppc-x-form rs ra rb 27)))
(defun ppc-srd (c ra rs rb) (ppc c (ppc-x-form rs ra rb 539)))
(defun ppc-srad (c ra rs rb) (ppc c (ppc-x-form rs ra rb 794)))
(defun ppc-sradi (c ra rs sh)
  (ppc c (logior (ash 31 26) (ash rs 21) (ash ra 16) (ash (ldb (byte 5 0) sh) 11)
                 (ash 413 2) (ash (ash sh -5) 1))))
(defun ppc-sldi (c ra rs n) (ppc c (ppc-md-form rs ra n (- 63 n) 1)))
(defun ppc-srdi (c ra rs n) (ppc c (ppc-md-form rs ra (mod (- 64 n) 64) n 0)))
(defun ppc-clrrdi (c ra rs n) (ppc c (ppc-md-form rs ra 0 (- 63 n) 1)))

(defun ppc-mtctr (c rs) (ppc c (logior #x7c0903a6 (ash rs 21))))
(defun ppc-mflr (c rt) (ppc c (logior #x7c0802a6 (ash rt 21))))
(defun ppc-mtlr (c rs) (ppc c (logior #x7c0803a6 (ash rs 21))))
(defun ppc-bctrl (c) (ppc c #x4e800421))
(defun ppc-bcl-next (c) (ppc c #x429f0005))              ; BCL 20,31,.+4

;;; Compares set CR0. Signed and unsigned forms set the same bits, so
;;; each branch names the comparison that preceded it.

(defun ppc-cmpd (c ra rb) (ppc c (ppc-x-form 1 ra rb 0)))
(defun ppc-cmpld (c ra rb) (ppc c (ppc-x-form 1 ra rb 32)))
(defun ppc-cmplw (c ra rb) (ppc c (ppc-x-form 0 ra rb 32)))

(defun ppc-cmp-imm (c ra imm)
  ;; Signed CMPDI, or CMPD with r14.
  (if (typep imm '(signed-byte 16))
      (ppc c (ppc-d-form 11 1 ra (ppc-s16 imm)))
      (progn (ppc-load-constant c 14 imm) (ppc-cmpd c ra 14))))

(defun ppc-cmpl-imm (c ra imm)
  ;; Unsigned CMPLDI, or CMPLD with r14.
  (if (typep imm '(unsigned-byte 16))
      (ppc c (ppc-d-form 10 1 ra imm))
      (progn (ppc-load-constant c 14 imm) (ppc-cmpld c ra 14))))

(defun ppc-cmpl-w-imm (c ra imm)
  ;; CMPLWI on the low word, for layout identifiers and immediate tags.
  (check-type imm (unsigned-byte 32))
  (if (< imm 65536)
      (ppc c (ppc-d-form 10 0 ra imm))
      (progn (ppc-load-constant c 14 imm) (ppc-cmplw c ra 14))))

;;; Constants. HALVES are the four 16-bit fields, least significant
;;; first. LI covers a sign-extended halfword, LIS and ORI a
;;; sign-extended word, and the full form is LIS, ORI, SLDI 32, ORIS,
;;; ORI. Zero ORI and ORIS fields are omitted.

(defun ppc-load-halves (c rd halves)
  (destructuring-bind (h0 h1 h2 h3) halves
    (flet ((all (value &rest hs) (every (lambda (h) (= h value)) hs)))
      (cond ((or (and (all 0 h3 h2 h1) (< h0 #x8000))
                 (and (all #xffff h3 h2 h1) (>= h0 #x8000)))
             (ppc-li c rd (if (>= h0 #x8000) (- h0 #x10000) h0)))
            ((or (and (all 0 h3 h2) (< h1 #x8000))
                 (and (all #xffff h3 h2) (>= h1 #x8000)))
             (ppc-lis c rd h1)
             (unless (zerop h0) (ppc-ori c rd rd h0)))
            (t
             (ppc-lis c rd h3)
             (unless (zerop h2) (ppc-ori c rd rd h2))
             (ppc-sldi c rd rd 32)
             (unless (zerop h1) (ppc-oris c rd rd h1))
             (unless (zerop h0) (ppc-ori c rd rd h0)))))))

(defun ppc-load-constant (c rd value)
  ;; VALUE is a signed or unsigned 64-bit pattern. Each LDB field fits a
  ;; target fixnum.
  (ppc-load-halves c rd (loop for i below 4 collect (ldb (byte 16 (* 16 i)) value))))

(defun ppc-load-tagged (c rd number)
  ;; The fixnum NUMBER shifted left once, from NUMBER's bit fields, so
  ;; the emitter also runs on 63-bit target fixnums.
  (ppc-load-halves c rd (list (* 2 (ldb (byte 15 0) number)) (ldb (byte 16 15) number)
                              (ldb (byte 16 31) number) (ldb (byte 16 47) number))))

(defun ppc-load-tagged-difference (c rd value &optional (base 0))
  ;; 2*(VALUE-BASE) modulo 2^64 from 31-bit halves.
  (let* ((lo (- (ldb (byte 31 0) value) (ldb (byte 31 0) base)))
         (hi (- (- (ash value -31) (ash base -31)) (if (minusp lo) 1 0)))
         (low (ldb (byte 32 0) (+ lo lo))) (high (ldb (byte 32 0) hi)))
    (ppc-load-halves c rd (list (ldb (byte 16 0) low) (ldb (byte 16 16) low)
                                (ldb (byte 16 0) high) (ldb (byte 16 16) high)))))

;;; Memory. Offsets are bytes. LD and STD need a multiple of four, so
;;; other displacements form the address first: in the destination for
;;; a load, in r15 for a store.

(defun ppc-ld (c rt ra offset)
  (assert (/= ra 0))
  (if (zerop (mod offset 4))
      (ppc c (ppc-d-form 58 rt ra (ppc-s16 offset)))
      (let ((base (if (= rt 0) 15 rt)))
        (ppc-addi c base ra offset)
        (ppc c (ppc-d-form 58 rt base 0)))))

(defun ppc-std (c rs ra offset)
  (assert (/= ra 0))
  (if (zerop (mod offset 4))
      (ppc c (ppc-d-form 62 rs ra (ppc-s16 offset)))
      (progn (assert (/= rs 15))
             (ppc-addi c 15 ra offset)
             (ppc c (ppc-d-form 62 rs 15 0)))))

(defun ppc-lwz (c rt ra offset) (ppc c (ppc-d-form 32 rt ra (ppc-s16 offset))))
(defun ppc-stw (c rs ra offset) (ppc c (ppc-d-form 36 rs ra (ppc-s16 offset))))

(defun ppc-load-indexed (c size rt ra rb)
  ;; LDX, LWZX, LHZX or LBZX RT,RA,RB.
  (ppc c (ppc-x-form rt ra rb (ecase size (3 21) (2 23) (1 279) (0 87)))))

(defun ppc-store-indexed (c size rs ra rb)
  (ppc c (ppc-x-form rs ra rb (ecase size (3 149) (1 407) (0 215)))))

(defun ppc-home-disp (home homes)
  (assert (<= 0 home (1- homes)))
  (- (* +word+ (1+ home))))

(defun ppc-home (c load reg home homes)
  ;; Every home is within the 16-bit displacement of LD and STD.
  (let ((disp (ppc-home-disp home homes)))
    (if load (ppc-ld c reg +ppc-fp+ disp) (ppc-std c reg +ppc-fp+ disp))))

(defun ppc-frame-to-sp (c frame)
  ;; ADDI r1,r31,-FRAME. It touches no condition field.
  (ppc-addi c +ppc-sp+ +ppc-fp+ (- frame)))

(defun ppc-sp-adjust (c bytes)
  (assert (zerop (mod bytes 16)))
  (unless (zerop bytes) (ppc-addi c +ppc-sp+ +ppc-sp+ bytes)))

;;; Branches. Local branches are fixups on a B, resolved by the runtime.
;;; A conditional branch is the inverse BC over that B.

(defun ppc-reference (c kind target word)
  (push (list (pc c) kind target) (body-code-fixups c))
  (ppc c word))

(defun ppc-skip (condition)
  ;; BC that skips the next word when CONDITION is false.
  (multiple-value-bind (bit true)
      (ecase condition
        ((:lt :lo) (values 0 t)) ((:ge :hs) (values 0 nil))
        ((:gt :hi) (values 1 t)) ((:le :ls) (values 1 nil))
        (:eq (values 2 t)) (:ne (values 2 nil))
        (:un (values 3 t)) (:nu (values 3 nil)))
    ;; Skip the B when the condition fails: branch on the opposite sense.
    (logior #x40000008 (ash (if true 4 12) 21) (ash bit 16))))

(defun ppc-branch (c condition label)
  (unless (eq condition :al) (ppc c (ppc-skip condition)))
  (ppc-reference c 0 label #x48000000))

(defun ppc-cbz (c reg label)
  (ppc-cmp-imm c reg 0)
  (ppc-branch c :eq label))

(defun ppc-cbnz (c reg label)
  (ppc-cmp-imm c reg 0)
  (ppc-branch c :ne label))

(defun ppc-root-load (c reg kind index)
  ;; BCL 20,31,.+4; MFLR r; ADDIS r,r,ha; LD r,lo(r). The fixup names
  ;; the ADDIS, relative to the MFLR.
  (assert (/= reg 0))
  (ppc-bcl-next c)
  (ppc-mflr c reg)
  (ppc-reference c kind index (ppc-d-form 15 reg reg 0))
  (ppc c (ppc-d-form 58 reg reg 0)))

(defun ppc-call-helper (c offset)
  ;; ELFv2 global entry derives the TOC from r12.
  (ppc-ld c 12 +ppc-exec+ offset)
  (ppc-mtctr c 12)
  (ppc-bctrl c))

(defun ppc-count-deopt (c)
  ;; LD r14; ADDI r14,r14,1; STD r14 on the execution's exit count.
  (ppc-ld c 14 +ppc-exec+ +exec-deopts+)
  (ppc-addi c 14 14 1)
  (ppc-std c 14 +ppc-exec+ +exec-deopts+))

(defun ppc-far-branch (c kind target)
  ;; BCL 20,31,.+4; MFLR r14; ADDIS r14,r14,ha; ADDI r14,r14,lo; MTCTR
  ;; r14; BCTR. The fixup names the ADDIS. The pinned T1 body can lie
  ;; beyond the reach of B, and the prologue has already saved LR.
  (ppc-bcl-next c)
  (ppc-mflr c 14)
  (ppc-reference c kind target (ppc-d-form 15 14 14 0))
  (ppc c (ppc-d-form 14 14 14 0))
  (ppc-mtctr c 14)
  (ppc c #x4e800420))

(defun ppc-arithmetic (c op rd ra rb)
  ;; RD = RA op RB, without overflow detection.
  (ecase op
    (:add (ppc-add c rd ra rb))
    (:sub (ppc-subf c rd rb ra))
    (:logand (ppc-and c rd ra rb))))

(defun ppc-pending (c transfer)
  ;; A helper left a pending transfer.
  (ppc-ld c 14 +ppc-exec+ +exec-pending+)
  (ppc-cbnz c 14 transfer))

;;; T1 profiling. r14 points into the body's non-executable profile page
;;; and r15 holds the heat. Aligned load, add and store deliberately
;;; permit lost increments but never wrap a saturated counter. Sampled
;;; kinds call a private stub with BL when the heat reaches the next
;;; threshold; the frame already holds LR. Stubs preserve r3-r10, so
;;; operands, arguments, the count and the callable survive. The branch
;;; key arrives in r11.

(defun ppc-profile (c kind site)
  (let ((sample (or (= kind +profile-call+) (= kind +profile-branch+) (= kind +profile-tags+)
                    (= kind +profile-layout+) (= kind +profile-trips+))))
    (ppc-bcl-next c)
    (ppc-mflr c 14)
    (ppc-reference c kind site (ppc-d-form 15 14 14 0))  ; ADDIS r14,r14,ha
    (ppc c (ppc-d-form 14 14 14 0))                      ; ADDI r14,r14,lo
    (ppc-lwz c 15 14 0)
    (ppc c (ppc-d-form 11 0 15 #xffff))                  ; CMPWI r15,-1
    (ppc c (if sample #x4182001c #x4182000c))            ; BEQ over the update
    (ppc-addi c 15 15 1)
    (ppc-stw c 15 14 0)
    (when sample
      (let ((stub (or (assoc kind (body-code-profile-stubs c))
                      (first (push (cons kind (gensym)) (body-code-profile-stubs c))))))
        (ppc-lwz c 0 14 4)
        (ppc-cmplw c 15 0)
        (ppc c #x41800008)                               ; BLT over the call
        (ppc-reference c +profile-sample+ (cdr stub) #x48000001))))) ; BL stub

(defun ppc-profile-stubs (c)
  ;; Private, non-collecting leaf entries reached with BL. Keys go in
  ;; r11. Each stub saves r3 and r4 in the protected zone below SP for
  ;; scratch; no pointer escapes into the profile page.
  (when (body-code-profile-stubs c)
    (let ((record (gensym)) (histogram (gensym)) (done (gensym)) (hits nil))
      (flet ((jump (condition label) (ppc-branch c condition label))
             (advance (warm)
               ;; The same 32-bit LCG and interval as x86-64.
               (multiple-value-bind (shift minimum) (sample-spacing warm)
                 (ppc-lwz c 12 14 +profile-seed+)
                 (ppc-load-constant c 3 +sample-multiplier+)
                 (ppc c (ppc-x-form 12 12 3 235))        ; MULLW r12,r12,r3
                 (ppc-load-constant c 3 +sample-increment+)
                 (ppc-add c 12 12 3)
                 (ppc-stw c 12 14 +profile-seed+)
                 ;; RLWINM r12,r12,32-SHIFT,SHIFT,31: a word shift right.
                 (ppc c (logior (ppc-d-form 21 12 12 0) (ash (- 32 shift) 11)
                                (ash shift 6) (ash 31 1)))
                 (ppc-add c 12 12 15)
                 (ppc-addi c 12 12 minimum)
                 (ppc-stw c 12 14 4)))
             (bump (offset)
               (ppc-lwz c 12 14 offset)
               (ppc-addi c 12 12 1)
               (ppc-stw c 12 14 offset)))
        (loop for (kind . label) in (body-code-profile-stubs c) do
          (mark-label c label)
          (ppc-std c 3 +ppc-sp+ -8)
          (ppc-std c 4 +ppc-sp+ -16)
          (cond
            ((= kind +profile-call+)
             ;; The callable is in r10 between its slot load and the call.
             (ppc-ld c 11 10 (- +callable-version-offset+ +callable-tag+)))
            ((= kind +profile-layout+)
             ;; Token one denotes a non-heap operand. Read only the layout
             ;; half of the header after checking the tag.
             (ppc-li c 11 1)
             (ppc-check-tag c +heap-tag+ record)
             (ppc-layout c 3 +heap-tag+ 11)
             (ppc-addi c 11 11 1))
            ((= kind +profile-trips+)
             ;; r3 is the tagged completed count at the taken exit. Keys
             ;; are 1 (zero), 2 (1..3), 3 (4..15) and 4 (16 or more).
             (ppc-li c 11 4)
             (dolist (threshold (trip-thresholds))
               (let ((reached (gensym)))
                 (check-type threshold (unsigned-byte 15))
                 (ppc-cmpl-imm c 3 (* 2 threshold))
                 (jump :hs reached)
                 (ppc-addi c 11 11 -1)
                 (mark-label c reached))))
            ((= kind +profile-tags+)
             ;; Normalize every even low nibble to fixnum tag zero.
             (flet ((nibble (reg from)
                      (let ((odd (gensym)))
                        (ppc-andi. c reg from 15)
                        (ppc-test-bits c reg 1)
                        (jump :ne odd)
                        (ppc-li c reg 0)
                        (mark-label c odd))))
               (nibble 11 3)
               (nibble 12 4)
               (ppc-sldi c 11 11 4)
               (ppc-or c 11 11 12)
               (ppc-addi c 11 11 1)))
            (t
             (assert (= kind +profile-branch+))
             ;; Only the branch sampler pays for the warmup test.
             (ppc-load-constant c 3 +branch-warm-visits+)
             (ppc-cmplw c 15 3)
             (jump :hs record)
             (advance t)
             (jump :al histogram)))
          (unless (= kind +profile-branch+) (jump :al record)))
        (mark-label c record)
        (advance nil)
        (mark-label c histogram)
        (dotimes (i 4)
          (let ((hit (gensym)) (next (gensym)) (retry (gensym)) (claimed (gensym))
                (key (+ +profile-keys+ (* i 8))))
            (push (cons hit (+ +profile-counts+ (* i 4))) hits)
            (ppc-ld c 12 14 key)
            (ppc-cmpd c 12 11)
            (jump :eq hit)
            (ppc-cbnz c 12 next)
            ;; Only a first observation competes to claim a zero key.
            (ppc-addi c 3 14 key)
            (mark-label c retry)
            (ppc c (ppc-x-form 12 0 3 84))               ; LDARX r12,0,r3
            (ppc-cbnz c 12 claimed)
            (ppc c (ppc-x-form 11 0 3 214 1))            ; STDCX. r11,0,r3
            (jump :ne retry)
            (jump :al hit)
            (mark-label c claimed)
            (ppc-cmpd c 12 11)
            (jump :eq hit)
            (mark-label c next)))
        (bump +profile-other+)
        (jump :al done)
        (loop for (label . count) in hits do
          (mark-label c label)
          (bump count)
          (jump :al done))
        (mark-label c done)
        (ppc-ld c 3 +ppc-sp+ -8)
        (ppc-ld c 4 +ppc-sp+ -16)
        (ppc c #x4e800020)))))                           ; BLR

(defun ppc-capture (c)
  ;; capture(exec, a, b, n, c) publishes the results in r3, r4 and r5
  ;; and the count in r9. Move them into C argument order first.
  (ppc-mr c 7 5)
  (ppc-mr c 6 9)
  (ppc-mr c 5 4)
  (ppc-mr c 4 3)
  (ppc-mr c 3 +ppc-exec+)
  (ppc-call-helper c +exec-capture+))

(defun ppc-peek-primary (c)
  (ppc-mr c 3 +ppc-exec+)
  (ppc-call-helper c +exec-peek-primary+))

(defun ppc-restore (c)
  ;; restore(exec) returns the saved prefix: count, then three results.
  (ppc-mr c 3 +ppc-exec+)
  (ppc-call-helper c +exec-restore+))

(defun ppc-saved-results (c)
  (ppc-restore c)
  (ppc-ld c 9 3 0)
  (ppc-ld c 4 3 16)
  (ppc-ld c 5 3 24)
  (ppc-ld c 3 3 8))

(defun ppc-epilogue (c status)
  (ppc-li c 11 status)
  (ppc-ld c 0 +ppc-fp+ 8)
  (ppc-mtlr c 0)
  (ppc-addi c +ppc-sp+ +ppc-fp+ 16)
  (ppc-ld c +ppc-fp+ +ppc-fp+ 0)
  (ppc c #x4e800020))                                    ; BLR

;;; Execution fields the inline float checks read. Asserted in code.rs.
(defconstant +ppc64le-exec-fp-traps+ 664)
(defconstant +ppc64le-exec-fp-fault+ 668)

(defun ppc-abs-single (c rd rs shift)
  ;; RLDICL RD,RS,SHIFT,33: the single-float bits of RS without the sign.
  ;; SHIFT 32 takes them from the high word of a tagged single.
  (ppc c (ppc-md-form rs rd shift 33 0)))

;;; r14 holds the bits of a single-float sum or product. Power runs with
;;; FPSCR traps disabled, so derive the IEEE exception as x86-64 hardware
;;; would raise it. Without its sign, a single's bits exceed #x7f800000
;;; for a NaN and equal it for an infinity. A NaN from non-NaN operands
;;; is invalid (1) and an infinity from finite operands is overflow (8).
;;; When that trap is enabled, record the fault for %SIGNAL-RUNTIME-ERROR
;;; and branch to FAILURE. Otherwise keep the IEEE result. ABS-A and
;;; ABS-B leave an operand's unsigned bits in r0. r15 is scratch.
(defun ppc-single-fault-check (c abs-a abs-b failure)
  (let ((done (gensym)) (nan (gensym)))
    (flet ((skip (operand condition)
             (funcall operand)
             (ppc-cmplw c 0 15)
             (ppc-branch c condition done))
           (trap (code)
             (ppc-lwz c 0 +ppc-exec+ +ppc64le-exec-fp-traps+)
             (ppc-andi. c 0 0 code)
             (ppc-branch c :eq done)
             (ppc-li c 0 code)
             (ppc-stw c 0 +ppc-exec+ +ppc64le-exec-fp-fault+)
             (ppc-branch c :al failure)))
      (ppc-lis c 15 #x7f80)
      (ppc-abs-single c 0 14 0)
      (ppc-cmplw c 0 15)
      (ppc-branch c :lo done)
      (ppc-branch c :hi nan)
      (skip abs-a :hs)
      (skip abs-b :hs)
      (trap 8)
      (mark-label c nan)
      (skip abs-a :hi)
      (skip abs-b :hi)
      (trap 1))
    (mark-label c done)))

(defun ppc-check-tag (c tag failure)
  ;; r12 = r3 & tag mask. Branch to FAILURE unless it equals TAG.
  (ppc-andi. c 12 3 15)
  (ppc-cmp-imm c 12 tag)
  (ppc-branch c :ne failure))

(defun ppc-test-bits (c reg mask)
  ;; ANDI. r0,REG,MASK sets EQ when no bit of MASK is set.
  (ppc-andi. c 0 reg mask))

(defun ppc-layout (c reg tag &optional (into 12))
  ;; Headers are WORDS<<32 | LAYOUT, so the layout is the low word.
  (ppc-lwz c into reg (- tag)))

(defun ppc-compare-nil (c reg)
  (ppc-ld c 14 +ppc-exec+ +exec-nil+)
  (ppc-cmpd c reg 14))

(defun ppc-load-nil (c reg) (ppc-ld c reg +ppc-exec+ +exec-nil+))

(defun ppc-single-cast (c op failure)
  ;; r3 holds the operand. A tagged unsigned word is in [0, 2^33) and
  ;; even. Integer shifts preserve every NaN payload, signaling ones too.
  (ecase op
    (:bits-single
     (ppc-test-bits c 3 1)
     (ppc-branch c :ne failure)
     (ppc-srdi c 12 3 33)
     (ppc-cbnz c 12 failure)
     (ppc-sldi c 3 3 31)
     (ppc-ori c 3 3 +single-tag+))
    (:single-bits
     (ppc-cmpl-w-imm c 3 +single-tag+)
     (ppc-branch c :ne failure)
     (ppc-srdi c 3 3 31))))

(defun ppc-bit-address (c)
  ;; r12 holds the tagged index 2I. Leave the byte offset I/8 in r12 and
  ;; the bit number I mod 8 in r9.
  (ppc-srdi c 12 12 1)
  (ppc-andi. c 9 12 7)
  (ppc-srdi c 12 12 3))

(defun ppc-check-simple-string (c failure)
  (ppc-check-tag c +heap-tag+ failure)
  (assert (= (1+ +string-layout+) +latin1-string-layout+ (1- +bmp-string-layout+)))
  (ppc-layout c 3 +heap-tag+)
  (ppc-addi c 12 12 (- +string-layout+))
  (ppc-cmpl-w-imm c 12 3)
  (ppc-branch c :hs failure))

(defun ppc-integer-helper (c operation transfer)
  ;; Noncollecting arithmetic(exec, r3, r4, OPERATION) with the original
  ;; tagged operands. It returns the exact integer in r3 or leaves a
  ;; pending type error.
  (ppc-mr c 5 4)
  (ppc-mr c 4 3)
  (ppc-mr c 3 +ppc-exec+)
  (ppc-li c 6 operation)
  (ppc-call-helper c +exec-arithmetic+)
  (ppc-pending c transfer))

(defun ppc-fixnum-pair (c failure)
  ;; Both r3 and r4 are fixnums when neither low tag bit is set.
  (ppc-or c 12 3 4)
  (ppc-test-bits c 12 1)
  (ppc-branch c :ne failure))

(defun ppc-fixnum-guard (c low high miss)
  ;; r3 carries the operand. After the tag check an unsigned range test
  ;; of the offset value also rejects values below LOW.
  (check-type low (signed-byte 63))
  (check-type high (signed-byte 63))
  (assert (<= low high))
  (ppc-test-bits c 3 1)
  (ppc-branch c :ne miss)
  (unless (and (= low -4611686018427387904) (= high 4611686018427387903))
    (unless (zerop low)
      (ppc-load-tagged-difference c 12 low)
      (ppc-subf c 3 12 3))
    (ppc-load-tagged-difference c 12 high low)
    (ppc-cmpld c 12 3)
    (ppc-branch c :lo miss)))

;;; Arrays and structures. r3 carries the object and result, r12 the
;;; tagged index and r4 a second value. Payloads start 16 bytes into
;;; the object. Elements load at their natural width.

(defun ppc-unwrap-vector (c &optional size-done logical)
  ;; Type predicates follow the entire descriptor chain. Size queries
  ;; stop at the first descriptor: its fill pointer when LOGICAL and
  ;; active, otherwise its size, regardless of any parent's fill.
  (let ((again (gensym)) (plain (gensym)) (capacity (gensym)))
    (mark-label c again)
    (ppc-check-tag c +instance-tag+ plain)
    (ppc-layout c 3 +instance-tag+)
    (ppc-cmpl-w-imm c 12 +adjustable-vector-layout+)
    (ppc-branch c :ne plain)
    (cond (size-done
           (when logical
             (ppc-ld c 12 3 (- 16 +instance-tag+))
             (ppc-compare-nil c 12)
             (ppc-branch c :eq capacity)
             (ppc-mr c 3 12)
             (ppc-branch c :al size-done)
             (mark-label c capacity))
           (ppc-ld c 3 3 (- 32 +instance-tag+))
           (ppc-branch c :al size-done))
          (t (ppc-ld c 3 3 (- 8 +instance-tag+))
             (ppc-branch c :al again)))
    (mark-label c plain)))

(defun ppc-resolve-array-index (c load-index failure)
  ;; Leave the physical owner in r3 and a tagged index in r12. Each
  ;; descriptor bounds the index by its size and may add a displaced
  ;; fixnum offset. r9 and r14 are scratch, so the index survives.
  (let ((wrapper (gensym)) (again (gensym)) (owned (gensym)) (done (gensym)))
    (ppc-check-tag c +heap-tag+ wrapper)                 ; r12 = low tag
    (funcall load-index)
    (ppc-branch c :al done)
    (mark-label c wrapper)
    (ppc-cmp-imm c 12 +instance-tag+)
    (ppc-branch c :ne failure)
    (funcall load-index)
    (mark-label c again)
    (ppc-layout c 3 +instance-tag+ 9)
    (ppc-cmpl-w-imm c 9 +adjustable-vector-layout+)
    (ppc-branch c :ne failure)
    (ppc-ld c 14 3 (- 32 +instance-tag+))
    (ppc-cmpld c 12 14)
    (ppc-branch c :hs failure)
    ;; NIL is odd. Only displaced descriptors hold a fixnum offset.
    (ppc-ld c 14 3 (- 40 +instance-tag+))
    (ppc-test-bits c 14 1)
    (ppc-branch c :ne owned)
    (ppc-add c 12 12 14)
    (mark-label c owned)
    (assert (and (= 0 (logand 2 +instance-tag+)) (= 2 (logand 2 +heap-tag+))))
    (ppc-ld c 3 3 (- 8 +instance-tag+))                  ; storage link
    (ppc-test-bits c 3 2)
    (ppc-branch c :eq again)                             ; another descriptor
    (mark-label c done)))

(defun ppc-check-string-layout (c failure)
  ;; The heap tag is already checked. r9 is scratch; r12 keeps the index.
  (ppc-layout c 3 +heap-tag+ 9)
  (ppc-cmpl-w-imm c 9 +string-layout+)
  (ppc-branch c :lo failure)
  (ppc-cmpl-w-imm c 9 +bmp-string-layout+)
  (ppc-branch c :hi failure))

(defun ppc-check-octet-vector (c failure)
  (ppc-unwrap-vector c)
  (ppc-check-tag c +heap-tag+ failure)
  (ppc-layout c 3 +heap-tag+)
  (ppc-cmpl-w-imm c 12 +octet-vector-layout+)
  (ppc-branch c :ne failure))

(defun ppc-check-array-index (c load-index failure)
  (funcall load-index)                                   ; r12 = tagged index
  (ppc-test-bits c 12 1)
  (ppc-branch c :ne failure)
  ;; Unsigned comparison with the tagged length rejects negatives too.
  (ppc-ld c 14 3 (- 8 +heap-tag+))
  (ppc-cmpld c 12 14)
  (ppc-branch c :hs failure))

(defun ppc-array-payload (c layout)
  ;; r3 is the checked owner and r12 the tagged index 2I. The element
  ;; replaces r3 before any safepoint can see an interior address.
  (ppc-addi c 14 3 (- 16 +heap-tag+))
  (cond ((= layout +simple-vector-layout+)
         (ppc-sldi c 12 12 2)
         (ppc-load-indexed c 3 3 14 12))
        ((= layout +string-layout+)
         (ppc-sldi c 12 12 1)
         (ppc-load-indexed c 2 3 14 12))
        ((= layout +i16-vector-layout+) (ppc c (ppc-x-form 3 14 12 343))) ; LHAX r3,r14,r12
        ((or (= layout +bmp-string-layout+) (= layout +u16-vector-layout+))
         (ppc-load-indexed c 1 3 14 12))
        ((= layout +bit-vector-layout+)
         (ppc-bit-address c)
         (ppc-load-indexed c 0 3 14 12)
         (ppc-srd c 3 3 9)
         (ppc-andi. c 3 3 1))
        (t (assert (or (= layout +latin1-string-layout+) (= layout +octet-vector-layout+)))
           (ppc-srdi c 12 12 1)
           (ppc-load-indexed c 0 3 14 12))))

(defun ppc-array-tag (c layout)
  (cond ((or (= layout +octet-vector-layout+) (= layout +u16-vector-layout+) (= layout +i16-vector-layout+) (= layout +bit-vector-layout+))
         (ppc-sldi c 3 3 1))
        ((/= layout +simple-vector-layout+)
         (ppc-sldi c 3 3 4)
         (ppc-addi c 3 3 +character-tag+))))

(defun ppc-string-ref (c load-index failure &optional unwrapped)
  (unless unwrapped (ppc-resolve-array-index c load-index failure))
  (let ((narrow (gensym)) (medium (gensym)) (tag (gensym)))
    (flet ((if-layout (layout label)
             (ppc-layout c 3 +heap-tag+ 9)
             (ppc-cmpl-w-imm c 9 layout)
             (ppc-branch c :eq label)))
      (ppc-check-string-layout c failure)
      (ppc-check-array-index c (lambda ()) failure)
      (if-layout +latin1-string-layout+ narrow)
      (if-layout +bmp-string-layout+ medium)
      (ppc-array-payload c +string-layout+)
      (ppc-branch c :al tag)
      (mark-label c medium)
      (ppc-array-payload c +bmp-string-layout+)
      (ppc-branch c :al tag)
      (mark-label c narrow)
      (ppc-array-payload c +latin1-string-layout+)
      (mark-label c tag)
      (ppc-array-tag c +string-layout+))))

(defun ppc-buffer-call (c helper plan inputs homes transfer &key owner-in-r3)
  ;; Noncollecting helper(exec, plan, words, count). Live words are in
  ;; their homes. The words form a temporary slice above a fresh link
  ;; area, in source order.
  (let* ((n (length inputs)) (reserve (+ +ppc-frame-link+ (* 16 (ceiling n 2)))))
    (ppc-sp-adjust c (- reserve))
    ;; The resolved physical owner and tagged index replace the first two.
    (when owner-in-r3
      (ppc-std c 3 +ppc-sp+ +ppc-frame-link+)
      (ppc-std c 12 +ppc-sp+ (+ +ppc-frame-link+ +word+)))
    (loop for h in (if owner-in-r3 (cddr inputs) inputs)
          for offset from (+ +ppc-frame-link+ (if owner-in-r3 (* 2 +word+) 0)) by +word+
          do (ppc-home c t 4 h homes)
             (ppc-std c 4 +ppc-sp+ offset))
    (ppc-addi c 5 +ppc-sp+ +ppc-frame-link+)
    (ppc-load-constant c 4 plan)
    (ppc-load-constant c 6 n)
    (ppc-mr c 3 +ppc-exec+)
    (ppc-call-helper c helper)
    (ppc-sp-adjust c reserve)
    (if (or (= helper +exec-symbol-cell+) (= helper +exec-process-env+) (= helper +exec-key+))
        ;; Symbol cells, file offsets, bytes and integer kernels can
        ;; return tagged zero.
        (ppc-pending c transfer)
        (ppc-cbz c 3 transfer))))                         ; zero means transfer

(defun ppc-check-double (c reg failure)
  ;; REG holds a boxed double-float, or branch to FAILURE. r14 is scratch.
  (ppc-andi. c 14 reg 15)
  (ppc-cmp-imm c 14 +heap-tag+)
  (ppc-branch c :ne failure)
  (ppc-layout c reg +heap-tag+ 14)
  (ppc-cmpl-w-imm c 14 +double-layout+)
  (ppc-branch c :ne failure))

(defun ppc-box-raw-double (c transfer)
  ;; r3 holds the raw binary64 payload. Pass its two halves as tagged
  ;; words to the noncollecting constructor, above a fresh link area.
  (let ((reserve (+ +ppc-frame-link+ 16)))
    (ppc-sp-adjust c (- reserve))
    (ppc c (ppc-md-form 3 14 0 32 0))                     ; CLRLDI r14,r3,32 (low half)
    (ppc-sldi c 14 14 1)
    (ppc-std c 14 +ppc-sp+ +ppc-frame-link+)
    (ppc-srdi c 14 3 32)
    (ppc-sldi c 14 14 1)
    (ppc-std c 14 +ppc-sp+ (+ +ppc-frame-link+ +word+))
    (ppc-addi c 5 +ppc-sp+ +ppc-frame-link+)
    (ppc-load-constant c 4 +double-layout+)
    (ppc-li c 6 2)
    (ppc-mr c 3 +ppc-exec+)
    (ppc-call-helper c +exec-instance+)
    (ppc-sp-adjust c reserve)
    (ppc-cbz c 3 transfer)))

(defun ppc-vector-access (c op load-index failure
                          &key strings store-word store-character load-byte logical transfer)
  ;; Both vector layouts have a tagged length. No interior address
  ;; survives a poll. Only tagged writes need the remembered-set helper.
  (let ((words (gensym)) (done (gensym)))
    (labels ((if-layout (layout label)
               ;; r12 holds the resolved index; test the layout in r9.
               (ppc-layout c 3 +heap-tag+ 9)
               (ppc-cmpl-w-imm c 9 layout)
               (ppc-branch c :eq label))
             (index () (ppc-check-array-index c (lambda ()) failure)))
      (case op
        (:array-size (ppc-unwrap-vector c done logical) (ppc-check-tag c +heap-tag+ failure))
        ((:svref :svstore) (ppc-check-tag c +heap-tag+ failure) (funcall load-index))
        (otherwise (ppc-resolve-array-index c load-index failure)))
      (when (eq op :char-store) (ppc-check-string-layout c failure))
      (if-layout +simple-vector-layout+ words)
      (case op
        (:array-size
         (if-layout +bit-vector-layout+ words)
         (if-layout +octet-vector-layout+ words)
         (if-layout +u16-vector-layout+ words)
         (if-layout +i16-vector-layout+ words)
         (if-layout +packed-vector-layout+ words)
         (if-layout +double-vector-layout+ words)
         (ppc-check-simple-string c failure))
        ((:svref :svstore) (ppc-branch c :al failure))
        (otherwise
         (let ((octets (gensym)) (u16s (gensym)) (i16s (gensym)) (packed (gensym)) (bits (gensym)) (doubles (gensym)))
           (if-layout +double-vector-layout+ doubles)
           (if-layout +bit-vector-layout+ bits)
           (if-layout +octet-vector-layout+ octets)
           (if-layout +u16-vector-layout+ u16s)
           (if-layout +i16-vector-layout+ i16s)
           (when (member op '(:aref :store))
             (if-layout +packed-vector-layout+ packed))
           (cond (strings (ppc-string-ref c load-index failure t) (ppc-branch c :al done))
                 (store-character
                  (ppc-check-string-layout c failure)
                  (index)
                  (funcall store-character)
                  (ppc-branch c :al done))
                 (t (ppc-branch c :al failure)))
           (mark-label c packed)
           (index)
           (cond
             ((or load-byte transfer)
                (if load-byte
                    (progn (funcall load-byte) (ppc-mr c 6 4))
                    (ppc-li c 6 +reserved-tag+))
                (ppc-mr c 5 12)
                (ppc-mr c 4 3)
                (ppc-mr c 3 +ppc-exec+)
                (ppc-call-helper c +exec-packed+)
                (if load-byte (ppc-cbz c 3 failure) (ppc-pending c transfer))
                (ppc-branch c :al done))
             (t (ppc-branch c :al failure)))
           (mark-label c bits)
           (index)
           (if load-byte
               (let ((clear (gensym)) (write (gensym)))
                 ;; Store only tagged 0 or 1. r4-r6 are free: stores
                 ;; happen only in templates, with values in homes.
                 (funcall load-byte)                      ; r4 = tagged value
                 (ppc-cmp-imm c 4 2)
                 (ppc-branch c :eq write)
                 (ppc-cbnz c 4 failure)
                 (mark-label c write)
                 (ppc-bit-address c)
                 (ppc-addi c 14 3 (- 16 +heap-tag+))
                 (ppc-load-indexed c 0 6 14 12)
                 (ppc-li c 5 1)
                 (ppc-sld c 5 5 9)
                 (ppc-cbz c 4 clear)
                 (ppc-or c 6 6 5)
                 (ppc-store-indexed c 0 6 14 12)
                 (ppc-branch c :al done)
                 (mark-label c clear)
                 (ppc-andc c 6 6 5)
                 (ppc-store-indexed c 0 6 14 12))
               (progn
                 (ppc-array-payload c +bit-vector-layout+)
                 (ppc-array-tag c +bit-vector-layout+)))
           (ppc-branch c :al done)
           (dolist (layout (list +u16-vector-layout+ +i16-vector-layout+))
             (let ((signed (= layout +i16-vector-layout+)))
               (mark-label c (if signed i16s u16s))
               (index)
               (if load-byte
                   (progn
                     (funcall load-byte)                      ; r4 = tagged value
                     ;; Bias only for the unsigned range check.
                     (when signed
                       (ppc c (ppc-d-form 15 4 4 1))) ; ADDIS r4,r4,1
                     (ppc-test-bits c 4 1)
                     (ppc-branch c :ne failure)
                     (ppc-cmpl-imm c 4 131070)
                     (ppc-branch c :hi failure)
                     (when signed (ppc c (ppc-d-form 15 4 4 #xffff)))
                     (ppc-srdi c 4 4 1)
                     (ppc-addi c 14 3 (- 16 +heap-tag+))
                     (ppc-store-indexed c 1 4 14 12))
                   (progn
                     (ppc-array-payload c layout)
                     (ppc-array-tag c layout)))
               (ppc-branch c :al done)))
           (mark-label c octets)
           (index)
           (if load-byte
               (progn
                 (ppc-srdi c 12 12 1)
                 (funcall load-byte)                      ; r4 = tagged value
                 (ppc-test-bits c 4 1)
                 (ppc-branch c :ne failure)
                 (ppc-cmpl-imm c 4 510)
                 (ppc-branch c :hi failure)
                 (ppc-srdi c 4 4 1)
                 (ppc-addi c 14 3 (- 16 +heap-tag+))
                 (ppc-store-indexed c 0 4 14 12))
               (progn
                 (ppc-array-payload c +octet-vector-layout+)
                 (ppc-array-tag c +octet-vector-layout+)))
           (ppc-branch c :al done)
           ;; Packed binary64 elements, eight bytes each. r12 is the
           ;; tagged index 2I, so the byte offset is r12*4.
           (mark-label c doubles)
           (index)
           (if load-byte
               (progn
                 (funcall load-byte)                      ; r4 = boxed double
                 (ppc-sldi c 15 12 2)
                 (ppc-add c 15 3 15)
                 (ppc-addi c 15 15 (- 16 +heap-tag+))
                 (ppc-check-double c 4 failure)
                 (ppc-ld c 4 4 (- 8 +heap-tag+))
                 (ppc c (ppc-d-form 62 4 15 0)))          ; STD r4,0(r15)
               (progn
                 (ppc-sldi c 14 12 2)
                 (ppc-add c 14 3 14)
                 (ppc-ld c 3 14 (- 16 +heap-tag+))
                 (if transfer (ppc-box-raw-double c transfer) (ppc-branch c :al failure))))
           (ppc-branch c :al done))))
      (mark-label c words)
      (if (eq op :array-size)
          (ppc-ld c 3 3 (- 8 +heap-tag+))
          (progn
            (index)
            (if store-word
                (funcall store-word)
                (ppc-array-payload c +simple-vector-layout+))))
      (mark-label c done))))

(defun ppc-vector-call (c mode inputs homes failure transfer)
  ;; A dense T1 frame reports a bad sequence or size with the object in
  ;; r3 through the runtime-error stubs, as template.lisp does.
  (flet ((load-input (reg h) (ppc-home c t reg h homes))
         (reported (kind) (if (body-code-runtime-ok c) (runtime-failure-label c kind) failure)))
    (ecase mode
      (:length
       (load-input 3 (first inputs))
       (ppc-vector-access c :array-size nil (reported +runtime-sequence-error+) :logical t))
      (:require
       (load-input 3 (first inputs))
       (ppc-compare-nil c 3)
       (ppc-branch c :eq failure))
      (:elements (ppc-buffer-call c +exec-vector+ 0 inputs homes transfer))
      (:packed (ppc-buffer-call c +exec-vector+ 9 inputs homes transfer))
      (:packed-kind (ppc-buffer-call c +exec-vector+ 10 inputs homes transfer))
      ((:fill :octets :u16s :i16s :bits :string :base-string :doubles)
       (assert (= 2 (length inputs)))
       (load-input 3 (first inputs))
       (ppc-fixnum-guard c 0 (- #xffffffff 2) (reported +runtime-size-error+))
       (when (eq mode :doubles)
         (load-input 4 (second inputs))
         (ppc-check-double c 4 failure))
       (when (member mode '(:octets :u16s :i16s :bits :base-string))
         (load-input 3 (second inputs))
         (ppc-fixnum-guard c (if (eq mode :i16s) -32768 0)
                           (ecase mode (:bits 1) ((:octets :base-string) 255) (:u16s 65535) (:i16s 32767)) failure))
       (when (eq mode :string)
         (load-input 3 (second inputs))
         (ppc-check-tag c +character-tag+ failure))
       (ppc-buffer-call c +exec-vector+ (ecase mode (:fill 1) (:octets 2) (:string 3) (:bits 4) (:doubles 5) (:u16s 6) (:base-string 7) (:i16s 8))
                        inputs homes transfer))
      ((:store :svstore :char-store :schar-store)
       (destructuring-bind (owner index value) inputs
         (load-input 3 owner)
         (when (eq mode :schar-store)
           (ppc-check-simple-string c failure)
           (setf mode :char-store))
         (ppc-vector-access
          c mode (lambda () (load-input 12 index)) failure
          :store-character
          (lambda ()
            ;; Preserve the resolved owner in r3 and index in r12.
            (load-input 4 value)
            (ppc-andi. c 9 4 15)
            (ppc-cmp-imm c 9 +character-tag+)
            (ppc-branch c :ne failure)
            (ppc-buffer-call c +exec-store-slot+ 1 inputs homes transfer :owner-in-r3 t))
          :load-byte (lambda () (load-input 4 value))
          :store-word (lambda ()
                        (ppc-buffer-call c +exec-store-slot+ 0 inputs homes transfer
                                         :owner-in-r3 t)))
         (load-input 3 value))))))

(defun ppc-copy-words (c count)
  ;; Copy COUNT>0 words from 8(r6) upward to 8(r7) upward. r5 counts.
  (let ((copy (gensym)))
    (ppc-load-constant c 5 count)
    (mark-label c copy)
    (ppc c (ppc-d-form 58 8 6 9))                          ; LDU r8,8(r6)
    (ppc c (ppc-d-form 62 8 7 9))                          ; STDU r8,8(r7)
    (ppc-addi c 5 5 -1)
    (ppc-cbnz c 5 copy)))

(defun ppc-structure (c descriptor inputs homes failure transfer)
  ;; Live inputs are in tagged homes before any helper call. r3 and r12
  ;; are scratch. Every guard precedes the first mutation.
  (destructuring-bind (kind operand variants) descriptor
    (let ((done (gensym)) (miss (if (eq kind :test) (gensym) failure)))
      (labels ((load-argument (home) (ppc-home c t 3 home homes))
               (check-field (home bounds)
                 (when bounds
                   (load-argument home)
                   (case bounds
                     (:octet-vector (ppc-check-octet-vector c failure))
                     (:boxed-double (ppc-check-double c 3 failure))
                     (otherwise (ppc-fixnum-guard c (first bounds) (second bounds) failure)))))
               (dispatch ()
                 (load-argument (first inputs))
                 (ppc-check-tag c +instance-tag+ miss)
                 (ppc-layout c 3 +instance-tag+)          ; r12 = layout id
                 (let ((handlers nil))
                   (loop for (id payload) in variants
                         for label = (or (cdr (assoc payload handlers :test #'equal))
                                         (cdar (push (cons payload (gensym)) handlers)))
                         do (ppc-cmpl-w-imm c 12 id)
                            (ppc-branch c :eq label))
                   (ppc-branch c :al miss)
                   (loop for (payload . label) in handlers do
                     (mark-label c label)
                     (ecase kind
                       (:test (load-argument (second inputs)))
                       (:read (ppc-ld c 3 3 (- (* +word+ (1+ operand)) +instance-tag+)))
                       (:copy
                        ;; Copy the actual layout into an aligned stack
                        ;; slice before borrowing the heap for allocation.
                        (let ((bytes (+ +ppc-frame-link+ (* 16 (ceiling payload 2)))))
                          (ppc-sp-adjust c (- bytes))
                          (when (plusp payload)
                            (ppc-addi c 6 3 (- +instance-tag+))
                            (ppc-addi c 7 +ppc-sp+ (- +ppc-frame-link+ +word+))
                            (ppc-copy-words c payload))
                          ;; instance(exec, layout, words, count)
                          (ppc-mr c 4 12)
                          (ppc-addi c 5 +ppc-sp+ +ppc-frame-link+)
                          (ppc-load-constant c 6 payload)
                          (ppc-mr c 3 +ppc-exec+)
                          (ppc-call-helper c +exec-instance+)
                          (ppc-sp-adjust c bytes))
                        (ppc-cbz c 3 transfer))
                       (:write
                        (if (eq payload :read-only)
                            (ppc-branch c :al failure)
                            (progn
                              (check-field (second inputs) payload)
                              (ppc-buffer-call c +exec-store-slot+ operand inputs homes transfer)
                              (load-argument (second inputs))))))
                     (ppc-branch c :al done)))))
        (if (eq kind :allocate)
            (progn
              (assert (= (length inputs) (length variants)))
              (mapc #'check-field inputs variants)
              (ppc-buffer-call c +exec-instance+ operand inputs homes transfer))
            (dispatch))
        (when (eq kind :test)
          (mark-label c miss)
          (ppc-load-nil c 3))
        (mark-label c done)))))

;;; Templates. r3 carries the operand and result unless a lambda list
;;; says otherwise.

(defun ppc-control (c action index load-key)
  ;; control(exec, owner, action, index, key), owner = FP.
  (ppc-mr c 4 +ppc-fp+)
  (ppc-load-constant c 5 action)
  (ppc-load-constant c 6 index)
  (if load-key (funcall load-key) (ppc-li c 7 0))
  (ppc-mr c 3 +ppc-exec+)
  (ppc-call-helper c +exec-control+))

(defun ppc-special (c op index load-key transfer)
  (check-type index (unsigned-byte 32))
  (ppc-control c (ecase op (:bind-special +ctrl-bind+) (:write-special +ctrl-write+)
                           (:read-special +ctrl-read+))
               index (unless (eq op :read-special) load-key))
  (ppc-pending c transfer))

(defun ppc-tag-test (c kind load-truth)
  ;; r3 holds the operand. Leave TRUTH or NIL in r3.
  (let ((hit (gensym)) (miss (gensym)) (done (gensym)))
    (flet ((if-nil (label)
             (ppc-compare-nil c 3)
             (ppc-branch c :eq label)))
      (ecase kind
        (:null (if-nil hit) (ppc-branch c :al miss))
        (:list (ppc-check-tag c +list-tag+ miss))
        (:cons (if-nil miss) (ppc-check-tag c +list-tag+ miss))
        (:atom (if-nil hit)
               (ppc-check-tag c +list-tag+ hit)
               (ppc-branch c :al miss))
        (:character (ppc-check-tag c +character-tag+ miss))
        (:function (ppc-check-tag c +callable-tag+ miss))
        (:heap (ppc-check-tag c +heap-tag+ miss))
        (:single-float (ppc-cmpl-w-imm c 3 +single-tag+)
                       (ppc-branch c :ne miss))
        (:octet-vector (ppc-check-octet-vector c miss))
        (:string (ppc-unwrap-vector c) (ppc-check-simple-string c miss))
        (:simple-string
         ;; Only a simple NIL vector has a zero adjustable flag.
         (let ((descriptor (gensym)))
           (ppc-check-simple-string c descriptor)
           (ppc-branch c :al hit)
           (mark-label c descriptor)
           (ppc-check-tag c +instance-tag+ miss)
           (ppc-layout c 3 +instance-tag+)
           (ppc-cmpl-w-imm c 12 +adjustable-vector-layout+)
           (ppc-branch c :ne miss)
           (ppc-ld c 12 3 (- 24 +instance-tag+))
           (ppc-cmp-imm c 12 0)
           (ppc-branch c :ne miss)))
        ((:symbol :simple-vector :ratio :bignum :double-float :complex :bit-vector :simple-bit-vector
          :u16-vector :i16-vector :double-vector)
         (when (member kind '(:bit-vector :u16-vector :i16-vector :double-vector)) (ppc-unwrap-vector c))
         (when (eq kind :symbol) (if-nil hit))
         (ppc-check-tag c +heap-tag+ miss)
         (ppc-layout c 3 +heap-tag+)
         (ppc-cmpl-w-imm c 12 (ecase kind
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
         (ppc-branch c :ne miss))))
    (mark-label c hit)
    (funcall load-truth)
    (ppc-branch c :al done)
    (mark-label c miss)
    (ppc-load-nil c 3)
    (mark-label c done)))

(defun ppc-fixnum-test (c low high load-truth)
  (let ((miss (gensym)) (done (gensym)))
    (ppc-fixnum-guard c low high miss)
    (funcall load-truth)
    (ppc-branch c :al done)
    (mark-label c miss)
    (ppc-load-nil c 3)
    (mark-label c done)))

(defun ppc-code-char (c failure)
  ;; r3 holds a tagged fixnum. Leave its character, or NIL for a
  ;; surrogate, in r3. r12 is scratch.
  (let ((scalar (gensym)) (done (gensym)))
    (ppc-fixnum-guard c 0 #x10ffff failure)
    ;; All surrogate code points share the same high bits.
    (ppc-srdi c 12 3 12)
    (ppc-cmp-imm c 12 27)
    (ppc-branch c :ne scalar)
    (ppc-load-nil c 3)
    (ppc-branch c :al done)
    (mark-label c scalar)
    (ppc-sldi c 3 3 3)
    (ppc-addi c 3 3 +character-tag+)
    (mark-label c done)))

(defun ppc-char-code (c failure)
  (ppc-check-tag c +character-tag+ failure)
  ;; Remove the low tag and leave the scalar shifted once.
  (ppc-addi c 3 3 (- +character-tag+))
  (ppc-srdi c 3 3 3))

(defun ppc-prepare (c tail exhausted)
  ;; prepare(exec, tail) is zero once the packet can hold TAIL.
  (ppc-load-constant c 4 tail)
  (ppc-mr c 3 +ppc-exec+)
  (ppc-call-helper c +exec-prepare+)
  (ppc-cbnz c 3 exhausted))

(defun ppc-result-tail (c sources grow load-source)
  ;; GROW may call out while every operand is still rooted. Once the
  ;; first tail word is written there is no poll before the return or
  ;; capture.
  (when sources
    (let ((ready (gensym)) (tail (length sources)))
      (assert (< (+ 3 tail) +count-limit+))
      (ppc-ld c 12 +ppc-exec+ +exec-capacity+)
      (ppc-cmpl-imm c 12 tail)
      (ppc-branch c :hs ready)
      (funcall grow tail)
      (mark-label c ready)
      (ppc-ld c 12 +ppc-exec+ +exec-scratch+)
      (loop for src in sources for offset from 0 by +word+
            do (funcall load-source 3 src)
               (ppc-std c 3 12 offset)))))

(defun ppc-overflow (c inputs load-source)
  ;; Overflow words go at SP in source order, so the callee reads
  ;; argument 6 at 16(FP). Padding sits above. Returns T if any.
  (let* ((tail (nthcdr 6 inputs))
         (reserve (* +word+ (+ (length tail) (if (oddp (length tail)) 1 0)))))
    (assert (<= (length inputs) +stack-argument-limit+))
    (when tail
      (ppc-sp-adjust c (- reserve))
      (loop for src in tail for k from 0
            do (funcall load-source 3 src)
               (ppc-std c 3 +ppc-sp+ (* +word+ k)))
      t)))

(defun ppc-named-dispatch (c slot transfer frame &optional site)
  ;; A sampled call profiles the callable between its load and the call.
  (ppc-root-load c 10 (if site +profile-slot+ 1) slot)
  (when site (ppc-profile c +profile-call+ site))
  (ppc-callable-dispatch c transfer frame))

(defun ppc-callable-dispatch (c transfer frame)
  ;; r10 holds the callable, r9 the count and r3-r8 the arguments. The
  ;; return map is the instruction after BCTRL, the address the callee
  ;; saves at 8(FP).
  (ppc-ld c 12 10 (- +entry-offset+ +callable-tag+))
  (ppc-mtctr c 12)
  (ppc-bctrl c)
  (push (pc c) (body-code-calls c))
  (when frame (ppc-frame-to-sp c frame))
  (ppc-cbnz c 11 transfer))

(defun ppc-count (c n) (ppc-load-constant c 9 n))

(defun ppc-nth-value (c load-index invalid)
  ;; Guard before consuming the packet, so T2 can resume in T1.
  (let ((prefix (gensym)) (missing (gensym)) (done (gensym)))
    (funcall load-index 4)
    (ppc-test-bits c 4 1)
    (ppc-branch c :ne invalid)
    (ppc-cmp-imm c 4 0)
    (ppc-branch c :lt invalid)
    (ppc-restore c)
    (funcall load-index 4)
    (ppc-srdi c 4 4 1)
    (ppc-ld c 14 3 0)
    (ppc-cmpld c 4 14)
    (ppc-branch c :hs missing)                           ; index >= count
    (ppc-cmpl-imm c 4 3)
    (ppc-sldi c 4 4 3)                                   ; leaves CR0 alone
    (ppc-branch c :lo prefix)
    (ppc-ld c 12 +ppc-exec+ +exec-scratch+)
    (ppc-addi c 12 12 (- (* 3 +word+)))
    (ppc-load-indexed c 3 3 12 4)
    (ppc-branch c :al done)
    (mark-label c prefix)
    (ppc-addi c 14 3 +word+)
    (ppc-load-indexed c 3 3 14 4)
    (ppc-branch c :al done)
    (mark-label c missing)
    (ppc-load-nil c 3)
    (mark-label c done)))

(defun ppc-pop-value (c item present store)
  ;; pop_value(exec) returns a 16-byte pair in r3 and r4.
  (ppc-mr c 3 +ppc-exec+)
  (ppc-call-helper c +exec-pop-value+)
  (funcall store item 3)
  (funcall store present 4))

(defun ppc-bind-values (c destinations store)
  ;; The restored tail is untraced until every home is filled.
  (ppc-restore c)
  (ppc-ld c 9 3 0)
  (ppc-ld c 12 +ppc-exec+ +exec-scratch+)
  (loop for dst in destinations for i from 0 for ready = (gensym)
        do (ppc-load-nil c 4)
           (ppc-cmpl-imm c 9 (1+ i))
           (ppc-branch c :lo ready)                      ; count <= i
           (if (< i 3)
               (ppc-ld c 4 3 (* +word+ (1+ i)))
               (ppc-ld c 4 12 (* +word+ (- i 3))))
           (mark-label c ready)
           (funcall store dst 4)))

(defun ppc-combine-values (c groups slot transfer frame &optional site invoke)
  (check-type groups (unsigned-byte 32))
  (check-type slot (or null (unsigned-byte 32)))
  ;; combine(exec, groups, call) returns the spread prefix COUNT,
  ;; A0..A5, then the tail, or zero on transfer.
  (ppc-load-constant c 4 groups)
  (ppc-li c 5 (if (or slot invoke) 1 0))
  (ppc-mr c 3 +ppc-exec+)
  (ppc-call-helper c +exec-combine+)
  (ppc-cbz c 3 transfer)
  (when (or slot invoke)
    ;; No poll until the callee owns the arguments.
    (let ((ready (gensym)) (stack (gensym)) (copy (gensym)))
      (ppc-mr c 12 3)
      (ppc-ld c 9 12 0)
      (ppc-cmpl-imm c 9 7)
      (ppc-branch c :lo ready)
      (ppc-cmpl-imm c 9 (1+ +stack-argument-limit+))
      (ppc-branch c :lo stack)
      ;; Beyond the limit the callee receives the packed vector.
      (ppc-sp-adjust c -16)
      (ppc-ld c 3 12 (* 7 +word+))
      (ppc-std c 3 +ppc-sp+ 0)
      (ppc-branch c :al ready)
      (mark-label c stack)
      ;; Reserve COUNT-6 words rounded up to 16 bytes, then copy them
      ;; in order from the lowest address.
      (ppc-addi c 5 9 -6)
      (ppc-sldi c 4 5 3)
      (ppc-addi c 4 4 15)
      (ppc-clrrdi c 4 4 4)
      (ppc-neg c 4 4)
      (ppc-add c +ppc-sp+ +ppc-sp+ 4)
      (ppc-addi c 6 12 (* 6 +word+))
      (ppc-addi c 7 +ppc-sp+ (- +word+))
      (mark-label c copy)
      (ppc c (ppc-d-form 58 8 6 9))                        ; LDU r8,8(r6)
      (ppc c (ppc-d-form 62 8 7 9))                        ; STDU r8,8(r7)
      (ppc-addi c 5 5 -1)
      (ppc-cbnz c 5 copy)
      (mark-label c ready))
    (loop for reg in (list +ppc64le-args-0+ +ppc64le-args-1+ +ppc64le-args-2+
                           +ppc64le-args-3+ +ppc64le-args-4+ +ppc64le-args-5+)
          for offset from +word+ by +word+
          do (ppc-ld c reg 12 offset))
    (ppc-ld c 9 12 0)
    (if invoke (funcall invoke) (ppc-named-dispatch c slot transfer frame site))
    (ppc-capture c)))

;; The count is checked before the first load. Beyond the stack argument
;; limit the single incoming word is the tagged packed vector. Every
;; register argument is already in its home, so r3 is free.
(defun ppc-incoming (c arity store)
  (let ((packed (> arity +stack-argument-limit+)))
    (when packed
      (ppc-ld c 12 +ppc-fp+ +incoming+)
      (ppc-addi c 12 12 (- (* 2 +word+) +heap-tag+)))
    (loop for i from 6 below arity do
      (if packed
          (ppc-ld c 3 12 (* +word+ (- i 6)))
          (ppc-ld c 3 +ppc-fp+ (+ +incoming+ (* +word+ (- i 6)))))
      (funcall store i 3))))

(defun ppc-spill-environment (c home store)
  ;; r10 still holds the callable. r3-r8 hold arguments, so stage in r12.
  (when home
    (ppc-ld c 12 10 (- +environment-offset+ +callable-tag+))
    (funcall store home 12)))

(defun emit-ranged-entry-ppc64le (c minimum maximum homes registers store failure rest-p transfer
                                  &optional environment)
  ;; Keep the raw count at the frame bottom for the walker. The tagged
  ;; copy is an ordinary input and may die before the first poll.
  (assert (<= 0 minimum (if rest-p maximum (1- maximum))))
  (flet ((compare-count (count condition label)
           (ppc-cmpl-imm c 9 count)
           (ppc-branch c condition label)))
    (compare-count minimum :lo failure)
    (compare-count (if rest-p (1- +count-limit+) maximum) :hi failure)
    (ppc-std c 9 +ppc-sp+ 0)
    (ppc-spill-environment c environment store)
    ;; r3-r8 still hold arguments, so stage the count and zeros in r12
    ;; and r0.
    (ppc-add c 12 9 9)
    (funcall store maximum 12)
    (ppc-li c 0 0)
    (loop for i from minimum below homes
          unless (or (= i maximum) (eql i environment)) do (funcall store i 0))
    (let ((done (gensym)))
      (dotimes (i maximum)
        ;; An omitted register may hold arbitrary bits. No unprovided
        ;; argument, including a stack word, may be read as a Lisp value.
        (when (>= i minimum) (compare-count i :eq done))
        (cond ((< i 6) (funcall store i (elt registers i)))
              (t
               (when (= i 6)
                 (ppc-addi c 12 +ppc-fp+ +incoming+)
                 (when (or rest-p (> maximum +stack-argument-limit+))
                   (let ((ready (gensym)))
                     (compare-count +stack-argument-limit+ :ls ready)
                     (ppc-ld c 12 12 0)
                     (ppc-addi c 12 12 (- (* 2 +word+) +heap-tag+))
                     (mark-label c ready))))
               (ppc-ld c 3 12 (* +word+ (- i 6)))
               (funcall store i 3))))
      (mark-label c done))
    (when rest-p
      ;; Spill the register prefix above a fresh link area in source
      ;; order. save_rest(exec, prefix, incoming, count, maximum) reads
      ;; only supplied positions and cannot poll.
      (let ((reserve (+ +ppc-frame-link+ 48)))
        (ppc-sp-adjust c (- reserve))
        (loop for reg from 3 to 8 for offset from +ppc-frame-link+ by +word+
              do (ppc-std c reg +ppc-sp+ offset))
        (ppc-addi c 4 +ppc-sp+ +ppc-frame-link+)
        (ppc-addi c 5 +ppc-fp+ +incoming+)
        (ppc-mr c 6 9)
        (ppc-load-constant c 7 maximum)
        (ppc-mr c 3 +ppc-exec+)
        (ppc-call-helper c +exec-save-rest+)
        (ppc-sp-adjust c reserve)
        (ppc-cbnz c 3 transfer)))))

(defun ppc-frame-size (homes minimum)
  ;; The homes, then the link area at the frame bottom.
  (+ (entry-frame-size homes minimum) +ppc-frame-link+))

(defun ppc-overflow-check (c op a b overflow)
  ;; r14 = A op B. Branch to OVERFLOW unless it is representable. For a
  ;; sum the result's sign differs from both operands' exactly on
  ;; overflow, for a difference from the minuend's and opposite the
  ;; subtrahend's.
  (ecase op
    (:add (ppc-add c 14 a b)
          (ppc-xor c 15 14 a)
          (ppc-xor c 0 14 b))
    (:sub (ppc-subf c 14 b a)
          (ppc-xor c 15 a b)
          (ppc-xor c 0 a 14)))
  (ppc-and. c 0 15 0)
  (ppc-branch c :lt overflow))

;;; r3 holds the counter and r4 the limit of a counted loop that failed
;;; the fixnum test. A fixnum limit means the counter overflowed. A
;;; bignum limit is beyond every fixnum, so its sign decides. Anything
;;; else is not an integer, as with EMIT-LIMIT-STUBS on x86-64.
(defun ppc-limit-stubs (c)
  (loop for (label op done resume bad-number bad-type) in (reverse (body-code-limit-stubs c)) do
    (let ((negative (gensym)) (other (gensym)))
      (mark-label c label)
      (ppc-test-bits c 4 +fixnum-mask+)
      (ppc-branch c :eq bad-number)
      (ppc-mr c 3 4)
      (ppc-check-tag c +heap-tag+ other)
      (ppc-layout c 3 +heap-tag+)
      (ppc-cmpl-w-imm c 12 +bignum-layout+)
      (ppc-branch c :ne other)
      ;; The tagged signed limb count.
      (ppc-ld c 12 3 (- 8 +heap-tag+))
      (ppc-cmp-imm c 12 0)
      (ppc-branch c :lt negative)
      (ppc-branch c :al (if (eq op :exit-ge) resume done))
      (mark-label c negative)
      (ppc-branch c :al (if (eq op :exit-ge) done resume))
      (mark-label c other)
      (ppc-branch c :al (if (body-code-runtime-ok c)
                            (runtime-failure-label c +runtime-integer-error+)
                            bad-type)))))

;;; r3 failed a type check. Run the Lisp signaller nested at this frame
;;; through runtime_error(exec, fp, pc, kind, datum), a poll-shaped site
;;; whose map covers every home: only dense T1 frames use it. A handler's
;;; transfer leaves its token pending, otherwise the type error code
;;; does, as with EMIT-RUNTIME-FAILURE-STUBS on x86-64.
(defun ppc-runtime-failure-stubs (c transfer)
  (loop for (kind . label) in (reverse (body-code-runtime-failures c)) do
    (let ((return (gensym)))
      (mark-label c label)
      (ppc-mr c 7 3)
      (ppc-li c 6 (* 2 kind))
      (ppc-ld c 12 +ppc-exec+ +exec-runtime-error+)
      (ppc-mr c 3 +ppc-exec+)
      (ppc-mr c 4 +ppc-fp+)
      (ppc-bcl-next c)
      (ppc-mflr c 5)
      (ppc-reference c 3 return (ppc-d-form 14 5 5 0))   ; ADDI r5,r5,return
      (ppc-mtctr c 12)
      (ppc-bctrl c)
      (mark-label c return)
      (push (logior #x80000000 (pc c)) (body-code-calls c))
      ;; The loader expects the poll status test after every such site.
      (ppc-cbnz c 3 transfer)
      (ppc-branch c :al transfer))))

;;; At the transfer label of a frame with handlers or bindings, an error
;;; code still pending from a failed check, helper or callee becomes its
;;; Lisp condition in this frame's dynamic context (EMIT-PENDING-CONVERSION
;;; in template.lisp). runtime_error(exec, fp, pc, kind, datum) runs the
;;; signaller nested at a poll-shaped site whose map covers every home,
;;; all of which are tagged in T1. A handler's transfer comes back to
;;; TRANSFER with its token pending; otherwise the code stays pending.
(defun ppc-pending-conversion (c transfer)
  (let ((skip (gensym)) (return (gensym)))
    (ppc-ld c 6 +ppc-exec+ +exec-pending+)
    (ppc-cbz c 6 skip)
    (ppc-cmpl-imm c 6 9)                                 ; the largest error code
    (ppc-branch c :hi skip)
    (ppc-cmpl-imm c 6 6)                                 ; DELIVER is a transfer
    (ppc-branch c :eq skip)
    (ppc-sldi c 6 6 1)
    (ppc-addi c 6 6 32)                                  ; fixnum 16+code
    (ppc-load-nil c 7)                                   ; no datum
    (ppc-ld c 12 +ppc-exec+ +exec-runtime-error+)
    (ppc-mr c 3 +ppc-exec+)
    (ppc-mr c 4 +ppc-fp+)
    (ppc-bcl-next c)
    (ppc-mflr c 5)
    (ppc-reference c 3 return (ppc-d-form 14 5 5 0))     ; ADDI r5,r5,return
    (ppc-mtctr c 12)
    (ppc-bctrl c)
    (mark-label c return)
    (push (logior #x80000000 (pc c)) (body-code-calls c))
    (ppc-cbnz c 3 transfer)
    (mark-label c skip)))

(defun emit-baseline-ppc64le (definition revision arity homes operations
                              &optional minimum rest-p selected encoder layout shuffle leaves)
  "Return an installable ppc64le object for the T1 templates, or for
stack-assigned or register-assigned T2 through SELECTED and SHUFFLE."
  (declare (ignore layout))
  (check-type definition (integer 1 #xffffffff))
  (check-type revision (integer 1 #xffffffff))
  (assert (<= 0 arity +home-limit+))
  (assert (<= arity homes +home-limit+))
  (let ((c (make-body-code :runtime-ok (not shuffle)))
        (frame (ppc-frame-size homes minimum))
        (environment (environment-home operations arity))
        (bad-arity (gensym)) (transfer (gensym)) (bad-number (gensym))
        (bad-call (gensym)) (unbound-call (gensym)) (symbol-calls nil)
        (bad-list (gensym)) (exhausted (gensym)) (landings nil)
        (seen (make-hash-table)) (fast-headers nil)
        (args (vector +ppc64le-args-0+ +ppc64le-args-1+ +ppc64le-args-2+
                      +ppc64le-args-3+ +ppc64le-args-4+ +ppc64le-args-5+)))
    (assert (< frame 32768))
    (labels ((load-home (reg index) (ppc-home c t reg index homes))
             (store-home (index reg) (ppc-home c nil reg index homes))
             (resume (id phase)
               (push (list id phase (pc c)) (body-code-resumes c)))
             (control (action &optional key landing (index 0) (literal 0))
               ;; Landing numbers never escape their owning body.
               (ppc-control c action (if landing (length (push landing landings)) index)
                            (cond (key (lambda () (load-home 7 key)))
                                  ((plusp literal) (lambda () (ppc-load-constant c 7 literal))))))
             (decision (condition target id)
               (if (eq t *profile-t1*)
                   (progn
                     ;; Encode false/true as nonzero histogram keys 1/2 in
                     ;; r11. LI leaves the condition field alone.
                     (ppc-li c 11 1)
                     (ppc c (ppc-skip condition))
                     (ppc-li c 11 2)
                     (ppc-profile c +profile-branch+ id)
                     (ppc-cmp-imm c 11 2)
                     (if (and *profile-trip-tests* (gethash id *profile-trip-tests*))
                         (let ((body (gensym)))
                           (ppc-branch c :ne body)
                           (ppc-profile c +profile-trips+ id)
                           (ppc-branch c :al target)
                           (mark-label c body))
                         (ppc-branch c :eq target)))
                   (ppc-branch c condition target)))
             (control-status (condition)
               ;; Branch to the transfer exit on the helper's result.
               (if (eq condition :eq) (ppc-cbz c 3 transfer) (ppc-cbnz c 3 transfer)))
             (prepare (tail) (ppc-prepare c tail exhausted))
             (invoke (target cleanup)
               ;; r10 is the callable register and r12 scratch, so r9
               ;; and r3-r8 survive the guard and any symbol resolution.
               (let ((miss (gensym)) (entry (gensym)))
                 (load-home 10 target)
                 (ppc-andi. c 12 10 15)
                 (ppc-cmp-imm c 12 +callable-tag+)
                 (ppc c (ppc-skip :ne))
                 (ppc-reference c +invoke-guard+ miss #x48000000) ; B miss
                 (push (cons miss entry) symbol-calls)
                 (mark-label c entry)
                 (ppc-callable-dispatch c transfer cleanup)))
             (result-tail (sources)
               (ppc-result-tail c sources #'prepare #'load-home))
             (poll (disabled id)
               ;; poll(exec, fp, pc) with the exact return address. The
               ;; map covers the homes, which are the only roots here.
               (let ((return (gensym)) (start nil))
                 (ppc-ld c 12 +ppc-exec+ +exec-poll+)
                 (ppc-cbz c 12 disabled)
                 ;; Assigned T2 publishes register roots only on this slow
                 ;; edge. The stores may use r3 and r15; reload the helper
                 ;; so its load directly precedes the arguments.
                 (setf start (pc c))
                 (when shuffle (funcall shuffle :save-poll id c #'load-home #'store-home))
                 (unless (= start (pc c)) (ppc-ld c 12 +ppc-exec+ +exec-poll+))
                 (ppc-mr c 3 +ppc-exec+)
                 (ppc-mr c 4 +ppc-fp+)
                 (ppc-bcl-next c)
                 (ppc-mflr c 5)
                 (ppc-reference c 3 return (ppc-d-form 14 5 5 0)) ; ADDI r5,r5,return
                 (ppc-mtctr c 12)
                 (ppc-bctrl c)
                 (mark-label c return)
                 (push (logior #x80000000 (pc c)) (body-code-calls c))
                 (ppc-cbnz c 3 transfer)
                 ;; A slow allocation resumes before the bump. All tagged
                 ;; inputs are still in their collector-updated homes.
                 (resume id 2)
                 (when shuffle (funcall shuffle :after-poll id c #'load-home #'store-home)))))
      ;; Prologue: link the frame, then reserve the homes and link area.
      (ppc-mflr c 0)
      (ppc-std c +ppc-fp+ +ppc-sp+ -16)
      (ppc-std c 0 +ppc-sp+ -8)
      (ppc-addi c +ppc-fp+ +ppc-sp+ -16)
      (ppc-frame-to-sp c frame)
      (if minimum
          (emit-ranged-entry-ppc64le c minimum (1- arity) homes args #'store-home
                                     bad-arity rest-p transfer environment)
          (progn
            (ppc-cmpl-imm c 9 arity)
            (ppc-branch c :ne bad-arity)
            (ppc-spill-environment c environment #'store-home)
            (dotimes (i (min 6 arity)) (store-home i (aref args i)))
            (ppc-incoming c arity #'store-home)
            (ppc-li c 0 0)
            (loop for i from arity below homes
                  unless (eql i environment) do (store-home i 0))))
      (when *profile-t1*
        (ppc-profile c +profile-entry+ 0)
        ;; r14 points at the entry counter and r15 holds its new heat.
        ;; Every 16K calls exchange a background job without a stack
        ;; walk. All arguments must already be in their canonical homes.
        (unless (or selected shuffle rest-p)
          (let ((done (gensym)))
            (ppc-test-bits c 15 #x3fff)
            (ppc-branch c :ne done)
            (ppc-ld c 12 +ppc-exec+ +exec-checkpoint+)
            (ppc-cbz c 12 done)
            (ppc-mr c 3 +ppc-exec+)
            (ppc-addi c 4 14 1)                          ; tagged counter address
            (ppc-load-constant c 5 definition)
            (ppc-mtctr c 12)
            (ppc-bctrl c)
            (mark-label c done))))
      (when shuffle (funcall shuffle :entry nil c #'load-home #'store-home))
      (loop for (id op . operands) in operations
            for contract = (core-contract op)
            for replacement = (and selected (gethash id selected))
            for prior-maps = (body-code-calls c) do
        (check-type id (unsigned-byte 32))
        (assert (not (gethash id seen)))
        (setf (gethash id seen) t)
        ;; Only scheduled backedges enter the mapped checkpoint. Keep
        ;; the Before PC and OSR source together after the bypass.
        (when (and (eq op :osr-header) (third operands))
          (push (cons (first operands) (third operands)) fast-headers)
          (ppc-branch c :al (third operands)))
        (resume id 0)
        (when shuffle (funcall shuffle :before id c #'load-home #'store-home))
        (case (cond (replacement :selected) ((and leaves (gethash id leaves)) :leaf) (t op))
          (:leaf
           (if (member op '(:add :sub))
               (funcall shuffle :numeric id c #'load-home #'store-home
                        (list op bad-number transfer (numeric-error-label c (fourth operands))))
               (funcall shuffle :leaf id c #'load-home #'store-home
                        (list op operands bad-list bad-arity bad-number))))
          (:inline-keep (assert shuffle))
          (:inline-guard
           (assert (and shuffle (funcall shuffle :inline-guard id c #'load-home #'store-home))))
          (:selected
           ;; Instruction selection proved these operations need no
           ;; guard. The encoder reads and writes the same homes.
           (assert (and (not *profile-t1*) (member op '(:add :sub :logand :aref :copy :constant))))
           (funcall encoder replacement c #'load-home #'store-home))
          (:label
           (destructuring-bind (name) operands
             (mark-label c name)
             (when (and shuffle (member name landings))
               (funcall shuffle :landing id c #'load-home #'store-home))))
          (:jump
           (destructuring-bind (name) operands
             (when (and *profile-t1* (gethash name (body-code-labels c)))
               (ppc-profile c +profile-backedge+ id)
               (let ((fast (cdr (assoc name fast-headers))))
                 (when fast
                   (ppc-test-bits c 15 #x3fff)
                   (ppc-branch c :ne fast))))
             (ppc-branch c :al name)))
          ((:checkpoint :osr-header)
           ;; A probe can request an in-frame transition at a canonical
           ;; loop header or just after packet publication. No scratch
           ;; values or register-only roots may cross this call.
           (let ((phase (if (eq op :osr-header) :before (first operands)))
                 (done (gensym)) (return (gensym)))
             (when (eq op :osr-header)
               (mark-label c (first operands))
               (resume id 3))
             (ppc-ld c 12 +ppc-exec+ +exec-checkpoint+)
             (ppc-cbz c 12 done)
             (ppc-mr c 3 +ppc-exec+)
             (ppc-mr c 4 +ppc-fp+)
             (ppc-bcl-next c)
             (ppc-mflr c 5)
             (ppc-reference c (ecase phase (:before 7) (:after-call 8)) return
                            (ppc-d-form 14 5 5 0))       ; ADDI r5,r5,return
             (ppc-mtctr c 12)
             (ppc-bctrl c)
             (mark-label c return)
             (push (logior #x80000000 (pc c)) (body-code-calls c))
             ;; Zero stays, one transfers, and anything else is the
             ;; address of an entry stub.
             (ppc-cmpl-imm c 3 1)
             (ppc-branch c :eq transfer)
             (ppc-branch c :lo done)
             (ppc-mtctr c 3)
             (ppc c #x4e800420)                          ; BCTR
             (mark-label c done)
             (when (eq op :osr-header)
               (check-type (second operands) (unsigned-byte 15))
               (ppc-li c 12 (second operands))           ; LI r12,depth
               (when (third operands) (mark-label c (third operands))))))
          (:constant
           (destructuring-bind (dst number) operands
             (check-type number (signed-byte 63))
             (ppc-load-tagged c 3 number)
             (store-home dst 3)))
          (:copy
           (destructuring-bind (dst src) operands
             (load-home 3 src)
             (store-home dst 3)))
          (:nil
           (destructuring-bind (dst) operands
             (ppc-load-nil c 3)
             (store-home dst 3)))
          ((:symbol :string :literal)
           ;; Load from the window's pinned roots, then the home store.
           (destructuring-bind (dst index) operands
             (ppc-root-load c 3 (ecase op (:symbol 2) (:string 9) (:literal 10)) index)
             (store-home dst 3)))
          (:numeric-failure (ppc-branch c :al bad-number))
          (:poll
           (let ((resume (gensym)))
             (poll resume id)
             (mark-label c resume)))
          (:fixnum-test
           (destructuring-bind (dst src truth low high) operands
             (load-home 3 src)
             (ppc-fixnum-test c low high (lambda () (load-home 3 truth)))
             (store-home dst 3)))
          (:tag-test
           (destructuring-bind (dst src truth kind) operands
             (load-home 3 src)
             (ppc-tag-test c kind (lambda () (load-home 3 truth)))
             (store-home dst 3)))
          (:branch-eq
           (destructuring-bind (a b target) operands
             (unless (and shuffle (funcall shuffle :compare id c #'load-home #'store-home))
               (load-home 3 a)
               (load-home 4 b)
               (ppc-cmpd c 3 4))
             (decision :eq target id)))
          (:branch-nil
           (destructuring-bind (src target) operands
             (load-home 3 src)
             (ppc-compare-nil c 3)
             (decision :eq target id)))
          (:check-end
           (destructuring-bind (src) operands
             (load-home 3 src)
             (ppc-compare-nil c 3)
             (ppc-branch c :ne bad-arity)))
          ((:car :cdr :require-cons)
           (destructuring-bind (dst src &optional failure)
               (if (eq op :require-cons) (cons nil operands) operands)
             (load-home 3 src)
             (ppc-check-tag c +list-tag+ (unary-failure-label c 3 failure bad-list))
             (cond ((eq op :require-cons)
                    (ppc-compare-nil c 3)
                    (ppc-branch c :eq bad-arity))
                   (t
                    (ppc-ld c 3 3 (- (if (eq op :car) +car-offset+ +cdr-offset+) +list-tag+))
                    (store-home dst 3)))))
          (:cons
           (destructuring-bind (dst car cdr) operands
             ;; Bump a 16-byte cons span. The cursor and limit are aligned.
             (let ((ready (gensym)))
               (ppc-ld c 3 +ppc-exec+ +exec-cons-next+)
               (ppc-ld c 12 +ppc-exec+ +exec-cons-end+)
               (ppc-cmpd c 3 12)
               (ppc-branch c :ne ready)
               (poll exhausted id)
               ;; Reload the new semispace and all operands after collection.
               (ppc-ld c 3 +ppc-exec+ +exec-cons-next+)
               (ppc-ld c 12 +ppc-exec+ +exec-cons-end+)
               (ppc-cmpd c 3 12)
               (ppc-branch c :eq exhausted)
               (mark-label c ready))
             (load-home 4 car)
             (ppc-std c 4 3 +car-offset+)
             (load-home 4 cdr)
             (ppc-std c 4 3 +cdr-offset+)
             ;; LWSYNC: publish the fields before the new cons itself.
             (ppc c #x7c2004ac)
             (ppc-addi c 12 3 +alignment+)
             (ppc-std c 12 +ppc-exec+ +exec-cons-next+)
             (ppc-addi c 3 3 +list-tag+)
             (store-home dst 3)))
          ((:short-group :full-group)
           ;; The dominating signed test proved both tags and I < N.
           ;; Tagged N-I can span the entire unsigned word.
           (destructuring-bind (i n target) operands
             (unless (and shuffle (funcall shuffle :distance id c #'load-home #'store-home))
               (load-home 3 n)
               (load-home 4 i)
               (ppc-subf c 3 4 3)
               (ppc-cmpl-imm c 3 8))
             (ppc-branch c (if (eq op :short-group) :lo :hs) target)))
          (:branch-real-ge
           (destructuring-bind (a b done &optional slot) operands
             (load-home 4 a)
             (load-home 5 b)
             (ppc-mr c 3 +ppc-exec+)
             (ppc-li c 6 6)
             (ppc-call-helper c +exec-arithmetic+)
             (ppc-pending c (numeric-miss c transfer slot a b +exec-type-error+))
             (ppc-cmp-imm c 3 0)
             (decision :ge done id)))
          ((:exit-ge :exit-lt)
           (destructuring-bind (a b done) operands
             (let ((limit nil))
               (unless (and shuffle
                            (funcall shuffle :compare id c #'load-home #'store-home bad-number))
                 (setf limit (gensym))
                 (load-home 3 a)
                 (load-home 4 b)
                 (ppc-fixnum-pair c limit)
                 (ppc-cmpd c 3 4))
               (decision (if (eq op :exit-ge) :ge :lt) done id)
               ;; A limit that is not a fixnum goes to an out-of-line stub
               ;; (CLHS DOTIMES: a negative count runs no iterations).
               (when limit
                 (let ((resume (gensym)))
                   (mark-label c resume)
                   (push (list limit op done resume bad-number bad-list)
                         (body-code-limit-stubs c)))))))
          ((:logand :logior :logxor)
           (destructuring-bind (dst a b &optional slot) operands
             (let ((slow (gensym)) (done (gensym)))
               (load-home 3 a)
               (load-home 4 b)
               (ppc-fixnum-pair c slow)
               (ecase op
                 (:logand (ppc-and c 3 3 4))
                 (:logior (ppc-or c 3 3 4))
                 (:logxor (ppc-xor c 3 3 4)))
               (ppc-branch c :al done)
               (mark-label c slow)
               (ppc-integer-helper c (bit-operation-code op)
                                   (numeric-miss c transfer slot a b +exec-type-error+))
               (mark-label c done)
               (store-home dst 3))))
          (:character
           (destructuring-bind (dst code) operands
             (assert (and (<= 0 code #x10ffff) (not (<= #xd800 code #xdfff))))
             (ppc-load-constant c 3 (logior (ash code 4) +character-tag+))
             (store-home dst 3)))
          (:char-code
           (destructuring-bind (dst value &optional failure) operands
             (load-home 3 value)
             (ppc-char-code c (unary-failure-label c 3 failure bad-list))
             (store-home dst 3)))
          (:cons-ref
           ;; Only materialize a derived address inside the final load.
           ;; The byte offset is a tagged fixnum, either 0 or 8.
           (destructuring-bind (dst owner offset) operands
             (load-home 3 owner)
             (ppc-check-tag c +list-tag+ bad-list)
             (load-home 12 offset)
             (ppc-cmpl-imm c 12 (* 2 +cdr-offset+))
             (ppc-branch c :hi bad-list)
             (ppc-test-bits c 12 15)
             (ppc-branch c :ne bad-list)
             (ppc-srdi c 12 12 1)
             (ppc-addi c 14 3 (- +list-tag+))
             (ppc-load-indexed c 3 3 14 12)
             (store-home dst 3)))
          (:fixnum-add
           ;; Both tag failures and overflow branch before committing DST.
           (destructuring-bind (dst lhs rhs slow) operands
             (load-home 3 lhs)
             (load-home 4 rhs)
             (ppc-test-bits c 3 1)
             (ppc-branch c :ne slow)
             (ppc-test-bits c 4 1)
             (ppc-branch c :ne slow)
             (ppc-overflow-check c :add 3 4 slow)
             (store-home dst 14)))
          ((:single-add :single-mul)
           (unless (and shuffle (funcall shuffle :single id c #'load-home #'store-home bad-number))
             (destructuring-bind (dst lhs rhs) operands
               (let ((number (gensym)))
                 (load-home 3 lhs)
                 (load-home 4 rhs)
                 ;; The entire low word is the immediate single tag.
                 (ppc-cmpl-w-imm c 3 +single-tag+)
                 (ppc-branch c :ne bad-number)
                 (ppc-cmpl-w-imm c 4 +single-tag+)
                 (ppc-branch c :ne bad-number)
                 ;; The tagged word keeps the float bits in its high half.
                 ;; Pass them through the protected zone below SP.
                 (ppc-srdi c 14 3 32)
                 (ppc-stw c 14 +ppc-sp+ -8)
                 (ppc-srdi c 14 4 32)
                 (ppc-stw c 14 +ppc-sp+ -16)
                 (ppc c (ppc-d-form 48 0 +ppc-sp+ (ppc-s16 -8)))   ; LFS f0,-8(r1)
                 (ppc c (ppc-d-form 48 1 +ppc-sp+ (ppc-s16 -16)))  ; LFS f1,-16(r1)
                 (ppc c (if (eq op :single-add)
                            #xec00082a                     ; FADDS f0,f0,f1
                            #xec000072))                   ; FMULS f0,f0,f1
                 (ppc c (ppc-d-form 52 0 +ppc-sp+ (ppc-s16 -8)))   ; STFS f0,-8(r1)
                 (ppc-lwz c 14 +ppc-sp+ -8)
                 ;; r3 and r4 still hold the tagged operands.
                 (ppc-single-fault-check c (lambda () (ppc-abs-single c 0 3 32))
                                         (lambda () (ppc-abs-single c 0 4 32)) bad-number)
                 (ppc c #xfc000000)                        ; FCMPU cr0,f0,f0
                 (ppc-branch c :nu number)
                 (ppc-lis c 14 #x7fc0)                     ; canonical NaN
                 (mark-label c number)
                 (ppc-sldi c 3 14 32)
                 (ppc-ori c 3 3 +single-tag+)
                 (store-home dst 3)))))
          ((:add :sub :rational-product)
           (destructuring-bind (dst lhs rhs &optional slot) operands
             (let ((slow (gensym)) (done (gensym)) (overflow (gensym))
                   (miss (numeric-miss c transfer slot lhs rhs +exec-number-error+)))
               (load-home 3 lhs)
               (load-home 4 rhs)
               ;; A guarded T2 exit resumes here. The owner uses the
               ;; advancing T1 counter to identify which body to demote.
               (when (or (member *profile-t1* '(t :arithmetic))
                         (and (consp *profile-t1*) (member id *profile-t1*)))
                 (ppc-profile c +profile-tags+ id))
               ;; Both tags clear in the low bit means two fixnums.
               (ppc-fixnum-pair c slow)
               (if (eq op :rational-product)
                   (progn
                     ;; Remove one tag factor. The tagged product is
                     ;; representable when MULHD is the sign of MULLD.
                     (ppc-sradi c 3 3 1)
                     (ppc-mulld c 14 3 4)
                     (ppc-mulhd c 15 3 4)
                     (ppc-sradi c 0 14 63)
                     (ppc-cmpd c 15 0)
                     (ppc-branch c :ne overflow))
                   (ppc-overflow-check c op 3 4 overflow))
               (ppc-mr c 3 14)
               (ppc-branch c :al done)
               ;; r4 still holds RHS. Reload LHS, and the exact helper
               ;; returns the bignum result so execution resumes.
               (mark-label c overflow)
               (load-home 3 lhs)
               (mark-label c slow)
               ;; Noncollecting helper: arithmetic(exec, lhs, rhs, op).
               (ppc-mr c 5 4)
               (ppc-mr c 4 3)
               (ppc-mr c 3 +ppc-exec+)
               (ppc-li c 6 (ecase op (:add 0) (:sub 1) (:rational-product 5)))
               (ppc-call-helper c +exec-arithmetic+)
               (ppc-pending c miss)
               (mark-label c done)
               (store-home dst 3))))
          (:ash-right
           (destructuring-bind (dst value count) operands
             (let ((slow (gensym)) (done (gensym)))
               (load-home 3 value)
               (load-home 4 count)
               ;; A bignum dividend, or a negative or oversized count,
               ;; takes the exact helper.
               (ppc-fixnum-pair c slow)
               (ppc-cmpl-imm c 4 124)
               (ppc-branch c :hi slow)
               ;; Shift the tagged dividend and clear the discarded bit.
               (ppc-srdi c 14 4 1)
               (ppc-srad c 3 3 14)
               (ppc-clrrdi c 3 3 1)
               (ppc-branch c :al done)
               (mark-label c slow)
               (ppc-integer-helper c 8 transfer)
               (mark-label c done)
               (store-home dst 3))))
          (:u16le
           (destructuring-bind (dst array index) operands
             (let ((miss (gensym)) (done (gensym)))
               (load-home 3 array)
               (ppc-check-tag c +heap-tag+ miss)
               (ppc-layout c 3 +heap-tag+)
               (ppc-cmpl-w-imm c 12 +octet-vector-layout+)
               (ppc-branch c :ne miss)
               ;; Reject negative indices before advancing to the second
               ;; byte. Neither byte may come from allocation padding.
               (ppc-check-array-index c (lambda () (load-home 12 index)) miss)
               (ppc-addi c 12 12 2)
               (ppc-ld c 14 3 (- 8 +heap-tag+))
               (ppc-cmpld c 12 14)
               (ppc-branch c :hs miss)
               (ppc-srdi c 12 12 1)
               (ppc-addi c 14 3 (- 15 +heap-tag+))
               (ppc-load-indexed c 1 4 14 12)
               (ppc-sldi c 3 4 1)
               (ppc-branch c :al done)
               (mark-label c miss)
               (ppc-load-nil c 3)
               (mark-label c done)
               (store-home dst 3))))
          (:function
           (destructuring-bind (dst slot) operands
             (ppc-root-load c 3 +function-slot+ slot)
             (store-home dst 3)))
          ((:call :save-call :forward-call :invoke :save-invoke)
           (destructuring-bind (dst slot &rest inputs) operands
             (when (member op '(:save-call :save-invoke))
               (assert (null dst))
               (prepare 0))
             (check-type slot (unsigned-byte 32))
             (let ((tail (ppc-overflow c inputs #'load-home)))
               (unless (and shuffle (funcall shuffle :prefix id c #'load-home #'store-home))
                 (loop for src in inputs for reg across args do (load-home reg src)))
               (ppc-count c (length inputs))
               (let ((cleanup (and tail frame)))
                 (if (member op '(:invoke :save-invoke))
                     (invoke slot cleanup)
                     (ppc-named-dispatch c slot transfer cleanup
                                         (and (eq t *profile-t1*) id))))
               (ecase op
                 (:forward-call (assert (null dst)) (ppc-epilogue c +status-normal+))
                 ((:save-call :save-invoke) (ppc-capture c))
                 ((:call :invoke)
                  (unless (and shuffle (funcall shuffle :result id c #'load-home #'store-home))
                    (store-home dst +ppc64le-results-0+)))))))
          ((:return :save-values :inline-publish)
           (when (eq op :inline-publish) (assert shuffle))
           (assert (< (length operands) +count-limit+))
           (when (eq op :save-values) (prepare 0))
           (unless operands (ppc-load-nil c 3))
           (result-tail (cdddr operands))
           (unless (and shuffle (funcall shuffle :prefix id c #'load-home #'store-home))
             (loop for src in operands
                   for reg in (list +ppc64le-results-0+ +ppc64le-results-1+ +ppc64le-results-2+)
                   do (load-home reg src)))
           (ppc-count c (length operands))
           (if (eq op :return)
               (ppc-epilogue c +status-normal+)
               (ppc-capture c)))
          (:return-saved
           (assert (null operands))
           (ppc-saved-results c)
           (ppc-epilogue c +status-normal+))
          (:peek-primary
           (ppc-peek-primary c)
           (store-home (first operands) 3))
          (:take-primary
           (destructuring-bind (dst) operands
             (ppc-restore c)
             (ppc-ld c 3 3 8)
             (store-home dst 3)))
          (:bind-values (ppc-bind-values c operands #'store-home))
          ((:pack-arguments :extend-values)
           ;; pack(exec, groups) and extend_values(exec, cursor) return
           ;; zero when they leave a pending transfer.
           (destructuring-bind (dst arg) operands
             (if (eq op :pack-arguments)
                 (ppc-load-constant c 4 arg)
                 (load-home 4 arg))
             (ppc-mr c 3 +ppc-exec+)
             (ppc-call-helper c (if (eq op :pack-arguments) +exec-pack+ +exec-extend-values+))
             (ppc-cbz c 3 transfer)
             (store-home dst 3)))
          (:nth-value
           (destructuring-bind (dst index) operands
             (ppc-nth-value c (lambda (r) (load-home r index)) bad-list)
             (store-home dst 3)))
          (:invoke-packet
           (destructuring-bind (groups target) operands
             (ppc-combine-values c groups nil transfer frame nil
                                 (lambda () (invoke target frame)))))
          (:combine-values
           (destructuring-bind (groups slot) operands
             (ppc-combine-values c groups slot transfer frame (and (eq t *profile-t1*) id))))
          ((:bind-special :write-special :read-special)
           (destructuring-bind (home index) operands
             (ppc-special c op index (lambda () (load-home 7 home)) transfer)
             (when (eq op :read-special) (store-home home 3))))
          (:bind-progv
           (control +ctrl-progv+ (first operands))
           (ppc-pending c transfer))
          (:end-progv (control +ctrl-end-progv+))
          (:unbind-special (control +ctrl-unbind+))
          ((:push-block :push-tags)
           (destructuring-bind (dst &rest targets) operands
             (assert (and targets (or (eq op :push-tags) (null (cdr targets)))))
             (let ((base (1+ (length landings))))
               (dolist (target targets) (push target landings))
               (control +ctrl-target+ nil nil base (if (eq op :push-tags) (length targets) 0)))
             (control-status :eq)
             (store-home dst 3)))
          (:return-from
           (destructuring-bind (key) operands
             (control +ctrl-return+ key)
             (ppc-branch c :al transfer)))
          (:go
           (destructuring-bind (key index) operands
             (check-type index (unsigned-byte 31))
             (control +ctrl-go+ key nil index)
             (ppc-branch c :al transfer)))
          (:push-catch
           (destructuring-bind (tag landing) operands
             (control +ctrl-catch+ tag landing)
             (control-status :ne)))
          ((:pop-catch :pop-target) (control +ctrl-pop+))
          (:push-cleanup
           (destructuring-bind (landing) operands
             (control +ctrl-protect+ nil landing)
             (control-status :ne)))
          (:begin-cleanup (control +ctrl-begin+))
          (:end-cleanup
           (control +ctrl-end+)
           (control-status :ne))
          (:throw
           (destructuring-bind (tag) operands
             (control +ctrl-throw+ tag)
             (ppc-branch c :al transfer)))
          (:aref
           (destructuring-bind (dst array index &optional failure) operands
             (load-home 3 array)
             (when (eq t *profile-t1*) (ppc-profile c +profile-layout+ id))
             (ppc-vector-access c :aref (lambda () (load-home 12 index))
                                 (indexed-miss c bad-list failure array index)
                                 :strings t :transfer transfer)
             (store-home dst 3)))
          ((:char :schar)
           ;; A linked failure slot reports the owner and index.
           (destructuring-bind (dst owner index &optional failure) operands
             (let ((miss (indexed-miss c bad-list failure owner index)))
               (load-home 3 owner)
               (when (eq op :schar) (ppc-check-simple-string c miss))
               (ppc-string-ref c (lambda () (load-home 12 index)) miss)
               (store-home dst 3))))
          ((:array-size :svref)
           (destructuring-bind (dst owner &optional index failure) operands
             (load-home 3 owner)
             (ppc-vector-access c op (lambda () (load-home 12 index))
                                (if (eq op :svref) (indexed-miss c bad-list failure owner index) bad-list))
             (store-home dst 3)))
          ((:store :svstore :char-store :schar-store)
           (destructuring-bind (dst owner index value &optional failure) operands
             (ppc-vector-call c op (list owner index value) homes
                              (indexed-miss c bad-list failure owner index value) transfer)
             (store-home dst 3)))
          (:vector-call
           (destructuring-bind (dst mode &rest inputs) operands
             (ppc-vector-call c (if (consp mode) (car mode) mode) inputs homes
                              (if (and (consp mode) (not (body-code-runtime-ok c)))
                                  (unary-failure-label c 3 (cdr mode) bad-list)
                                  bad-list)
                              transfer)
             (store-home dst 3)))
          (:structure
           (destructuring-bind (dst descriptor &rest inputs) operands
             (ppc-structure c descriptor inputs homes bad-list transfer)
             (store-home dst 3)))
          ((:format :key-call :process-env :install-code :symbol-cell)
           (destructuring-bind (dst plan &rest inputs) operands
             (ppc-buffer-call c (ecase op (:format +exec-format+) (:key-call +exec-key+)
                                  (:process-env +exec-process-env+)
                                  (:install-code +exec-install-code+)
                                  (:symbol-cell +exec-symbol-cell+))
                              plan inputs homes transfer)
             (store-home dst 3)))
          (:environment (assert (eql id (caar operations))))
          ((:real-compare :rational-divide :rational-numerator :rational-denominator)
           (destructuring-bind (dst lhs &optional third fourth) operands
             ;; Binary operations carry RHS then the error slot, unary
             ;; ones only the slot. A linked slot reports the operands.
             (let* ((binary (member op '(:real-compare :rational-divide)))
                    (rhs (and binary third))
                    (slot (if binary fourth third)))
               ;; Noncollecting helper: arithmetic(exec, lhs, rhs, op).
               (load-home 4 lhs)
               (if rhs (load-home 5 rhs) (ppc-li c 5 0))
               (ppc-mr c 3 +ppc-exec+)
               (ppc-li c 6 (ecase op (:real-compare 6) (:rational-divide 2)
                             (:rational-numerator 3) (:rational-denominator 4)))
               (ppc-call-helper c +exec-arithmetic+)
               (ppc-pending c (numeric-miss c transfer slot lhs rhs
                                            (if (eq op :real-compare) +exec-type-error+ +exec-number-error+)))
               (store-home dst 3))))
          ((:words-double :make-complex)
           (destructuring-bind (dst a b) operands
             (ppc-buffer-call c +exec-instance+
                              (if (eq op :words-double) +double-layout+ +complex-layout+)
                              (list a b) homes transfer)
             (store-home dst 3)))
          ((:complex-real :complex-imag :double-low :double-high)
           (destructuring-bind (dst value) operands
             (load-home 3 value)
             (ppc-check-tag c +heap-tag+ bad-list)
             (ppc-layout c 3 +heap-tag+)
             (ppc-cmpl-w-imm c 12 (if (member op '(:complex-real :complex-imag))
                                      +complex-layout+ +double-layout+))
             (ppc-branch c :ne bad-list)
             (ecase op
               (:complex-real (ppc-ld c 3 3 (- 8 +heap-tag+)))
               (:complex-imag (ppc-ld c 3 3 (- 16 +heap-tag+)))
               ;; The binary64 word is little-endian: low half first.
               ((:double-low :double-high)
                (ppc-lwz c 3 3 (- (if (eq op :double-low) 8 12) +heap-tag+))
                (ppc-sldi c 3 3 1)))
             (store-home dst 3)))
          ((:bits-single :single-bits)
           (destructuring-bind (dst value) operands
             (load-home 3 value)
             (ppc-single-cast c op bad-list)
             (store-home dst 3)))
          (:code-char
           (destructuring-bind (dst value &optional failure) operands
             (load-home 3 value)
             (ppc-code-char c (unary-failure-label c 3 failure bad-list))
             (store-home dst 3)))
          (:cell-store (ppc-buffer-call c +exec-store-slot+ 0 operands homes transfer))
          (:closure
           (destructuring-bind (dst body env) operands
             (ppc-buffer-call c +exec-instance+ +callable-layout+ (list body env) homes transfer)
             (store-home dst 3)))
          (:pop-value
           (destructuring-bind (item present) operands
             (ppc-pop-value c item present #'store-home)))
          (t (error "The ppc64le T1 emitter does not support ~S yet" op)))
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
        (assert (= reg 3))
        (mark-label c label)
        (ppc-count c 1)
        (ppc-named-dispatch c slot transfer nil)
        (ppc-epilogue c +status-normal+))
      ;; The arithmetic helper clobbers the argument registers. Reload
      ;; the original operands from their homes only on the error path.
      (loop for (label lhs rhs target) in (body-code-numeric-inputs c) do
        (mark-label c label)
        (load-home 3 lhs)
        (when rhs (load-home 4 rhs))
        (ppc-branch c :al target))
      (loop for (slot label sentinel count) in (body-code-numeric-errors c) do
        (mark-label c label)
        ;; Consume only a numeric error. Allocation failures propagate.
        (ppc-ld c 14 +ppc-exec+ +exec-pending+)
        (ppc-ld c 15 +ppc-exec+ sentinel)
        (ppc-cmpd c 14 15)
        (ppc-branch c :ne transfer)
        (ppc-li c 14 0)
        (ppc-std c 14 +ppc-exec+ +exec-pending+)
        (ppc-count c count)
        (ppc-named-dispatch c slot transfer nil)
        (ppc-epilogue c +status-normal+))
      ;; Resolve symbols only after argument evaluation and packing. r10
      ;; holds the designator and r12 its low tag. r9 and r3-r8 survive.
      (loop for (miss . entry) in symbol-calls do
        (mark-label c miss)
        (ppc-compare-nil c 10)
        (ppc-branch c :eq unbound-call)
        (ppc-cmp-imm c 12 +heap-tag+)
        (ppc-branch c :ne bad-call)
        (ppc-layout c 10 +heap-tag+)
        (ppc-cmpl-w-imm c 12 +symbol-layout+)
        (ppc-branch c :ne bad-call)
        (ppc-ld c 10 10 (- +symbol-link-offset+ +heap-tag+))
        (ppc-cbz c 10 unbound-call)
        (ppc-ld c 10 10 0)
        (ppc-cbz c 10 unbound-call)
        (ppc-branch c :al entry))
      (when symbol-calls
        ;; Failed checks can still have outgoing arguments on the stack.
        (mark-label c unbound-call)
        (ppc-frame-to-sp c frame)
        (ppc-ld c 3 +ppc-exec+ +exec-undefined-function+)
        (ppc-std c 3 +ppc-exec+ +exec-pending+)
        (ppc-branch c :al transfer)
        (mark-label c bad-call)
        (ppc-frame-to-sp c frame)
        (ppc-branch c :al bad-list))
      ;; Reload the original arguments after displacement and range checks.
      ;; The Lisp failure entry signals a condition in the caller's handlers.
      (loop for (label slot owner index value) in (body-code-indexed-failures c) do
        (mark-label c label)
        (load-home 3 owner)
        (load-home 4 index)
        (when value (load-home 5 value))
        (ppc-count c (if value 3 2))
        (ppc-named-dispatch c slot transfer nil)
        (ppc-epilogue c +status-normal+))
      (ppc-profile-stubs c)
      (ppc-limit-stubs c)
      (ppc-runtime-failure-stubs c transfer)
      (loop for label in (list bad-number bad-list exhausted bad-arity)
            for offset in (list +exec-number-error+ +exec-type-error+
                                +exec-storage-error+ +exec-arity-error+)
            when (find label (body-code-fixups c) :key #'third)
              do (mark-label c label)
                 (ppc-ld c 3 +ppc-exec+ offset)
                 (ppc-std c 3 +ppc-exec+ +exec-pending+)
                 (unless (eq label bad-arity) (ppc-branch c :al transfer)))
      (mark-label c transfer)
      ;; Only frames with dynamic obligations pay for dispatch, and only
      ;; on transfer. The unwinder has installed the target's dynamic
      ;; state and packet before it returns a landing number.
      (when (or landings (find :bind-special operations :key #'second)
                (find :bind-progv operations :key #'second))
        (ppc-pending-conversion c transfer)
        (control +ctrl-unwind+)
        (loop for target in (reverse landings) for i from 1
              do (ppc-cmp-imm c 3 i)
                 (ppc-branch c :eq target)))
      (ppc-epilogue c +status-transfer+)
      (when shuffle (funcall shuffle :stubs nil c #'load-home #'store-home))
      (finish-object c definition revision frame homes arity minimum rest-p))))

(setf *object-target* +linux-ppc64le+
      *target-feature* :ppc64
      *machine-target* :ppc64le
      *baseline-emitter* #'emit-baseline-ppc64le)
