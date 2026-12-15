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
;;; instruction word whose immediate field is zero: a B, BL, B.cond,
;;; CBZ or CBNZ for a local label, or an ADRP followed by the LDR or
;;; ADD that completes the window address.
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
  (unless (typep value `(signed-byte ,width)) (error "A64 immediate ~D does not fit ~D bits" value width))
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

(defun a64-add-imm (c rd rn imm)
  ;; ADD or SUB with a 12-bit immediate, optionally shifted by 12.
  (let* ((sub (minusp imm)) (n (abs imm))
         (op (if sub #xd1000000 #x91000000)))
    (cond ((< n 4096) (a64 c (logior op (ash n 10) (ash rn 5) rd)))
          ((and (zerop (logand n 4095)) (< n (ash 1 24)))
           (a64 c (logior op #x400000 (ash (ash n -12) 10) (ash rn 5) rd)))
          (t (error "A64 add immediate ~D out of range" imm)))))

(defun a64-cmp-imm (c rn imm)
  ;; SUBS XZR,Xn,#imm or ADDS XZR,Xn,#-imm.
  (assert (< (abs imm) 4096))
  (a64 c (logior (if (minusp imm) #xb100001f #xf100001f) (ash (abs imm) 10) (ash rn 5))))

(defun a64-cmp (c rn rm) (a64 c (logior #xeb00001f (ash rm 16) (ash rn 5))))
(defun a64-orr (c rd rn rm) (a64 c (logior #xaa000000 (ash rm 16) (ash rn 5) rd)))
(defun a64-and (c rd rn rm) (a64 c (logior #x8a000000 (ash rm 16) (ash rn 5) rd)))
(defun a64-adds (c rd rn rm) (a64 c (logior #xab000000 (ash rm 16) (ash rn 5) rd)))
(defun a64-subs (c rd rn rm) (a64 c (logior #xeb000000 (ash rm 16) (ash rn 5) rd)))
(defun a64-tst-bit0 (c rn) (a64 c (logior #xf240001f (ash rn 5))))  ; TST Xn,#1

;;; Memory. Offsets are bytes.

(defun a64-ldr (c rt rn offset)
  (cond ((and (>= offset 0) (zerop (mod offset 8)) (< offset 32768))
         (a64 c (logior #xf9400000 (ash (floor offset 8) 10) (ash rn 5) rt)))
        ((<= -256 offset 255)
         (a64 c (logior #xf8400000 (a64-imm offset 9 12) (ash rn 5) rt)))
        (t (error "A64 load offset ~D out of range" offset))))

(defun a64-str (c rt rn offset)
  (cond ((and (>= offset 0) (zerop (mod offset 8)) (< offset 32768))
         (a64 c (logior #xf9000000 (ash (floor offset 8) 10) (ash rn 5) rt)))
        ((<= -256 offset 255)
         (a64 c (logior #xf8000000 (a64-imm offset 9 12) (ash rn 5) rt)))
        (t (error "A64 store offset ~D out of range" offset))))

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

(defun a64-call-helper (c offset)
  ;; LDR X16,[X28,#offset]; BLR X16. SP stays 16-byte aligned.
  (a64-ldr c 16 +a64-exec+ offset)
  (a64 c #xd63f0200))

(defun a64-epilogue (c status)
  (a64-movz c 8 status)
  (a64-mov c +a64-sp+ +a64-fp+)
  (a64 c #xa8c17bfd)                                     ; LDP X29,X30,[SP],#16
  (a64 c #xd65f03c0))                                    ; RET

(defun emit-baseline-arm64 (definition revision arity homes operations
                            &optional minimum rest-p selected encoder layout shuffle leaves)
  "Return an installable AArch64 object for the supported T1 subset."
  (declare (ignore encoder layout))
  (check-type definition (integer 1 #xffffffff))
  (check-type revision (integer 1 #xffffffff))
  (assert (<= 0 arity +home-limit+))
  (assert (<= arity homes +home-limit+))
  (when (or minimum rest-p selected shuffle leaves *profile-t1*)
    (error "The AArch64 T1 emitter does not support optional arguments, profiles or T2 yet"))
  (when (> arity +stack-argument-limit+)
    (error "The AArch64 T1 emitter does not support packed arguments yet"))
  (let ((c (make-body-code))
        (frame (entry-frame-size homes minimum))
        (bad-arity (gensym)) (transfer (gensym)) (bad-number (gensym))
        (seen (make-hash-table))
        (args (vector +arm64-args-0+ +arm64-args-1+ +arm64-args-2+
                      +arm64-args-3+ +arm64-args-4+ +arm64-args-5+)))
    (labels ((load-home (reg index) (a64-home c t reg index homes))
             (store-home (index reg) (a64-home c nil reg index homes))
             (resume (id phase)
               (push (list id phase (pc c)) (body-code-resumes c))))
      ;; Prologue: link the frame, then reserve the homes.
      (a64 c #xa9bf7bfd)                                 ; STP X29,X30,[SP,#-16]!
      (a64-mov c +a64-fp+ +a64-sp+)
      (a64-movz c 16 (floor frame 16))
      (a64 c (logior #xcb207000 (ash 16 16) (ash +a64-sp+ 5) +a64-sp+)) ; SUB SP,SP,X16,UXTX#4
      (if (< arity 4096)
          (a64-cmp-imm c 6 arity)
          (progn (a64-movz c 16 arity) (a64-cmp c 6 16)))
      (a64-branch c :ne bad-arity)
      (dotimes (i (min 6 arity)) (store-home i (aref args i)))
      (loop for i from 6 below arity do
        (a64-ldr c 0 +a64-fp+ (+ +incoming+ (* +word+ (- i 6))))
        (store-home i 0))
      (loop for i from arity below homes do (store-home i +a64-zr+))
      (loop for (id op . operands) in operations
            for contract = (core-contract op)
            for prior-maps = (body-code-calls c) do
        (check-type id (unsigned-byte 32))
        (assert (not (gethash id seen)))
        (setf (gethash id seen) t)
        (resume id 0)
        (case op
          (:label (mark-label c (first operands)))
          (:jump (a64-branch c :al (first operands)))
          (:constant
           (destructuring-bind (dst number) operands
             (check-type number (signed-byte 63))
             (a64-load-tagged c 0 number)
             (store-home dst 0)))
          (:copy
           (destructuring-bind (dst src) operands
             (load-home 0 src)
             (store-home dst 0)))
          (:numeric-failure (a64-branch c :al bad-number))
          ((:add :sub)
           (destructuring-bind (dst lhs rhs) operands
             (let ((slow (gensym)) (done (gensym)))
               (load-home 0 lhs)
               (load-home 1 rhs)
               ;; Both tags clear in the low bit means two fixnums.
               (a64-orr c 9 0 1)
               (a64-tst-bit0 c 9)
               (a64-branch c :ne slow)
               (if (eq op :add) (a64-adds c 0 0 1) (a64-subs c 0 0 1))
               (a64-branch c :vs bad-number)
               (a64-branch c :al done)
               (mark-label c slow)
               ;; Noncollecting helper: arithmetic(exec, lhs, rhs, op).
               (a64-mov c 2 1)
               (a64-mov c 1 0)
               (a64-mov c 0 +a64-exec+)
               (a64-movz c 3 (if (eq op :sub) 1 0))
               (a64-call-helper c +exec-arithmetic+)
               (a64-ldr c 16 +a64-exec+ +exec-pending+)
               (a64-cbnz c 16 transfer)
               (mark-label c done)
               (store-home dst 0))))
          (:return
           (assert (<= (length operands) 3))
           (if operands
               (loop for src in operands
                     for reg in (list +arm64-results-0+ +arm64-results-1+ +arm64-results-2+)
                     do (load-home reg src))
               (a64-ldr c 0 +a64-exec+ +exec-nil+))
           (a64-movz c 6 (length operands))
           (a64-epilogue c +status-normal+))
          (t (error "The AArch64 T1 emitter does not support ~S yet" op)))
        (let ((maps (body-code-calls c)) (point (core-safepoint contract operands)))
          (unless (eq point (unless (eq maps prior-maps) :call))
            (error "Wrong safepoint map for ~S at ~D" op id))))
      (assert (member (second (car (last operations))) '(:return :numeric-failure)))
      (loop for label in (list bad-number bad-arity)
            for offset in (list +exec-number-error+ +exec-arity-error+)
            when (find label (body-code-fixups c) :key #'third)
              do (mark-label c label)
                 (a64-ldr c 0 +a64-exec+ offset)
                 (a64-str c 0 +a64-exec+ +exec-pending+)
                 (unless (eq label bad-arity) (a64-branch c :al transfer)))
      (mark-label c transfer)
      (a64-epilogue c +status-transfer+)
      (finish-object c definition revision frame homes arity minimum rest-p))))

(setf *object-target* +linux-arm64+
      *target-feature* :arm64
      *machine-target* :arm64
      *baseline-emitter* #'emit-baseline-arm64)
