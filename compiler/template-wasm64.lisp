;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; T1 templates for WebAssembly. Load after template.lisp and wasm.lisp.
;;; runtime/src/code/wasm.rs describes the calling convention.
;;;
;;; Every tagged value lives in a frame home, as on the other ports, and
;;; $VAL carries a template's operand and result. An object's text is one
;;; function body. Return PCs, polls and resume points are offsets in it.
(in-package #:egcl.abi)

;;; Function types that runtime/src/code/wasm.rs puts in every module.
;;; I is a word, i a 32-bit integer.
(defconstant +wasm-entry+ 0)            ; (I I I I I I I I I) -> I
(defconstant +wasm-1+ 1)                ; (I) -> I
(defconstant +wasm-2+ 2)
(defconstant +wasm-3+ 3)
(defconstant +wasm-4+ 4)
(defconstant +wasm-5+ 5)
(defconstant +wasm-capture+ 6)          ; (I I I I I) -> ()
(defconstant +wasm-buffer+ 7)           ; (I i I I) -> I
(defconstant +wasm-control+ 8)          ; (I I i I I) -> I
(defconstant +wasm-pop+ 9)              ; (I I) -> ()

;;; Execution fields only this port has. Asserted in code.rs.
(defconstant +wasm-exec-fp-traps+ 664)
(defconstant +wasm-exec-fp-fault+ 668)
(defconstant +wasm-exec-helper-fp+ 736)
(defconstant +wasm-exec-sp+ 744)
(defconstant +wasm-exec-limit+ 752)
(defconstant +wasm-exec-status+ 760)
(defconstant +wasm-exec-count+ 768)
(defconstant +wasm-exec-second+ 776)
(defconstant +wasm-exec-third+ 784)
(defconstant +wasm-exec-suspend+ 792)
(defconstant +wasm-exec-tick+ 800)
(defconstant +wasm-exec-heat+ 808)

(defun wasm-epilogue (c)
  ;; Return $VAL, with the count and further values in the execution.
  (wasm c (:store $exec +wasm-exec-sp+ (:add $base (:const (+ 32 (wasm-code-frame c)))))
        (:return $val)))

(defun wasm-count (c n) (wasm c (:store $exec +wasm-exec-count+ (:const n))))

(defun wasm-fail (c code)
  ;; CODE is the offset of an error code in the execution.
  (wasm c (:store $exec +exec-pending+ (:load $exec code))))

(defun wasm-pending (c transfer)
  (wasm c (:br-if transfer (:nonzero (:load $exec +exec-pending+)))))

(defun wasm-set-capture (c)
  ;; Publish the results in $VAL and the execution as a saved packet.
  (wasm c (:helper +exec-capture+ +wasm-capture+ $val (:load $exec +wasm-exec-second+)
                   (:load $exec +wasm-exec-count+) (:load $exec +wasm-exec-third+))))

;;; Calls. $CALLEE holds a callable. COUNT emits the argument count and
;;; LOAD register argument K, or zero beyond the last one. MOVED says that
;;; $T3 already points 16 below the stack arguments, as $BASE does without.
(defun wasm-call (c transfer count load &optional moved)
  (let ((return (fresh-label)))
    (cond (moved
           (wasm c (:store $t3 0 (:frame-pointer)) (:store $t3 8 (:pc return))
                 (:store $exec +wasm-exec-sp+ (:add $t3 16))))
          (t (wasm c (:store $base 0 (:frame-pointer)) (:store $base 8 (:pc return)))))
    (wasm c $exec $callee (:lisp (funcall count)))
    (dotimes (k 6) (funcall load k))
    (wasm c (:load $callee (- +entry-offset+ +callable-tag+)))
    (octets-3 c #x11 +wasm-entry+ 0)
    (mark-label c return)
    (push (pc c) (body-code-calls c))
    (octets-2 c #x21 10)                                  ; $VAL
    ;; A caller that suspended here resumes with the primary in $VAL.
    (wasm-resume-point c)
    (when moved
      (wasm c (:store $exec +wasm-exec-sp+ (:add $base 16))))
    (wasm c (:br-if transfer (:nonzero (:load $exec +wasm-exec-status+))))))

(defun wasm-call-homes (c transfer inputs)
  ;; Stack arguments go at SP in source order, so the callee reads the
  ;; seventh at 16(FP). Padding sits above.
  (let* ((tail (nthcdr 6 inputs)) (area (* 16 (ceiling (length tail) 2))))
    (assert (<= (length inputs) +stack-argument-limit+))
    (when tail
      (wasm c (:set $t3 (:sub $base (:const area))))
      (loop for src in tail for offset from 16 by +word+
            do (wasm c (:store $t3 offset (:home src)))))
    (wasm-call c transfer
               (lambda () (wasm-const c (length inputs)))
               (lambda (k)
                 (let ((src (nth k inputs)))
                   (if src (wasm-home c src) (wasm-const c 0))))
               (consp tail))))

(defun wasm-named (c slot)
  (wasm c (:set $callee (:window 1 slot))))

(defun wasm-forward (c slot transfer loads)
  ;; Call a Lisp error function in place of this body's own return.
  (wasm-named c slot)
  (wasm-call c transfer (lambda () (wasm-const c (length loads)))
             (lambda (k)
               (let ((load (nth k loads)))
                 (if load (funcall load) (wasm-const c 0)))))
  (wasm-epilogue c))

(defun wasm-resolve (c home unbound bad-call)
  ;; Leave the callable that HOME designates in $CALLEE.
  (wasm c (:set $callee (:home home))
        (:when (:tag/= $callee +callable-tag+)
          (:br-if unbound (:eq $callee (:nil)))
          (:br-if bad-call (:tag/= $callee +heap-tag+))
          (:br-if bad-call (:ne (:load32 (:sub $callee +heap-tag+) 0) +symbol-layout+))
          (:set $callee (:load $callee (- +symbol-link-offset+ +heap-tag+)))
          (:br-if unbound (:eqz $callee))
          (:set $callee (:load $callee 0))
          (:br-if unbound (:eqz $callee)))))

(defun wasm-buffer-call (c helper plan inputs transfer &key owner)
  ;; Helper(exec, plan, words, count), with the words in a slice below
  ;; SP. OWNER says the resolved $VAL and $INDEX replace the first two.
  ;; A helper that can enter Lisp needs SP below the slice.
  (let* ((n (length inputs)) (area (* 16 (max 1 (ceiling n 2))))
         (enters (or (= helper +exec-symbol-cell+) (= helper +exec-process-env+)
                     (= helper +exec-key+) (= helper +exec-install-code+)
                     (= helper +exec-format+)))
         (pending (or (= helper +exec-symbol-cell+) (= helper +exec-process-env+)
                      (= helper +exec-key+))))
    ;; $T3 is 16 below the slice, which ends at SP.
    (wasm c (:set $t3 (:sub $base (:const area))))
    (when owner
      (wasm c (:store $t3 16 $val) (:store $t3 24 $index)))
    (loop for h in (if owner (cddr inputs) inputs)
          for offset from (if owner 32 16) by +word+
          do (wasm c (:store $t3 offset (:home h))))
    (when enters (wasm c (:store $exec +wasm-exec-sp+ (:add $t3 16))))
    ;; A foreign call can call back. It then suspends this frame's caller.
    (when (and (= helper +exec-process-env+) (eql plan 35))
      (wasm c (:store $exec +wasm-exec-helper-fp+ (:frame-pointer))))
    (if (= helper +exec-format+)
        (wasm c (:set $val (:helper helper +wasm-4+ (:const plan) (:add $t3 16) (:const n))))
        (wasm c (:set $val (:helper helper +wasm-buffer+ (:i32 (wasm-signed-32 plan))
                                    (:add $t3 16) (:const n)))))
    (when enters (wasm c (:store $exec +wasm-exec-sp+ (:add $base 16))))
    (if pending
        ;; These can return tagged zero.
        (wasm-pending c transfer)
        (wasm c (:br-if transfer (:eqz $val))))))

(defun wasm-signed-32 (n)
  (check-type n (unsigned-byte 32))
  (if (logbitp 31 n) (- n #x100000000) n))

(defun wasm-control (c action index load-key)
  ;; control(exec, owner, action, index, key), owner = FP.
  (wasm c (:helper +exec-control+ +wasm-control+ (:frame-pointer) (:i32 action) (:const index)
                   (:lisp (if load-key (funcall load-key) (wasm-const c 0))))))

(defun wasm-integer-helper (c operation transfer)
  (wasm c (:set $val (:helper +exec-arithmetic+ +wasm-4+ $val $rhs (:const operation))))
  (wasm-pending c transfer))

(defun wasm-runtime-error (c transfer kind datum)
  ;; runtime_error(exec, fp, pc, kind, datum) runs a Lisp signaller nested
  ;; at this poll-shaped site. All homes are tagged and current. No body
  ;; resumes here, so every resume point must come before the first of these.
  (let ((return (fresh-label)))
    (wasm c (:lisp (wasm-mark c)))
    (wasm c $exec (:frame-pointer) (:pc return) (:lisp (funcall kind) (funcall datum))
          (:load $exec +exec-runtime-error+))
    (octets-3 c #x11 +wasm-5+ 0)
    (mark-label c return)
    (push (logior #x80000000 (pc c)) (body-code-calls c))
    (wasm c (:lisp (wasm-nonzero c) (wasm-branch c transfer #x0d)))))

(defun wasm-nonzero (c) (octets-3 c #x42 0 #x52))

;;; Object guards. $VAL carries the object unless stated.

(defun wasm-check-tag (c tag failure)
  (wasm c (:br-if failure (:tag/= $val tag))))

(defun wasm-heap-layout (c)
  ;; Headers are WORDS<<32 | LAYOUT.
  (wasm c (:load32 (:sub $val +heap-tag+) 0)))

(defun wasm-instance-layout (c)
  (wasm c (:load32 (:sub $val +instance-tag+) 0)))

(defun wasm-check-fixnum (c failure) (wasm c (:br-if failure (:test $val 1))))

(defun wasm-unwrap-vector (c &optional size-done logical)
  ;; Type predicates follow the whole descriptor chain. Size queries stop
  ;; at the first descriptor: its fill pointer when LOGICAL and active,
  ;; otherwise its size.
  (let ((again (fresh-label)) (plain (fresh-label)))
    (unless size-done (wasm c (:label again)))
    (wasm c (:br-if plain (:tag/= $val +instance-tag+))
          (:br-if plain (:ne (:lisp (wasm-instance-layout c)) +adjustable-vector-layout+)))
    (cond (size-done
           (when logical
             (wasm c (:set $t1 (:load $val (- 16 +instance-tag+)))
                   (:when (:ne $t1 (:nil))
                     (:set $val $t1)
                     (:br size-done))))
           (wasm c (:set $val (:load $val (- 32 +instance-tag+)))
                 (:br size-done)))
          (t (wasm c (:set $val (:load $val (- 8 +instance-tag+)))
                   (:br again))))
    (wasm c (:label plain))))

(defun wasm-resolve-index (c load-index failure)
  ;; Leave the physical owner in $VAL and its tagged index in $INDEX.
  (let ((again (fresh-label)) (done (fresh-label)))
    (wasm c (:set $index (:lisp (funcall load-index)))
          (:br-if done (:tag= $val +heap-tag+))
          (:br-if failure (:tag/= $val +instance-tag+))
          (:label again)
          (:br-if failure (:ne (:lisp (wasm-instance-layout c)) +adjustable-vector-layout+))
          (:br-if failure (:ge-u $index (:load $val (- 32 +instance-tag+))))
          ;; NIL is odd. Only displaced descriptors hold a fixnum offset.
          (:set $t1 (:load $val (- 40 +instance-tag+)))
          (:when (:eqz (:and $t1 1)) (:set $index (:add $index $t1)))
          (:set $val (:load $val (- 8 +instance-tag+)))
          (:br-if again (:tag= $val +instance-tag+))
          (:label done))))

(defun wasm-check-simple-string (c failure)
  (assert (= (1+ +string-layout+) +latin1-string-layout+ (1- +bmp-string-layout+)))
  (wasm-check-tag c +heap-tag+ failure)
  (wasm-check-string-layout c failure))

(defun wasm-check-string-layout (c failure)
  (wasm c (:br-if failure (:gt-u (:sub (:lisp (wasm-heap-layout c)) +string-layout+) 2))))

(defun wasm-check-layout (c layout failure)
  (wasm-check-tag c +heap-tag+ failure)
  (wasm c (:br-if failure (:ne (:lisp (wasm-heap-layout c)) (:const layout)))))

(defun wasm-check-index (c failure)
  ;; An unsigned comparison with the tagged length rejects negatives too.
  (wasm c (:br-if failure (:test $index 1))
        (:br-if failure (:ge-u $index (:load $val (- 8 +heap-tag+))))))

(defun wasm-fixnum-guard (c low high miss)
  (check-type low (signed-byte 63))
  (check-type high (signed-byte 63))
  (assert (<= low high))
  (wasm-check-fixnum c miss)
  (unless (and (= low (- (expt 2 62))) (= high (1- (expt 2 62))))
    (wasm c (:br-if miss (:lt-s $val (:const (* 2 low))))
          (:br-if miss (:gt-s $val (:const (* 2 high)))))))

(defconstant +wasm-payload+ (- 16 +heap-tag+))

(defun wasm-element (c layout)
  ;; $INDEX is a checked tagged index. Leave the tagged element in $VAL.
  (flet ((scalar (shift)
           (wasm c (:lisp (if (= shift 1) (wasm c 1) (wasm c 4))) (:lisp (octets c #x86)))))
    (cond ((= layout +simple-vector-layout+)
           (wasm c (:set $val (:load (:add $val (:shl $index 2)) +wasm-payload+))))
          ((= layout +string-layout+)
           (wasm c (:load32 (:add $val (:shl $index 1)) +wasm-payload+)
                 (:lisp (scalar 4)) (:const +character-tag+)
                 (:lisp (octets-3 c #x84 #x21 10))))      ; or, set $VAL
          ((= layout +bmp-string-layout+)
           (wasm c (:load16 (:add $val $index) +wasm-payload+)
                 (:lisp (scalar 4)) (:const +character-tag+) (:lisp (octets-3 c #x84 #x21 10))))
          ((= layout +latin1-string-layout+)
           (wasm c (:load8 (:add $val (:shr-u $index 1)) +wasm-payload+)
                 (:lisp (scalar 4)) (:const +character-tag+) (:lisp (octets-3 c #x84 #x21 10))))
          ((= layout +octet-vector-layout+)
           (wasm c (:set $val (:shl (:load8 (:add $val (:shr-u $index 1)) +wasm-payload+) 1))))
          ((= layout +u16-vector-layout+)
           (wasm c (:set $val (:shl (:load16 (:add $val $index) +wasm-payload+) 1))))
          ((= layout +i16-vector-layout+)
           (wasm c (:set $val (:shl (:load16-s (:add $val $index) +wasm-payload+) 1))))
          (t (assert (= layout +bit-vector-layout+))
             ;; Bit I of the vector is bit I mod 8 of octet I/8.
             (wasm c (:set $val (:shl (:and (:shr-u (:load8 (:add $val (:shr-u $index 4)) +wasm-payload+)
                                                    (:and (:shr-u $index 1) 7))
                                            1)
                                      1)))))))

(defun wasm-string-ref (c failure done)
  ;; $VAL is a heap object and $INDEX its unchecked index.
  (wasm-check-string-layout c failure)
  (wasm-check-index c failure)
  (wasm c (:set $t2 (:lisp (wasm-heap-layout c)))
        (:when (:eq $t2 +latin1-string-layout+)
          (:lisp (wasm-element c +latin1-string-layout+)) (:br done))
        (:when (:eq $t2 +bmp-string-layout+)
          (:lisp (wasm-element c +bmp-string-layout+)) (:br done))
        (:lisp (wasm-element c +string-layout+)) (:br done)))

(defun wasm-box-double (c transfer)
  ;; $VAL holds raw binary64 bits. The constructor takes tagged halves.
  (wasm c (:store $base 0 (:shl (:and $val #xffffffff) 1))
        (:store $base 8 (:shl (:shr-u $val 32) 1))
        (:set $val (:helper +exec-instance+ +wasm-buffer+ (:i32 +double-layout+) $base 2))
        (:br-if transfer (:eqz $val))))

(defun wasm-check-double (c failure)
  ;; $RHS holds a boxed double.
  (wasm c (:br-if failure (:tag/= $rhs +heap-tag+))
        (:br-if failure (:ne (:load32 (:sub $rhs +heap-tag+) 0) +double-layout+))))

(defun wasm-double-arithmetic (c op transfer done)
  "T2's path for two boxed doubles in $VAL and $RHS. Go to DONE with the
boxed result in $VAL. Fall through, with both operands unchanged, if either
has another type or the result needs the helper."
  (let ((miss (fresh-label)))
    (wasm-check-layout c +double-layout+ miss)
    (wasm-check-double c miss)
    (wasm c (:set $t1 (:lisp (wasm c (:load $val (- 8 +heap-tag+)))
                             (octets c #xbf) ; f64.reinterpret_i64
                             (wasm c (:load $rhs (- 8 +heap-tag+)))
                             (octets c #xbf
                                     (ecase op (:add #xa0) (:sub #xa1) (:rational-product #xa2))
                                     #xbd))) ; i64.reinterpret_f64
          ;; The helper raises the traps, so leave it every zero,
          ;; subnormal, infinity and NaN.
          (:set $t2 (:and (:shr-u $t1 52) 2047))
          (:br-if miss (:ge-u (:sub $t2 1) 2046))
          (:set $val $t1))
    (wasm-box-double c transfer)
    (wasm c (:br done) (:label miss))))

(defun wasm-read-element (c load-index failure transfer)
  ;; AREF of any vector in $VAL.
  (let ((done (fresh-label)))
    (wasm-resolve-index c load-index failure)
    (wasm c (:set $t2 (:lisp (wasm-heap-layout c))))
    (flet ((read-layout (layout)
             (let ((next (fresh-label)))
               (wasm c (:br-if next (:ne $t2 (:const layout))))
               (wasm-check-index c failure)
               (cond ((= layout +packed-vector-layout+)
                      (wasm c (:set $val (:helper +exec-packed+ +wasm-4+ $val $index +reserved-tag+)))
                      (wasm-pending c transfer))
                     ((= layout +double-vector-layout+)
                      (wasm c (:set $val (:load (:add $val (:shl $index 2)) +wasm-payload+)))
                      (wasm-box-double c transfer))
                     (t (wasm-element c layout)))
               (wasm c (:br done) (:label next)))))
      (mapc #'read-layout
            (list +simple-vector-layout+ +double-vector-layout+ +bit-vector-layout+ +octet-vector-layout+
                  +u16-vector-layout+ +i16-vector-layout+ +packed-vector-layout+)))
    (wasm-string-ref c failure done)
    (wasm c (:label done))))

(defun wasm-array-size (c failure &optional logical)
  (let ((done (fresh-label)))
    (wasm-unwrap-vector c done logical)
    (wasm-check-tag c +heap-tag+ failure)
    ;; One bit per layout with a tagged length.
    (let ((mask (loop for layout in (list +simple-vector-layout+ +bit-vector-layout+ +octet-vector-layout+
                                          +u16-vector-layout+ +i16-vector-layout+ +packed-vector-layout+
                                          +double-vector-layout+ +string-layout+ +latin1-string-layout+
                                          +bmp-string-layout+)
                      sum (ash 1 layout))))
      (wasm c (:set $t2 (:lisp (wasm-heap-layout c)))
            (:br-if failure (:gt-u $t2 63))
            (:br-if failure (:eqz (:and (:shr-u (:const mask) $t2) 1)))
            (:set $val (:load $val (- 8 +heap-tag+)))
            (:label done)))))

(defun wasm-store-element (c mode inputs failure transfer)
  (destructuring-bind (owner index value) inputs
    (wasm c (:set $val (:home owner)))
    (when (eq mode :schar-store)
      (wasm-check-simple-string c failure)
      (setf mode :char-store))
    (let ((done (fresh-label)))
      (cond ((eq mode :svstore)
             (wasm-check-tag c +heap-tag+ failure)
             (wasm c (:set $index (:home index))))
            (t (wasm-resolve-index c (lambda () (wasm-home c index)) failure)))
      (wasm c (:set $t2 (:lisp (wasm-heap-layout c))) (:set $rhs (:home value)))
      (labels ((store-layout (layout)
                 (let ((next (fresh-label)))
                   (wasm c (:br-if next (:ne $t2 (:const layout))))
                   (wasm-check-index c failure)
                   (cond
                     ((= layout +simple-vector-layout+)
                      ;; Tagged writes need the remembered-set helper.
                      (wasm-buffer-call c +exec-store-slot+ 0 inputs transfer :owner t))
                     ((= layout +packed-vector-layout+)
                      (wasm c (:br-if failure (:eqz (:helper +exec-packed+ +wasm-4+ $val $index $rhs)))))
                     ((= layout +double-vector-layout+)
                      (wasm-check-double c failure)
                      (wasm c (:store (:add $val (:shl $index 2)) +wasm-payload+
                                      (:load $rhs (- 8 +heap-tag+)))))
                     ((= layout +bit-vector-layout+)
                      (wasm c (:br-if failure (:nonzero (:and $rhs -3)))
                            (:set $t1 (:and (:shr-u $index 1) 7))
                            (:set $val (:add $val (:shr-u $index 4)))
                            (:store8 $val +wasm-payload+
                                     (:or (:and (:load8 $val +wasm-payload+)
                                                (:xor (:shl 1 $t1) -1))
                                          (:shl (:shr-u $rhs 1) $t1)))))
                     ((= layout +octet-vector-layout+)
                      (wasm c (:br-if failure (:nonzero (:and $rhs (:const (- -1 510)))))
                            (:store8 (:add $val (:shr-u $index 1)) +wasm-payload+ (:shr-u $rhs 1))))
                     ((= layout +u16-vector-layout+)
                      (wasm c (:br-if failure (:nonzero (:and $rhs (:const (- -1 131070)))))
                            (:store16 (:add $val $index) +wasm-payload+ (:shr-u $rhs 1))))
                     (t (assert (= layout +i16-vector-layout+))
                        (wasm c (:br-if failure (:nonzero (:and (:add $rhs 65536) (:const (- -1 131070)))))
                              (:store16 (:add $val $index) +wasm-payload+ (:shr-s $rhs 1)))))
                   (wasm c (:br done) (:label next)))))
        (when (member mode '(:store :svstore)) (store-layout +simple-vector-layout+))
        (when (eq mode :svstore) (wasm c (:br failure)))
        (when (eq mode :store)
          (mapc #'store-layout
                (list +double-vector-layout+ +bit-vector-layout+ +octet-vector-layout+
                      +u16-vector-layout+ +i16-vector-layout+ +packed-vector-layout+)))
        (unless (eq mode :svstore)
          (wasm-check-string-layout c failure)
          (wasm-check-index c failure)
          (wasm c (:br-if failure (:tag/= $rhs +character-tag+)))
          (wasm-buffer-call c +exec-store-slot+ 1 inputs transfer :owner t)))
      (wasm c (:label done) (:set $val (:home value))))))

(defun wasm-vector-call (c mode inputs failure transfer)
  ;; A bad sequence or size is reported with the object in $VAL.
  (flet ((load-input (h) (wasm c (:set $val (:home h))))
         (create (code) (wasm-buffer-call c +exec-vector+ code inputs transfer)))
    (ecase mode
      (:length
       (load-input (first inputs))
       (wasm-array-size c (runtime-failure-label c +runtime-sequence-error+) t))
      (:require
       (wasm c (:br-if failure (:eq (:home (first inputs)) (:nil)))
             (:set $val (:home (first inputs)))))
      (:elements (create 0))
      (:packed (create 9))
      (:packed-kind (create 10))
      ((:fill :octets :u16s :i16s :bits :string :base-string :doubles)
       (assert (= 2 (length inputs)))
       (load-input (first inputs))
       (wasm-fixnum-guard c 0 (- #xffffffff 2) (runtime-failure-label c +runtime-size-error+))
       (case mode
         (:doubles (wasm c (:set $rhs (:home (second inputs)))) (wasm-check-double c failure))
         (:string (load-input (second inputs)) (wasm-check-tag c +character-tag+ failure))
         (:fill)
         (t (load-input (second inputs))
            (wasm-fixnum-guard c (if (eq mode :i16s) -32768 0)
                               (ecase mode (:bits 1) ((:octets :base-string) 255)
                                 (:u16s 65535) (:i16s 32767))
                               failure)))
       (create (ecase mode (:fill 1) (:octets 2) (:string 3) (:bits 4) (:doubles 5) (:u16s 6)
                 (:base-string 7) (:i16s 8))))
      ((:store :svstore :char-store :schar-store)
       (wasm-store-element c mode inputs failure transfer)))))

(defun wasm-structure (c descriptor inputs failure transfer)
  ;; Every guard precedes the first mutation.
  (destructuring-bind (kind operand variants) descriptor
    (let ((done (fresh-label)) (miss (if (eq kind :test) (fresh-label) failure)))
      (labels ((check-field (home bounds)
                 (when bounds
                   (wasm c (:set $val (:home home)))
                   (case bounds
                     (:octet-vector (wasm-unwrap-vector c)
                      (wasm-check-layout c +octet-vector-layout+ failure))
                     (:boxed-double (wasm-check-layout c +double-layout+ failure))
                     (otherwise (wasm-fixnum-guard c (first bounds) (second bounds) failure)))))
               (handle (payload)
                 (ecase kind
                   (:test (wasm c (:set $val (:home (second inputs)))))
                   (:read (wasm c (:set $val (:load $val (- (* +word+ (1+ operand)) +instance-tag+)))))
                   (:copy
                    ;; Copy the fields to the stack before allocating.
                    (let ((area (* 16 (ceiling (max 1 payload) 2))))
                      (wasm c (:set $t3 (:sub $base (:const area))))
                      (dotimes (i payload)
                        (wasm c (:store $t3 (+ 16 (* 8 i)) (:load $val (- (* 8 (1+ i)) +instance-tag+)))))
                      (wasm c (:set $val (:helper +exec-instance+ +wasm-buffer+ (:lisp (wasm c $t2) (octets c #xa7))
                                                  (:add $t3 16) (:const payload)))
                            (:br-if transfer (:eqz $val)))))
                   (:write
                    (cond ((eq payload :read-only) (wasm c (:br failure)))
                          (t (check-field (second inputs) payload)
                             (wasm-buffer-call c +exec-store-slot+ operand inputs transfer)
                             (wasm c (:set $val (:home (second inputs))))))))))
        (cond
          ((eq kind :allocate)
           (assert (= (length inputs) (length variants)))
           (mapc #'check-field inputs variants)
           (wasm-buffer-call c +exec-instance+ operand inputs transfer))
          (t
           (wasm c (:set $val (:home (first inputs))))
           (wasm-check-tag c +instance-tag+ miss)
           (wasm c (:set $t2 (:lisp (wasm-instance-layout c))))
           ;; Group the layouts that share a handler.
           (let ((groups nil))
             (loop for (id payload) in variants
                   for group = (assoc payload groups :test #'equal)
                   do (if group (push id (cdr group)) (push (list payload id) groups)))
             (loop for (payload . ids) in (reverse groups) for hit = (fresh-label) for next = (fresh-label) do
               (dolist (id (reverse (rest ids))) (wasm c (:br-if hit (:eq $t2 (:const id)))))
               (wasm c (:br-if next (:ne $t2 (:const (first ids))))
                     (:label hit))
               (handle payload)
               (wasm c (:br done) (:label next))))
           (wasm c (:br miss))))
        (when (eq kind :test)
          (wasm c (:label miss) (:set $val (:nil))))
        (wasm c (:label done))))))

(defun wasm-truth (c hit miss truth)
  ;; HIT may be unreferenced when the test falls through to success.
  (let ((done (fresh-label)))
    (wasm c (:label hit) (:set $val (:home truth)) (:br done)
          (:label miss) (:set $val (:nil))
          (:label done))))

(defun wasm-tag-test (c kind truth)
  (let ((hit (fresh-label)) (miss (fresh-label)))
    (flet ((if-nil (label) (wasm c (:br-if label (:eq $val (:nil))))))
      (ecase kind
        (:null (wasm c (:br-if miss (:ne $val (:nil)))))
        (:list (wasm-check-tag c +list-tag+ miss))
        (:cons (if-nil miss) (wasm-check-tag c +list-tag+ miss))
        (:atom (if-nil hit) (wasm c (:br-if miss (:tag= $val +list-tag+))))
        (:character (wasm-check-tag c +character-tag+ miss))
        (:function (wasm-check-tag c +callable-tag+ miss))
        (:heap (wasm-check-tag c +heap-tag+ miss))
        (:single-float (wasm c (:br-if miss (:ne (:and $val #xffffffff) +single-tag+))))
        (:octet-vector (wasm-unwrap-vector c) (wasm-check-layout c +octet-vector-layout+ miss))
        (:string (wasm-unwrap-vector c) (wasm-check-simple-string c miss))
        (:simple-string
         ;; Only a simple NIL vector has a zero adjustable flag.
         (let ((descriptor (fresh-label)))
           (wasm-check-simple-string c descriptor)
           (wasm c (:br hit) (:label descriptor))
           (wasm-check-tag c +instance-tag+ miss)
           (wasm c (:br-if miss (:ne (:lisp (wasm-instance-layout c)) +adjustable-vector-layout+))
                 (:br-if miss (:nonzero (:load $val (- 24 +instance-tag+)))))))
        ((:symbol :simple-vector :ratio :bignum :double-float :complex :bit-vector :simple-bit-vector
          :u16-vector :i16-vector :double-vector)
         (when (member kind '(:bit-vector :u16-vector :i16-vector :double-vector)) (wasm-unwrap-vector c))
         (when (eq kind :symbol) (if-nil hit))
         (wasm-check-layout c (ecase kind
                                (:symbol +symbol-layout+)
                                ((:bit-vector :simple-bit-vector) +bit-vector-layout+)
                                (:complex +complex-layout+)
                                (:double-float +double-layout+)
                                (:u16-vector +u16-vector-layout+)
                                (:i16-vector +i16-vector-layout+)
                                (:double-vector +double-vector-layout+)
                                (:ratio +ratio-layout+)
                                (:bignum +bignum-layout+)
                                (:simple-vector +simple-vector-layout+))
                            miss))))
    (wasm-truth c hit miss truth)))

(defun wasm-result-tail (c sources transfer)
  ;; prepare(exec, tail) may leave a storage error. No poll may follow the
  ;; first tail word before the return or capture.
  (when sources
    (let ((tail (length sources)))
      (assert (< (+ 3 tail) +count-limit+))
      (wasm c (:when (:lt-u (:load $exec +exec-capacity+) (:const tail))
                (:br-if transfer (:nonzero (:helper +exec-prepare+ +wasm-2+ (:const tail)))))
            (:set $t1 (:load $exec +exec-scratch+)))
      (loop for src in sources for offset from 0 by +word+
            do (wasm c (:store $t1 offset (:home src)))))))

(defun wasm-restore (c)
  ;; restore(exec) returns the saved prefix: count, then three results.
  (wasm c (:set $t1 (:helper +exec-restore+ +wasm-1+))))

(defun wasm-single-operation (c op lhs rhs dst bad-number)
  ;; WebAssembly never traps on an IEEE exception, so derive the one that
  ;; x86-64 would raise. See PPC-SINGLE-FAULT-CHECK.
  (let ((done (fresh-label)) (check (fresh-label)))
    (wasm c (:set $val (:home lhs)) (:set $rhs (:home rhs))
          (:br-if bad-number (:ne (:and $val #xffffffff) +single-tag+))
          (:br-if bad-number (:ne (:and $rhs #xffffffff) +single-tag+)))
    (flet ((operand (x) (wasm c (:lisp x) (:lisp (octets c #xa7 #xbe)))))
      (wasm c (:lisp (operand (wasm c (:shr-u $val 32))) (operand (wasm c (:shr-u $rhs 32)))
                     (octets c (if (eq op :single-add) #x92 #x94) #xbc #xad))
            (:lisp (octets-2 c #x21 13))))                ; $T1
    (wasm c (:set $t2 (:and $t1 #x7fffffff))
          (:br-if done (:lt-u $t2 #x7f800000))
          ;; An infinity from finite operands overflowed (8). A NaN from
          ;; operands that are not NaN is invalid (1).
          (:set $n (:lisp (wasm c 1 8 (:eq $t2 #x7f800000)) (octets c #x45 #x1b)))
          (:set $t3 (:lisp (wasm c #x7f800001 #x7f800000 (:eq $t2 #x7f800000)) (octets c #x45 #x1b)))
          (:br-if check (:ge-u (:and (:shr-u $val 32) #x7fffffff) $t3))
          (:br-if check (:ge-u (:and (:shr-u $rhs 32) #x7fffffff) $t3))
          (:when (:nonzero (:and (:load32 $exec +wasm-exec-fp-traps+) $n))
            (:store32 $exec +wasm-exec-fp-fault+ $n)
            (:br bad-number))
          (:label check)
          (:when (:gt-u $t2 #x7f800000) (:set $t1 #x7fc00000))
          (:label done)
          (:set-home dst (:or (:shl $t1 32) +single-tag+)))))

(defun wasm-count-heat (c)
  "Count a call or a loop trip in T1. Every so often the runtime samples
this body, and compiles it as T2 once it has enough samples."
  (wasm c (:store $exec +wasm-exec-heat+ (:tee $t1 (:sub (:load $exec +wasm-exec-heat+) 1)))
        (:when (:eqz $t1)
          (:drop (:helper +wasm-exec-tick+ +wasm-2+ (:pc :body))))))

(defun wasm-entry (c minimum maximum homes rest-p environment transfer bad-arity heat)
  "Check the count and move the arguments to their homes. MAXIMUM is the
exact arity, or the home of the count when MINIMUM is given."
  (let ((frame (wasm-code-frame c)) (counted (and minimum maximum)))
    (flet ((unusual ()
             ;; A count of -1 resumes at call site or poll $A1 with $A0 as its value.
             (wasm c (:br-if bad-arity (:ne $count -1)) (:set $val $a0)
                   (:lisp (wasm-resume c) (octets c 0))))
           (argument (i)
             (wasm c (:lisp (octets-2 c #x20 (+ 3 i)))))
           (incoming (packed)
             (wasm c (:set $t1 (:add $base (:const (+ 32 frame)))))
             (when packed
               (wasm c (:when (:gt-u $count +stack-argument-limit+)
                         (:set $t1 (:add (:load $t1 0) (:const (- (* 2 +word+) +heap-tag+)))))))))
      ;; Reserve the frame, or suspend: suspend(exec, callable, count, a0..a5).
      (wasm c (:set $base (:sub (:load $exec +wasm-exec-sp+) (:const (+ 32 frame))))
            (:when (:lt-s $base (:load $exec +wasm-exec-limit+))
              $exec $callable $count $a0 $a1 $a2 $a3 $a4 $a5
              (:load $exec +wasm-exec-suspend+)
              (:return (:lisp (octets-3 c #x11 +wasm-entry+ 0))))
            (:store $exec +wasm-exec-sp+ (:add $base 16)))
      ;; A sample can make the next entry suspend, never this one.
      (when heat (wasm-count-heat c))
      (cond
        (minimum
         (wasm c (:when (:gt-u (:sub $count (:const minimum))
                               (:const (- (if rest-p (1- +count-limit+) maximum) minimum)))
                   (:lisp (unusual)))
               ;; The walker reads the raw count at the frame bottom.
               (:store $base 16 $count)
               (:set-home counted (:shl $count 1))))
        (t (wasm c (:when (:ne $count (:const maximum)) (:lisp (unusual))))))
      (when environment
        (wasm c (:set-home environment (:load $callable (- +environment-offset+ +callable-tag+)))))
      (let ((required (or minimum maximum)))
        (loop for i from required below homes
              unless (or (eql i counted) (eql i environment))
                do (wasm c (:set-home i 0)))
        (let ((done (fresh-label)))
          (dotimes (i maximum)
            (when (>= i required) (wasm c (:br-if done (:eq $count (:const i)))))
            (when (= i 6) (incoming (or rest-p (> maximum +stack-argument-limit+))))
            (if (< i 6)
                (wasm c (:set-home i (:lisp (argument i))))
                (wasm c (:set-home i (:load $t1 (* +word+ (- i 6)))))))
          (wasm c (:label done))))
      (when rest-p
        ;; save_rest(exec, prefix, incoming, count, maximum) reads only
        ;; supplied positions and cannot poll.
        (wasm c (:set $t3 (:sub $base 48)))
        (dotimes (i 6) (wasm c (:store $t3 (+ 16 (* 8 i)) (:lisp (argument i)))))
        (wasm c (:br-if transfer
                        (:nonzero (:helper +exec-save-rest+ +wasm-5+ (:add $t3 16)
                                           (:add $base (:const (+ 32 frame))) $count
                                           (:const maximum)))))))))

(defun emit-baseline-wasm64 (definition revision arity homes operations
                             &optional minimum rest-p selected encoder layout shuffle leaves)
  "Return an installable wasm64 object for the T1 templates, or for
register-assigned T2 through SELECTED, ENCODER and SHUFFLE. T2 has a plain
copy of the operations LAYOUT behind it, and a failed guard goes there."
  (declare (ignore leaves))
  (check-type definition (integer 1 #xffffffff))
  (check-type revision (integer 1 #xffffffff))
  (assert (<= 0 arity homes +home-limit+))
  (let* ((frame (entry-frame-size homes minimum))
         (c (make-wasm-code :runtime-ok t :frame frame
                            :locals (if shuffle 39 +wasm-locals+)))
         (exits (when shuffle (make-hash-table))) (copying nil) (known 0)
         (stub-reads nil)
         ;; Only T2 inlines arithmetic on doubles, and only near a constant
         ;; that may be one. Even unused, it slows a loop over fixnums.
         (doubles (and shuffle (find-if (lambda (op) (member op '(:words-double :literal)))
                                        operations :key #'second)))
         (environment (environment-home operations arity))
         (restart (fresh-label)) (landings nil)
         (bad-arity (fresh-label)) (transfer (fresh-label)) (bad-number (fresh-label))
         (bad-list (fresh-label)) (exhausted (fresh-label)) (unbound (fresh-label))
         (dispatches (find-if (lambda (op)
                                (member op '(:push-block :push-tags :push-catch :push-cleanup)))
                              operations :key #'second))
         (obligations (or dispatches
                          (find-if (lambda (op) (member op '(:bind-special :bind-progv)))
                                   operations :key #'second)))
         (seen (make-hash-table)))
    (labels ((result (index) (wasm c (:set-home index $val)))
             (load-pair (a b) (wasm c (:set $val (:home a)) (:set $rhs (:home b))))
             (fixnum-pair (slow)
               ;; T2 may know the tag of either operand.
               (case known
                 (0 (wasm c (:br-if slow (:test (:or $val $rhs) 1))))
                 (1 (wasm c (:br-if slow (:test $rhs 1))))
                 (2 (wasm c (:br-if slow (:test $val 1))))))
             (resume (id phase)
               (unless copying (push (list id phase (pc c)) (body-code-resumes c))))
             (control (action &optional key landing (index 0))
               ;; Landing numbers never escape their owning body.
               (wasm-control c action (if landing (length (push landing landings)) index)
                             (and key (lambda () (wasm-home c key)))))
             (forward (slot &rest homes)
               (wasm-forward c slot transfer
                             (mapcar (lambda (h) (lambda () (wasm-home c h))) homes)))
             (poll (disabled id)
               ;; The map covers the homes, which are the only roots here.
               (let ((return (fresh-label)))
                 (wasm c (:br-if disabled (:eqz (:load $exec +exec-poll+))))
                 (when (and shuffle (not copying)) (funcall shuffle :save-poll id c nil nil))
                 (wasm c
                       (:lisp (wasm-mark c)) $exec (:frame-pointer) (:pc return)
                       (:load $exec +exec-poll+)
                       (:lisp (octets-3 c #x11 +wasm-3+ 0)))
                 (mark-label c return)
                 (push (logior #x80000000 (pc c)) (body-code-calls c))
                 (octets-2 c #x21 10)                     ; $VAL
                 ;; A thread that gave way here resumes with 0, or with 1
                 ;; and a transfer pending.
                 (wasm-resume-point c)
                 (wasm c (:br-if transfer (:nonzero $val)))
                 (resume id 2)
                 (when (and shuffle (not copying)) (funcall shuffle :after-poll id c nil nil))))
             (arithmetic (operation lhs rhs miss)
               (wasm c (:set $val (:helper +exec-arithmetic+ +wasm-4+ (:lisp (funcall lhs))
                                           (:lisp (funcall rhs)) (:const operation))))
               (wasm-pending c miss)))
      (wasm-entry c minimum (if minimum (1- arity) arity) homes rest-p environment transfer bad-arity
                  (not shuffle))
      (when dispatches (wasm c (:label restart)))
      ;; The dispatch below needs every landing, so gather them now.
      (when dispatches
        (let ((targets nil))
          (loop for (nil op . operands) in operations do
            (case op
              ((:push-block :push-tags) (dolist (target (rest operands)) (push target targets)))
              (:push-catch (push (second operands) targets))
              (:push-cleanup (push (first operands) targets))))
          (wasm c (:when (:nonzero $landing)
                    (:lisp (loop for target in (reverse targets) for i from 1
                                 do (wasm c (:br-if target (:eq $landing (:const i))))))))))
      (when shuffle
        (assert (not dispatches))
        (funcall shuffle :entry nil c exits nil))
      (flet ((walk (operations)
               (loop for (id op . operands) in operations
                     for contract = (core-contract op)
                     for replacement = (and selected (not copying) (gethash id selected))
                     for prior-maps = (body-code-calls c)
                     for prior-inputs = (body-code-numeric-inputs c)
                     for prior-failures = (body-code-indexed-failures c) do
                 (check-type id (unsigned-byte 32))
                 (cond (copying
                        (let ((exit (gethash id exits))) (when exit (wasm c (:label exit)))))
                       (t (assert (not (gethash id seen)))
                          (setf (gethash id seen) t)))
                 (resume id 0)
                 (when (and shuffle (not copying))
                   (setf known (funcall shuffle :before id c exits (cons op operands))))
                 (case (if replacement :selected op)
                   (:selected (funcall encoder replacement c exits nil))
                   (:label (wasm c (:label (first operands))))
                   (:jump (wasm c (:br (first operands))))
                   (:constant
                    (destructuring-bind (dst number) operands
                      (check-type number (signed-byte 63))
                      (wasm c (:set-home dst (:const (* 2 number))))))
                   (:copy
                    (destructuring-bind (dst src) operands (wasm c (:set-home dst (:home src)))))
                   (:nil (wasm c (:set-home (first operands) (:nil))))
                   ((:symbol :string :literal :function)
                    (destructuring-bind (dst index) operands
                      (let ((kind (ecase op (:symbol 2) (:string 9) (:literal 10) (:function +function-slot+))))
                        (wasm c (:set-home dst (:window kind index))))))
                   (:character
                    (destructuring-bind (dst code) operands
                      (assert (and (<= 0 code #x10ffff) (not (<= #xd800 code #xdfff))))
                      (wasm c (:set-home dst (:const (logior (ash code 4) +character-tag+))))))
                   (:numeric-failure (wasm c (:br bad-number)))
                   (:poll
                    (let ((skip (fresh-label)))
                      ;; Look for a user interrupt now and then.
                      (if shuffle
                          (wasm c (:set $polls (:add $polls 1))
                                (:when (:eqz (:and $polls #xffff))
                                  (:drop (:helper +wasm-exec-tick+ +wasm-2+ 0))))
                          (wasm-count-heat c))
                      (wasm c (:br-if skip (:lisp (wasm c $exec) (octets-2 c #x2d 0) ; i32.load8_u
                                                  (wasm-uleb c +exec-poll-requested+) (octets c #x45))))
                      (poll skip id)
                      (wasm c (:label skip))))
                   (:fixnum-test
                    (destructuring-bind (dst src truth low high) operands
                      (let ((miss (fresh-label)))
                        (wasm c (:set $val (:home src)))
                        (wasm-fixnum-guard c low high miss)
                        (wasm-truth c (fresh-label) miss truth)
                        (result dst))))
                   (:tag-test
                    (destructuring-bind (dst src truth kind) operands
                      (wasm c (:set $val (:home src)))
                      (wasm-tag-test c kind truth)
                      (result dst)))
                   (:branch-eq
                    (destructuring-bind (a b target) operands
                      (wasm c (:br-if target (:eq (:home a) (:home b))))))
                   (:branch-nil
                    (destructuring-bind (src target) operands
                      (wasm c (:br-if target (:eq (:home src) (:nil))))))
                   (:check-end (wasm c (:br-if bad-arity (:ne (:home (first operands)) (:nil)))))
                   (:require-cons
                    (wasm c (:set $val (:home (first operands))))
                    (wasm-check-tag c +list-tag+ bad-list)
                    (wasm c (:br-if bad-arity (:eq $val (:nil)))))
                   ((:car :cdr)
                    (destructuring-bind (dst src &optional failure) operands
                      (wasm c (:set $val (:home src)))
                      (wasm-check-tag c +list-tag+ (unary-failure-label c 3 failure bad-list))
                      ;; The tag exceeds CAR's offset, and offsets are unsigned.
                      (if (eq op :car)
                          (wasm c (:set-home dst (:load (:sub $val +list-tag+) +car-offset+)))
                          (wasm c (:set-home dst (:load $val (- +cdr-offset+ +list-tag+)))))))
                   (:cons
                    (destructuring-bind (dst car cdr) operands
                      (let ((ready (fresh-label)))
                        (wasm c (:br-if ready (:ne (:tee $val (:load $exec +exec-cons-next+))
                                                   (:load $exec +exec-cons-end+))))
                        (poll exhausted id)
                        (wasm c (:br-if exhausted (:eq (:tee $val (:load $exec +exec-cons-next+))
                                                       (:load $exec +exec-cons-end+)))
                              (:label ready)
                              (:store $val +car-offset+ (:home car))
                              (:store $val +cdr-offset+ (:home cdr))
                              (:store $exec +exec-cons-next+ (:add $val +alignment+))
                              (:set-home dst (:add $val +list-tag+))))))
                   (:cons-ref
                    ;; The offset is a tagged fixnum, either 0 or 8.
                    (destructuring-bind (dst owner offset) operands
                      (wasm c (:set $val (:home owner)))
                      (wasm-check-tag c +list-tag+ bad-list)
                      (wasm c (:set $index (:home offset))
                            (:br-if bad-list (:nonzero (:and $index -17)))
                            (:set-home dst (:load (:add (:sub $val +list-tag+) (:shr-u $index 1)) 0)))))
                   ((:short-group :full-group)
                    ;; Tagged N-I can span the entire unsigned word.
                    (destructuring-bind (i n target) operands
                      (if (eq op :short-group)
                          (wasm c (:br-if target (:lt-u (:sub (:home n) (:home i)) 8)))
                          (wasm c (:br-if target (:ge-u (:sub (:home n) (:home i)) 8))))))
                   (:branch-real-ge
                    (destructuring-bind (a b done &optional slot) operands
                      ;; Other numbers leave the sign of their difference and zero.
                      (load-pair a b)
                      (unless (= known 3)
                       (wasm c (:when (:test (:or $val $rhs) 1)
                                (:lisp (wasm-integer-helper c 6 (numeric-miss c transfer slot a b +exec-type-error+)))
                                (:set $rhs 0))))
                      (wasm c (:br-if done (:ge-s $val $rhs)))))
                   ((:exit-ge :exit-lt)
                    (destructuring-bind (a b done) operands
                      (let ((resume (fresh-label)) (ge (eq op :exit-ge)))
                        (load-pair a b)
                        ;; A fixnum limit here means the counter overflowed. A bignum
                        ;; limit is beyond every fixnum, so its sign decides.
                        (cond
                         ((= known 3))
                         ((wasm-code-miss c)
                          (wasm c (:br-if (wasm-code-miss c) (:test (:or $val $rhs) 1))))
                         (t
                          (wasm c (:when (:test (:or $val $rhs) 1)
                                  (:br-if bad-number (:eqz (:and $rhs 1)))
                                  (:set $val $rhs)
                                  (:lisp (let ((other (runtime-failure-label c +runtime-integer-error+)))
                                           (wasm-check-tag c +heap-tag+ other)
                                           (wasm c (:br-if other (:ne (:lisp (wasm-heap-layout c)) +bignum-layout+)))))
                                  ;; The tagged signed limb count.
                                  (:br-if (if ge done resume) (:lt-s (:load $val (- 8 +heap-tag+)) 0))
                                  (:br (if ge resume done))))))
                        (if ge
                            (wasm c (:br-if done (:ge-s $val $rhs)))
                            (wasm c (:br-if done (:lt-s $val $rhs))))
                        (wasm c (:label resume)))))
                   ((:logand :logior :logxor)
                    (destructuring-bind (dst a b &optional slot) operands
                      (let ((slow (fresh-label)) (done (fresh-label)))
                        (load-pair a b)
                        (fixnum-pair slow)
                        (ecase op
                          (:logand (wasm c (:set $val (:and $val $rhs))))
                          (:logior (wasm c (:set $val (:or $val $rhs))))
                          (:logxor (wasm c (:set $val (:xor $val $rhs)))))
                        (wasm c (:br done) (:label slow))
                        (wasm-integer-helper c (bit-operation-code op)
                                             (numeric-miss c transfer slot a b +exec-type-error+))
                        (wasm c (:label done))
                        (result dst))))
                   (:char-code
                    (destructuring-bind (dst value &optional failure) operands
                      (wasm c (:set $val (:home value)))
                      (wasm-check-tag c +character-tag+ (unary-failure-label c 3 failure bad-list))
                      (wasm c (:set-home dst (:shr-u (:sub $val +character-tag+) 3)))))
                   (:code-char
                    (destructuring-bind (dst value &optional failure) operands
                      (wasm c (:set $val (:home value)))
                      (wasm-fixnum-guard c 0 #x10ffff (unary-failure-label c 3 failure bad-list))
                      ;; All surrogate code points share the same high bits.
                      (wasm c (:if (:eq (:shr-u $val 12) 27)
                                   ((:set $val (:nil)))
                                   ((:set $val (:or (:shl $val 3) +character-tag+)))))
                      (result dst)))
                   (:fixnum-add
                    (destructuring-bind (dst lhs rhs slow) operands
                      (load-pair lhs rhs)
                      (fixnum-pair slow)
                      (wasm c (:set $t1 (:add $val $rhs))
                            (:br-if slow (:lt-s (:and (:xor $t1 $val) (:xor $t1 $rhs)) 0))
                            (:set-home dst $t1))))
                   ((:single-add :single-mul)
                    (destructuring-bind (dst lhs rhs) operands
                      (wasm-single-operation c op lhs rhs dst bad-number)))
                   ((:add :sub :rational-product)
                    (destructuring-bind (dst lhs rhs &optional slot) operands
                      (let ((slow (fresh-label)) (done (fresh-label)))
                        (load-pair lhs rhs)
                        (fixnum-pair slow)
                        (ecase op
                          (:add (wasm c (:set $t1 (:add $val $rhs))
                                      (:br-if slow (:lt-s (:and (:xor $t1 $val) (:xor $t1 $rhs)) 0))))
                          (:sub (wasm c (:set $t1 (:sub $val $rhs))
                                      (:br-if slow (:lt-s (:and (:xor $val $rhs) (:xor $t1 $val)) 0))))
                          (:rational-product
                           ;; There is no high product. The helper is exact, so
                           ;; multiply here only when both fit in 32 bits.
                           (wasm c (:set $t1 (:shr-s $val 1))
                                 (:br-if slow (:ne $t1 (:extend32-s $t1)))
                                 (:br-if slow (:ne $rhs (:extend32-s $rhs)))
                                 (:set $t1 (:mul $t1 $rhs)))))
                        (wasm c (:set-home dst $t1) (:br done) (:label slow))
                        (let ((boxed (fresh-label)))
                          (when (and doubles (not copying))
                            (wasm-double-arithmetic c op transfer boxed))
                          (wasm-integer-helper c (ecase op (:add 0) (:sub 1) (:rational-product 5))
                                               (numeric-miss c transfer slot lhs rhs +exec-number-error+))
                          (wasm c (:label boxed)))
                        (result dst)
                        (wasm c (:label done)))))
                   (:ash-right
                    (destructuring-bind (dst value count) operands
                      (let ((slow (fresh-label)) (done (fresh-label)))
                        (load-pair value count)
                        (fixnum-pair slow)
                        (wasm c (:br-if slow (:gt-u $rhs 124))
                              (:set $val (:and (:shr-s $val (:shr-u $rhs 1)) -2))
                              (:br done) (:label slow))
                        (wasm-integer-helper c 8 transfer)
                        (wasm c (:label done))
                        (result dst))))
                   (:u16le
                    (destructuring-bind (dst array index) operands
                      (let ((miss (fresh-label)) (done (fresh-label)))
                        (wasm c (:set $val (:home array)) (:set $index (:home index)))
                        (wasm-check-layout c +octet-vector-layout+ miss)
                        (wasm-check-index c miss)
                        ;; Neither byte may come from allocation padding.
                        (wasm c (:br-if miss (:ge-u (:add $index 2) (:load $val (- 8 +heap-tag+))))
                              (:set $val (:shl (:load16 (:add $val (:shr-u $index 1)) +wasm-payload+) 1))
                              (:br done) (:label miss) (:set $val (:nil)) (:label done))
                        (result dst))))
                   ((:call :save-call :forward-call :invoke :save-invoke)
                    (destructuring-bind (dst slot &rest inputs) operands
                      (when (member op '(:save-call :save-invoke))
                        (assert (null dst))
                        (wasm c (:br-if exhausted (:nonzero (:helper +exec-prepare+ +wasm-2+ 0)))))
                      (if (member op '(:invoke :save-invoke))
                          (wasm-resolve c slot unbound bad-list)
                          (wasm-named c slot))
                      (wasm-call-homes c transfer inputs)
                      (ecase op
                        (:forward-call (assert (null dst)) (wasm-epilogue c))
                        ((:save-call :save-invoke) (wasm-set-capture c))
                        ((:call :invoke) (result dst)))))
                   ((:return :save-values)
                    (assert (< (length operands) +count-limit+))
                    (when (eq op :save-values)
                      (wasm c (:br-if exhausted (:nonzero (:helper +exec-prepare+ +wasm-2+ 0)))))
                    (wasm-result-tail c (cdddr operands) exhausted)
                    (if operands
                        (wasm c (:set $val (:home (first operands))))
                        (wasm c (:set $val (:nil))))
                    (when (second operands)
                      (wasm c (:store $exec +wasm-exec-second+ (:home (second operands)))))
                    (when (third operands)
                      (wasm c (:store $exec +wasm-exec-third+ (:home (third operands)))))
                    (wasm-count c (length operands))
                    (if (eq op :return) (wasm-epilogue c) (wasm-set-capture c)))
                   (:return-saved
                    (assert (null operands))
                    (wasm-restore c)
                    (wasm c (:store $exec +wasm-exec-count+ (:load $t1 0))
                          (:set $val (:load $t1 8))
                          (:store $exec +wasm-exec-second+ (:load $t1 16))
                          (:store $exec +wasm-exec-third+ (:load $t1 24)))
                    (wasm-epilogue c))
                   (:peek-primary
                    (wasm c (:set-home (first operands) (:helper +exec-peek-primary+ +wasm-1+))))
                   (:take-primary
                    (wasm-restore c)
                    (wasm c (:set-home (first operands) (:load $t1 8))))
                   (:bind-values
                    ;; The restored tail is untraced until every home is filled.
                    (wasm-restore c)
                    (wasm c (:set $n (:load $t1 0)) (:set $t2 (:load $exec +exec-scratch+)))
                    (loop for dst in operands for i from 0 do
                      (wasm c (:set $val (:nil))
                            (:when (:gt-u $n (:const i))
                              (:lisp (if (< i 3)
                                         (wasm c (:set $val (:load $t1 (* +word+ (1+ i)))))
                                         (wasm c (:set $val (:load $t2 (* +word+ (- i 3)))))))))
                      (result dst)))
                   (:pack-arguments
                    (destructuring-bind (dst groups) operands
                      (wasm c (:set $val (:helper +exec-pack+ +wasm-2+ (:const groups)))
                            (:br-if transfer (:eqz $val)))
                      (result dst)))
                   (:extend-values
                    (destructuring-bind (dst cursor) operands
                      (wasm c (:set $val (:helper +exec-extend-values+ +wasm-2+ (:home cursor)))
                            (:br-if transfer (:eqz $val)))
                      (result dst)))
                   (:nth-value
                    (destructuring-bind (dst index) operands
                      (wasm c (:set $rhs (:home index))
                            (:br-if bad-list (:test $rhs 1))
                            (:br-if bad-list (:lt-s $rhs 0)))
                      (wasm-restore c)
                      (wasm c (:set $rhs (:shr-u (:home index) 1))
                            (:set $val (:nil))
                            (:when (:lt-u $rhs (:load $t1 0))
                              (:if (:lt-u $rhs 3)
                                   ((:set $val (:load (:add $t1 (:shl $rhs 3)) +word+)))
                                   ((:set $val (:load (:add (:load $exec +exec-scratch+)
                                                            (:shl (:sub $rhs 3) 3))
                                                      0))))))
                      (result dst)))
                   ((:invoke-packet :combine-values)
                    ;; combine(exec, groups, call) returns the spread prefix COUNT,
                    ;; A0..A5, then the tail, or zero on transfer.
                    (destructuring-bind (groups target) operands
                      (check-type groups (unsigned-byte 32))
                      (wasm c (:set $t1 (:helper +exec-combine+ +wasm-3+ (:const groups) (:const (if target 1 0))))
                            (:br-if transfer (:eqz $t1)))
                      (when target
                        (if (eq op :invoke-packet)
                            (wasm-resolve c target unbound bad-list)
                            (wasm-named c target))
                        ;; No poll until the callee owns the arguments. Beyond the
                        ;; limit it receives the packed vector in the seventh word.
                        (let ((ready (fresh-label)) (copy (fresh-label)))
                          (wasm c (:set $count (:load $t1 0)) (:set $t3 $base) (:set $n 0)
                                (:br-if ready (:lt-u $count 7))
                                (:set $n (:lisp (wasm c 1 (:sub $count 6)
                                                      (:gt-u $count +stack-argument-limit+))
                                                (octets c #x1b)))
                                (:set $t3 (:sub $base (:and (:add (:shl $n 3) 15) -16)))
                                (:set $t2 0)
                                (:label copy)
                                (:store (:add $t3 $t2) 16 (:load (:add $t1 $t2) (* 7 +word+)))
                                (:set $t2 (:add $t2 8))
                                (:set $n (:sub $n 1))
                                (:br-if copy (:nonzero $n))
                                (:label ready)))
                        (wasm-call c transfer (lambda () (wasm c $count))
                                   (lambda (k) (wasm c (:load $t1 (* +word+ (1+ k)))))
                                   t)
                        (wasm-set-capture c))))
                   ((:bind-special :write-special :read-special)
                    (destructuring-bind (home index) operands
                      (check-type index (unsigned-byte 32))
                      (wasm c (:set $val (:lisp (wasm-control
                                                 c (ecase op (:bind-special +ctrl-bind+) (:write-special +ctrl-write+)
                                                     (:read-special +ctrl-read+))
                                                 index
                                                 (unless (eq op :read-special) (lambda () (wasm-home c home)))))))
                      (wasm-pending c transfer)
                      (when (eq op :read-special) (result home))))
                   (:bind-progv
                    (wasm c (:drop (:lisp (control +ctrl-progv+ (first operands)))))
                    (wasm-pending c transfer))
                   (:end-progv (wasm c (:drop (:lisp (control +ctrl-end-progv+)))))
                   (:unbind-special (wasm c (:drop (:lisp (control +ctrl-unbind+)))))
                   ((:push-block :push-tags)
                    (destructuring-bind (dst &rest targets) operands
                      (assert (and targets (or (eq op :push-tags) (null (cdr targets)))))
                      (let ((base (1+ (length landings))) (count (if (eq op :push-tags) (length targets) 0)))
                        (dolist (target targets) (push target landings))
                        (wasm c (:set $val (:lisp (wasm-control c +ctrl-target+ base
                                                                (lambda () (wasm-const c count)))))
                              (:br-if transfer (:eqz $val))))
                      (result dst)))
                   (:return-from
                    (wasm c (:drop (:lisp (control +ctrl-return+ (first operands)))) (:br transfer)))
                   (:go
                    (destructuring-bind (key index) operands
                      (check-type index (unsigned-byte 31))
                      (wasm c (:drop (:lisp (control +ctrl-go+ key nil index))) (:br transfer))))
                   (:push-catch
                    (destructuring-bind (tag landing) operands
                      (wasm c (:br-if transfer (:nonzero (:lisp (control +ctrl-catch+ tag landing)))))))
                   ((:pop-catch :pop-target) (wasm c (:drop (:lisp (control +ctrl-pop+)))))
                   (:push-cleanup
                    (wasm c (:br-if transfer (:nonzero (:lisp (control +ctrl-protect+ nil (first operands)))))))
                   (:begin-cleanup (wasm c (:drop (:lisp (control +ctrl-begin+)))))
                   (:end-cleanup (wasm c (:br-if transfer (:nonzero (:lisp (control +ctrl-end+))))))
                   (:throw
                    (wasm c (:drop (:lisp (control +ctrl-throw+ (first operands)))) (:br transfer)))
                   (:aref
                    (destructuring-bind (dst array index &optional failure) operands
                      (wasm c (:set $val (:home array)))
                      (wasm-read-element c (lambda () (wasm-home c index))
                                         (indexed-miss c bad-list failure array index) transfer)
                      (result dst)))
                   (:svref
                    (destructuring-bind (dst array index &optional failure) operands
                      (let ((miss (indexed-miss c bad-list failure array index)))
                        (wasm c (:set $val (:home array)) (:set $index (:home index)))
                        (wasm-check-layout c +simple-vector-layout+ miss)
                        (wasm-check-index c miss)
                        (wasm-element c +simple-vector-layout+)
                        (result dst))))
                   ((:char :schar)
                    (destructuring-bind (dst owner index &optional failure) operands
                      (let ((miss (indexed-miss c bad-list failure owner index)) (done (fresh-label)))
                        (wasm c (:set $val (:home owner)))
                        (when (eq op :schar) (wasm-check-tag c +heap-tag+ miss))
                        (wasm-resolve-index c (lambda () (wasm-home c index)) miss)
                        (wasm-string-ref c miss done)
                        (wasm c (:label done))
                        (result dst))))
                   (:array-size
                    (destructuring-bind (dst owner) operands
                      (wasm c (:set $val (:home owner)))
                      (wasm-array-size c bad-list)
                      (result dst)))
                   ((:store :svstore :char-store :schar-store)
                    (destructuring-bind (dst owner index value &optional failure) operands
                      (wasm-vector-call c op (list owner index value)
                                        (indexed-miss c bad-list failure owner index value) transfer)
                      (result dst)))
                   (:vector-call
                    (destructuring-bind (dst mode &rest inputs) operands
                      (wasm-vector-call c (if (consp mode) (car mode) mode) inputs bad-list transfer)
                      (result dst)))
                   (:structure
                    (destructuring-bind (dst descriptor &rest inputs) operands
                      (wasm-structure c descriptor inputs bad-list transfer)
                      (result dst)))
                   ((:format :key-call :process-env :install-code :symbol-cell)
                    (destructuring-bind (dst plan &rest inputs) operands
                      (wasm-buffer-call c (ecase op (:format +exec-format+) (:key-call +exec-key+)
                                            (:process-env +exec-process-env+)
                                            (:install-code +exec-install-code+)
                                            (:symbol-cell +exec-symbol-cell+))
                                        plan inputs transfer)
                      (result dst)))
                   (:environment (assert (eql id (caar operations))))
                   (:real-compare
                    (destructuring-bind (dst a b &optional slot) operands
                      (load-pair a b)
                      (wasm c (:if (:test (:or $val $rhs) 1)
                                   ((:lisp (wasm-integer-helper c 6 (numeric-miss c transfer slot a b +exec-type-error+))))
                                   ((:set $val (:shl (:sub (:extend-u (:gt-s $val $rhs))
                                                           (:extend-u (:lt-s $val $rhs)))
                                                     1)))))
                      (result dst)))
                   ((:rational-divide :rational-numerator :rational-denominator)
                    (destructuring-bind (dst lhs &optional third fourth) operands
                      ;; Binary operations carry RHS then the error slot, unary ones
                      ;; only the slot.
                      (let* ((binary (eq op :rational-divide))
                             (rhs (and binary third))
                             (slot (if binary fourth third)))
                        (arithmetic (ecase op (:rational-divide 2)
                                      (:rational-numerator 3) (:rational-denominator 4))
                                    (lambda () (wasm-home c lhs))
                                    (lambda () (if rhs (wasm-home c rhs) (wasm-const c 0)))
                                    (numeric-miss c transfer slot lhs rhs +exec-number-error+))
                        (result dst))))
                   ((:words-double :make-complex :closure)
                    (destructuring-bind (dst a b) operands
                      (wasm-buffer-call c +exec-instance+
                                        (ecase op (:words-double +double-layout+) (:make-complex +complex-layout+)
                                          (:closure +callable-layout+))
                                        (list a b) transfer)
                      (result dst)))
                   ((:complex-real :complex-imag :double-low :double-high)
                    (destructuring-bind (dst value) operands
                      (wasm c (:set $val (:home value)))
                      (wasm-check-layout c (if (member op '(:complex-real :complex-imag))
                                               +complex-layout+ +double-layout+)
                                         bad-list)
                      (ecase op
                        (:complex-real (wasm c (:set $val (:load $val (- 8 +heap-tag+)))))
                        (:complex-imag (wasm c (:set $val (:load $val (- 16 +heap-tag+)))))
                        (:double-low (wasm c (:set $val (:shl (:load32 $val (- 8 +heap-tag+)) 1))))
                        (:double-high (wasm c (:set $val (:shl (:load32 $val (- 12 +heap-tag+)) 1)))))
                      (result dst)))
                   (:bits-single
                    ;; Integer shifts preserve every NaN payload.
                    (destructuring-bind (dst value) operands
                      (wasm c (:set $val (:home value))
                            (:br-if bad-list (:test $val 1))
                            (:br-if bad-list (:nonzero (:shr-u $val 33)))
                            (:set-home dst (:or (:shl $val 31) +single-tag+)))))
                   (:single-bits
                    (destructuring-bind (dst value) operands
                      (wasm c (:set $val (:home value))
                            (:br-if bad-list (:ne (:and $val #xffffffff) +single-tag+))
                            (:set-home dst (:shr-u $val 31)))))
                   (:cell-store (wasm-buffer-call c +exec-store-slot+ 0 operands transfer))
                   (:pop-value
                    ;; pop_value returns a pair through a hidden pointer. The words
                    ;; below SP are free here.
                    (destructuring-bind (item present) operands
                      (wasm c $base $exec (:load $exec +exec-pop-value+)
                            (:lisp (octets-3 c #x11 +wasm-pop+ 0))
                            (:set-home item (:load $base 0))
                            (:set-home present (:load $base 8)))))
                   (t (error "The wasm64 T1 emitter does not support ~S yet" op)))
                 (let ((maps (body-code-calls c)) (point (core-safepoint contract operands)))
                   (unless (eq point (unless (eq maps prior-maps)
                                       (assert (eq (rest maps) prior-maps))
                                       (if (logbitp 31 (first maps)) :poll :call)))
                     (error "Wrong safepoint map for ~S at ~D" op id))
                   (when (after-call-p contract point) (resume id 1)))
                 (when (and shuffle (not copying))
                   ;; An error stub reads its operands where this operation did.
                   (loop for (rows prior) in (list (list (body-code-numeric-inputs c) prior-inputs)
                                                   (list (body-code-indexed-failures c) prior-failures))
                         do (loop for tail on rows until (eq tail prior)
                                  do (push (cons (first (car tail)) (wasm-code-reads c)) stub-reads)))
                   (setf known 0)
                   (funcall shuffle :after id c nil (cons op operands))))))
        (walk operations)
        (when shuffle
          (funcall shuffle :stubs nil c exits nil)
          (when (plusp (hash-table-count exits))
            ;; What guards leave for. All values are in their homes.
            (setf copying t (wasm-code-names c) (make-hash-table))
            (loop for (nil op name) in layout
                  when (eq op :label) do (setf (gethash name (wasm-code-names c)) (fresh-label)))
            (walk layout)
            (setf (wasm-code-names c) nil))))
      (assert (member (second (car (last operations)))
                      '(:return :return-saved :forward-call :numeric-failure :jump
                        :throw :return-from :go)))
      ;; Failure stubs. Each branches only forward, so none forms a loop.
      (loop for ((nil . slot) . label) in (body-code-unary-failures c) do
        (wasm c (:label label))
        (wasm-forward c slot transfer (list (lambda () (wasm c $val)))))
      (loop for (label lhs rhs target) in (body-code-numeric-inputs c) do
        ;; The arithmetic error stubs reload the original operands.
        (setf (wasm-code-reads c) (cdr (assoc label stub-reads)))
        (wasm c (:label label) (:set $val (:home lhs)))
        (when rhs (wasm c (:set $rhs (:home rhs))))
        (wasm c (:br target)))
      (setf (wasm-code-reads c) nil)
      (loop for (slot label sentinel count) in (body-code-numeric-errors c) do
        ;; Consume only a numeric error. Allocation failures propagate.
        (wasm c (:label label)
              (:br-if transfer (:ne (:load $exec +exec-pending+) (:load $exec sentinel)))
              (:store $exec +exec-pending+ 0))
        (wasm-forward c slot transfer
                      (subseq (list (lambda () (wasm c $val)) (lambda () (wasm c $rhs))) 0 count)))
      (loop for (label slot owner index value) in (body-code-indexed-failures c) do
        (wasm c (:label label))
        (setf (wasm-code-reads c) (cdr (assoc label stub-reads)))
        (if value (forward slot owner index value) (forward slot owner index)))
      (setf (wasm-code-reads c) nil)
      (loop for (kind . label) in (reverse (body-code-runtime-failures c)) do
        (wasm c (:label label))
        (wasm-runtime-error c transfer (lambda () (wasm-const c (* 2 kind))) (lambda () (wasm c $val)))
        (wasm c (:br transfer)))
      (loop for label in (list unbound bad-number bad-list exhausted bad-arity)
            for code in (list +exec-undefined-function+ +exec-number-error+ +exec-type-error+
                              +exec-storage-error+ +exec-arity-error+)
            when (wasm-referenced-p c label)
              do (wasm c (:label label))
                 (wasm-fail c code)
                 (wasm c (:br transfer)))
      (wasm c (:label transfer)
            ;; A suspended callee leaves this frame in place.
            (:when (:eq (:load $exec +wasm-exec-status+) 2) (:return 0)))
      (when obligations
        ;; The unwinder installs the target's dynamic state and packet
        ;; before it returns a landing number. An error code still pending
        ;; first becomes its Lisp condition in this frame's context.
        (let ((skip (fresh-label)))
          (wasm c (:store $exec +wasm-exec-status+ 0)
                (:set $n (:load $exec +exec-pending+))
                (:br-if skip (:eqz $n))
                (:br-if skip (:gt-u $n 9))                ; the largest error code
                (:br-if skip (:eq $n 6)))                 ; DELIVER is a transfer
          (wasm-runtime-error c transfer (lambda () (wasm c (:add (:shl $n 1) 32)))
                              (lambda () (wasm c (:nil))))
          (wasm c (:label skip)
                (:set $landing (:lisp (control +ctrl-unwind+)))))
        (when dispatches
          (wasm c (:br-if restart (:nonzero $landing)))))
      (wasm c (:store $exec +wasm-exec-status+ 1) (:set $val 0))
      (wasm-epilogue c)
      ;; The loader reads the argument counts ahead of the code.
      (wasm-assemble c (or minimum arity)
                     (cond (rest-p (1- +count-limit+)) (minimum (1- arity)) (t arity)))
      (finish-object c definition revision frame homes arity minimum rest-p))))

;;; What T2 selects (assigned-wasm64.lisp). FAIL leaves for the plain copy
;;; with every input still where it was.

(defun wasm-guard (c kind to a b fail known &optional layout)
  (wasm c (:lisp (wasm-load-location c a) (octets-2 c #x21 10))) ; $VAL
  (cond ((eq kind :guard-aref)
         (wasm c (:lisp (wasm-load-location c b) (octets-2 c #x21 12))) ; $INDEX
         (wasm-check-layout c layout fail)
         (wasm-check-index c fail)
         (wasm-element c layout)
         (wasm-begin-location c to)
         (wasm c $val))
        (t
         (wasm c (:lisp (wasm-load-location c b) (octets-2 c #x21 11))) ; $RHS
         (case known
           (0 (wasm c (:br-if fail (:test (:or $val $rhs) 1))))
           (1 (wasm c (:br-if fail (:test $rhs 1))))
           (2 (wasm c (:br-if fail (:test $val 1)))))
         (ecase kind
           (:guard-add (wasm c (:set $t1 (:add $val $rhs))
                             (:br-if fail (:lt-s (:and (:xor $t1 $val) (:xor $t1 $rhs)) 0))))
           (:guard-sub (wasm c (:set $t1 (:sub $val $rhs))
                             (:br-if fail (:lt-s (:and (:xor $val $rhs) (:xor $t1 $val)) 0)))))
         (wasm-begin-location c to)
         (wasm c $t1)))
  (wasm-end-location c to))

(defun wasm-proven-operation (c kind to a b)
  ;; The operands are fixnums and so is the result.
  (wasm-begin-location c to)
  (cond ((eq kind :vector-read)
         (wasm c (:load (:add (:lisp (wasm-load-location c a))
                              (:shl (:lisp (wasm-load-location c b)) 2)) +wasm-payload+)))
        (t (wasm-load-location c a)
           (wasm-load-location c b)
           (octets c (ecase kind (:add #x7c) (:sub #x7d) (:logand #x83) (:logior #x84) (:logxor #x85)))))
  (wasm-end-location c to))

(defun wasm-entry-check (c home length fail)
  ;; A fixnum, or a simple vector with at least LENGTH elements.
  (wasm c (:lisp (wasm-load-slot c home) (octets-2 c #x21 10)))
  (cond (length
         (wasm-check-layout c +simple-vector-layout+ fail)
         (wasm c (:br-if fail (:lt-u (:load $val (- 8 +heap-tag+)) (:const (* 2 length))))))
        (t (wasm-check-fixnum c fail))))

(setf *object-target* +wasm64+
      *target-feature* :wasm64
      *machine-target* :wasm64
      *baseline-emitter* #'emit-baseline-wasm64)
