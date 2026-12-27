;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; Bootstrap T1 emitter for Linux AArch64. Load after template.lisp.
;;;
;;; The frame contract matches the other targets: X29 holds FP, the
;;; caller's FP is at 0(FP), the return address at 8(FP), home I at
;;; -8(I+1)(FP), and incoming stack arguments start at 16(FP). X0 is
;;; the scratch result, X1 the second operand and X9 the transition
;;; scratch. X28 holds the execution, X6 the count, X7 the callable and
;;; X8 the status. X16 and X17 are private to a single template step.
;;; X18 is never touched, since Android reserves it.
;;;
;;; Instructions are little-endian words. A fixup names a whole
;;; instruction word whose immediate field is zero: a B, B.cond, CBZ,
;;; CBNZ or ADR for a local label, or an ADRP followed by the LDR that
;;; completes the window address.
(in-package #:egcl.abi)

(defconstant +a64-fp+ 29)
(defconstant +a64-lr+ 30)
(defconstant +a64-sp+ 31)
(defconstant +a64-zr+ 31)
(defconstant +a64-exec+ 28)

(defun a64 (c word)
  (check-type word (unsigned-byte 32))
  (little c word 4))

(defun a64-imm (value width shift)
  (unless (typep value `(signed-byte ,width))
    (error "A64 immediate ~D does not fit ~D bits" value width))
  (ash (ldb (byte width 0) value) shift))

;;; Moves and arithmetic.

(defun a64-mov (c rd rm)
  ;; ORR Xd,XZR,Xm. SP moves use ADD with immediate zero instead.
  (if (or (= rd +a64-sp+) (= rm +a64-sp+))
      (a64 c (logior #x91000000 (ash rm 5) rd))
      (a64 c (logior #xaa0003e0 (ash rm 16) rd))))

(defun a64-movz (c rd imm &optional (hw 0))
  (check-type imm (unsigned-byte 16))
  (a64 c (logior #xd2800000 (ash hw 21) (ash imm 5) rd)))

(defun a64-movk (c rd imm hw)
  (check-type imm (unsigned-byte 16))
  (a64 c (logior #xf2800000 (ash hw 21) (ash imm 5) rd)))

(defun a64-movn (c rd imm &optional (hw 0))
  (check-type imm (unsigned-byte 16))
  (a64 c (logior #x92800000 (ash hw 21) (ash imm 5) rd)))

(defun a64-load-halves (c rd halves)
  ;; HALVES are the four 16-bit fields, least significant first. MOVN
  ;; seeds all-ones fields when they outnumber zero fields.
  (let* ((fill (if (> (count #xffff halves) (count 0 halves)) #xffff 0))
         (first t))
    (loop for h in halves for i from 0
          unless (= h fill)
            do (cond ((not first) (a64-movk c rd h i))
                     ((= fill 0) (a64-movz c rd h i))
                     (t (a64-movn c rd (logxor h #xffff) i)))
               (setf first nil))
    (when first
      (if (= fill 0) (a64-movz c rd 0) (a64-movn c rd 0)))))

(defun a64-load-constant (c rd value)
  ;; VALUE is a signed or unsigned 64-bit pattern that fits a host
  ;; integer. Each LDB field fits a target fixnum.
  (a64-load-halves c rd (loop for i below 4 collect (ldb (byte 16 (* 16 i)) value))))

(defun a64-load-tagged (c rd number)
  ;; The fixnum NUMBER shifted left once. The tagged value need not fit
  ;; a target fixnum, so build its fields from NUMBER's bits directly.
  (a64-load-halves c rd (list (* 2 (ldb (byte 15 0) number)) (ldb (byte 16 15) number)
                              (ldb (byte 16 31) number) (ldb (byte 16 47) number))))

(defun a64-load-tagged-difference (c rd value &optional (base 0))
  ;; 2*(VALUE-BASE) modulo 2^64 from 31-bit halves, as on s390x. Each
  ;; half fits a target fixnum.
  (let* ((lo (- (ldb (byte 31 0) value) (ldb (byte 31 0) base)))
         (hi (- (- (ash value -31) (ash base -31)) (if (minusp lo) 1 0)))
         (low (ldb (byte 32 0) (+ lo lo))) (high (ldb (byte 32 0) hi)))
    (a64-load-halves c rd (list (ldb (byte 16 0) low) (ldb (byte 16 16) low)
                                (ldb (byte 16 0) high) (ldb (byte 16 16) high)))))

(defun a64-add-imm (c rd rn imm &optional flags)
  ;; ADD or SUB with a 12-bit immediate, optionally shifted by 12.
  (let* ((n (abs imm)) (op (logior (if (minusp imm) #xd1000000 #x91000000)
                                  (if flags #x20000000 0))))
    (cond ((< n 4096) (a64 c (logior op (ash n 10) (ash rn 5) rd)))
          ((and (zerop (logand n 4095)) (< n (ash 1 24)))
           (a64 c (logior op #x400000 (ash (ash n -12) 10) (ash rn 5) rd)))
          (t (error "A64 add immediate ~D out of range" imm)))))

(defun a64-cmp-imm (c rn imm)
  ;; CMP Xn,#IMM. Wider immediates go through X16.
  (cond ((< -4096 imm 0) (a64 c (logior #xb100001f (ash (- imm) 10) (ash rn 5))))
        ((< -1 imm 4096) (a64 c (logior #xf100001f (ash imm 10) (ash rn 5))))
        (t (a64-load-constant c 16 imm) (a64-cmp c rn 16))))

(defun a64-cmp-w-imm (c rn imm)
  ;; CMP Wn,#IMM for 32-bit layout identifiers and tags.
  (check-type imm (unsigned-byte 32))
  (if (< imm 4096)
      (a64 c (logior #x7100001f (ash imm 10) (ash rn 5)))
      (progn (a64-load-constant c 16 imm)
             (a64 c (logior #x6b00001f (ash 16 16) (ash rn 5))))))

(defun a64-cmp (c rn rm) (a64 c (logior #xeb00001f (ash rm 16) (ash rn 5))))
(defun a64-eor (c rd rn rm) (a64 c (logior #xca000000 (ash rm 16) (ash rn 5) rd)))
(defun a64-orr (c rd rn rm) (a64 c (logior #xaa000000 (ash rm 16) (ash rn 5) rd)))
(defun a64-and (c rd rn rm) (a64 c (logior #x8a000000 (ash rm 16) (ash rn 5) rd)))
(defun a64-bic (c rd rn rm) (a64 c (logior #x8a200000 (ash rm 16) (ash rn 5) rd)))
(defun a64-add (c rd rn rm) (a64 c (logior #x8b000000 (ash rm 16) (ash rn 5) rd)))
(defun a64-sub (c rd rn rm) (a64 c (logior #xcb000000 (ash rm 16) (ash rn 5) rd)))
(defun a64-adds (c rd rn rm) (a64 c (logior #xab000000 (ash rm 16) (ash rn 5) rd)))
(defun a64-subs (c rd rn rm) (a64 c (logior #xeb000000 (ash rm 16) (ash rn 5) rd)))
(defun a64-arithmetic (c op rd rn rm)
  (ecase op
    (:add (a64-add c rd rn rm))
    (:sub (a64-sub c rd rn rm))
    (:logand (a64-and c rd rn rm))))
(defun a64-lsl (c rd rn s) (a64 c (logior #xd3400000 (ash (mod (- s) 64) 16) (ash (- 63 s) 10) (ash rn 5) rd)))
(defun a64-lsr (c rd rn s) (a64 c (logior #xd340fc00 (ash s 16) (ash rn 5) rd)))
(defun a64-asr (c rd rn s) (a64 c (logior #x9340fc00 (ash s 16) (ash rn 5) rd)))
(defun a64-lsrv (c rd rn rm) (a64 c (logior #x9ac02400 (ash rm 16) (ash rn 5) rd)))
(defun a64-lslv (c rd rn rm) (a64 c (logior #x9ac02000 (ash rm 16) (ash rn 5) rd)))
(defun a64-asrv (c rd rn rm) (a64 c (logior #x9ac02800 (ash rm 16) (ash rn 5) rd)))

;;; Logical immediates used by the templates, as N:immr:imms fields.
(defun a64-mask-field (mask)
  (ecase mask
    (1 #x400000) (2 #x7f0000) (7 #x400800) (15 #x400c00) (31 #x401000)
    (#xff0 #x7c1c00) (#x3fff #x403400) (:not-1 #x7ff800) (:not-15 #x7cec00)))
(defun a64-and-imm (c rd rn mask) (a64 c (logior #x92000000 (a64-mask-field mask) (ash rn 5) rd)))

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

(defun a64-and-bits (c rd rn value)
  ;; AND Xd,Xn,#VALUE for an encodable logical immediate.
  (a64 c (logior #x92000000 (or (a64-logical-immediate value)
                                (error "Unencodable A64 logical immediate ~S" value))
                 (ash rn 5) rd)))

(defun a64-add-immediate-p (imm)
  ;; ADD or SUB accepts a 12-bit magnitude, optionally shifted by 12.
  (let ((n (abs imm)))
    (or (< n 4096) (and (zerop (logand n 4095)) (< n (ash 1 24))))))
(defun a64-tst-imm (c rn mask) (a64 c (logior #xf200001f (a64-mask-field mask) (ash rn 5))))

;;; Memory. Offsets are bytes. Out-of-range offsets compute the address
;;; in X17 first.

(defun a64-memory (c scaled unscaled register size rt rn offset)
  (let ((scale (ash 1 size)))
    (cond ((and (>= offset 0) (zerop (mod offset scale)) (< (floor offset scale) 4096))
           (a64 c (logior scaled (ash (floor offset scale) 10) (ash rn 5) rt)))
          ((<= -256 offset 255)
           (a64 c (logior unscaled (a64-imm offset 9 12) (ash rn 5) rt)))
          (t (a64-load-constant c 17 offset)
             (a64 c (logior register (ash 17 16) (ash rn 5) rt))))))

(defun a64-store-barrier (c)
  ;; DMB ISHST: a new object's fields become visible to other cores
  ;; before any later store that publishes it, as HotSpot orders object
  ;; initialization before publication on weakly ordered machines.
  (a64 c #xd5033abf))

(defun a64-ldr (c rt rn offset) (a64-memory c #xf9400000 #xf8400000 #xf8606800 3 rt rn offset))
(defun a64-str (c rt rn offset) (a64-memory c #xf9000000 #xf8000000 #xf8206800 3 rt rn offset))
(defun a64-ldr-w (c rt rn offset) (a64-memory c #xb9400000 #xb8400000 #xb8606800 2 rt rn offset))
(defun a64-ldrb (c rt rn offset) (a64-memory c #x39400000 #x38400000 #x38606800 0 rt rn offset))

(defun a64-load-indexed (c size rt rn rm)
  ;; LDR/LDRH/LDRB Rt,[Xn,Xm] with an unshifted index.
  (a64 c (logior (ecase size (3 #xf8606800) (2 #xb8606800) (1 #x78606800) (0 #x38606800))
                 (ash rm 16) (ash rn 5) rt)))

(defun a64-store-indexed (c size rt rn rm)
  (a64 c (logior (ecase size (3 #xf8206800) (2 #xb8206800) (1 #x78206800) (0 #x38206800)) (ash rm 16) (ash rn 5) rt)))

(defun a64-home-disp (home homes)
  (assert (<= 0 home (1- homes)))
  (- (* +word+ (1+ home))))

(defun a64-home (c load reg home homes)
  ;; LDUR/STUR reach the first 32 homes. Farther homes use X17 as a
  ;; negative index: MOVN X17,#(8(H+1)-1); LDR/STR Xt,[X29,X17].
  (let ((disp (a64-home-disp home homes)))
    (if (>= disp -256)
        (if load (a64-ldr c reg +a64-fp+ disp) (a64-str c reg +a64-fp+ disp))
        (progn
          (a64-movn c 17 (1- (- disp)))
          (a64 c (logior (if load #xf8606800 #xf8206800) (ash 17 16) (ash +a64-fp+ 5) reg))))))

(defun a64-frame-to-sp (c frame)
  ;; MOVZ X16,#(FRAME/16); SUB SP,X29,X16,UXTX #4. Neither touches flags.
  (a64-movz c 16 (floor frame 16))
  (a64 c (logior #xcb207000 (ash 16 16) (ash +a64-fp+ 5) +a64-sp+)))

(defun a64-sp-adjust (c bytes)
  (assert (and (zerop (mod bytes 16)) (< (abs bytes) 4096)))
  (unless (zerop bytes) (a64-add-imm c +a64-sp+ +a64-sp+ bytes)))

;;; Branches. Local branches are fixups resolved by the runtime.

(defun a64-cond (name)
  (ecase name (:eq 0) (:ne 1) (:hs 2) (:lo 3) (:mi 4) (:pl 5) (:vs 6) (:vc 7)
    (:hi 8) (:ls 9) (:ge 10) (:lt 11) (:gt 12) (:le 13)))

(defun a64-reference (c kind target word)
  (push (list (pc c) kind target) (body-code-fixups c))
  (a64 c word))

(defun a64-branch (c condition label)
  (if (eq condition :al)
      (a64-reference c 0 label #x14000000)
      (a64-reference c 0 label (logior #x54000000 (a64-cond condition)))))

(defun a64-cbz (c reg label) (a64-reference c 0 label (logior #xb4000000 reg)))
(defun a64-cbnz (c reg label) (a64-reference c 0 label (logior #xb5000000 reg)))

(defun a64-root-load (c reg kind index)
  ;; ADRP Xr,root; LDR Xr,[Xr,#lo12]. The fixup names the ADRP.
  (a64-reference c kind index (logior #x90000000 reg))
  (a64 c (logior #xf9400000 (ash reg 5) reg)))

(defun a64-call-helper (c offset)
  ;; LDR X16,[X28,#offset]; BLR X16. SP stays 16-byte aligned.
  (a64-ldr c 16 +a64-exec+ offset)
  (a64 c #xd63f0200))

(defun a64-runtime-error (c transfer)
  ;; X3 carries the tagged error kind and X4 the offending datum.
  (let ((return (gensym)))
    ;; A nested handler can collect. Publish the return PC and all homes
    ;; with the same map as a poll before calling runtime_error.
    (a64-ldr c 16 +a64-exec+ +exec-runtime-error+)
    (a64-mov c 0 +a64-exec+)
    (a64-mov c 1 +a64-fp+)
    (a64-reference c 3 return #x10000002)
    (a64 c #xd63f0200)
    (mark-label c return)
    (push (logior #x80000000 (pc c)) (body-code-calls c))
    (a64-cbnz c 0 transfer)))

(defun a64-limit-stubs (c)
  ;; In a counted loop the counter is a fixnum. A bignum limit is
  ;; outside its range, so the signed limb count decides the comparison.
  (loop for (label op done resume bad-number bad-type) in (reverse (body-code-limit-stubs c)) do
    (let ((other (gensym)))
      (mark-label c label)
      (a64-tst-imm c 1 +fixnum-mask+)
      (a64-branch c :eq bad-number)
      (a64-mov c 0 1)
      (a64-check-tag c +heap-tag+ other)
      (a64-layout c 0 +heap-tag+)
      (a64-cmp-w-imm c 9 +bignum-layout+)
      (a64-branch c :ne other)
      (a64-ldr c 9 0 (- +word+ +heap-tag+))
      (a64-cmp-imm c 9 0)
      (a64-branch c :lt (if (eq op :exit-ge) done resume))
      (a64-branch c :al (if (eq op :exit-ge) resume done))
      (mark-label c other)
      (a64-branch c :al (if (body-code-runtime-ok c)
                            (runtime-failure-label c +runtime-integer-error+)
                            bad-type)))))

(defun a64-pending-conversion (c transfer)
  ;; Turn runtime error codes into Lisp conditions while this frame's
  ;; handlers are still active. DELIVER and unwind tokens pass through.
  (let ((skip (gensym)))
    (a64-ldr c 3 +a64-exec+ +exec-pending+)
    (a64-cbz c 3 skip)
    (a64-cmp-imm c 3 9)
    (a64-branch c :hi skip)
    (a64-cmp-imm c 3 6)
    (a64-branch c :eq skip)
    (a64-add-imm c 3 3 16)
    (a64-lsl c 3 3 1)                                ; tagged 16 + code
    (a64-ldr c 4 +a64-exec+ +exec-nil+)
    (a64-runtime-error c transfer)
    (mark-label c skip)))

(defun a64-count-deopt (c)
  ;; LDR X16; ADD X16,X16,#1; STR X16 on the execution's exit count.
  (a64-ldr c 16 +a64-exec+ +exec-deopts+)
  (a64-add-imm c 16 16 1)
  (a64-str c 16 +a64-exec+ +exec-deopts+))

(defun a64-far-branch (c kind target)
  ;; ADRP X16,target; ADD X16,X16,#lo12; BR X16. The fixup names the
  ;; ADRP. The pinned T1 body can lie beyond the reach of B.
  (a64-reference c kind target #x90000010)
  (a64 c #x91000210)
  (a64 c #xd61f0200))


;;; T1 profiling. X16 points into the body's non-executable profile page
;;; and W17 holds the heat. Aligned load, add and store deliberately
;;; permit lost increments but never wrap a saturated counter. Sampled
;;; kinds call a private stub with BL when the heat reaches the next
;;; threshold. Stubs preserve X0-X7, so operands, arguments, the count
;;; and the callable survive. The branch key arrives in X8.

(defun a64-profile (c kind site)
  (let ((sample (or (= kind +profile-call+) (= kind +profile-invoke+) (= kind +profile-branch+) (= kind +profile-tags+)
                    (= kind +profile-layout+) (= kind +profile-trips+))))
    (a64-reference c kind site #x90000010)               ; ADRP X16,site
    (a64 c #x91000210)                                   ; ADD X16,X16,#lo12
    (a64 c #xb9400211)                                   ; LDR W17,[X16]
    (a64 c #x3100063f)                                   ; CMN W17,#1
    (a64 c (if sample #x540000e0 #x54000060))            ; B.EQ over the update
    (a64 c #x11000631)                                   ; ADD W17,W17,#1
    (a64 c #xb9000211)                                   ; STR W17,[X16]
    (when sample
      (let ((stub (or (assoc kind (body-code-profile-stubs c))
                      (first (push (cons kind (gensym)) (body-code-profile-stubs c))))))
        (a64 c #xb9400609)                               ; LDR W9,[X16,#4]
        (a64 c #x6b09023f)                               ; CMP W17,W9
        (a64 c #x54000043)                               ; B.LO over the call
        (a64-reference c +profile-sample+ (cdr stub) #x94000000))))) ; BL stub

(defun a64-profile-stubs (c)
  ;; Private, non-collecting leaf entries reached with BL. Keys go in
  ;; X8. Each stub saves X0 and X1 below SP for scratch; no pointer
  ;; escapes into the profile page.
  (when (body-code-profile-stubs c)
    (let ((record (gensym)) (histogram (gensym)) (done (gensym)) (hits nil))
      (flet ((jump (condition label) (a64-branch c condition label))
             (advance (warm)
               ;; The same 32-bit LCG and interval as x86-64.
               (multiple-value-bind (shift minimum) (sample-spacing warm)
                 (a64 c (logior #xb9400209 (ash (/ +profile-seed+ 4) 10))) ; LDR W9,seed
                 (a64-load-constant c 0 +sample-multiplier+)
                 (a64 c #x1b007d29)                      ; MUL W9,W9,W0
                 (a64-load-constant c 0 +sample-increment+)
                 (a64 c #x0b000129)                      ; ADD W9,W9,W0
                 (a64 c (logior #xb9000209 (ash (/ +profile-seed+ 4) 10))) ; STR W9,seed
                 (a64 c (logior #x53007d29 (ash shift 16))) ; LSR W9,W9,#shift
                 (a64 c #x0b110129)                      ; ADD W9,W9,W17
                 (a64 c (logior #x11000129 (ash minimum 10))) ; ADD W9,W9,#minimum
                 (a64 c #xb9000609)))                    ; STR W9,[X16,#4]
             (bump (offset)
               (a64 c (logior #xb9400209 (ash (/ offset 4) 10))) ; LDR W9
               (a64 c #x11000529)                        ; ADD W9,W9,#1
               (a64 c (logior #xb9000209 (ash (/ offset 4) 10))))) ; STR W9
        (loop for (kind . label) in (body-code-profile-stubs c) do
          (mark-label c label)
          (a64 c #xa9bf07e0)                             ; STP X0,X1,[SP,#-16]!
          (cond
            ((or (= kind +profile-call+) (= kind +profile-invoke+))
             ;; The callable is in X7 between its slot load and the call.
             (a64-ldr c 8 7 (- +callable-version-offset+ +callable-tag+)))
            ((= kind +profile-layout+)
             ;; Token one denotes a non-heap operand. Read only the layout
             ;; half of the header after checking the tag.
             (a64-movz c 8 1)
             (a64-and-imm c 9 0 15)
             (a64-cmp-imm c 9 +heap-tag+)
             (jump :ne record)
             (a64-layout c 0 +heap-tag+ 8)
             (a64-add-imm c 8 8 1))
            ((= kind +profile-trips+)
             ;; X0 is the tagged completed count at the taken exit. Keys
             ;; are 1 (zero), 2 (1..3), 3 (4..15) and 4 (16 or more).
             (a64-movz c 8 4)
             (dolist (threshold (trip-thresholds))
               (let ((reached (gensym)))
                 (a64-cmp-imm c 0 (* 2 threshold))
                 (jump :hs reached)
                 (a64-add-imm c 8 8 -1)
                 (mark-label c reached))))
            ((= kind +profile-tags+)
             ;; Normalize every even low nibble to fixnum tag zero.
             (flet ((nibble (reg from)
                      (let ((odd (gensym)))
                        (a64-and-imm c reg from 15)
                        (a64-tst-imm c reg 1)
                        (jump :ne odd)
                        (a64-movz c reg 0)
                        (mark-label c odd))))
               (nibble 8 0)
               (nibble 9 1)
               (a64-lsl c 8 8 4)
               (a64-orr c 8 8 9)
               (a64-add-imm c 8 8 1)))
            (t
             (assert (= kind +profile-branch+))
             ;; Only the branch sampler pays for the warmup test.
             (a64-load-constant c 0 +branch-warm-visits+)
             (a64 c #x6b00023f)                          ; CMP W17,W0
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
            (a64-ldr c 9 16 key)
            (a64-cmp c 9 8)
            (jump :eq hit)
            (a64-cbnz c 9 next)
            ;; Only a first observation competes to claim a zero key.
            (a64-add-imm c 0 16 key)
            (mark-label c retry)
            (a64 c #xc85f7c09)                           ; LDXR X9,[X0]
            (a64-cbnz c 9 claimed)
            (a64 c #xc8017c08)                           ; STXR W1,X8,[X0]
            (a64-cbnz c 1 retry)
            (jump :al hit)
            (mark-label c claimed)
            (a64-cmp c 9 8)
            (jump :eq hit)
            (mark-label c next)))
        (bump +profile-other+)
        (jump :al done)
        (loop for (label . count) in hits do
          (mark-label c label)
          (bump count)
          (jump :al done))
        (mark-label c done)
        (a64 c #xa8c107e0)                               ; LDP X0,X1,[SP],#16
        (a64 c #xd65f03c0)))))                           ; RET

(defun a64-pending (c transfer)
  ;; A helper left a pending transfer.
  (a64-ldr c 16 +a64-exec+ +exec-pending+)
  (a64-cbnz c 16 transfer))

(defun a64-capture (c)
  ;; capture(exec, a, b, n, c) publishes the results in X0, X1 and X2
  ;; and the count in X6. Move them into C argument order first.
  (a64-mov c 4 2)
  (a64-mov c 3 6)
  (a64-mov c 2 1)
  (a64-mov c 1 0)
  (a64-mov c 0 +a64-exec+)
  (a64-call-helper c +exec-capture+))

(defun a64-peek-primary (c)
  (a64-mov c 0 +a64-exec+)
  (a64-call-helper c +exec-peek-primary+))

(defun a64-restore (c)
  ;; restore(exec) returns the saved prefix: count, then three results.
  (a64-mov c 0 +a64-exec+)
  (a64-call-helper c +exec-restore+))

(defun a64-saved-results (c)
  (a64-restore c)
  (a64-ldr c 6 0 0)
  (a64-ldr c 1 0 16)
  (a64-ldr c 2 0 24)
  (a64-ldr c 0 0 8))

(defun a64-epilogue (c status)
  (a64-movz c 8 status)
  (a64-mov c +a64-sp+ +a64-fp+)
  (a64 c #xa8c17bfd)                                     ; LDP X29,X30,[SP],#16
  (a64 c #xd65f03c0))                                    ; RET

(defun a64-check-tag (c tag failure)
  ;; X9 = X0 & tag mask. Branch to FAILURE unless it equals TAG.
  (a64-and-imm c 9 0 15)
  (a64-cmp-imm c 9 tag)
  (a64-branch c :ne failure))

(defun a64-layout (c reg tag &optional (into 9))
  ;; Headers are WORDS<<32 | LAYOUT, so the layout is the low word.
  (a64-ldr-w c into reg (- tag)))

(defun a64-compare-nil (c reg)
  (a64-ldr c 16 +a64-exec+ +exec-nil+)
  (a64-cmp c reg 16))

(defun a64-load-nil (c reg) (a64-ldr c reg +a64-exec+ +exec-nil+))

(defun a64-single-cast (c op failure)
  ;; X0 holds the operand. A tagged unsigned word is in [0, 2^33) and
  ;; even. Integer shifts preserve every NaN payload, signaling ones too.
  (ecase op
    (:bits-single
     (a64-tst-imm c 0 1)
     (a64-branch c :ne failure)
     (a64-lsr c 9 0 33)
     (a64-cbnz c 9 failure)
     (a64-lsl c 0 0 31)
     (a64-movk c 0 +single-tag+ 0))
    (:single-bits
     (a64-cmp-w-imm c 0 +single-tag+)
     (a64-branch c :ne failure)
     (a64-lsr c 0 0 31))))

(defun a64-bit-address (c)
  ;; X9 holds the tagged index 2I. Leave the byte offset I/8 in X9 and
  ;; the bit number I mod 8 in X6.
  (a64-lsr c 9 9 1)
  (a64-and-imm c 6 9 7)
  (a64-lsr c 9 9 3))

(defun a64-check-simple-string (c failure)
  (a64-check-tag c +heap-tag+ failure)
  (assert (= (1+ +string-layout+) +latin1-string-layout+ (1- +bmp-string-layout+)))
  (a64-layout c 0 +heap-tag+)
  (a64-add-imm c 9 9 (- +string-layout+))
  (a64-cmp-w-imm c 9 3)
  (a64-branch c :hs failure))

(defun a64-integer-helper (c operation transfer)
  ;; Noncollecting arithmetic(exec, X0, X1, OPERATION) with the original
  ;; tagged operands. It returns the exact integer in X0 or leaves a
  ;; pending type error.
  (a64-mov c 2 1)
  (a64-mov c 1 0)
  (a64-mov c 0 +a64-exec+)
  (a64-movz c 3 operation)
  (a64-call-helper c +exec-arithmetic+)
  (a64-pending c transfer))

(defun a64-fixnum-pair (c failure)
  ;; Both X0 and X1 are fixnums when neither low tag bit is set.
  (a64-orr c 9 0 1)
  (a64-tst-imm c 9 1)
  (a64-branch c :ne failure))

(defun a64-checked-product (c rhs overflow)
  ;; Exactly one operand carries the fixnum tag factor. The full
  ;; product fits if the high word sign-extends the low word.
  (a64 c (logior #x9b007c10 (ash rhs 16))) ; MUL X16,X0,RHS
  (a64 c (logior #x9b407c11 (ash rhs 16))) ; SMULH X17,X0,RHS
  (a64 c #xeb90fe3f)                      ; CMP X17,X16,ASR #63
  (a64-branch c :ne overflow)
  (a64-mov c 0 16))

(defun a64-try-ash (c &optional proof)
  ;; X0 and X9 are tagged operands. A NIL result asks Lisp to handle
  ;; arbitrary precision or signal a type error using the original inputs.
  (flet ((right (&optional (bias 0))
           (a64-sub c 9 +a64-zr+ 9)
           ;; BOUNDED-SHIFT-PROOF guarantees an exact left shift
           ;; and a final distance BIAS - COUNT in [0,63].
           (unless (zerop bias)
             (a64-lsl c 0 0 bias)
             (a64-add-imm c 9 9 (* 2 bias)))
           (a64-lsr c 9 9 1)
           (a64-asrv c 0 0 9)
           (a64-and-imm c 0 0 :not-1)))
    (cond ((eq proof :left)
           (a64-lsr c 9 9 1)
           (a64-lslv c 0 0 9))
          ((and (consp proof) (eq (first proof) :right)) (right (second proof)))
          (t
           (let ((negative (gensym)) (miss (gensym)) (done (gensym)))
             (a64-orr c 16 0 9)
             (a64-tst-imm c 16 1)
             (a64-branch c :ne miss)
             ;; Exclude counts outside [-62,62] before the hardware
             ;; masks the shift distance. Round-trip to detect overflow.
             (a64-add-imm c 16 9 124)
             (a64-cmp-imm c 16 248)
             (a64-branch c :hi miss)
             (a64-cmp-imm c 9 0)
             (a64-branch c :lt negative)
             (a64-lsr c 9 9 1)
             (a64-lslv c 16 0 9)
             (a64-asrv c 17 16 9)
             (a64-cmp c 17 0)
             (a64-branch c :ne miss)
             (a64-mov c 0 16)
             (a64-branch c :al done)
             (mark-label c negative)
             (right)
             (a64-branch c :al done)
             (mark-label c miss)
             (a64-load-nil c 0)
             (mark-label c done))))))

(defun a64-fixnum-guard (c low high miss)
  ;; X0 carries the operand. After the tag check an unsigned range
  ;; test of the offset value also rejects values below LOW.
  (check-type low (signed-byte 63))
  (check-type high (signed-byte 63))
  (assert (<= low high))
  (a64-tst-imm c 0 1)
  (a64-branch c :ne miss)
  (unless (and (= low -4611686018427387904) (= high 4611686018427387903))
    (unless (zerop low)
      (a64-load-tagged-difference c 9 low)
      (a64-sub c 0 0 9))
    (a64-load-tagged-difference c 9 high low)
    (a64-cmp c 9 0)
    (a64-branch c :lo miss)))

;;; Arrays and structures. X0 carries the object and result, X9 the
;;; tagged index and X1 a second value. Payloads start 16 bytes into
;;; the object. Elements load at their natural width.

(defun a64-unwrap-vector (c &optional size-done logical)
  ;; Type predicates follow the entire descriptor chain. Size queries
  ;; stop at the first descriptor: its fill pointer when LOGICAL and
  ;; active, otherwise its size, regardless of any parent's fill.
  (let ((again (gensym)) (plain (gensym)) (capacity (gensym)))
    (mark-label c again)
    (a64-check-tag c +instance-tag+ plain)
    (a64-layout c 0 +instance-tag+)
    (a64-cmp-w-imm c 9 +adjustable-vector-layout+)
    (a64-branch c :ne plain)
    (cond (size-done
           (when logical
             (a64-ldr c 9 0 (- 16 +instance-tag+))
             (a64-compare-nil c 9)
             (a64-branch c :eq capacity)
             (a64-mov c 0 9)
             (a64-branch c :al size-done)
             (mark-label c capacity))
           (a64-ldr c 0 0 (- 32 +instance-tag+))
           (a64-branch c :al size-done))
          (t (a64-ldr c 0 0 (- 8 +instance-tag+))
             (a64-branch c :al again)))
    (mark-label c plain)))

(defun a64-resolve-array-index (c load-index failure)
  ;; Leave the physical owner in X0 and a tagged index in X9. Each
  ;; descriptor bounds the index by its size and may add a displaced
  ;; fixnum offset. X6 and X16 are scratch, so the index survives.
  (let ((wrapper (gensym)) (again (gensym)) (owned (gensym)) (done (gensym)))
    (a64-check-tag c +heap-tag+ wrapper)                 ; X9 = low tag
    (funcall load-index)
    (a64-branch c :al done)
    (mark-label c wrapper)
    (a64-cmp-imm c 9 +instance-tag+)
    (a64-branch c :ne failure)
    (funcall load-index)
    (mark-label c again)
    (a64-layout c 0 +instance-tag+ 6)
    (a64-cmp-w-imm c 6 +adjustable-vector-layout+)
    (a64-branch c :ne failure)
    (a64-ldr c 16 0 (- 32 +instance-tag+))
    (a64-cmp c 9 16)
    (a64-branch c :hs failure)
    ;; NIL is odd. Only displaced descriptors hold a fixnum offset.
    (a64-ldr c 16 0 (- 40 +instance-tag+))
    (a64-tst-imm c 16 1)
    (a64-branch c :ne owned)
    (a64-add c 9 9 16)
    (mark-label c owned)
    (assert (and (= 0 (logand 2 +instance-tag+)) (= 2 (logand 2 +heap-tag+))))
    (a64-ldr c 0 0 (- 8 +instance-tag+))                 ; storage link
    (a64-tst-imm c 0 2)
    (a64-branch c :eq again)                             ; another descriptor
    (mark-label c done)))

(defun a64-check-string-layout (c failure)
  ;; The heap tag is already checked. X6 is scratch; X9 keeps the index.
  (a64-layout c 0 +heap-tag+ 6)
  (a64-cmp-w-imm c 6 +string-layout+)
  (a64-branch c :lo failure)
  (a64-cmp-w-imm c 6 +bmp-string-layout+)
  (a64-branch c :hi failure))

(defun a64-check-octet-vector (c failure)
  (a64-unwrap-vector c)
  (a64-check-tag c +heap-tag+ failure)
  (a64-layout c 0 +heap-tag+)
  (a64-cmp-w-imm c 9 +octet-vector-layout+)
  (a64-branch c :ne failure))

(defun a64-check-array-index (c load-index failure)
  (funcall load-index)                                   ; X9 = tagged index
  (a64-tst-imm c 9 1)
  (a64-branch c :ne failure)
  ;; Unsigned comparison with the tagged length rejects negatives too.
  (a64-ldr c 16 0 (- 8 +heap-tag+))
  (a64-cmp c 9 16)
  (a64-branch c :hs failure))

(defun a64-array-payload (c layout)
  ;; X0 is the checked owner and X9 the tagged index 2I. The element
  ;; replaces X0 before any safepoint can see an interior address.
  (a64-add-imm c 16 0 (- 16 +heap-tag+))
  (cond ((= layout +simple-vector-layout+)
         (a64-lsl c 9 9 2)
         (a64-load-indexed c 3 0 16 9))
        ((= layout +string-layout+)
         (a64-lsl c 9 9 1)
         (a64-load-indexed c 2 0 16 9))
        ((= layout +i16-vector-layout+) (a64 c #x78a96a00)) ; LDRSH X0,[X16,X9]
        ((or (= layout +bmp-string-layout+) (= layout +u16-vector-layout+))
         (a64-load-indexed c 1 0 16 9))
        ((= layout +bit-vector-layout+)
         (a64-bit-address c)
         (a64-load-indexed c 0 0 16 9)
         (a64-lsrv c 0 0 6)
         (a64-and-imm c 0 0 1))
        (t (assert (or (= layout +latin1-string-layout+) (= layout +octet-vector-layout+)))
           (a64-lsr c 9 9 1)
           (a64-load-indexed c 0 0 16 9))))

(defun a64-array-tag (c layout)
  (cond ((or (= layout +octet-vector-layout+) (= layout +u16-vector-layout+) (= layout +i16-vector-layout+) (= layout +bit-vector-layout+))
         (a64-lsl c 0 0 1))
        ((/= layout +simple-vector-layout+)
         (a64-lsl c 0 0 4)
         (a64-add-imm c 0 0 +character-tag+))))

(defun a64-string-ref (c load-index failure &optional unwrapped)
  (unless unwrapped (a64-resolve-array-index c load-index failure))
  (let ((narrow (gensym)) (medium (gensym)) (tag (gensym)))
    (flet ((if-layout (layout label)
             (a64-layout c 0 +heap-tag+ 6)
             (a64-cmp-w-imm c 6 layout)
             (a64-branch c :eq label)))
      (a64-check-string-layout c failure)
      (a64-check-array-index c (lambda ()) failure)
      (if-layout +latin1-string-layout+ narrow)
      (if-layout +bmp-string-layout+ medium)
      (a64-array-payload c +string-layout+)
      (a64-branch c :al tag)
      (mark-label c medium)
      (a64-array-payload c +bmp-string-layout+)
      (a64-branch c :al tag)
      (mark-label c narrow)
      (a64-array-payload c +latin1-string-layout+)
      (mark-label c tag)
      (a64-array-tag c +string-layout+))))

(defun a64-buffer-call (c helper plan inputs homes transfer &key owner-in-x0)
  ;; Noncollecting helper(exec, plan, words, count). Live words are in
  ;; their homes. The words form a temporary slice at SP in source order.
  (let* ((n (length inputs)) (reserve (* 16 (ceiling n 2))))
    (a64-sp-adjust c (- reserve))
    ;; The resolved physical owner and tagged index replace the first two.
    (when owner-in-x0
      (a64-str c 0 +a64-sp+ 0)
      (a64-str c 9 +a64-sp+ +word+))
    (loop for h in (if owner-in-x0 (cddr inputs) inputs)
          for offset from (if owner-in-x0 (* 2 +word+) 0) by +word+
          do (a64-home c t 1 h homes)
             (a64-str c 1 +a64-sp+ offset))
    (a64-mov c 2 +a64-sp+)
    (a64-load-constant c 1 plan)
    (a64-load-constant c 3 n)
    (a64-mov c 0 +a64-exec+)
    (a64-call-helper c helper)
    (a64-sp-adjust c reserve)
    (if (or (= helper +exec-symbol-cell+) (= helper +exec-process-env+) (= helper +exec-key+))
        ;; Symbol cells, file offsets, bytes and integer kernels can
        ;; return tagged zero.
        (a64-pending c transfer)
        (a64-cbz c 0 transfer))))                         ; zero means transfer

(defun a64-box-raw-double (c transfer)
  ;; X0 holds the raw binary64 payload. Pass its two halves as tagged
  ;; words to the noncollecting constructor. No interior pointer
  ;; survives the call.
  (a64-sp-adjust c -16)
  (a64 c #xd3407c10)                                     ; UBFX X16,X0,#0,#32 (low half)
  (a64-lsl c 16 16 1)
  (a64-str c 16 +a64-sp+ 0)
  (a64-lsr c 16 0 32)
  (a64-lsl c 16 16 1)
  (a64-str c 16 +a64-sp+ +word+)
  (a64-mov c 2 +a64-sp+)
  (a64-load-constant c 1 +double-layout+)
  (a64-movz c 3 2)
  (a64-mov c 0 +a64-exec+)
  (a64-call-helper c +exec-instance+)
  (a64-sp-adjust c 16)
  (a64-cbz c 0 transfer))

(defun a64-check-double (c reg failure)
  ;; REG holds a boxed double-float, or branch to FAILURE. X16 is scratch.
  (a64-and-imm c 16 reg 15)
  (a64-cmp-imm c 16 +heap-tag+)
  (a64-branch c :ne failure)
  (a64-layout c reg +heap-tag+ 16)
  (a64-cmp-w-imm c 16 +double-layout+)
  (a64-branch c :ne failure))

(defun a64-sum-octet-blocks (c count result)
  ;; Advance X0 by 1..32 full vectors. Each halfword accumulates at
  ;; most 32 pairs of octets. No interior pointer crosses a poll.
  (let ((step (gensym)))
    (a64 c #x4f008400)                                 ; MOVI V0.8H,#0
    (mark-label c step)
    (a64 c #x3cc10401)                                 ; LDR Q1,[X0],#16
    (a64 c #x6e206820)                                 ; UADALP V0.8H,V1.16B
    (a64-add-imm c count count -1)
    (a64-cbnz c count step)
    (a64 c #x6e703800)                                 ; UADDLV S0,V0.8H
    (a64 c (logior #x1e260000 result))))                ; FMOV Wresult,S0

(defun a64-octet-sum (c operands load store)
  ;; X2 and X3 keep the original tagged index and sum until all checks
  ;; pass. The scalar loop handles tails, other layouts and overflow.
  (destructuring-bind ((flag out-i out-sum) array i limit sum) operands
    (let ((slow (gensym)) (bounded (gensym)) (save (gensym)))
      (funcall load 2 i)
      (funcall load 3 sum)
      (funcall load 1 limit)
      (funcall load 0 array)
      (a64-check-tag c +heap-tag+ slow)
      (a64-layout c 0 +heap-tag+)
      (a64-cmp-w-imm c 9 +octet-vector-layout+)
      (a64-branch c :ne slow)
      (a64-orr c 9 2 3)
      (a64-orr c 9 9 1)
      (a64-tst-imm c 9 +fixnum-mask+)
      (a64-branch c :ne slow)
      ;; Unsigned comparisons prove 0 <= i < limit <= length.
      (a64-ldr c 9 0 (- +word+ +heap-tag+))
      (a64-cmp c 9 1)
      (a64-branch c :lo slow)
      (a64-cmp c 2 1)
      (a64-branch c :hs slow)
      (a64-load-tagged c 9 (* 256 255))
      (a64-adds c 9 3 9)
      (a64-branch c :vs slow)
      ;; Round the tagged chunk down to a multiple of 16 octets.
      (a64-sub c 1 1 2)
      (a64-cmp-imm c 1 512)
      (a64-branch c :ls bounded)
      (a64-movz c 1 512)
      (mark-label c bounded)
      (a64-lsr c 1 1 5)
      (a64-cbz c 1 slow)
      (a64-lsr c 9 2 1)
      (a64-add c 0 0 9)
      (a64-add-imm c 0 0 (- 16 +heap-tag+))
      (a64-lsl c 9 1 5)
      (a64-add c 2 2 9)
      (a64-sum-octet-blocks c 1 0)
      (a64-add c 0 0 0)
      (a64-add c 3 3 0)
      (a64-movz c 0 0)
      (a64-branch c :al save)
      (mark-label c slow)
      (a64-load-nil c 0)
      (mark-label c save)
      (funcall store flag 0)
      (funcall store out-i 2)
      (funcall store out-sum 3))))

(defun a64-double-chunk (c operands load store map-p)
  ;; The original loop remains the fallback. X2 is always the tagged
  ;; first uncommitted index. D0 holds the last committed sum. No raw
  ;; pointer or floating register has to survive the next poll.
  (destructuring-bind (operation (flag next &optional low high) &rest inputs) operands
    (let* ((kind (if (consp operation) (first operation) operation))
           (out (and map-p (first inputs)))
           (a (if map-p (second inputs) (first inputs)))
           (b (if map-p (third inputs) (sixth inputs)))
           (i (if map-p (fourth inputs) (second inputs)))
           (limit (if map-p (fifth inputs) (third inputs)))
           (scale (and map-p (sixth inputs)))
           (slow (gensym)) (step (gensym)) (fault (gensym)) (save (gensym)))
      (flet ((base (reg home)
               (funcall load 0 home)
               (a64-check-tag c +heap-tag+ slow)
               (a64-layout c 0 +heap-tag+)
               (a64-cmp-w-imm c 9 +double-vector-layout+)
               (a64-branch c :ne slow)
               (a64-ldr c 9 0 (- 8 +heap-tag+))
               (a64-cmp c 9 1)
               (a64-branch c :lo slow)
               (a64-add-imm c reg 0 (- 16 +heap-tag+))))
        (funcall load 2 i)
        (unless map-p
          (funcall load 6 (fourth inputs))
          (funcall load 7 (fifth inputs))
          (a64-lsr c 6 6 1)
          (a64-lsl c 7 7 31)
          (a64-orr c 6 6 7)
          (a64 c #x9e6700c0))                           ; FMOV D0,X6
        (funcall load 1 limit)
        (a64-tst-imm c 1 +fixnum-mask+)
        (a64-branch c :ne slow)
        (a64-cmp c 2 1)
        (a64-branch c :ge slow)
        (base 3 a)
        (when b (base 4 b))
        (when out (base 5 out))
        (when scale
          (funcall load 7 scale)
          (a64-check-double c 7 slow)
          (a64-ldr c 7 7 (- 8 +heap-tag+))
          (a64 c #x9e6700e3))                           ; FMOV D3,X7
        ;; FPCR masks traps on Lisp entry. Check FPSR before committing
        ;; each element, then replay any exceptional operation in Lisp
        ;; under the current trap policy. Keep the incoming sticky flags.
        (a64 c #xd53b442a)                              ; MRS X10,FPSR
        (a64 c #xd51b443f)                              ; MSR FPSR,XZR
        (a64-add-imm c 8 2 512)                         ; at most 256 elements
        (mark-label c step)
        (a64-lsr c 9 2 1)
        (a64 c #xfc697861)                              ; LDR D1,[X3,X9,LSL #3]
        (when b (a64 c #xfc697882))                     ; LDR D2,[X4,X9,LSL #3]
        (cond (scale
               (a64 c (ecase (second operation)
                        (:left #x1e610861)               ; FMUL D1,D3,D1
                        (:right #x1e630821))))           ; FMUL D1,D1,D3
              ((and b (not map-p)) (a64 c #x1e620821))) ; FMUL D1,D1,D2
        ;; Keep separate rounding of the product and the add/subtract.
        (a64 c (if map-p
                   (ecase kind (:add #x1e622824) (:sub #x1e623824)) ; D4 = D1 +/- D2
                   (ecase kind (:add #x1e612804) (:sub #x1e613804)))) ; D4 = D0 +/- D1
        (a64 c #xd53b442b)                              ; MRS X11,FPSR
        (a64-tst-imm c 11 15)                           ; IOC, DZC, OFC, UFC
        (a64-branch c :ne fault)
        (a64 c (if map-p #xfc2978a4 #x1e604080))        ; STR D4,[X5,X9,LSL #3] or FMOV D0,D4
        (a64-add-imm c 2 2 2)
        (a64-cmp c 2 1)
        (a64-branch c :eq save)
        (a64-cmp c 2 8)
        (a64-branch c :lo step)
        (mark-label c save)
        (a64 c #xd51b442a)                              ; MSR FPSR,X10
        (a64-movz c 0 0)                                ; non-NIL success
        (let ((ready (gensym)))
          (a64-branch c :al ready)
          (mark-label c fault)
          (a64 c #xd51b442a)
          (mark-label c slow)
          (a64-load-nil c 0)
          (mark-label c ready))
        (funcall store flag 0)
        (funcall store next 2)
        (unless map-p
          (a64 c #x9e660006)                            ; FMOV X6,D0
          (a64-lsr c 7 6 32)
          (a64-and-bits c 6 6 #xffffffff)
          (a64-lsl c 6 6 1)
          (a64-lsl c 7 7 1)
          (funcall store low 6)
          (funcall store high 7))))))

(defun a64-vector-access (c op load-index failure
                          &key strings store-word store-character load-byte logical svref-slot
                            transfer)
  ;; Both vector layouts have a tagged length. No interior address
  ;; survives a poll. Only tagged writes need the remembered-set helper.
  (let ((words (gensym)) (done (gensym)) (index-failure failure))
    (when svref-slot
      ;; SVREF reports the owner and the index it was given.
      (assert (eq op :svref))
      (let ((labels (or (assoc svref-slot (body-code-svref-failures c))
                        (let ((entry (list svref-slot (gensym) (gensym))))
                          (push entry (body-code-svref-failures c))
                          entry))))
        (setf failure (second labels) index-failure (third labels))))
    (labels ((if-layout (layout label)
               ;; X9 holds the resolved index; test the layout in W6.
               (a64-layout c 0 +heap-tag+ 6)
               (a64-cmp-w-imm c 6 layout)
               (a64-branch c :eq label))
             (index () (a64-check-array-index c (lambda ()) index-failure)))
      (case op
        (:array-size (a64-unwrap-vector c done logical) (a64-check-tag c +heap-tag+ failure))
        ((:svref :svstore) (a64-check-tag c +heap-tag+ failure) (funcall load-index))
        (otherwise (a64-resolve-array-index c load-index failure)))
      (when (eq op :char-store) (a64-check-string-layout c failure))
      (if-layout +simple-vector-layout+ words)
      (case op
        (:array-size
         (if-layout +bit-vector-layout+ words)
         (if-layout +octet-vector-layout+ words)
         (if-layout +u16-vector-layout+ words)
         (if-layout +i16-vector-layout+ words)
         (if-layout +packed-vector-layout+ words)
         (if-layout +double-vector-layout+ words)
         (a64-check-simple-string c failure))
        ((:svref :svstore) (a64-branch c :al failure))
        (otherwise
         (let ((octets (gensym)) (u16s (gensym)) (i16s (gensym)) (packed (gensym)) (bits (gensym)) (doubles (gensym)))
           (if-layout +double-vector-layout+ doubles)
           (if-layout +bit-vector-layout+ bits)
           (if-layout +octet-vector-layout+ octets)
           (if-layout +u16-vector-layout+ u16s)
           (if-layout +i16-vector-layout+ i16s)
           (when (member op '(:aref :store))
             (if-layout +packed-vector-layout+ packed))
           (cond (strings (a64-string-ref c load-index failure t) (a64-branch c :al done))
                 (store-character
                  (a64-check-string-layout c failure)
                  (index)
                  (funcall store-character)
                  (a64-branch c :al done))
                 (t (a64-branch c :al failure)))
           (mark-label c packed)
           (index)
           (cond
             ((or load-byte transfer)
                (if load-byte
                    (progn (funcall load-byte) (a64-mov c 3 1))
                    (a64-movz c 3 +reserved-tag+))
                (a64-mov c 2 9)
                (a64-mov c 1 0)
                (a64-mov c 0 +a64-exec+)
                (a64-call-helper c +exec-packed+)
                (if load-byte (a64-cbz c 0 failure) (a64-pending c transfer))
                (a64-branch c :al done))
             (t (a64-branch c :al failure)))
           (mark-label c bits)
           (index)
           (if load-byte
               (let ((clear (gensym)) (write (gensym)))
                 ;; Store only tagged 0 or 1. X1-X3 are free: stores
                 ;; happen only in templates, with values in homes.
                 (funcall load-byte)                      ; X1 = tagged value
                 (a64-cmp-imm c 1 2)
                 (a64-branch c :eq write)
                 (a64-cbnz c 1 failure)
                 (mark-label c write)
                 (a64-bit-address c)
                 (a64-add-imm c 16 0 (- 16 +heap-tag+))
                 (a64-load-indexed c 0 3 16 9)
                 (a64-movz c 2 1)
                 (a64-lslv c 2 2 6)
                 (a64-cbz c 1 clear)
                 (a64-orr c 3 3 2)
                 (a64-store-indexed c 0 3 16 9)
                 (a64-branch c :al done)
                 (mark-label c clear)
                 (a64-bic c 3 3 2)
                 (a64-store-indexed c 0 3 16 9))
               (progn
                 (a64-array-payload c +bit-vector-layout+)
                 (a64-array-tag c +bit-vector-layout+)))
           (a64-branch c :al done)
           (dolist (layout (list +u16-vector-layout+ +i16-vector-layout+))
             (let ((signed (= layout +i16-vector-layout+)))
               (mark-label c (if signed i16s u16s))
               (index)
               (if load-byte
                   (progn
                     (funcall load-byte)                      ; X1 = tagged value
                     ;; Bias only for the unsigned range check.
                     (when signed
                       (a64-add-imm c 1 1 65536))
                     (a64-tst-imm c 1 1)
                     (a64-branch c :ne failure)
                     (a64-cmp-imm c 1 131070)
                     (a64-branch c :hi failure)
                     (when signed (a64-add-imm c 1 1 -65536))
                     (a64-lsr c 1 1 1)
                     (a64-add-imm c 16 0 (- 16 +heap-tag+))
                     (a64-store-indexed c 1 1 16 9))
                   (progn
                     (a64-array-payload c layout)
                     (a64-array-tag c layout)))
               (a64-branch c :al done)))
           (mark-label c octets)
           (index)
           (if load-byte
               (progn
                 (a64-lsr c 9 9 1)
                 (funcall load-byte)                      ; X1 = tagged value
                 (a64-tst-imm c 1 1)
                 (a64-branch c :ne failure)
                 (a64-cmp-imm c 1 510)
                 (a64-branch c :hi failure)
                 (a64-lsr c 1 1 1)
                 (a64-add-imm c 16 0 (- 16 +heap-tag+))
                 (a64-store-indexed c 0 1 16 9))
               (progn
                 (a64-array-payload c +octet-vector-layout+)
                 (a64-array-tag c +octet-vector-layout+)))
           (a64-branch c :al done)
           ;; Packed binary64 elements, eight bytes each. X9 is the
           ;; tagged index 2I, so the byte offset is X9*4.
           (mark-label c doubles)
           (index)
           (a64 c (logior #x8b090810))                   ; ADD X16,X0,X9,LSL #2
           (if load-byte
               (progn
                 (funcall load-byte)                      ; X1 = boxed double
                 (a64 c (logior #x8b090811))              ; ADD X17,X0,X9,LSL #2
                 (a64-check-double c 1 failure)
                 (a64-ldr c 1 1 (- 8 +heap-tag+))
                 (a64-str c 1 17 (- 16 +heap-tag+)))
               (progn
                 (a64-ldr c 0 16 (- 16 +heap-tag+))
                 (if transfer (a64-box-raw-double c transfer) (a64-branch c :al failure))))
           (a64-branch c :al done))))
      (mark-label c words)
      (if (eq op :array-size)
          (a64-ldr c 0 0 (- 8 +heap-tag+))
          (progn
            (index)
            (if store-word
                (funcall store-word)
                (a64-array-payload c +simple-vector-layout+))))
      (mark-label c done))))

(defun a64-alist-probe (c mode)
  ;; X1 walks the spine, X2 is the key. Return a matching pair in X0
  ;; or fixnum zero on exhaustion. NIL retries the polling Lisp scan
  ;; from the original arguments for long lists and unusual entries.
  (let ((step (gensym)) (absent (gensym)) (miss (gensym)) (done (gensym)))
    (a64-movz c 3 64)
    (a64-load-nil c 4)
    (mark-label c step)
    (a64-cmp c 1 4)
    (a64-branch c :eq absent)
    (a64-and-imm c 9 1 +tag-mask+)
    (a64-cmp-imm c 9 +list-tag+)
    (a64-branch c :ne miss)
    (a64-ldr c 0 1 (- +car-offset+ +list-tag+))
    (a64-ldr c 1 1 (- +cdr-offset+ +list-tag+))
    (a64-cmp c 0 4)
    (a64-branch c :eq miss)
    (a64-check-tag c +list-tag+ miss)
    (a64-ldr c 9 0 (- (if (eq mode :try-assoc) +car-offset+ +cdr-offset+) +list-tag+))
    (a64-cmp c 9 2)
    (a64-branch c :eq done)
    (a64-add-imm c 3 3 -1)
    (a64-cbnz c 3 step)
    (mark-label c miss)
    (a64-mov c 0 4)
    (a64-branch c :al done)
    (mark-label c absent)
    (a64-movz c 0 0)
    (mark-label c done)))

(defun a64-vector-call (c mode inputs homes failure transfer)
  (flet ((load-input (reg h) (a64-home c t reg h homes))
         (reported (kind) (if (body-code-runtime-ok c) (runtime-failure-label c kind) failure)))
    (ecase mode
      (:exclude-char
       (load-input 1 (first inputs))
       (load-input 2 (second inputs))
       (a64-mov c 0 +a64-exec+)
       (a64-call-helper c +exec-exclude-char+))
      ((:try-assoc :try-rassoc)
       (load-input 2 (first inputs))
       (load-input 1 (second inputs))
       (a64-alist-probe c mode))
      ((:slice :uppercase :lowercase)
       ;; Reload after the poll. A miss returns NIL to the Lisp fallback.
       (destructuring-bind (source start end) inputs
         (load-input 1 source)
         (load-input 2 start)
         (load-input 3 end)
         (a64-movz c 4 (ecase mode (:slice 7) (:uppercase 8) (:lowercase 9)))
         (a64-mov c 0 +a64-exec+)
         (a64-call-helper c +exec-string-copy+)))
      (:length
       (load-input 0 (first inputs))
       (a64-vector-access c :array-size nil (reported +runtime-sequence-error+) :logical t))
      (:require
       (load-input 0 (first inputs))
       (a64-compare-nil c 0)
       (a64-branch c :eq failure))
      (:elements (a64-buffer-call c +exec-vector+ 0 inputs homes transfer))
      (:packed (a64-buffer-call c +exec-vector+ 9 inputs homes transfer))
      (:packed-kind (a64-buffer-call c +exec-vector+ 10 inputs homes transfer))
      ((:fill :octets :u16s :i16s :bits :string :base-string :doubles)
       (assert (= 2 (length inputs)))
       (load-input 0 (first inputs))
       (a64-fixnum-guard c 0 (- #xffffffff 2) (reported +runtime-size-error+))
       (when (eq mode :doubles)
         (load-input 1 (second inputs))
         (a64-check-double c 1 failure))
       (when (member mode '(:octets :u16s :i16s :bits :base-string))
         (load-input 0 (second inputs))
         (a64-fixnum-guard c (if (eq mode :i16s) -32768 0)
                           (ecase mode (:bits 1) ((:octets :base-string) 255) (:u16s 65535) (:i16s 32767)) failure))
       (when (eq mode :string)
         (load-input 0 (second inputs))
         (a64-check-tag c +character-tag+ failure))
       (a64-buffer-call c +exec-vector+ (ecase mode (:fill 1) (:octets 2) (:string 3) (:bits 4) (:doubles 5) (:u16s 6) (:base-string 7) (:i16s 8))
                        inputs homes transfer))
      ((:store :svstore :char-store :schar-store)
       (destructuring-bind (owner index value) inputs
         (load-input 0 owner)
         (when (eq mode :schar-store)
           (a64-check-simple-string c failure)
           (setf mode :char-store))
         (a64-vector-access
          c mode (lambda () (load-input 9 index)) failure
          :store-character
          (lambda ()
            ;; Preserve the resolved owner in X0 and index in X9.
            (load-input 1 value)
            (a64-and-imm c 6 1 15)
            (a64-cmp-imm c 6 +character-tag+)
            (a64-branch c :ne failure)
            ;; Reject a non-Latin-1 character before the store helper.
            ;; Its generic type-error transfer does not carry this site's
            ;; condition landing on AArch64, while FAILURE does.
            (let ((wide (gensym)))
              (a64-layout c 0 +heap-tag+ 6)
              (a64-cmp-w-imm c 6 +latin1-string-layout+)
              (a64-branch c :ne wide)
              (a64-lsr c 6 1 4)
              (a64-cmp-w-imm c 6 #xff)
              (a64-branch c :hi failure)
              (mark-label c wide))
            (a64-buffer-call c +exec-store-slot+ 1 inputs homes transfer :owner-in-x0 t))
          :load-byte (lambda () (load-input 1 value))
          :store-word (lambda ()
                        (a64-buffer-call c +exec-store-slot+ 0 inputs homes transfer
                                         :owner-in-x0 t)))
         (load-input 0 value))))))

(defun a64-buffer-character (c descriptor miss)
  ;; Staged arguments are (character stream) or (stream eofp fallback).
  ;; Leave X0..X6 intact on every miss, including compact strings and EOF.
  (destructuring-bind (kind size variants) descriptor
    (let* ((out (eq kind :buffer-write)) (stream (if out 1 0)))
      (flet ((field (i) (- (* +word+ (1+ i)) +instance-tag+))
             (check-tag (reg tag)
               (a64-and-imm c 9 reg +tag-mask+)
               (a64-cmp-imm c 9 tag)
               (a64-branch c :ne miss)))
        (check-tag stream +instance-tag+)
        (a64-layout c stream +instance-tag+)
        (a64-cmp-w-imm c 9 (caar variants))
        (a64-branch c :ne miss)
        (a64-ldr-w c 9 stream (- 4 +instance-tag+))
        (a64-cmp-w-imm c 9 size)
        (a64-branch c :ne miss)
        (a64-ldr c 9 stream (field (if out 2 4)))
        (a64-compare-nil c 9)
        (a64-branch c :ne miss)
        (a64-ldr c 7 stream (field (if out 5 2)))
        (a64-ldr c 8 stream (field (if out 6 3)))
        (a64-orr c 9 7 8)
        (a64-tst-imm c 9 +fixnum-mask+)
        (a64-branch c :ne miss)
        (a64-cmp c 7 8)
        (a64-branch c :hs miss)
        (a64-ldr c 8 stream (field (if out 4 0)))
        (check-tag 8 +heap-tag+)
        (a64-layout c 8 +heap-tag+)
        (a64-cmp-w-imm c 9 +string-layout+)
        (a64-branch c :ne miss)
        (when out
          (a64-ldr-w c 9 8 (- 4 +heap-tag+))
          (a64-lsr c 9 9 (1- (integer-length +literal-string-size+)))
          (a64-cmp-imm c 9 0)
          (a64-branch c :ne miss)
          (check-tag 0 +character-tag+))
        (a64-ldr c 9 8 (- 8 +heap-tag+))
        (a64-cmp c 7 9)
        (a64-branch c :hs miss)
        ;; The tagged cursor is twice the index. Both stores are unboxed
        ;; or immediate, and no safepoint intervenes.
        (a64-add-imm c 16 8 (- 16 +heap-tag+))
        (a64-lsl c 9 7 1)
        (if out
            (progn (a64-lsr c 17 0 4) (a64-store-indexed c 2 17 16 9))
            (a64-load-indexed c 2 17 16 9))
        (a64-add-imm c 7 7 2)
        (a64-str c 7 stream (field (if out 5 2)))
        (unless out
          (a64-lsl c 0 17 4)
          (a64-add-imm c 0 0 +character-tag+))))))

(defun a64-structure (c descriptor inputs homes failure transfer)
  ;; Live inputs are in tagged homes before any helper call. X0 and X9
  ;; are scratch. Every guard precedes the first mutation.
  (destructuring-bind (kind operand variants) descriptor
    (let ((done (gensym)) (errors nil))
      (when (member kind '(:buffer-write :buffer-read))
        (let ((miss (gensym)))
          (if (eq kind :buffer-write)
              (progn (a64-home c t 0 (second inputs) homes)
                     (a64-home c t 1 (first inputs) homes))
              (a64-home c t 0 (first inputs) homes))
          (a64-buffer-character c descriptor miss)
          (a64-branch c :al done)
          (mark-label c miss)
          (a64-load-nil c 0)
          (return-from a64-structure (mark-label c done))))
      (labels ((load-argument (home) (a64-home c t 0 home homes))
               (guard-error (home id index)
                 (if *structure-error-link*
                     (let ((label (gensym)))
                       (push (list label home (funcall *structure-error-link* id index)) errors)
                       label)
                     failure))
               (check-field (home bounds id index)
                 (when bounds
                   (let ((bad (guard-error home id index)))
                     (load-argument home)
                     (case bounds
                       (:octet-vector (a64-check-octet-vector c bad))
                       (:boxed-double (a64-check-double c 0 bad))
                       (otherwise (a64-fixnum-guard c (first bounds) (second bounds) bad))))))
               (dispatch (miss)
                 (load-argument (first inputs))
                 (a64-check-tag c +instance-tag+ miss)
                 (a64-layout c 0 +instance-tag+)         ; W9 = layout id
                 (let ((handlers nil))
                   (loop for (id payload) in variants
                         for label = (or (cdr (assoc payload handlers :test #'equal))
                                         (cdar (push (cons payload (gensym)) handlers)))
                         do (a64-cmp-w-imm c 9 id)
                            (a64-branch c :eq label))
                   (a64-branch c :al miss)
                   (loop for (payload . label) in handlers do
                     (mark-label c label)
                     (ecase kind
                       (:test (load-argument (second inputs)))
                       (:read (a64-ldr c 0 0 (- (* +word+ (1+ operand)) +instance-tag+)))
                       (:copy
                        ;; Copy the actual layout into an aligned stack
                        ;; slice before borrowing the heap for allocation.
                        (let ((bytes (* 16 (ceiling payload 2))) (copy (gensym)))
                          (a64-sp-adjust c (- bytes))
                          (when (plusp payload)
                            (a64-add-imm c 3 0 (- 8 +instance-tag+))
                            (a64-mov c 4 +a64-sp+)
                            (a64-load-constant c 2 payload)
                            (mark-label c copy)
                            (a64 c #xf8408465)            ; LDR X5,[X3],#8
                            (a64 c #xf8008485)            ; STR X5,[X4],#8
                            (a64 c #xf1000442)            ; SUBS X2,X2,#1
                            (a64-branch c :ne copy))
                          ;; instance(exec, layout, words, count)
                          (a64-mov c 1 9)
                          (a64-mov c 2 +a64-sp+)
                          (a64-load-constant c 3 payload)
                          (a64-mov c 0 +a64-exec+)
                          (a64-call-helper c +exec-instance+)
                          (a64-sp-adjust c bytes))
                        (a64-cbz c 0 transfer))
                       (:write
                        (if (eq payload :read-only)
                            (a64-branch c :al (guard-error (second inputs) nil nil))
                            (progn
                              (check-field (second inputs) payload
                                           (first (find payload variants :key #'second :test #'equal))
                                           operand)
                              (a64-buffer-call c +exec-store-slot+ operand inputs homes transfer)
                              (load-argument (second inputs))))))
                     (a64-branch c :al done)))))
        (case kind
          (:allocate
           (assert (= (length inputs) (length variants)))
           (loop for home in inputs for bounds in variants for index from 0
                 do (check-field home bounds operand index))
           (a64-buffer-call c +exec-instance+ operand inputs homes transfer)
           (when errors (a64-branch c :al done)))
          (:test
           (let ((miss (gensym)))
             (dispatch miss)
             (mark-label c miss)
             (a64-load-nil c 0)))
          (otherwise (dispatch (guard-error (first inputs) (caar variants) nil))))
        ;; The range guard can adjust X0. Reload the original tagged datum
        ;; from its home before calling the linked condition handler.
        (loop for (label home slot) in errors do
          (mark-label c label)
          (load-argument home)
          (a64-branch c :al (unary-failure-label c 0 slot failure)))
        (mark-label c done)))))

;;; Templates. X0 carries the operand and result unless a lambda list
;;; says otherwise.

(defun a64-control (c action index load-key)
  ;; control(exec, owner, action, index, key), owner = FP.
  (a64-mov c 1 +a64-fp+)
  (a64-load-constant c 2 action)
  (a64-load-constant c 3 index)
  (if load-key (funcall load-key) (a64-movz c 4 0))
  (a64-mov c 0 +a64-exec+)
  (a64-call-helper c +exec-control+))

(defun a64-special (c op index load-key transfer)
  (check-type index (unsigned-byte 32))
  (a64-control c (ecase op (:bind-special +ctrl-bind+) (:write-special +ctrl-write+)
                           (:read-special +ctrl-read+))
               index (unless (eq op :read-special) load-key))
  (a64-pending c transfer))

(defun a64-tag-test (c kind load-truth)
  ;; X0 holds the operand. Leave TRUTH or NIL in X0.
  (let ((hit (gensym)) (miss (gensym)) (done (gensym)))
    (flet ((if-nil (label)
             (a64-compare-nil c 0)
             (a64-branch c :eq label)))
      (ecase kind
        (:null (if-nil hit) (a64-branch c :al miss))
        (:list (a64-check-tag c +list-tag+ miss))
        (:cons (if-nil miss) (a64-check-tag c +list-tag+ miss))
        (:atom (if-nil hit)
               (a64-check-tag c +list-tag+ hit)
               (a64-branch c :al miss))
        (:character (a64-check-tag c +character-tag+ miss))
        (:function (a64-check-tag c +callable-tag+ miss))
        (:heap (a64-check-tag c +heap-tag+ miss))
        (:single-float (a64-cmp-w-imm c 0 +single-tag+)
                       (a64-branch c :ne miss))
        (:octet-vector (a64-check-octet-vector c miss))
        (:string (a64-unwrap-vector c) (a64-check-simple-string c miss))
        (:simple-string
         ;; Only a simple NIL vector has a zero adjustable flag.
         (let ((descriptor (gensym)))
           (a64-check-simple-string c descriptor)
           (a64-branch c :al hit)
           (mark-label c descriptor)
           (a64-check-tag c +instance-tag+ miss)
           (a64-layout c 0 +instance-tag+)
           (a64-cmp-w-imm c 9 +adjustable-vector-layout+)
           (a64-branch c :ne miss)
           (a64-ldr c 9 0 (- 24 +instance-tag+))
           (a64-cmp-imm c 9 0)
           (a64-branch c :ne miss)))
        ((:symbol :simple-vector :ratio :bignum :double-float :complex :bit-vector :simple-bit-vector
          :u16-vector :i16-vector :double-vector)
         (when (member kind '(:bit-vector :u16-vector :i16-vector :double-vector)) (a64-unwrap-vector c))
         (when (eq kind :symbol) (if-nil hit))
         (a64-check-tag c +heap-tag+ miss)
         (a64-layout c 0 +heap-tag+)
         (a64-cmp-w-imm c 9 (ecase kind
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
         (a64-branch c :ne miss))))
    (mark-label c hit)
    (funcall load-truth)
    (a64-branch c :al done)
    (mark-label c miss)
    (a64-load-nil c 0)
    (mark-label c done)))

(defun a64-fixnum-test (c low high load-truth)
  (let ((miss (gensym)) (done (gensym)))
    (a64-fixnum-guard c low high miss)
    (funcall load-truth)
    (a64-branch c :al done)
    (mark-label c miss)
    (a64-load-nil c 0)
    (mark-label c done)))

(defun a64-code-char (c failure)
  ;; X0 holds a tagged fixnum. Leave its character, or NIL for a
  ;; surrogate, in X0. X9 is scratch.
  (let ((scalar (gensym)) (done (gensym)))
    (a64-fixnum-guard c 0 #x10ffff failure)
    ;; All surrogate code points share the same high bits.
    (a64-lsr c 9 0 12)
    (a64-cmp-imm c 9 27)
    (a64-branch c :ne scalar)
    (a64-load-nil c 0)
    (a64-branch c :al done)
    (mark-label c scalar)
    (a64-lsl c 0 0 3)
    (a64-add-imm c 0 0 +character-tag+)
    (mark-label c done)))

(defun a64-char-code (c failure)
  (a64-check-tag c +character-tag+ failure)
  ;; Remove the low tag and leave the scalar shifted once.
  (a64-add-imm c 0 0 (- +character-tag+))
  (a64-lsr c 0 0 3))

(defun a64-prepare (c tail exhausted)
  ;; prepare(exec, tail) is zero once the packet can hold TAIL.
  (a64-load-constant c 1 tail)
  (a64-mov c 0 +a64-exec+)
  (a64-call-helper c +exec-prepare+)
  (a64-cbnz c 0 exhausted))

(defun a64-result-tail (c sources grow load-source)
  ;; GROW may call out while every operand is still rooted. Once the
  ;; first tail word is written there is no poll before the return or
  ;; capture.
  (when sources
    (let ((ready (gensym)) (tail (length sources)))
      (assert (< (+ 3 tail) +count-limit+))
      (a64-ldr c 9 +a64-exec+ +exec-capacity+)
      (a64-cmp-imm c 9 tail)
      (a64-branch c :hs ready)
      (funcall grow tail)
      (mark-label c ready)
      (a64-ldr c 9 +a64-exec+ +exec-scratch+)
      (loop for src in sources for offset from 0 by +word+
            do (funcall load-source 0 src)
               (a64-str c 0 9 offset)))))

(defun a64-overflow (c inputs load-source)
  ;; Overflow words go below SP in source order, so the callee reads
  ;; argument 6 at 16(FP). Padding sits above. Returns T if any.
  (let* ((tail (nthcdr 6 inputs))
         (reserve (* +word+ (+ (length tail) (if (oddp (length tail)) 1 0)))))
    (assert (<= (length inputs) +stack-argument-limit+))
    (when tail
      (a64-sp-adjust c (- reserve))
      (loop for src in tail for k from 0
            do (funcall load-source 0 src)
               (a64-str c 0 +a64-sp+ (* +word+ k)))
      t)))

(defun a64-resident-read (c)
  ;; X0 is a symbol literal. Preserve it and X6 for the mapped call on
  ;; every miss. The chain and cache are thread-local. Keyword adoption
  ;; and the global value are shared with other threads.
  (let ((miss (gensym)) (local (gensym)) (hit (gensym)))
    (a64-ldr c 9 +a64-exec+ +exec-chain+)
    (a64-ldr c 16 9 +chain-keyword-adoption+)
    (a64 c #xc8dffe10)                                   ; LDAR X16,[X16]
    (a64-cbnz c 16 miss)
    (a64-and-imm c 16 0 (* +alignment+ (1- +movable-read-slots+)))
    (a64-add c 9 9 16)
    (a64-ldr c 16 9 +chain-movable-reads+)
    (a64-cmp c 16 0)
    (a64-branch c :ne miss)
    (a64-ldr c 9 9 (+ +chain-movable-reads+ +word+))
    (a64-cmp-imm c 9 +reserved-tag+)
    (a64-branch c :ne local)
    (a64-add-imm c 16 0 (- +symbol-value-offset+ +heap-tag+))
    (a64 c #xc8dffe09)                                   ; LDAR X9,[X16]
    (mark-label c local)
    (a64-cmp-imm c 9 +marker-tag+)
    (a64-branch c :eq miss)
    (a64-mov c 0 9)
    (a64-branch c :al hit)
    (mark-label c miss)
    hit))

(defun a64-named-dispatch (c slot transfer frame &optional site)
  ;; A sampled call profiles the callable between its load and the call.
  (a64-root-load c 7 (if site +profile-slot+ 1) slot)
  (when site (a64-profile c +profile-call+ site))
  (a64-callable-dispatch c transfer frame))

(defun a64-callable-dispatch (c transfer frame)
  ;; X7 holds the callable, X6 the count and X0-X5 the arguments. The
  ;; return map is the instruction after BLR, the address the callee
  ;; saves at 8(FP).
  (a64-ldr c 9 7 (- +entry-offset+ +callable-tag+))
  (a64 c #xd63f0120)                                     ; BLR X9
  (push (pc c) (body-code-calls c))
  (when frame (a64-frame-to-sp c frame))
  (a64-cbnz c 8 transfer))

(defun a64-count (c n) (a64-load-constant c 6 n))

(defun a64-nth-value (c load-index invalid)
  ;; Guard before consuming the packet, so T2 can resume in T1.
  (let ((prefix (gensym)) (missing (gensym)) (done (gensym)))
    (funcall load-index 1)
    (a64-tst-imm c 1 1)
    (a64-branch c :ne invalid)
    (a64-cmp-imm c 1 0)
    (a64-branch c :lt invalid)
    (a64-restore c)
    (funcall load-index 1)
    (a64-lsr c 1 1 1)
    (a64-ldr c 16 0 0)
    (a64-cmp c 1 16)
    (a64-branch c :hs missing)                           ; index >= count
    (a64-cmp-imm c 1 3)
    (a64-lsl c 1 1 3)
    (a64-branch c :lo prefix)
    (a64-ldr c 9 +a64-exec+ +exec-scratch+)
    (a64-add-imm c 9 9 (- (* 3 +word+)))
    (a64-load-indexed c 3 0 9 1)
    (a64-branch c :al done)
    (mark-label c prefix)
    (a64-add-imm c 16 0 +word+)
    (a64-load-indexed c 3 0 16 1)
    (a64-branch c :al done)
    (mark-label c missing)
    (a64-load-nil c 0)
    (mark-label c done)))

(defun a64-pop-value (c item present store)
  ;; pop_value(exec) returns a 16-byte pair in X0 and X1.
  (a64-mov c 0 +a64-exec+)
  (a64-call-helper c +exec-pop-value+)
  (funcall store item 0)
  (funcall store present 1))

(defun a64-bind-values (c destinations store)
  ;; The restored tail is untraced until every home is filled.
  (a64-restore c)
  (a64-ldr c 6 0 0)
  (a64-ldr c 9 +a64-exec+ +exec-scratch+)
  (loop for dst in destinations for i from 0 for ready = (gensym)
        do (a64-load-nil c 1)
           (a64-cmp-imm c 6 (1+ i))
           (a64-branch c :lo ready)                      ; count <= i
           (if (< i 3)
               (a64-ldr c 1 0 (* +word+ (1+ i)))
               (a64-ldr c 1 9 (* +word+ (- i 3))))
           (mark-label c ready)
           (funcall store dst 1)))

;;; Failures forwarded to Lisp. A failed check calls the operation's
;;; Lisp function with the original operands, which signals the
;;; condition. No normal continuation can resume the operation, so the
;;; callee's values become this frame's results. Dynamic landing sites
;;; already require canonical frame homes.

(defun a64-failure-call (c slot count transfer)
  (a64-count c count)
  (a64-named-dispatch c slot transfer nil)
  (a64-epilogue c +status-normal+))

(defun a64-unary-failures (c transfer)
  ;; Each source register needs one cold move into the first argument.
  (loop for ((reg . slot) . label) in (body-code-unary-failures c) do
    (mark-label c label)
    (unless (= reg 0) (a64-mov c 0 reg))
    (a64-failure-call c slot 1 transfer)))

(defun a64-svref-failures (c transfer)
  ;; X0 holds the owner and X9 the tagged index. Supply a safe tagged
  ;; zero when the owner failed before the index was loaded.
  (loop for (slot owner index) in (body-code-svref-failures c) do
    (mark-label c owner)
    (a64-movz c 9 0)
    (mark-label c index)
    (a64-mov c 1 9)
    (a64-failure-call c slot 2 transfer)))

(defun a64-indexed-failures (c transfer load-home)
  ;; Displacement can overwrite X0 and X9. Recover the original tagged
  ;; operands only on failure and share dispatch for each link.
  (let ((targets nil))
    (loop for (label slot owner index value) in (body-code-indexed-failures c) do
      (mark-label c label)
      (funcall load-home 0 owner)
      (funcall load-home 1 index)
      (when value (funcall load-home 2 value))
      (let* ((count (if value 3 2))
             (key (cons slot count))
             (target (assoc key targets :test #'equal)))
        (if target
            (a64-branch c :al (cdr target))
            (let ((call (gensym)))
              (push (cons key call) targets)
              (mark-label c call)
              (a64-failure-call c slot count transfer)))))))

(defun a64-numeric-failures (c transfer load-home)
  ;; The helper can overwrite the argument registers. Reload the
  ;; original operands only on the failure edge.
  (loop for (label lhs rhs target) in (body-code-numeric-inputs c) do
    (mark-label c label)
    (funcall load-home 0 lhs)
    (when rhs (funcall load-home 1 rhs))
    (a64-branch c :al target))
  (loop for (slot label sentinel count) in (body-code-numeric-errors c) do
    (mark-label c label)
    ;; Overflow comes here directly. Consume only the numeric sentinel
    ;; from the host helper, never an allocation failure.
    (let ((invoke (gensym)))
      (a64-ldr c 16 +a64-exec+ +exec-pending+)
      (a64-cbz c 16 invoke)
      (a64-ldr c 17 +a64-exec+ sentinel)
      (a64-cmp c 16 17)
      (a64-branch c :ne transfer)
      (a64-str c +a64-zr+ +a64-exec+ +exec-pending+)
      (mark-label c invoke))
    (a64-failure-call c slot count transfer)))

(defun a64-combine-values (c groups slot transfer frame &optional site invoke)
  (check-type groups (unsigned-byte 32))
  (check-type slot (or null (unsigned-byte 32)))
  ;; combine(exec, groups, call) returns the spread prefix COUNT,
  ;; A0..A5, then the tail, or zero on transfer.
  (a64-load-constant c 1 groups)
  (a64-movz c 2 (if (or slot invoke) 1 0))
  (a64-mov c 0 +a64-exec+)
  (a64-call-helper c +exec-combine+)
  (a64-cbz c 0 transfer)
  (when (or slot invoke)
    ;; No poll until the callee owns the arguments.
    (let ((ready (gensym)) (stack (gensym)) (copy (gensym)))
      (a64-mov c 9 0)
      (a64-ldr c 6 9 0)
      (a64-cmp-imm c 6 7)
      (a64-branch c :lo ready)
      (a64-cmp-imm c 6 (1+ +stack-argument-limit+))
      (a64-branch c :lo stack)
      ;; Beyond the limit the callee receives the packed vector.
      (a64-sp-adjust c -16)
      (a64-ldr c 0 9 (* 7 +word+))
      (a64-str c 0 +a64-sp+ 0)
      (a64-branch c :al ready)
      (mark-label c stack)
      ;; Reserve COUNT-6 words rounded up to 16 bytes, then copy them
      ;; in order from the lowest address.
      (a64-add-imm c 2 6 -6)
      (a64-lsl c 1 2 3)
      (a64-add-imm c 1 1 15)
      (a64-and-imm c 1 1 :not-15)
      (a64 c #xcb2163ff)                                 ; SUB SP,SP,X1,UXTX
      (a64-add-imm c 3 9 (* 7 +word+))
      (a64-mov c 4 +a64-sp+)
      (mark-label c copy)
      (a64 c #xf8408465)                                 ; LDR X5,[X3],#8
      (a64 c #xf8008485)                                 ; STR X5,[X4],#8
      (a64 c #xf1000442)                                 ; SUBS X2,X2,#1
      (a64-branch c :ne copy)
      (mark-label c ready))
    (loop for reg in (list +arm64-args-0+ +arm64-args-1+ +arm64-args-2+
                           +arm64-args-3+ +arm64-args-4+ +arm64-args-5+)
          for offset from +word+ by +word+
          do (a64-ldr c reg 9 offset))
    (a64-ldr c 6 9 0)
    (if invoke (funcall invoke) (a64-named-dispatch c slot transfer frame site))
    (a64-capture c)))

;; The count is checked before the first load. Beyond the stack argument
;; limit the single incoming word is the tagged packed vector. Every
;; register argument is already in its home, so X0 is free.
(defun a64-incoming (c arity store)
  (let ((packed (> arity +stack-argument-limit+)))
    (when packed
      (a64-ldr c 9 +a64-fp+ +incoming+)
      (a64-add-imm c 9 9 (- (* 2 +word+) +heap-tag+)))
    (loop for i from 6 below arity do
      (if packed
          (a64-ldr c 0 9 (* +word+ (- i 6)))
          (a64-ldr c 0 +a64-fp+ (+ +incoming+ (* +word+ (- i 6)))))
      (funcall store i 0))))

(defun a64-spill-environment (c home store)
  ;; X7 still holds the callable. X0-X5 hold arguments, so stage in X9.
  (when home
    (a64-ldr c 9 7 (- +environment-offset+ +callable-tag+))
    (funcall store home 9)))

(defvar *a64-slot-writer* nil)

(defun a64-slot-deletion (c)
  ;; X13 is the fields payload, X14 the byte index. Record the
  ;; overwritten pointer in the owner's SATB log before the store.
  ;; A zero cursor disables logging. Saturation forces exact tracing.
  (let ((done (gensym)))
    (a64-ldr c 4 +a64-exec+ +exec-satb+)
    (a64-ldr c 5 4 0)
    (a64-cbz c 5 done)
    (a64-cmp-imm c 5 +satb-limit+)
    (a64-branch c :hs done)
    (a64-load-indexed c 3 9 13 14)
    (a64-tst-imm c 9 +fixnum-mask+)
    (a64-branch c :eq done)
    (a64-lsl c 16 5 3)
    (a64-store-indexed c 3 9 4 16)
    (a64-add-imm c 5 5 1)
    (a64-str c 5 4 0)
    (mark-label c done)))

(defun a64-slot-writer-entry (c plan)
  ;; The owner observed a generated two-argument primary. Validate its
  ;; immutable cache line again on every call. Preserve X0, X1, X6 and
  ;; X7 until success so a miss can enter the original generic body.
  (destructuring-bind (profile state index layout) plan
    (assert (member index '(0 1)))
    (let ((miss (gensym)))
      (labels ((field (i) (- (* +word+ (+ 2 i)) +heap-tag+))
               (equal-imm (reg n)
                 (a64-cmp-imm c reg n)
                 (a64-branch c :ne miss))
               (equal-field (reg owner offset)
                 (a64-ldr c 9 owner offset)
                 (a64-cmp c reg 9)
                 (a64-branch c :ne miss))
               (check-layout (reg tag id)
                 (a64-and-imm c 9 reg +tag-mask+)
                 (equal-imm 9 tag)
                 (a64-layout c reg tag)
                 (a64-cmp-w-imm c 9 id)
                 (a64-branch c :ne miss))
               (check-vector (reg size)
                 (check-layout reg +heap-tag+ +simple-vector-layout+)
                 (when size
                   (a64-ldr c 9 reg (- 8 +heap-tag+))
                   (equal-imm 9 (* 2 size))))
               (increment (reg i)
                 (a64-ldr c reg 10 (field i))
                 (a64-tst-imm c reg +fixnum-mask+)
                 (a64-branch c :ne miss)
                 (a64-adds c reg reg 16)
                 (a64-branch c :vs miss)))
        (equal-imm 6 2)
        (a64-tst-imm c 0 +fixnum-mask+)
        (a64-branch c :ne miss)
        (check-layout 1 +instance-tag+ layout)
        (a64-root-load c 10 10 profile)
        (check-vector 10 16)
        ;; Only generated writer lines have six fields.
        (a64-add-imm c 12 10 (field 15))
        (a64 c #xc8dffd8c) ; LDAR X12,[X12]
        (check-vector 12 6)
        (a64-ldr c 9 12 (field 4))
        (equal-imm 9 (* 2 index))
        (a64-root-load c 11 10 state)
        (a64-ldr c 4 11 (- +list-tag+))
        (equal-field 4 12 (field 0))
        (equal-field 4 10 (field 0))
        (a64-ldr c 4 11 (- 8 +list-tag+))
        (a64-ldr c 4 4 (- +list-tag+))
        (equal-field 4 12 (field 5))
        ;; The bootstrap checks the private instance and class layouts.
        (a64-ldr c 4 1 (- 8 +instance-tag+))
        (equal-field 4 12 (field 2))
        (a64-ldr c 9 4 (- (* 14 +word+) +instance-tag+))
        (a64-compare-nil c 9)
        (a64-branch c :ne miss)
        (a64-ldr c 13 1 (- 16 +instance-tag+))
        (check-vector 13 nil)
        (a64-ldr c 14 12 (field 3))
        (a64-tst-imm c 14 +fixnum-mask+)
        (a64-branch c :ne miss)
        (a64-ldr c 9 13 (- 8 +heap-tag+))
        (a64-cmp c 14 9)
        (a64-branch c :hs miss)
        (a64-add-imm c 13 13 (field 0))
        (a64-lsl c 14 14 2)
        ;; Neither counter changes until both increments have succeeded.
        (a64-movz c 16 2)
        (increment 2 1)
        (increment 3 (+ 7 index))
        (a64-str c 2 10 (field 1))
        (a64-str c 3 10 (field (+ 7 index)))
        (a64-slot-deletion c)
        (a64-store-indexed c 3 0 13 14)
        (a64-count c 1)
        (a64-epilogue c +status-normal+)
        (mark-label c miss)))))

(defun emit-ranged-entry-arm64 (c minimum maximum homes registers store failure rest-p transfer
                                &optional environment)
  ;; Keep the raw count at the frame bottom for the walker. The tagged
  ;; copy is an ordinary input and may die before the first poll.
  (assert (<= 0 minimum (if rest-p maximum (1- maximum))))
  (flet ((compare-count (count condition label)
           (a64-cmp-imm c 6 count)
           (a64-branch c condition label)))
    (compare-count minimum :lo failure)
    (compare-count (if rest-p (1- +count-limit+) maximum) :hi failure)
    (a64-str c 6 +a64-sp+ 0)
    (when *a64-slot-writer* (a64-slot-writer-entry c *a64-slot-writer*))
    (a64-spill-environment c environment store)
    ;; X0-X5 still hold arguments, so stage the count and zeros in X9.
    (a64-add c 9 6 6)
    (funcall store maximum 9)
    (loop for i from minimum below homes
          unless (or (= i maximum) (eql i environment)) do (funcall store i +a64-zr+))
    (let ((done (gensym)))
      (dotimes (i maximum)
        ;; An omitted register may hold arbitrary bits. No unprovided
        ;; argument, including a stack word, may be read as a Lisp value.
        (when (>= i minimum) (compare-count i :eq done))
        (cond ((< i 6) (funcall store i (elt registers i)))
              (t
               (when (= i 6)
                 (a64-add-imm c 9 +a64-fp+ +incoming+)
                 (when (or rest-p (> maximum +stack-argument-limit+))
                   (let ((ready (gensym)))
                     (compare-count +stack-argument-limit+ :ls ready)
                     (a64-ldr c 9 9 0)
                     (a64-add-imm c 9 9 (- (* 2 +word+) +heap-tag+))
                     (mark-label c ready))))
               (a64-ldr c 0 9 (* +word+ (- i 6)))
               (funcall store i 0))))
      (mark-label c done))
    (when rest-p
      ;; Spill the register prefix below the frame in source order.
      ;; save_rest(exec, prefix, incoming, count, maximum) reads only
      ;; supplied positions and cannot poll.
      (a64-sp-adjust c -48)
      (a64 c #xa90007e0)                                 ; STP X0,X1,[SP]
      (a64 c #xa9010fe2)                                 ; STP X2,X3,[SP,#16]
      (a64 c #xa90217e4)                                 ; STP X4,X5,[SP,#32]
      (a64-mov c 1 +a64-sp+)
      (a64-add-imm c 2 +a64-fp+ +incoming+)
      (a64-mov c 3 6)
      (a64-load-constant c 4 maximum)
      (a64-mov c 0 +a64-exec+)
      (a64-call-helper c +exec-save-rest+)
      (a64-sp-adjust c 48)
      (a64-cbnz c 0 transfer))))

(defvar *a64-named* nil)
(defvar *a64-pair* nil)
(defvar *a64-lender* nil)

(defvar *a64-buffers* nil)
(defvar *a64-writer* nil)

(defun a64-guard-binding (c slot expected miss)
  ;; The owner expands the five NOPs and both root loads into
  ;; full addresses and LDAR. Only the owner sees either address.
  (dotimes (i 5) (a64 c #xd503201f))
  (a64-root-load c 9 5 slot)
  (a64-root-load c 16 6 expected)
  (a64-cmp c 9 16)
  (a64-branch c :ne miss))

(defun a64-inline-buffer (c plan)
  (destructuring-bind (slot expected descriptor) plan
    (let ((miss (gensym)) (hit (gensym)))
      (a64-guard-binding c slot expected miss)
      (a64-buffer-character c descriptor miss)
      (a64-count c 1)
      (a64-branch c :al hit)
      (mark-label c miss)
      hit)))

(defun a64-inline-named (c slots steps)
  (let ((miss (gensym)) (hit (gensym)))
    (dolist (slot slots) (a64-guard-binding c slot 0 miss))
    (if (eq (first steps) :conditional-sub)
        (destructuring-bind (kind shift mask limit high) steps
          (declare (ignore kind))
          ;; LOW is zero, so a failed range guard preserves the argument.
          ;; Shift away the fixnum tag and restore it after truncation.
          (a64-fixnum-guard c 0 high miss)
          (a64-lsr c 9 0 (1+ shift))
          (a64-lsl c 9 9 1)
          (a64-load-tagged c 16 mask)
          (a64-and c 16 0 16)
          (a64-add c 9 9 16)
          (a64-load-tagged c 16 limit)
          (a64-subs c 16 9 16)
          (a64 c #x9a903120)) ; CSEL X0,X9,X16,LO
        (progn
          (a64-tst-imm c 0 1)
          (a64-branch c :ne miss)
          (a64-mov c 9 0)
          (loop for (op constant reverse) in steps do
            (a64-load-tagged c 16 constant)
            (cond ((eq op :add) (a64-adds c 9 9 16))
                  (reverse (a64-subs c 9 16 9))
                  (t (a64-subs c 9 9 16)))
            (a64-branch c :vs miss))
          (a64-mov c 0 9)))
    (a64-count c 1)
    (a64-branch c :al hit)
    (mark-label c miss)
    hit))

(defvar *a64-capture* nil)

(defun a64-inline-capture (c definition operation)
  ;; X7 is the actual callable. A pinned descriptor has no environment.
  ;; Leave X0 intact until success so ordinary INVOKE can retry the call.
  (let ((miss (gensym)) (hit (gensym)))
    (a64-and-imm c 9 7 15)
    (a64-cmp-imm c 9 +callable-tag+)
    (a64-branch c :ne miss)
    (a64-ldr-w c 9 7 (- 4 +callable-tag+))
    (a64-cmp-w-imm c 9 5)
    (a64-branch c :ne miss)
    (a64-ldr-w c 9 7 (- (+ +callable-version-offset+ 4) +callable-tag+))
    (a64-cmp-w-imm c 9 definition)
    (a64-branch c :ne miss)
    ;; Closures sharing this definition may have different mutable cells.
    (a64-ldr c 9 7 (- +environment-offset+ +callable-tag+))
    (dotimes (i 2)
      (a64-and-imm c 16 9 15)
      (a64-cmp-imm c 16 +list-tag+)
      (a64-branch c :ne miss)
      (a64-ldr c 9 9 (- +car-offset+ +list-tag+)))
    (if (eq operation :read)
        (a64-mov c 0 9)
        (progn
          (a64-orr c 16 0 9)
          (a64-tst-imm c 16 1)
          (a64-branch c :ne miss)
          (if (eq operation :rational-product)
              (progn
                (a64-asr c 9 9 1)
                (a64-checked-product c 9 miss))
              (progn
                (ecase operation
                  (:add (a64-adds c 16 9 0))
                  (:sub (a64-subs c 16 9 0))
                  (:argument-minus-capture (a64-subs c 16 0 9)))
                (a64-branch c :vs miss)
                (a64-mov c 0 16)))))
    (a64-count c 1)
    (a64-branch c :al hit)
    (mark-label c miss)
    hit))

(defvar *a64-primary* nil)
(defvar *a64-stack-rest-site* nil)

(defun a64-rest-cons (c car cdr load maximum done)
  ;; The raw argument count at SP is immutable. Choose one storage
  ;; class for the whole spine. The aligned pairs start above the count
  ;; and padding, in zero-initialized homes scanned by the collector.
  (let ((heap (gensym)) (ready (gensym)))
    (a64-ldr c 0 +a64-sp+ 0)
    (a64-cmp-imm c 0 (+ maximum +stack-rest-limit+))
    (a64-branch c :hi heap)
    (funcall load 1 cdr)
    (a64-add-imm c 0 1 +alignment+)
    (a64-compare-nil c 1)
    (a64-branch c :ne ready)
    (a64-add-imm c 0 +a64-sp+ (+ +alignment+ +list-tag+))
    (mark-label c ready)
    (a64-str c 1 0 (- +cdr-offset+ +list-tag+))
    (funcall load 1 car)
    (a64-str c 1 0 (- +car-offset+ +list-tag+))
    (a64-branch c :al done)
    (mark-label c heap)))

(defun a64-inline-primary (c definition operation)
  ;; The dispatcher has checked the class and live method list. X7
  ;; contains the selected callable. Keep X0-X6 intact on every miss.
  (let ((miss (gensym)) (hit (gensym)))
    (a64-and-imm c 9 7 15)
    (a64-cmp-imm c 9 +callable-tag+)
    (a64-branch c :ne miss)
    (a64-ldr-w c 9 7 (- (+ +callable-version-offset+ 4) +callable-tag+))
    (a64-cmp-w-imm c 9 definition)
    (a64-branch c :ne miss)
    (ecase (first operation)
      (:values
       ;; Stage projections before writing any result register. A
       ;; permutation or repeated argument still reads its input value.
       (let ((values (or (rest operation) '((:nil)))))
         (loop for value in values for reg in '(9 16 17) do
           (ecase (first value)
             (:argument (a64-mov c reg (second value)))
             (:constant (a64-load-tagged c reg (second value)))
             (:nil (a64-load-nil c reg))))
         (loop for value in values for reg in '(9 16 17) for dst from 0
               do (a64-mov c dst reg)))
       (a64-count c (length (rest operation))))
      ((:add :sub)
       (a64-tst-imm c 2 1)
       (a64-branch c :ne miss)
       (a64-load-tagged c 9 (second operation))
       (if (eq (first operation) :add) (a64-adds c 9 2 9) (a64-subs c 9 2 9))
       (a64-branch c :vs miss)
       (a64-mov c 0 9)
       (a64-count c 1)))
    (a64-branch c :al hit)
    (mark-label c miss)
    hit))

(defun emit-baseline-arm64 (definition revision arity homes operations
                            &optional minimum rest-p selected encoder layout shuffle leaves)
  "Return an installable AArch64 object for the T1 templates, or for
stack-assigned or register-assigned T2 through SELECTED and SHUFFLE."
  (declare (ignore layout))
  (check-type definition (integer 1 #xffffffff))
  (check-type revision (integer 1 #xffffffff))
  (assert (<= 0 arity +home-limit+))
  (assert (<= arity homes +home-limit+))
  ;; Keep the guarded callable in a mapped home above the aligned
  ;; fields at SP and SP+8. All three homes start out zeroed.
  (when *a64-lender*
    (assert (and shuffle (not minimum) (not rest-p)))
    (incf homes (+ 3 (mod (1+ homes) 2)))
    (assert (<= homes +home-limit+)))
  (when *a64-stack-rest-site*
    (assert (and rest-p minimum shuffle))
    (incf homes (+ (mod homes 2) (* 2 +stack-rest-limit+))))
  (let ((c (make-body-code :runtime-ok (not (or shuffle selected))))
        (frame (entry-frame-size homes minimum))
        (environment (environment-home operations arity))
        (bad-arity (gensym)) (transfer (gensym)) (bad-number (gensym))
        (bad-call (gensym)) (unbound-call (gensym)) (symbol-calls nil)
        (bad-list (gensym)) (exhausted (gensym)) (landings nil)
        (seen (make-hash-table)) (fast-headers nil) (previous-symbol nil)
        (args (vector +arm64-args-0+ +arm64-args-1+ +arm64-args-2+
                      +arm64-args-3+ +arm64-args-4+ +arm64-args-5+)))
    (labels ((load-home (reg index) (a64-home c t reg index homes))
             (store-home (index reg) (a64-home c nil reg index homes))
             (resume (id phase)
               (push (list id phase (pc c)) (body-code-resumes c)))
             (control (action &optional key landing (index 0) (literal 0))
               ;; Landing numbers never escape their owning body.
               (a64-control c action (if landing (length (push landing landings)) index)
                            (cond (key (lambda () (load-home 4 key)))
                                  ((plusp literal) (lambda () (a64-load-constant c 4 literal))))))
             (decision (condition target id)
               (if (eq t *profile-t1*)
                   (progn
                     ;; Encode false/true as nonzero histogram keys 1/2 in X8.
                     (a64-movz c 8 2)
                     (a64 c (logior #x54000040 (a64-cond condition))) ; B.cond over
                     (a64-movz c 8 1)
                     (a64-profile c +profile-branch+ id)
                     (a64-cmp-imm c 8 2)
                     (if (and *profile-trip-tests* (gethash id *profile-trip-tests*))
                         (let ((body (gensym)))
                           (a64-branch c :ne body)
                           (a64-profile c +profile-trips+ id)
                           (a64-branch c :al target)
                           (mark-label c body))
                         (a64-branch c :eq target)))
                   (a64-branch c condition target)))
             (control-status (condition)
               ;; Branch to the transfer exit on the helper's result.
               (if (eq condition :eq) (a64-cbz c 0 transfer) (a64-cbnz c 0 transfer)))
             (prepare (tail) (a64-prepare c tail exhausted))
             (invoke (target cleanup &optional site)
               ;; X7 is the callable register and X9 scratch, so X6 and
               ;; X0-X5 survive the guard and any symbol resolution.
               (let ((miss (gensym)) (entry (gensym)))
                 (load-home 7 target)
                 (a64-and-imm c 9 7 15)
                 (a64-cmp-imm c 9 +callable-tag+)
                 (a64-reference c +invoke-guard+ miss #x54000001) ; B.NE miss
                 (push (cons miss entry) symbol-calls)
                 (mark-label c entry)
                 (when site (a64-profile c +profile-invoke+ site))
                 (a64-callable-dispatch c transfer cleanup)))
             (result-tail (sources)
               (a64-result-tail c sources #'prepare #'load-home))
             (poll (disabled id)
               ;; poll(exec, fp, pc) with the exact return address. The
               ;; map covers the homes, which are the only roots here.
               (let ((return (gensym)) (start nil))
                 (a64-ldr c 16 +a64-exec+ +exec-poll+)
                 (a64-cbz c 16 disabled)
                 ;; Assigned T2 publishes register roots only on this slow
                 ;; edge. The stores use X0 and X17; reload the helper so
                 ;; its load directly precedes the arguments.
                 (setf start (pc c))
                 (when shuffle (funcall shuffle :save-poll id c #'load-home #'store-home))
                 (unless (= start (pc c)) (a64-ldr c 16 +a64-exec+ +exec-poll+))
                 (a64-mov c 0 +a64-exec+)
                 (a64-mov c 1 +a64-fp+)
                 (a64-reference c 3 return #x10000002)    ; ADR X2,return
                 (a64 c #xd63f0200)                       ; BLR X16
                 (mark-label c return)
                 (push (logior #x80000000 (pc c)) (body-code-calls c))
                 (a64-cbnz c 0 transfer)
                 ;; A slow allocation resumes before the bump. All tagged
                 ;; inputs are still in their collector-updated homes.
                 (resume id 2)
                 (when shuffle (funcall shuffle :after-poll id c #'load-home #'store-home)))))
      ;; Prologue: link the frame, then reserve the homes.
      (a64 c #xa9bf7bfd)                                 ; STP X29,X30,[SP,#-16]!
      (a64-mov c +a64-fp+ +a64-sp+)
      (a64-movz c 16 (floor frame 16))
      (a64 c (logior #xcb207000 (ash 16 16) (ash +a64-sp+ 5) +a64-sp+)) ; SUB SP,SP,X16,UXTX#4
      (if minimum
          (emit-ranged-entry-arm64 c minimum (1- arity) homes args #'store-home
                                   bad-arity rest-p transfer environment)
          (progn
            (if (< arity 4096)
                (a64-cmp-imm c 6 arity)
                (progn (a64-movz c 16 arity) (a64-cmp c 6 16)))
            (a64-branch c :ne bad-arity)
            (a64-spill-environment c environment #'store-home)
            (dotimes (i (min 6 arity)) (store-home i (aref args i)))
            (a64-incoming c arity #'store-home)
            (loop for i from arity below homes
                  unless (eql i environment) do (store-home i +a64-zr+))))
      (when *profile-t1*
        (a64-profile c +profile-entry+ 0)
        ;; X16 points at the entry counter and W17 holds its new heat.
        ;; Every 16K calls exchange a background job without a stack
        ;; walk. All arguments must already be in their canonical homes.
        ;; Sampled dispatchers have also saved the ranged count and rest arguments.
        (unless (or selected shuffle (and rest-p (not (sampled-dispatcher-p operations))))
          (let ((done (gensym)))
            (a64-tst-imm c 17 #x3fff)
            (a64-branch c :ne done)
            (a64-ldr c 17 +a64-exec+ +exec-checkpoint+)
            (a64-cbz c 17 done)
            (a64-mov c 0 +a64-exec+)
            (a64-add-imm c 1 16 1)                       ; tagged counter address
            (a64-load-constant c 2 definition)
            (a64 c #xd63f0220)                           ; BLR X17
            (mark-label c done))))
      (when *a64-lender*
        (destructuring-bind (slot fields actuals) *a64-lender*
          (let ((miss (gensym)))
            ;; Use the guarded callable itself. A concurrent redefinition
            ;; must never receive a stack address through a second lookup.
            (a64-guard-binding c slot 0 miss)
            (store-home (- homes 3) 9)
            (loop for home in fields for offset in '(0 8) do
              (if (eq home :nil) (a64-load-nil c 9) (load-home 9 home))
              (a64-str c 9 +a64-sp+ offset))
            (loop for arg in actuals for reg across args do
              (case arg
                (:pair (a64-add-imm c reg +a64-sp+ +list-tag+))
                (:nil (a64-load-nil c reg))
                (t (load-home reg arg))))
            (a64-count c (length actuals))
            (invoke (- homes 3) nil)
            (a64-epilogue c +status-normal+)
            (mark-label c miss))))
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
          (a64-branch c :al (third operands)))
        (resume id 0)
        (when shuffle (funcall shuffle :before id c #'load-home #'store-home))
        (case (cond (replacement :selected) ((and leaves (gethash id leaves)) :leaf) (t op))
          (:leaf
           (if (member op '(:add :sub))
               (funcall shuffle :numeric id c #'load-home #'store-home
                        (list op bad-number transfer (numeric-error-label c (fourth operands))))
               (funcall shuffle :leaf id c #'load-home #'store-home
                        (list op operands bad-list bad-arity bad-number))))
          (:octet-sum (a64-octet-sum c operands #'load-home #'store-home))
          ((:double-map :double-reduce)
           (assert (not shuffle))
           (a64-double-chunk c operands #'load-home #'store-home (eq op :double-map)))
          (:inline-keep (assert shuffle))
          (:inline-guard
           (assert (and shuffle (funcall shuffle :inline-guard id c #'load-home #'store-home))))
          (:selected
           ;; The assigned encoder emits the operation and any guards.
           (assert (and (not *profile-t1*) (member op '(:add :sub :rational-product :logand :aref :store :copy :constant :field-inline))))
           (funcall encoder replacement c #'load-home #'store-home))
          (:label
           (destructuring-bind (name) operands
             (mark-label c name)
             (when (and shuffle (member name landings))
               (funcall shuffle :landing id c #'load-home #'store-home))))
          (:jump
           (destructuring-bind (name) operands
             (when (and *profile-t1* (gethash name (body-code-labels c)))
               (a64-profile c +profile-backedge+ id)
               (let ((fast (cdr (assoc name fast-headers))))
                 (when fast
                   (a64-tst-imm c 17 #x3fff)
                   (a64-branch c :ne fast))))
             (a64-branch c :al name)))
          (:constant
           (destructuring-bind (dst number) operands
             (check-type number (signed-byte 63))
             (a64-load-tagged c 0 number)
             (store-home dst 0)))
          (:copy
           (destructuring-bind (dst src) operands
             (load-home 0 src)
             (store-home dst 0)))
          (:nil
           (destructuring-bind (dst) operands
             (a64-load-nil c 0)
             (store-home dst 0)))
          ((:symbol :string :literal)
           ;; Load from the window's pinned roots, then the home store.
           (destructuring-bind (dst index) operands
             (a64-root-load c 0 (ecase op (:symbol 2) (:string 9) (:literal 10)) index)
             (store-home dst 0)))
          ((:checkpoint :osr-header)
           ;; A probe can request an in-frame transition at a canonical
           ;; loop header or just after packet publication. No scratch
           ;; values or register-only roots may cross this call.
           (let ((phase (if (eq op :osr-header) :before (first operands)))
                 (done (gensym)) (return (gensym)))
             (when (eq op :osr-header)
               (mark-label c (first operands))
               (resume id 3))
             (a64-ldr c 16 +a64-exec+ +exec-checkpoint+)
             (a64-cbz c 16 done)
             (a64-mov c 0 +a64-exec+)
             (a64-mov c 1 +a64-fp+)
             (a64-reference c (ecase phase (:before 7) (:after-call 8)) return #x10000002) ; ADR X2
             (a64 c #xd63f0200)                           ; BLR X16
             (mark-label c return)
             (push (logior #x80000000 (pc c)) (body-code-calls c))
             ;; Zero stays, one transfers, anything else is a landing.
             (a64-cmp-imm c 0 1)
             (a64-branch c :eq transfer)
             (a64-branch c :lo done)
             (a64 c #xd61f0000)                           ; BR X0
             (mark-label c done)
             (when (eq op :osr-header)
               (check-type (second operands) (unsigned-byte 16))
               (a64-movz c 9 (second operands))           ; MOVZ X9,depth
               (when (third operands) (mark-label c (third operands))))))
          (:numeric-failure (a64-branch c :al bad-number))
          (:poll
           (let ((resume (gensym)))
             (poll resume id)
             (mark-label c resume)))
          (:fixnum-test
           (destructuring-bind (dst src truth low high) operands
             (load-home 0 src)
             (a64-fixnum-test c low high (lambda () (load-home 0 truth)))
             (store-home dst 0)))
          (:tag-test
           (destructuring-bind (dst src truth kind) operands
             (load-home 0 src)
             (a64-tag-test c kind (lambda () (load-home 0 truth)))
             (store-home dst 0)))
          (:branch-eq
           (destructuring-bind (a b target) operands
             (unless (and shuffle (funcall shuffle :compare id c #'load-home #'store-home))
               (load-home 0 a)
               (load-home 1 b)
               (a64-cmp c 0 1))
             (decision :eq target id)))
          (:branch-nil
           (destructuring-bind (src target) operands
             (load-home 0 src)
             (a64-compare-nil c 0)
             (decision :eq target id)))
          (:check-end
           (destructuring-bind (src) operands
             (load-home 0 src)
             (a64-compare-nil c 0)
             (a64-branch c :ne bad-arity)))
          ((:car :cdr :require-cons)
           (destructuring-bind (dst src &optional failure)
               (if (eq op :require-cons) (cons nil operands) operands)
             (load-home 0 src)
             (a64-check-tag c +list-tag+ (unary-failure-label c 0 failure bad-list))
             (cond ((eq op :require-cons)
                    (a64-compare-nil c 0)
                    (a64-branch c :eq bad-arity))
                   (t
                    (a64-ldr c 0 0 (- (if (eq op :car) +car-offset+ +cdr-offset+) +list-tag+))
                    (store-home dst 0)))))
          (:cons
           (destructuring-bind (dst car cdr) operands
             (when (eql id (first *a64-pair*))
               ;; The CONS inputs are already in mapped homes. On a
               ;; miss keep them there for the allocating path below.
               (let ((miss (gensym)) (results (third *a64-pair*)))
                 (a64-guard-binding c (second *a64-pair*) 0 miss)
                 (loop for src in results
                       for reg in (list +arm64-results-0+ +arm64-results-1+ +arm64-results-2+)
                       do (load-home reg src))
                 (a64-count c (length results))
                 (a64-epilogue c +status-normal+)
                 (mark-label c miss)))
             (let ((done (gensym)))
               (when (eql id *a64-stack-rest-site*)
                 (a64-rest-cons c car cdr #'load-home (1- arity) done))
               ;; Bump a 16-byte cons span. The cursor and limit are aligned.
               (let ((ready (gensym)))
                 (a64-ldr c 0 +a64-exec+ +exec-cons-next+)
                 (a64-ldr c 9 +a64-exec+ +exec-cons-end+)
                 (a64-cmp c 0 9)
                 (a64-branch c :ne ready)
                 (poll exhausted id)
                 ;; Reload the new semispace and all operands after collection.
                 (a64-ldr c 0 +a64-exec+ +exec-cons-next+)
                 (a64-ldr c 9 +a64-exec+ +exec-cons-end+)
                 (a64-cmp c 0 9)
                 (a64-branch c :eq exhausted)
                 (mark-label c ready))
               (load-home 1 car)
               (a64-str c 1 0 +car-offset+)
               (load-home 1 cdr)
               (a64-str c 1 0 +cdr-offset+)
               (a64-store-barrier c)
               (a64-add-imm c 9 0 +alignment+)
               (a64-str c 9 +a64-exec+ +exec-cons-next+)
               (a64-add-imm c 0 0 +list-tag+)
               (mark-label c done))
             (store-home dst 0)))
          ((:short-group :full-group)
           ;; The dominating signed test proved both tags and I < N.
           ;; Tagged N-I can span the entire unsigned word.
           (destructuring-bind (i n target) operands
             (unless (and shuffle (funcall shuffle :distance id c #'load-home #'store-home))
               (load-home 0 n)
               (load-home 1 i)
               (a64-sub c 0 0 1)
               (a64-cmp-imm c 0 8))
             (a64-branch c (if (eq op :short-group) :lo :hs) target)))
          (:branch-real-ge
           (destructuring-bind (a b done &optional slot) operands
             (load-home 1 a)
             (load-home 2 b)
             (a64-mov c 0 +a64-exec+)
             (a64-movz c 3 6)
             (a64-call-helper c +exec-arithmetic+)
             (a64-pending c (numeric-miss c transfer slot a b +exec-type-error+))
             (a64-cmp-imm c 0 0)
             (decision :ge done id)))
          ((:exit-ge :exit-lt)
           (destructuring-bind (a b done) operands
             (let ((limit nil))
               (unless (and shuffle
                            (funcall shuffle :compare id c #'load-home #'store-home bad-number))
                 (setf limit (gensym))
                 (load-home 0 a)
                 (load-home 1 b)
                 (a64-fixnum-pair c limit)
                 (a64-cmp c 0 1))
               (decision (if (eq op :exit-ge) :ge :lt) done id)
               (when limit
                 (let ((resume (gensym)))
                   (mark-label c resume)
                   (push (list limit op done resume bad-number bad-list)
                         (body-code-limit-stubs c)))))))
          ((:logand :logior :logxor)
           (destructuring-bind (dst a b &optional slot) operands
             (let ((slow (gensym)) (done (gensym)))
               (load-home 0 a)
               (load-home 1 b)
               (a64-fixnum-pair c slow)
               (ecase op
                 (:logand (a64-and c 0 0 1))
                 (:logior (a64-orr c 0 0 1))
                 (:logxor (a64-eor c 0 0 1)))
               (a64-branch c :al done)
               (mark-label c slow)
               (a64-integer-helper c (bit-operation-code op) (numeric-miss c transfer slot a b +exec-type-error+))
               (mark-label c done)
               (store-home dst 0))))
          (:character
           (destructuring-bind (dst code) operands
             (assert (and (<= 0 code #x10ffff) (not (<= #xd800 code #xdfff))))
             (a64-load-constant c 0 (logior (ash code 4) +character-tag+))
             (store-home dst 0)))
          (:char-code
           (destructuring-bind (dst value &optional failure) operands
             (load-home 0 value)
             (a64-char-code c (unary-failure-label c 0 failure bad-list))
             (store-home dst 0)))
          (:cons-ref
           ;; Only materialize a derived address inside the final load.
           ;; The byte offset is a tagged fixnum, either 0 or 8.
           (destructuring-bind (dst owner offset) operands
             (load-home 0 owner)
             (a64-check-tag c +list-tag+ bad-list)
             (load-home 9 offset)
             (a64-cmp-imm c 9 (* 2 +cdr-offset+))
             (a64-branch c :hi bad-list)
             (a64-tst-imm c 9 15)
             (a64-branch c :ne bad-list)
             (a64-lsr c 9 9 1)
             (a64-add-imm c 16 0 (- +list-tag+))
             (a64-load-indexed c 3 0 16 9)
             (store-home dst 0)))
          (:fixnum-add
           ;; Both tag failures and overflow branch before committing DST.
           (destructuring-bind (dst lhs rhs slow) operands
             (load-home 0 lhs)
             (load-home 1 rhs)
             (a64-tst-imm c 0 1)
             (a64-branch c :ne slow)
             (a64-tst-imm c 1 1)
             (a64-branch c :ne slow)
             (a64-adds c 0 0 1)
             (a64-branch c :vs slow)
             (store-home dst 0)))
          ((:single-add :single-mul)
           (unless (and shuffle (funcall shuffle :single id c #'load-home #'store-home bad-number))
             (destructuring-bind (dst lhs rhs) operands
               (let ((number (gensym)))
                 (load-home 0 lhs)
                 (load-home 1 rhs)
                 ;; The entire low word is the immediate single tag.
                 (a64-cmp-w-imm c 0 +single-tag+)
                 (a64-branch c :ne bad-number)
                 (a64-cmp-w-imm c 1 +single-tag+)
                 (a64-branch c :ne bad-number)
                 ;; The tagged word keeps the float bits in its high half.
                 (a64-lsr c 16 0 32)
                 (a64 c #x1e270200)                           ; FMOV S0,W16
                 (a64-lsr c 16 1 32)
                 (a64 c #x1e270201)                           ; FMOV S1,W16
                 (a64 c (if (eq op :single-add) #x1e212800 #x1e210800)) ; FADD/FMUL S0,S0,S1
                 (a64 c #x1e260010)                           ; FMOV W16,S0
                 (a64 c #x1e202000)                           ; FCMP S0,S0: V for NaN
                 (a64-branch c :vc number)
                 (a64-movz c 16 #x7fc0 1)                     ; canonical NaN
                 (mark-label c number)
                 (a64-lsl c 0 16 32)
                 (a64-movk c 0 +single-tag+ 0)
                 (store-home dst 0)))))
          ((:add :sub :rational-product)
           (destructuring-bind (dst lhs rhs &optional slot) operands
             (let ((slow (gensym)) (done (gensym)) (overflow (gensym))
                   (miss (numeric-miss c nil slot lhs rhs +exec-number-error+)))
               (load-home 0 lhs)
               (load-home 1 rhs)
               ;; A guarded T2 exit resumes here. The owner uses the
               ;; advancing T1 counter to identify which body to demote.
               (when (or (member *profile-t1* '(t :arithmetic))
                         (and (consp *profile-t1*) (member id *profile-t1*)))
                 (a64-profile c +profile-tags+ id))
               ;; Both tags clear in the low bit means two fixnums.
               (a64-fixnum-pair c slow)
               (if (eq op :rational-product)
                   (progn
                     ;; Remove one tag factor. The tagged product is
                     ;; representable when SMULH is the sign of MUL.
                     (a64-asr c 0 0 1)
                     (a64-checked-product c 1 overflow))
                   (progn
                     (if (eq op :add) (a64-adds c 0 0 1) (a64-subs c 0 0 1))
                     (a64-branch c :vs overflow)))
               (a64-branch c :al done)
               ;; X1 still holds RHS. Reload LHS, and the exact helper
               ;; returns the bignum result so execution resumes.
               (mark-label c overflow)
               (load-home 0 lhs)
               (mark-label c slow)
               ;; Noncollecting helper: arithmetic(exec, lhs, rhs, op).
               (a64-mov c 2 1)
               (a64-mov c 1 0)
               (a64-mov c 0 +a64-exec+)
               (a64-movz c 3 (ecase op (:add 0) (:sub 1) (:rational-product 5)))
               (a64-call-helper c +exec-arithmetic+)
               (a64-pending c (or miss transfer))
               (mark-label c done)
               (store-home dst 0))))
          (:try-ash
           (destructuring-bind (dst value count) operands
             (load-home 0 value)
             (load-home 9 count)
             (a64-try-ash c)
             (store-home dst 0)))
          (:ash-right
           (destructuring-bind (dst value count) operands
             (let ((slow (gensym)) (done (gensym)))
               (load-home 0 value)
               (load-home 1 count)
               ;; A bignum dividend, or a negative or oversized count,
               ;; takes the exact helper.
               (a64-fixnum-pair c slow)
               (a64-cmp-imm c 1 124)
               (a64-branch c :hi slow)
               ;; Shift the tagged dividend and clear the discarded bit.
               (a64-lsr c 1 1 1)
               (a64-asrv c 0 0 1)
               (a64-and-imm c 0 0 :not-1)
               (a64-branch c :al done)
               (mark-label c slow)
               (a64-integer-helper c 8 transfer)
               (mark-label c done)
               (store-home dst 0))))
          (:u16le
           (destructuring-bind (dst array index) operands
             (let ((miss (gensym)) (done (gensym)))
               (load-home 0 array)
               (a64-check-tag c +heap-tag+ miss)
               (a64-layout c 0 +heap-tag+)
               (a64-cmp-w-imm c 9 +octet-vector-layout+)
               (a64-branch c :ne miss)
               ;; Reject negative indices before advancing to the second
               ;; byte. Neither byte may come from allocation padding.
               (a64-check-array-index c (lambda () (load-home 9 index)) miss)
               (a64-add-imm c 9 9 2)
               (a64-ldr c 16 0 (- 8 +heap-tag+))
               (a64-cmp c 9 16)
               (a64-branch c :hs miss)
               (a64-lsr c 9 9 1)
               (a64-add-imm c 16 0 (- 15 +heap-tag+))
               (a64-load-indexed c 1 1 16 9)
               (a64-lsl c 0 1 1)
               (a64-branch c :al done)
               (mark-label c miss)
               (a64-load-nil c 0)
               (mark-label c done)
               (store-home dst 0))))
          (:function
           (destructuring-bind (dst slot) operands
             (a64-root-load c 0 +function-slot+ slot)
             (store-home dst 0)))
          ((:call :save-call :forward-call :invoke :save-invoke)
           (destructuring-bind (dst slot &rest inputs) operands
             (when (member op '(:save-call :save-invoke))
               (assert (null dst))
               (prepare 0))
             (check-type slot (unsigned-byte 32))
             (let ((tail (a64-overflow c inputs #'load-home)))
               (unless (and shuffle (funcall shuffle :prefix id c #'load-home #'store-home))
                 (loop for src in inputs for reg across args do (load-home reg src)))
               (a64-count c (length inputs))
               (let ((cleanup (and tail frame)))
                 (if (member op '(:invoke :save-invoke))
                     (let ((hit (cond ((and (eq op :save-invoke) (eql id (first *a64-primary*)))
                                       (load-home 7 slot)
                                       (a64-inline-primary c (second *a64-primary*) (third *a64-primary*)))
                                      ((and (eq op :invoke) (eql id (first *a64-capture*)))
                                       (load-home 7 slot)
                                       (a64-inline-capture c (second *a64-capture*) (third *a64-capture*))))))
                       (invoke slot cleanup (and (consp *profile-t1*) (member id *profile-t1*) id))
                       (when hit (mark-label c hit)))
                     (let ((hit (cond ((eql id (first *a64-named*))
                                       (a64-inline-named c (second *a64-named*) (third *a64-named*)))
                                      ((and *a64-writer* (eq op :call) (= (length inputs) 2)
                                            (funcall *a64-writer* c id slot)))
                                      ((assoc id *a64-buffers*)
                                       (a64-inline-buffer c (cdr (assoc id *a64-buffers*))))
                                      ((and (eq op :call) (eql slot *resident-read-slot*)
                                            (= (length inputs) 1) (eql (first inputs) previous-symbol))
                                       (a64-resident-read c)))))
                       (a64-named-dispatch c slot transfer cleanup
                                           (and (or (eq t *profile-t1*)
                                                    (and (consp *profile-t1*) (member id *profile-t1*)))
                                                id))
                       (when hit (mark-label c hit)))))
               (ecase op
                 (:forward-call (assert (null dst)) (a64-epilogue c +status-normal+))
                 ((:save-call :save-invoke) (a64-capture c))
                 ((:call :invoke)
                  (unless (and shuffle (funcall shuffle :result id c #'load-home #'store-home))
                    (store-home dst +arm64-results-0+)))))))
          ((:return :save-values :inline-publish)
           (when (eq op :inline-publish) (assert shuffle))
           (assert (< (length operands) +count-limit+))
           (when (eq op :save-values) (prepare 0))
           (unless operands (a64-load-nil c 0))
           (result-tail (cdddr operands))
           (unless (and shuffle (funcall shuffle :prefix id c #'load-home #'store-home))
             (loop for src in operands
                   for reg in (list +arm64-results-0+ +arm64-results-1+ +arm64-results-2+)
                   do (load-home reg src)))
           (a64-count c (length operands))
           (if (eq op :return)
               (a64-epilogue c +status-normal+)
               (a64-capture c)))
          (:return-saved
           (assert (null operands))
           (a64-saved-results c)
           (a64-epilogue c +status-normal+))
          (:peek-primary
           (a64-peek-primary c)
           (store-home (first operands) 0))
          (:take-primary
           (destructuring-bind (dst) operands
             (a64-restore c)
             (a64-ldr c 0 0 8)
             (store-home dst 0)))
          (:bind-values (a64-bind-values c operands #'store-home))
          ((:pack-arguments :extend-values)
           ;; pack(exec, groups) and extend_values(exec, cursor) return
           ;; zero when they leave a pending transfer.
           (destructuring-bind (dst arg) operands
             (if (eq op :pack-arguments)
                 (a64-load-constant c 1 arg)
                 (load-home 1 arg))
             (a64-mov c 0 +a64-exec+)
             (a64-call-helper c (if (eq op :pack-arguments) +exec-pack+ +exec-extend-values+))
             (a64-cbz c 0 transfer)
             (store-home dst 0)))
          (:nth-value
           (destructuring-bind (dst index) operands
             (a64-nth-value c (lambda (r) (load-home r index)) bad-list)
             (store-home dst 0)))
          (:invoke-packet
           (destructuring-bind (groups target) operands
             (a64-combine-values c groups nil transfer frame nil
                                 (lambda () (invoke target frame)))))
          (:combine-values
           (destructuring-bind (groups slot) operands
             (a64-combine-values c groups slot transfer frame (and (eq t *profile-t1*) id))))
          ((:bind-special :write-special :read-special)
           (destructuring-bind (home index) operands
             (a64-special c op index (lambda () (load-home 4 home)) transfer)
             (when (eq op :read-special) (store-home home 0))))
          (:bind-progv
           (control +ctrl-progv+ (first operands))
           (a64-pending c transfer))
          (:end-progv (control +ctrl-end-progv+))
          (:unbind-special (control +ctrl-unbind+))
          ((:push-block :push-tags)
           (destructuring-bind (dst &rest targets) operands
             (assert (and targets (or (eq op :push-tags) (null (cdr targets)))))
             (let ((base (1+ (length landings))))
               (dolist (target targets) (push target landings))
               (control +ctrl-target+ nil nil base (if (eq op :push-tags) (length targets) 0)))
             (control-status :eq)
             (store-home dst 0)))
          (:return-from
           (destructuring-bind (key) operands
             (control +ctrl-return+ key)
             (a64-branch c :al transfer)))
          (:go
           (destructuring-bind (key index) operands
             (check-type index (unsigned-byte 31))
             (control +ctrl-go+ key nil index)
             (a64-branch c :al transfer)))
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
             (a64-branch c :al transfer)))
          (:aref
           (destructuring-bind (dst array index &optional slot) operands
             (load-home 0 array)
             (when (or (eq t *profile-t1*)
                       (and (consp *profile-t1*) (member id *profile-t1*)))
               (a64-profile c +profile-layout+ id))
             (a64-vector-access c :aref (lambda () (load-home 9 index))
                                (indexed-miss c bad-list slot array index) :strings t
                                :transfer transfer)
             (store-home dst 0)))
          ((:char :schar)
           (destructuring-bind (dst owner index &optional slot) operands
             (let ((miss (indexed-miss c bad-list slot owner index)))
               (load-home 0 owner)
               (when (eq op :schar) (a64-check-simple-string c miss))
               (a64-string-ref c (lambda () (load-home 9 index)) miss))
             (store-home dst 0)))
          ((:array-size :svref)
           (destructuring-bind (dst owner &optional index slot) operands
             (load-home 0 owner)
             (a64-vector-access c op (lambda () (load-home 9 index)) bad-list
                                :svref-slot (and (eq op :svref) slot))
             (store-home dst 0)))
          ((:store :svstore :char-store :schar-store)
           (destructuring-bind (dst owner index value &optional slot) operands
             (when (and (eq op :store) (consp *profile-t1*) (member id *profile-t1*))
               (load-home 0 owner)
               (a64-profile c +profile-layout+ id))
             (a64-vector-call c op (list owner index value) homes
                              (indexed-miss c bad-list slot owner index value) transfer)
             (store-home dst 0)))
          (:vector-call
           (destructuring-bind (dst mode &rest inputs) operands
             ;; Dense T1 reports through its runtime stub. Assigned frames
             ;; pass the offending X0 to the linked sequence error handler.
             (a64-vector-call c (if (consp mode) (car mode) mode) inputs homes
                              (if (and (consp mode) (not (body-code-runtime-ok c)))
                                  (unary-failure-label c 0 (cdr mode) bad-list)
                                  bad-list)
                              transfer)
             (store-home dst 0)))
          (:structure
           (destructuring-bind (dst descriptor &rest inputs) operands
             (a64-structure c descriptor inputs homes bad-list transfer)
             (store-home dst 0)))
          ((:format :key-call :process-env :install-code :symbol-cell)
           (destructuring-bind (dst plan &rest inputs) operands
             (a64-buffer-call c (ecase op (:format +exec-format+) (:key-call +exec-key+)
                                  (:process-env +exec-process-env+)
                                  (:install-code +exec-install-code+)
                                  (:symbol-cell +exec-symbol-cell+))
                              plan inputs homes transfer)
             (store-home dst 0)))
          (:environment (assert (eql id (caar operations))))
          ((:real-compare :rational-divide :rational-numerator :rational-denominator)
           (destructuring-bind (dst lhs &optional rhs slot) operands
             ;; Unary forms carry the slot in RHS's position.
             (unless (member op '(:real-compare :rational-divide))
               (setf slot rhs rhs nil))
             ;; Noncollecting helper: arithmetic(exec, lhs, rhs, op).
             (load-home 1 lhs)
             (if (member op '(:real-compare :rational-divide))
                 (load-home 2 rhs)
                 (a64-movz c 2 0))
             (a64-mov c 0 +a64-exec+)
             (a64-movz c 3 (ecase op (:real-compare 6) (:rational-divide 2)
                             (:rational-numerator 3) (:rational-denominator 4)))
             (a64-call-helper c +exec-arithmetic+)
             (a64-pending c (numeric-miss c transfer slot lhs rhs
                                          (if (eq op :real-compare) +exec-type-error+
                                              +exec-number-error+)))
             (store-home dst 0)))
          ((:words-double :make-complex)
           (destructuring-bind (dst a b) operands
             (a64-buffer-call c +exec-instance+
                              (if (eq op :words-double) +double-layout+ +complex-layout+)
                              (list a b) homes transfer)
             (store-home dst 0)))
          ((:complex-real :complex-imag :double-low :double-high)
           (destructuring-bind (dst value) operands
             (load-home 0 value)
             (a64-check-tag c +heap-tag+ bad-list)
             (a64-layout c 0 +heap-tag+)
             (a64-cmp-w-imm c 9 (if (member op '(:complex-real :complex-imag))
                                    +complex-layout+ +double-layout+))
             (a64-branch c :ne bad-list)
             (ecase op
               (:complex-real (a64-ldr c 0 0 (- 8 +heap-tag+)))
               (:complex-imag (a64-ldr c 0 0 (- 16 +heap-tag+)))
               ;; The binary64 word is little-endian: low half first.
               ((:double-low :double-high)
                (a64-ldr-w c 0 0 (- (if (eq op :double-low) 8 12) +heap-tag+))
                (a64-lsl c 0 0 1)))
             (store-home dst 0)))
          ((:bits-single :single-bits)
           (destructuring-bind (dst value) operands
             (load-home 0 value)
             (a64-single-cast c op bad-list)
             (store-home dst 0)))
          (:code-char
           (destructuring-bind (dst value &optional failure) operands
             (load-home 0 value)
             (a64-code-char c (unary-failure-label c 0 failure bad-list))
             (store-home dst 0)))
          (:cell-store (a64-buffer-call c +exec-store-slot+ 0 operands homes transfer))
          (:closure
           (destructuring-bind (dst body env) operands
             (a64-buffer-call c +exec-instance+ +callable-layout+ (list body env) homes transfer)
             (store-home dst 0)))
          (:pop-value
           (destructuring-bind (item present) operands
             (a64-pop-value c item present #'store-home)))
          (t (error "The AArch64 T1 emitter does not support ~S yet" op)))
        (let ((maps (body-code-calls c)) (point (core-safepoint contract operands)))
          (unless (eq point (unless (eq maps prior-maps)
                              (assert (eq (rest maps) prior-maps))
                              (if (logbitp 31 (first maps)) :poll :call)))
            (error "Wrong safepoint map for ~S at ~D" op id))
          (when (after-call-p contract point) (resume id 1)))
        (setf previous-symbol (and (eq op :symbol) (first operands)))
        (when shuffle (funcall shuffle :after id c #'load-home #'store-home)))
      (assert (member (second (car (last operations)))
                      '(:return :return-saved :forward-call :numeric-failure)))
      (a64-numeric-failures c transfer #'load-home)
      (a64-unary-failures c transfer)
      (a64-svref-failures c transfer)
      (a64-indexed-failures c transfer #'load-home)
      ;; Resolve symbols only after argument evaluation and packing. X7
      ;; holds the designator and X9 its low tag. X6 and X0-X5 survive.
      (loop for (miss . entry) in symbol-calls do
        (mark-label c miss)
        (a64-compare-nil c 7)
        (a64-branch c :eq unbound-call)
        (a64-cmp-imm c 9 +heap-tag+)
        (a64-branch c :ne bad-call)
        (a64-layout c 7 +heap-tag+)
        (a64-cmp-w-imm c 9 +symbol-layout+)
        (a64-branch c :ne bad-call)
        (a64-ldr c 7 7 (- +symbol-link-offset+ +heap-tag+))
        (a64-cbz c 7 unbound-call)
        (a64-ldr c 7 7 0)
        (a64-cbz c 7 unbound-call)
        (a64-branch c :al entry))
      (when symbol-calls
        ;; Failed checks can still have outgoing arguments on the stack.
        (mark-label c unbound-call)
        (a64-frame-to-sp c frame)
        (a64-ldr c 0 +a64-exec+ +exec-undefined-function+)
        (a64-str c 0 +a64-exec+ +exec-pending+)
        (a64-branch c :al transfer)
        (mark-label c bad-call)
        (a64-frame-to-sp c frame)
        (a64-branch c :al bad-list))
      (a64-limit-stubs c)
      (loop for (kind . label) in (reverse (body-code-runtime-failures c)) do
        (mark-label c label)
        (a64-mov c 4 0)
        (a64-movz c 3 (* 2 kind))
        (a64-runtime-error c transfer)
        (a64-branch c :al transfer))
      (when (find bad-arity (body-code-fixups c) :key #'third)
        ;; KEY mode 4 signals PROGRAM-ERROR at the caller's return map.
        ;; The frame record at X29 already holds its FP and return PC.
        ;; Our homes can still be uninitialized, so bypass local unwind.
        (mark-label c bad-arity)
        (a64-mov c 0 +a64-exec+)
        (a64-movz c 1 4)
        (a64-mov c 2 +a64-fp+)
        (a64-movz c 3 2)
        (a64-call-helper c +exec-key+)
        (a64-epilogue c +status-transfer+))
      (loop for label in (list bad-number bad-list exhausted)
            for offset in (list +exec-number-error+ +exec-type-error+
                                +exec-storage-error+)
            when (find label (body-code-fixups c) :key #'third)
              do (mark-label c label)
                 (a64-ldr c 0 +a64-exec+ offset)
                 (a64-str c 0 +a64-exec+ +exec-pending+)
                 (a64-branch c :al transfer))
      (mark-label c transfer)
      ;; Only frames with dynamic obligations pay for dispatch, and only
      ;; on transfer. The unwinder has installed the target's dynamic
      ;; state and packet before it returns a landing number.
      (when (or landings (find :bind-special operations :key #'second)
                (find :bind-progv operations :key #'second))
        (a64-pending-conversion c transfer)
        (control +ctrl-unwind+)
        (loop for target in (reverse landings) for i from 1
              do (a64-cmp-imm c 0 i)
                 (a64-branch c :eq target)))
      (a64-epilogue c +status-transfer+)
      (when shuffle (funcall shuffle :stubs nil c #'load-home #'store-home))
      (a64-profile-stubs c)
      (finish-object c definition revision frame homes arity minimum rest-p))))

(setf *object-target* +linux-arm64+
      *target-feature* :arm64
      ;; The EGC1 graph target. :ARM64 remains the A64-unit backend.
      *machine-target* :aarch64
      *baseline-emitter* #'emit-baseline-arm64)
