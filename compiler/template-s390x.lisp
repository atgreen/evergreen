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
  (let ((bytes (body-code-bytes code)))
    (loop for i from (1- width) downto 0
          do (vector-push-extend (ldb (byte 8 (* 8 i)) value) bytes))))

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

(defun s390-epilogue (c status)
  (s390-lghi c 9 status)
  (s390-lgr c +s390-sp+ +s390-fp+)
  (s390-lg c +s390-link+ 8 +s390-sp+)
  (s390-lg c +s390-fp+ 0 +s390-sp+)
  (s390-aghi c +s390-sp+ 16)
  (s390-rr c #x07 15 +s390-link+))                     ; BR R14

(defun emit-baseline-s390x (definition revision arity homes operations
                            &optional minimum rest-p selected encoder layout shuffle)
  "Return an installable s390x object for the supported T1 subset."
  (declare (ignore encoder layout))
  (check-type definition (integer 1 #xffffffff))
  (check-type revision (integer 1 #xffffffff))
  (assert (<= 0 arity +home-limit+))
  (assert (<= arity homes +home-limit+))
  (when (or minimum rest-p selected shuffle *profile-t1*)
    (error "The s390x T1 emitter does not support optional arguments, profiles or T2 yet"))
  (when (> arity +stack-argument-limit+)
    (error "The s390x T1 emitter does not support packed arguments yet"))
  (let ((c (make-body-code))
        (frame (entry-frame-size homes minimum))
        (bad-arity (gensym)) (transfer (gensym)) (bad-number (gensym))
        (seen (make-hash-table))
        (args (vector +s390x-args-0+ +s390x-args-1+ +s390x-args-2+
                      +s390x-args-3+ +s390x-args-4+ +s390x-args-5+)))
    (labels ((home (index)
               (assert (< -1 index homes))
               (- (* +word+ (1+ index))))
             (load-home (reg index) (s390-lg c reg (home index) +s390-fp+))
             (store-home (index reg) (s390-stg c reg (home index) +s390-fp+))
             (resume (id phase)
               (push (list id phase (pc c)) (body-code-resumes c))))
      ;; Prologue: link the frame, then reserve the homes.
      (s390-aghi c +s390-sp+ -16)
      (s390-stg c +s390-fp+ 0 +s390-sp+)
      (s390-stg c +s390-link+ 8 +s390-sp+)
      (s390-lgr c +s390-fp+ +s390-sp+)
      (s390-ril c #xc28 +s390-sp+ (- frame))            ; AGFI
      (if (< arity #x8000)
          (s390-ri c #xa7f 0 arity)                     ; CGHI R0
          (s390-ril c #xc2c 0 arity))                   ; CGFI R0
      (s390-branch c 7 bad-arity)
      (dotimes (i (min 6 arity)) (store-home i (aref args i)))
      (loop for i from 6 below arity do
        (s390-lg c 2 (+ +incoming+ (* +word+ (- i 6))) +s390-fp+)
        (store-home i 2))
      (when (< arity homes)
        (s390-lghi c 2 0)
        (loop for i from arity below homes do (store-home i 2)))
      (loop for (id op . operands) in operations
            for contract = (core-contract op)
            for prior-maps = (body-code-calls c) do
        (check-type id (unsigned-byte 32))
        (assert (not (gethash id seen)))
        (setf (gethash id seen) t)
        (resume id 0)
        (case op
          (:label (mark-label c (first operands)))
          (:jump (s390-branch c 15 (first operands)))
          (:constant
           (destructuring-bind (dst number) operands
             (check-type number (signed-byte 63))
             (s390-load-constant c 2 (ldb (byte 64 0) (ash number 1)))
             (store-home dst 2)))
          (:copy
           (destructuring-bind (dst src) operands
             (load-home 2 src)
             (store-home dst 2)))
          (:numeric-failure (s390-branch c 15 bad-number))
          ((:add :sub)
           (destructuring-bind (dst lhs rhs) operands
             (let ((slow (gensym)) (done (gensym)))
               (load-home 2 lhs)
               (load-home 3 rhs)
               ;; Both tags clear in the low bit means two fixnums.
               (s390-lgr c 8 2)
               (s390-rre c #xb981 8 3)                  ; OGR
               (s390-ri c #xa71 8 +fixnum-mask+)        ; TMLL
               (s390-branch c 7 slow)
               (s390-rre c (if (eq op :add) #xb908 #xb909) 2 3) ; AGR/SGR
               (s390-branch c 1 bad-number)             ; overflow
               (s390-branch c 15 done)
               (mark-label c slow)
               ;; Noncollecting helper: arithmetic(exec, lhs, rhs, op).
               (s390-lgr c 4 3)
               (s390-lgr c 3 2)
               (s390-lgr c 2 13)
               (s390-lghi c 5 (if (eq op :sub) 1 0))
               (s390-call-helper c +exec-arithmetic+)
               (s390-sil c #xe558 +exec-pending+ 13 0)  ; CGHSI
               (s390-branch c 7 transfer)
               (mark-label c done)
               (store-home dst 2))))
          (:return
           (assert (<= (length operands) 3))
           (if operands
               (loop for src in operands
                     for reg in (list +s390x-results-0+ +s390x-results-1+ +s390x-results-2+)
                     do (load-home reg src))
               (s390-lg c 2 +exec-nil+ 13))
           (s390-lghi c 0 (length operands))
           (s390-epilogue c +status-normal+))
          (t (error "The s390x T1 emitter does not support ~S yet" op)))
        (let ((maps (body-code-calls c)) (point (core-safepoint contract operands)))
          (unless (eq point (unless (eq maps prior-maps) :call))
            (error "Wrong safepoint map for ~S at ~D" op id))))
      (assert (member (second (car (last operations))) '(:return :numeric-failure)))
      (loop for label in (list bad-number bad-arity)
            for offset in (list +exec-number-error+ +exec-arity-error+)
            when (find label (body-code-fixups c) :key #'third)
              do (mark-label c label)
                 (s390-lg c 2 offset 13)
                 (s390-stg c 2 +exec-pending+ 13)
                 (unless (eq label bad-arity) (s390-branch c 15 transfer)))
      (mark-label c transfer)
      (s390-epilogue c +status-transfer+)
      (finish-object c definition revision frame homes arity minimum rest-p))))

(setf *object-target* +linux-s390x+
      *target-feature* :s390x
      *baseline-emitter* #'emit-baseline-s390x)
