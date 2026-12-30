;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; T1 template steps shared by the AArch64 and ppc64le emitters. Load
;;; after template.lisp and before template-arm64.lisp or
;;; template-ppc64le.lisp.
;;;
;;; A step is written once over register roles and primitive emitters.
;;; Each port file fills a RISC-PORT and stores it in *RISC*. An image
;;; loads one port's templates, as it has one EMIT-BASELINE, so *RISC*
;;; names that port. A primitive emits exactly the instructions the
;;; port's own step used to emit, so the shared step writes the same
;;; bytes.
(in-package #:egcl.abi)

;;; Register roles, named for their use in a template step:
;;;   OBJ   the object, operand and result (X0, r3)
;;;   IDX   the tagged index and the layout scratch (X9, r12)
;;;   ARG   a second value (X1, r4)
;;;   AUX   the argument count, scratch inside a step (X6, r9)
;;;   TMP   private to one step (X16, r14)
;;;   EXEC  the execution (X28, r30)
;;;
;;; Primitive emitters. Each takes the code buffer first. Conditions
;;; are the A64 names: :EQ :NE :LO :LS :HI :HS for unsigned compares,
;;; :LT :LE :GT :GE for signed ones, and :AL. A port whose compares fix
;;; their signedness, such as ppc64le, gets the signedness from the
;;; primitive that sets the flags.
;;;   LD (rt base disp)          load a word
;;;   LAYOUT (reg tag into)      the 32-bit layout of the header at REG-TAG
;;;   MOV (rd rs)
;;;   ADD, SUB, OR (rd ra rb)    RD = RA op RB
;;;   ADD-IMM (rd ra imm)        RD = RA + IMM, IMM a 16-bit signed value
;;;                              or a multiple of 65536 that fits 32 bits
;;;   AND-IMM (rd rs mask)       RD = RS & MASK, for the masks steps use
;;;   LSL, LSR (rd rs n)         shift by a constant
;;;   LSR-REG (rd rs rb)         shift right by a register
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
(defstruct risc-port
  obj idx arg aux tmp exec
  ld layout mov add sub or add-imm and-imm lsl lsr lsr-reg insert-low
  cmp cmp-signed cmp-imm cmpl-imm cmp-w-imm test-bits branch cbz cbnz
  load-tagged-difference load-indexed load-nil compare-nil)

(defvar *risc* nil "The RISC-PORT of the loaded T1 templates.")

(defmacro with-risc-registers (&body body)
  `(let ((obj (risc-port-obj *risc*)) (idx (risc-port-idx *risc*))
         (arg (risc-port-arg *risc*)) (aux (risc-port-aux *risc*))
         (tmp (risc-port-tmp *risc*)) (exec (risc-port-exec *risc*)))
     (declare (ignorable obj idx arg aux tmp exec))
     ,@body))

(defun r-ld (c rt base disp) (funcall (risc-port-ld *risc*) c rt base disp))
(defun r-layout (c reg tag &optional (into (risc-port-idx *risc*)))
  (funcall (risc-port-layout *risc*) c reg tag into))
(defun r-mov (c rd rs) (funcall (risc-port-mov *risc*) c rd rs))
(defun r-add (c rd ra rb) (funcall (risc-port-add *risc*) c rd ra rb))
(defun r-sub (c rd ra rb) (funcall (risc-port-sub *risc*) c rd ra rb))
(defun r-or (c rd ra rb) (funcall (risc-port-or *risc*) c rd ra rb))
(defun r-add-imm (c rd ra imm) (funcall (risc-port-add-imm *risc*) c rd ra imm))
(defun r-and-imm (c rd rs mask) (funcall (risc-port-and-imm *risc*) c rd rs mask))
(defun r-lsl (c rd rs n) (funcall (risc-port-lsl *risc*) c rd rs n))
(defun r-lsr (c rd rs n) (funcall (risc-port-lsr *risc*) c rd rs n))
(defun r-lsr-reg (c rd rs rb) (funcall (risc-port-lsr-reg *risc*) c rd rs rb))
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
(defun r-load-nil (c reg) (funcall (risc-port-load-nil *risc*) c reg))
(defun r-compare-nil (c reg) (funcall (risc-port-compare-nil *risc*) c reg))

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
    (r-add-imm c idx idx (- +string-layout+))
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
      (r-add-imm c obj obj +character-tag+)
      (mark-label c done))))

(defun risc-char-code (c failure)
  (with-risc-registers
    (risc-check-tag c +character-tag+ failure)
    ;; Remove the low tag and leave the scalar shifted once.
    (r-add-imm c obj obj (- +character-tag+))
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
      (r-ld c tmp obj (- 32 +instance-tag+))
      (r-cmp c idx tmp)
      (r-branch c :hs failure)
      ;; NIL is odd. Only displaced descriptors hold a fixnum offset.
      (r-ld c tmp obj (- 40 +instance-tag+))
      (r-test-bits c tmp 1)
      (r-branch c :ne owned)
      (r-add c idx idx tmp)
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
    (r-ld c tmp obj (- 8 +heap-tag+))
    (r-cmp c idx tmp)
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
           (r-add-imm c obj obj +character-tag+)))))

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
                              (r-ld c idx obj (- 24 +instance-tag+))
                              (r-cmp-imm c idx 0)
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
