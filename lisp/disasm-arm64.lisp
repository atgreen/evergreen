;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; An A64 decoder for egcl --disassemble listings on AArch64. It covers
;;; the instruction forms the AArch64 emitters produce and prints any
;;; other word as .inst with its value, never guessing.
;;;
;;; MAIN receives the little-endian words of one installed body, in
;;; order from offset zero. For each word it prints one line: the
;;; instruction text, a tab, and the byte offset a relative branch or
;;; ADR reaches, or nothing.

(defun a64-field (word position size) (ldb (byte size position) word))

(defun a64-signed (value bits)
  (if (logbitp (1- bits) value) (- value (ash 1 bits)) value))

(defun a64-reg (n sf &optional sp)
  ;; Register 31 is SP where the form allows it, otherwise the zero register.
  (cond ((and (= n 31) sp) (if sf "sp" "wsp"))
        ((= n 31) (if sf "xzr" "wzr"))
        (t (format nil "~a~d" (if sf "x" "w") n))))

(defun a64-imm (n)
  (if (< -4096 n 4096) (format nil "#~d" n) (format nil "#~:[~;-~]0x~(~x~)" (minusp n) (abs n))))

(defun a64-condition (n)
  (nth n '("eq" "ne" "hs" "lo" "mi" "pl" "vs" "vc" "hi" "ls" "ge" "lt" "gt" "le" "al" "nv")))

(defun a64-shift-name (n) (nth n '("lsl" "lsr" "asr" "ror")))

(defun a64-extend-name (n)
  (nth n '("uxtb" "uxth" "uxtw" "uxtx" "sxtb" "sxth" "sxtw" "sxtx")))

(defun a64-bitmask (n immr imms sf)
  ;; Decode the logical immediate: a rotated run of ones in an element.
  (let* ((width (if sf 64 32))
         (len (integer-length (logior (ash n 6) (logxor imms #x3f))))
         (esize (ash 1 (1- len)))
         (levels (1- esize))
         (s (logand imms levels))
         (r (logand immr levels))
         (welem (1- (ash 1 (1+ s))))
         (rotated (logand (logior (ash welem (- r)) (ash welem (- esize r))) (1- (ash 1 esize))))
         (value 0))
    (when (or (< len 2) (= s levels))
      (return-from a64-bitmask nil))
    (loop for i from 0 below width by esize
          do (setf value (logior value (ash rotated i))))
    value))

(defun a64-memory-operand (rn offset)
  (if (zerop offset)
      (format nil "[~a]" (a64-reg rn t t))
      (format nil "[~a, ~a]" (a64-reg rn t t) (a64-imm offset))))

(defun a64-load-store-name (size opc fp)
  ;; Integer loads and stores by size and opc; FP uses s or d registers.
  (if fp
      (values (if (zerop (logand opc 1)) "str" "ldr") (if (= size 3) "d" "s"))
      (values (case opc
                (0 (case size (0 "strb") (1 "strh") (t "str")))
                (1 (case size (0 "ldrb") (1 "ldrh") (t "ldr")))
                (2 (case size (0 "ldrsb") (1 "ldrsh") (2 "ldrsw") (t "prfm")))
                (t (case size (0 "ldrsb") (1 "ldrsh") (t nil))))
              (if (and (= size 3) (/= opc 3)) "x" "w"))))

(defun a64-decode (word pc)
  "Return the text of WORD at byte offset PC and the target it reaches."
  (let ((rd (a64-field word 0 5)) (rn (a64-field word 5 5)) (rm (a64-field word 16 5))
        (sf (logbitp 31 word)))
    (macrolet ((is (mask value) `(= (logand word ,mask) ,value)))
      (cond
        ;; Branches.
        ((is #x7c000000 #x14000000)
         (let ((to (+ pc (* 4 (a64-signed (a64-field word 0 26) 26)))))
           (values (format nil "~:[b~;bl~] ~a" (logbitp 31 word) (a64-target to)) to)))
        ((is #xff000010 #x54000000)
         (let ((to (+ pc (* 4 (a64-signed (a64-field word 5 19) 19)))))
           (values (format nil "b.~a ~a" (a64-condition (a64-field word 0 4)) (a64-target to)) to)))
        ((is #x7e000000 #x34000000)
         (let ((to (+ pc (* 4 (a64-signed (a64-field word 5 19) 19)))))
           (values (format nil "~:[cbz~;cbnz~] ~a, ~a" (logbitp 24 word) (a64-reg rd sf)
                           (a64-target to))
                   to)))
        ((is #xfffffc1f #xd61f0000) (format nil "br ~a" (a64-reg rn t)))
        ((is #xfffffc1f #xd63f0000) (format nil "blr ~a" (a64-reg rn t)))
        ((= word #xd65f03c0) "ret")
        ;; PC-relative addresses. ADRP pages depend on the load address.
        ((is #x9f000000 #x10000000)
         (let ((to (+ pc (a64-signed (logior (ash (a64-field word 5 19) 2) (a64-field word 29 2)) 21))))
           (values (format nil "adr ~a, ~a" (a64-reg rd t) (a64-target to)) to)))
        ((is #x9f000000 #x90000000)
         (format nil "adrp ~a, ~a pages" (a64-reg rd t)
                 (a64-signed (logior (ash (a64-field word 5 19) 2) (a64-field word 29 2)) 21)))
        ;; Add and subtract immediate, with MOV, CMP and CMN aliases.
        ((is #x1f800000 #x11000000)
         (let* ((sub (logbitp 30 word)) (flags (logbitp 29 word))
                (imm (ash (a64-field word 10 12) (if (logbitp 22 word) 12 0))))
           (cond ((and flags (= rd 31))
                  (format nil "~:[cmn~;cmp~] ~a, ~a" sub (a64-reg rn sf t) (a64-imm imm)))
                 ((and (not sub) (not flags) (zerop imm) (or (= rd 31) (= rn 31)))
                  (format nil "mov ~a, ~a" (a64-reg rd sf t) (a64-reg rn sf t)))
                 (t (format nil "~a~:[~;s~] ~a, ~a, ~a" (if sub "sub" "add") flags
                            (a64-reg rd sf (not flags)) (a64-reg rn sf t) (a64-imm imm))))))
        ;; Logical immediate, with TST and MOV aliases.
        ((is #x1f800000 #x12000000)
         (let ((opc (a64-field word 29 2))
               (mask (a64-bitmask (a64-field word 22 1) (a64-field word 16 6) (a64-field word 10 6) sf)))
           (cond ((null mask) nil)
                 ((and (= opc 3) (= rd 31)) (format nil "tst ~a, ~a" (a64-reg rn sf) (a64-imm mask)))
                 (t (format nil "~a ~a, ~a, ~a" (nth opc '("and" "orr" "eor" "ands"))
                            (a64-reg rd sf (/= opc 3)) (a64-reg rn sf) (a64-imm mask))))))
        ;; Move wide immediate.
        ((is #x1f800000 #x12800000)
         (let ((opc (a64-field word 29 2)) (hw (a64-field word 21 2)) (imm (a64-field word 5 16)))
           (unless (= opc 1)
             (format nil "~a ~a, ~a~:[~;, lsl #~d~]" (nth opc '("movn" nil "movz" "movk"))
                     (a64-reg rd sf) (a64-imm imm) (plusp hw) (* 16 hw)))))
        ;; Bitfield moves, with the shift aliases.
        ((is #x1f800000 #x13000000)
         (let ((opc (a64-field word 29 2)) (immr (a64-field word 16 6)) (imms (a64-field word 10 6))
               (top (if sf 63 31)))
           (cond ((and (= opc 2) (= imms top)) (format nil "lsr ~a, ~a, #~d" (a64-reg rd sf) (a64-reg rn sf) immr))
                 ((and (= opc 0) (= imms top)) (format nil "asr ~a, ~a, #~d" (a64-reg rd sf) (a64-reg rn sf) immr))
                 ((and (= opc 2) (= (1+ imms) immr))
                  (format nil "lsl ~a, ~a, #~d" (a64-reg rd sf) (a64-reg rn sf) (- top imms)))
                 ((/= opc 3)
                  (format nil "~a ~a, ~a, #~d, #~d" (nth opc '("sbfm" "bfm" "ubfm"))
                          (a64-reg rd sf) (a64-reg rn sf) immr imms)))))
        ;; Logical shifted register, with MOV and TST aliases.
        ((is #x1f000000 #x0a000000)
         (let* ((opc (a64-field word 29 2)) (invert (logbitp 21 word))
                (shift (a64-field word 22 2)) (amount (a64-field word 10 6))
                (suffix (if (plusp amount) (format nil ", ~a #~d" (a64-shift-name shift) amount) "")))
           (cond ((and (= opc 1) (not invert) (= rn 31) (zerop amount))
                  (format nil "mov ~a, ~a" (a64-reg rd sf) (a64-reg rm sf)))
                 ((and (= opc 3) (not invert) (= rd 31))
                  (format nil "tst ~a, ~a~a" (a64-reg rn sf) (a64-reg rm sf) suffix))
                 (t (format nil "~a ~a, ~a, ~a~a"
                            (nth opc (if invert '("bic" "orn" "eon" "bics") '("and" "orr" "eor" "ands")))
                            (a64-reg rd sf) (a64-reg rn sf) (a64-reg rm sf) suffix)))))
        ;; Add and subtract shifted register, with CMP and CMN aliases.
        ((is #x1f200000 #x0b000000)
         (let* ((sub (logbitp 30 word)) (flags (logbitp 29 word))
                (shift (a64-field word 22 2)) (amount (a64-field word 10 6))
                (suffix (if (plusp amount) (format nil ", ~a #~d" (a64-shift-name shift) amount) "")))
           (if (and flags (= rd 31))
               (format nil "~:[cmn~;cmp~] ~a, ~a~a" sub (a64-reg rn sf) (a64-reg rm sf) suffix)
               (format nil "~a~:[~;s~] ~a, ~a, ~a~a" (if sub "sub" "add") flags
                       (a64-reg rd sf) (a64-reg rn sf) (a64-reg rm sf) suffix))))
        ;; Add and subtract extended register.
        ((is #x1f200000 #x0b200000)
         (let* ((sub (logbitp 30 word)) (flags (logbitp 29 word))
                (option (a64-field word 13 3)) (amount (a64-field word 10 3)))
           (format nil "~a~:[~;s~] ~a, ~a, ~a, ~a~:[~; #~d~]" (if sub "sub" "add") flags
                   (a64-reg rd sf (not flags)) (a64-reg rn sf t)
                   (a64-reg rm (= (logand option 3) 3)) (a64-extend-name option)
                   (plusp amount) amount)))
        ;; Multiply.
        ((is #x7fe08000 #x1b000000)
         (let ((ra (a64-field word 10 5)))
           (if (= ra 31)
               (format nil "mul ~a, ~a, ~a" (a64-reg rd sf) (a64-reg rn sf) (a64-reg rm sf))
               (format nil "madd ~a, ~a, ~a, ~a" (a64-reg rd sf) (a64-reg rn sf) (a64-reg rm sf)
                       (a64-reg ra sf)))))
        ((is #xffe0fc00 #x9b407c00)
         (format nil "smulh ~a, ~a, ~a" (a64-reg rd t) (a64-reg rn t) (a64-reg rm t)))
        ;; Variable shifts.
        ((is #x7fe0f000 #x1ac02000)
         (format nil "~a ~a, ~a, ~a" (a64-shift-name (a64-field word 10 2))
                 (a64-reg rd sf) (a64-reg rn sf) (a64-reg rm sf)))
        ;; Exclusive pair of a load and a store.
        ((is #xfffffc00 #xc85f7c00) (format nil "ldxr ~a, [~a]" (a64-reg rd t) (a64-reg rn t t)))
        ((is #xffe0fc00 #xc8007c00)
         (format nil "stxr ~a, ~a, [~a]" (a64-reg rm nil) (a64-reg rd t) (a64-reg rn t t)))
        ;; Load and store pairs of X registers.
        ((is #xfe000000 #xa8000000)
         (let* ((mode (a64-field word 23 2)) (load (logbitp 22 word))
                (offset (* 8 (a64-signed (a64-field word 15 7) 7)))
                (pair (format nil "~a ~a, ~a, " (if load "ldp" "stp")
                              (a64-reg rd t) (a64-reg (a64-field word 10 5) t))))
           (case mode
             (1 (format nil "~a[~a], ~a" pair (a64-reg rn t t) (a64-imm offset)))
             (2 (format nil "~a~a" pair (a64-memory-operand rn offset)))
             (3 (format nil "~a[~a, ~a]!" pair (a64-reg rn t t) (a64-imm offset))))))
        ;; Load and store with an unsigned scaled offset.
        ((is #x3b000000 #x39000000)
         (let ((size (a64-field word 30 2)) (opc (a64-field word 22 2)) (fp (logbitp 26 word)))
           (multiple-value-bind (name width) (a64-load-store-name size opc fp)
             (when name
               (format nil "~a ~a~d, ~a" name width rd
                       (a64-memory-operand rn (* (a64-field word 10 12) (ash 1 size))))))))
        ;; Unscaled, post-indexed and pre-indexed offsets.
        ((is #x3b200000 #x38000000)
         (let ((size (a64-field word 30 2)) (opc (a64-field word 22 2)) (fp (logbitp 26 word))
               (mode (a64-field word 10 2)) (offset (a64-signed (a64-field word 12 9) 9)))
           (multiple-value-bind (name width) (a64-load-store-name size opc fp)
             (when (and name (/= mode 2))
               (let ((target (if (= rd 31) (if (string= width "x") "xzr" "wzr")
                                 (format nil "~a~d" width rd))))
                 (case mode
                   (0 (format nil "~a ~a, ~a"
                              (if (char= (char name 0) #\l) (concatenate 'string "ldur" (subseq name 3))
                                  (concatenate 'string "stur" (subseq name 3)))
                              target (a64-memory-operand rn offset)))
                   (1 (format nil "~a ~a, [~a], ~a" name target (a64-reg rn t t) (a64-imm offset)))
                   (3 (format nil "~a ~a, [~a, ~a]!" name target (a64-reg rn t t) (a64-imm offset)))))))))
        ;; Register offset.
        ((is #x3b200c00 #x38200800)
         (let ((size (a64-field word 30 2)) (opc (a64-field word 22 2)) (fp (logbitp 26 word))
               (option (a64-field word 13 3)) (scaled (logbitp 12 word)))
           (multiple-value-bind (name width) (a64-load-store-name size opc fp)
             (when name
               (format nil "~a ~a, [~a, ~a~a]" name
                       (if (= rd 31) (if (string= width "x") "xzr" "wzr") (format nil "~a~d" width rd))
                       (a64-reg rn t t) (a64-reg rm (logbitp 0 option))
                       (cond ((= option 3) (if scaled (format nil ", lsl #~d" size) ""))
                             (t (format nil ", ~a~:[~; #~d~]" (a64-extend-name option) scaled size))))))))
        ;; Double-vector chunks preserve FPSR and round each operation.
        ((is #xffffffe0 #xd53b4420) (format nil "mrs ~a, fpsr" (a64-reg rd t)))
        ((is #xffffffe0 #xd51b4420) (format nil "msr fpsr, ~a" (a64-reg rd t)))
        ((is #xfffffc00 #x9e670000) (format nil "fmov d~d, ~a" rd (a64-reg rn t)))
        ((is #xfffffc00 #x9e660000) (format nil "fmov ~a, d~d" (a64-reg rd t) rn))
        ((is #xfffffc00 #x1e604000) (format nil "fmov d~d, d~d" rd rn))
        ((is #xffe0fc00 #x1e602800) (format nil "fadd d~d, d~d, d~d" rd rn rm))
        ((is #xffe0fc00 #x1e603800) (format nil "fsub d~d, d~d, d~d" rd rn rm))
        ((is #xffe0fc00 #x1e600800) (format nil "fmul d~d, d~d, d~d" rd rn rm))
        ;; Single-precision moves, arithmetic and comparison.
        ((is #xfffffc00 #x1e270000) (format nil "fmov s~d, ~a" rd (a64-reg rn nil)))
        ((is #xfffffc00 #x1e260000) (format nil "fmov ~a, s~d" (a64-reg rd nil) rn))
        ((is #xffe0fc00 #x1e202800) (format nil "fadd s~d, s~d, s~d" rd rn rm))
        ((is #xffe0fc00 #x1e200800) (format nil "fmul s~d, s~d, s~d" rd rn rm))
        ((is #xffe0fc1f #x1e202000) (format nil "fcmp s~d, s~d" rn rm))))))

(defun a64-target (to)
  (if (minusp to) (format nil "-~(~4,'0x~)" (- to)) (format nil "+~(~4,'0x~)" to)))

(defun main (&rest words)
  (let ((pc 0))
    (dolist (word words)
      (multiple-value-bind (text target) (a64-decode word pc)
        (format t "~a	~@[~d~]~%" (or text (format nil ".inst 0x~(~8,'0x~)" word)) target))
      (incf pc 4)))
  (values))
