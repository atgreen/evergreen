;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
;;; A64 fields and logical immediates adapted from Evergreen c0926876,
;;; crates/egcl-rt/src/asm/a64.rs. Both tiers write the same two sections.
(in-package #:egcl.xc)

(defun a64-buffer ()
  (make-array 256 :element-type '(unsigned-byte 8) :adjustable t :fill-pointer 0))

(defstruct a64-unit text maps labels patches listing)

(defun new-a64-unit ()
  (make-a64-unit :text (a64-buffer) :maps (a64-buffer)
                 :labels (make-hash-table :test #'equal)))

(defvar *a64-unit* nil)
(defvar *a64-listing* nil)

(defun a64-u (x size shift)
  (unless (typep x (list 'unsigned-byte size)) (error "A64 unsigned ~D: ~S" size x))
  (ash x shift))

(defun a64-s (x size shift)
  (unless (typep x (list 'signed-byte size)) (error "A64 signed ~D: ~S" size x))
  (ash (ldb (byte size 0) x) shift))

(defun a64-word (buffer value)
  (check-type value (unsigned-byte 32))
  (dotimes (i 4) (vector-push-extend (ldb (byte 8 (* 8 i)) value) buffer)))

(defun a64-pc () (length (a64-unit-text *a64-unit*)))
(defun a64-put (word) (a64-word (a64-unit-text *a64-unit*) word))

(defun a64-mask (value)
  ;; A repeated element consisting of a rotated low run of ones.
  (setf value (ldb (byte 64 0) value))
  (loop for width in '(2 4 8 16 32 64)
        for mask = (1- (ash 1 width)) for element = (logand mask value)
        when (and (< 0 element mask)
                  (= value (* element (/ #xffffffffffffffff mask)))) do
          (dotimes (r width)
            (let ((rotated (logand mask (logior (ash element r) (ash element (- r width))))))
              (when (zerop (logand rotated (1+ rotated)))
                (return-from a64-mask
                  (logior (if (= width 64) #x400000 0) (ash r 16)
                          (ash (logior (logand 63 (* -2 width)) (1- (logcount element))) 10)))))))
  (error "Unencodable A64 logical immediate ~S" value))

(defun a64-cc (name)
  (cond ((string-equal name "hs") 2) ((string-equal name "lo") 3)
        (t (or (position name '(:eq :ne :cs :cc :mi :pl :vs :vc :hi :ls :ge :lt :gt :le)
                         :test #'string-equal)
               (error "Bad A64 condition ~S" name)))))

(defun a64-label (name)
  (let ((labels (a64-unit-labels *a64-unit*)))
    (when (gethash name labels) (error "Duplicate A64 label ~S" name))
    (setf (gethash name labels) (a64-pc))))

(defun a64-branch (word name width &optional (shift 5))
  (push (list (a64-pc) name word width shift) (a64-unit-patches *a64-unit*))
  (a64-put 0))

(defun a64-finish (unit)
  (let ((text (a64-unit-text unit)))
    (loop for (pc name base width shift) in (a64-unit-patches unit)
          for target = (or (gethash name (a64-unit-labels unit))
                           (error "Unresolved A64 label ~S" name))
          for word = (logior base (a64-s (/ (- target pc) 4) width shift))
          do (dotimes (i 4) (setf (aref text (+ pc i)) (ldb (byte 8 (* 8 i)) word))))
    (setf (a64-unit-patches unit) nil (a64-unit-labels unit) nil)
    unit))

(defun a64-memory (op size mode rt rn offset shift)
  (let ((load (member op '(:ldr :ldrb :ldrh :ldur))))
    (logior (ash size 30) (if load #x400000 0) (a64-u rt 5 0) (a64-u rn 5 5)
            (ecase mode
              (:scaled (logior #x39000000 (a64-u (/ offset (ash 1 size)) 12 10)))
              (:register
               (assert (= shift size))
               (logior #x38206800 (if (plusp shift) #x1000 0) (a64-u offset 5 16)))
              ((:pre :post :unscaled)
               (logior #x38000000 (a64-s offset 9 12)
                       (ecase mode (:pre #xc00) (:post #x400) (:unscaled 0))))))))

(defun a64-pair (op size mode rt rt2 rn offset)
  (logior (if (= size 3) #x80000000 0) (if (eq op :ldp) #x400000 0)
          (ecase mode (:pre #x29800000) (:post #x28800000) (:scaled #x29000000))
          (a64-s (/ offset (ash 1 size)) 7 15) (a64-u rt2 5 10)
          (a64-u rn 5 5) (a64-u rt 5 0)))

(defun a64-alu (op wide immediate rd rn rm shift)
  (logior (if wide #x80000000 0) (a64-u rd 5 0) (a64-u rn 5 5)
          (if immediate
              (if (eq op :and)
                  (logior #x12000000 (a64-mask rm))
                  (logior (ecase op (:add #x11000000) (:adds #x31000000) (:sub #x51000000)
                                    (:subs #x71000000))
                          (if (< rm 4096) (a64-u rm 12 10)
                              (logior #x400000 (a64-u (/ rm 4096) 12 10)))))
              (logior (ecase op (:add #x0b000000) (:adds #x2b000000) (:sub #x4b000000)
                                (:subs #x6b000000) (:and #x0a000000) (:orr #x2a000000))
                      (a64-u rm 5 16) shift))))

;;; Compile the emitter's literal instruction templates into field writes
;;; when loading the compiler. No target assembly is parsed at run time.
(defun a64-fields (fmt)
  (loop for start = 0 then (1+ end)
        for end = (position-if (lambda (c) (find c " ,[]!")) fmt :start start)
        when (< start (or end (length fmt))) collect (subseq fmt start end)
        while end))

(defun a64-template (fmt args)
  (flet ((starts (prefix) (eql 0 (search prefix fmt))))
    (cond
      ((or (starts ".text") (starts ".p2align") (starts ".global")
           (starts ".pushsection") (starts ".popsection") (equal fmt "0:")) nil)
      ((starts ".long")
       (let ((values (cond ((starts ".long 0b") `(list (a64-pc) ,@args))
                           ((starts ".long ~{") (first args))
                           ((equal fmt ".long ~D,7,~D") `(list ,(first args) 7 ,(second args)))
                           (t (error "Unknown map record ~S" fmt)))))
         (return-from a64-template
           `(dolist (v ,values) (a64-word (a64-unit-maps *a64-unit*) v)))))
      ((starts ".inst") `(a64-put ,(parse-integer fmt :start 8 :radix 16)))
      ((char= (char fmt (1- (length fmt))) #\:)
       `(a64-label ,(if (equal fmt "~A:") (first args)
                        `(format nil ,(subseq fmt 0 (1- (length fmt))) ,@args))))
      ((starts "b .Lentry") `(a64-branch #x14000000 (format nil ".Lentry_~D_~D" ,@args) 26 0))
      ((starts "b.") `(a64-branch (logior #x54000000
                                             (a64-cc ,(if (starts "b.~") (pop args)
                                                          (subseq fmt 2 4))))
                                  ,(first args) 19))
      ((or (starts "b ") (starts "bl "))
       `(a64-branch ,(if (starts "bl ") #x94000000 #x14000000) ,(first args) 26 0))
      ((or (starts "adrp") (search ":lo12:" fmt)) '(error "Static external A64 reference"))
      ((equal fmt "adr x9,.+16") '(a64-put #x10000089))
      ((equal fmt "adr x2,~A") `(a64-branch #x10000002 ,(first args) 19))
      ((equal fmt "mov w12,~A")
       `(a64-put (let ((src ,(first args)))
                   (cond ((equal src "w15") #x2a0f03ec) ((equal src "wzr") #x2a1f03ec)
                         ((equal src "#19") #x5280026c) ((equal src "#20") #x5280028c)
                         (t (error "Unknown sample tag ~S" src))))))
      (t (a64-instruction-template fmt args)))))

(defun a64-instruction-template (fmt args)
  (destructuring-bind (name &rest tokens) (a64-fields fmt)
    (let* ((op (intern (string-upcase name) :keyword))
           (dynamic (equal name "~A"))
           (kind (if dynamic
                     `(or (find ,(pop args) '(:fadd :fmul :add :sub :and :adds :subs)
                                :test #'string-equal)
                          (error "Invalid A64 operation")) op))
           (wide (and tokens (or (eql #\x (char (car tokens) 0)) (equal (car tokens) "sp"))))
           (sf (if wide #x80000000 0))
           (size (case op (:ldrb 0) (:ldrh 1) (t (if wide 3 2))))
           (mode (cond ((search "],#" fmt) :post) ((find #\! fmt) :pre)
                       ((member op '(:ldur :stur)) :unscaled)
                       ((search ",[x" fmt)
                        (if (and (third tokens) (char= #\x (char (third tokens) 0))
                                 (not (member op '(:ldp :stp)))) :register :scaled))
                       ((search ",[sp,x" fmt) :register) (t :scaled)))
           (immediate (and (third tokens) (char= #\# (char (third tokens) 0))))
           (fields
             (loop for token in tokens collect
               (cond ((member token '("sp" "xzr" "wzr") :test #'equal) 31)
                     ((equal token "#-~D") `(- ,(pop args)))
                     ((search "~" token) (pop args))
                     ((eql (search "#0x" token) 0) (parse-integer token :start 3 :radix 16))
                     ((and (> (length token) 1) (find (char token 0) "xws#")
                           (or (digit-char-p (char token 1)) (eql (char token 1) #\-)))
                      (parse-integer token :start 1))
                     (t token)))))
      (assert (null args))
      (destructuring-bind (&optional d n m a b) fields
        (flet ((reg (r shift) `(a64-u ,r 5 ,shift)))
          (when (member op '(:cbz :cbnz :tbnz))
            (return-from a64-instruction-template
              (if (eq op :tbnz)
                  `(a64-branch (logior #x37000000 ,(reg d 0) (a64-u ,n 5 19)) ,m 14)
                  `(a64-branch (logior ,sf ,(if (eq op :cbz) #x34000000 #x35000000) ,(reg d 0))
                               ,n 19))))
          `(a64-put
            ,(case op
               (:ret #xd65f03c0) (:clrex #xd5033f5f)
               ((:blr :br) `(logior ,(if (eq op :blr) #xd63f0000 #xd61f0000) ,(reg d 5)))
               ((:ldr :str :ldrb :ldrh :ldur :stur)
                `(a64-memory ,op ,size ,mode ,d ,n ,(or m 0) ,(or b 0)))
               ((:ldp :stp) `(a64-pair ,op ,size ,mode ,d ,n ,m ,(or a 0)))
               (:ldxr `(logior #xc85f7c00 ,(reg d 0) ,(reg n 5)))
               (:stxr `(logior #xc8007c00 ,(reg d 16) ,(reg n 0) ,(reg m 5)))
               (:mov
                (cond ((member "sp" tokens :test #'equal)
                       `(logior #x91000000 ,(reg d 0) ,(reg n 5)))
                      ((equal (second tokens) "#0x7fc00000") #x52aff809)
                      ((find #\# fmt) `(logior ,sf #x52800000 ,(reg d 0) (a64-u ,n 16 5)))
                      (t `(logior ,sf #x2a0003e0 ,(reg d 0) ,(reg n 16)))))
               ((:movz :movk)
                `(logior ,(if (eq op :movk) #xf2800000 #xd2800000)
                         ,(reg d 0) (a64-u ,n 16 5) (a64-u (/ ,(or a 0) 16) 2 21)))
               (:cmp `(a64-alu :subs ,wide ,(not (null (find #\# fmt))) 31 ,d ,n 0))
               (:tst `(logior #xf200001f ,(reg d 5) (a64-mask ,n)))
               (:lsrv `(logior #x9ac02400 ,(reg d 0) ,(reg n 5) ,(reg m 16)))
               (:asr `(logior #x9340fc00 ,(reg d 0) ,(reg n 5) (a64-u ,m 6 16)))
               (:mul `(logior #x9b007c00 ,(reg d 0) ,(reg n 5) ,(reg m 16)))
               (:smulh `(logior #x9b407c00 ,(reg d 0) ,(reg n 5) ,(reg m 16)))
               (:asrv `(logior #x9ac02800 ,(reg d 0) ,(reg n 5) ,(reg m 16)))
               ((:lsl :lsr)
                `(logior #xd3400000 ,(reg d 0) ,(reg n 5)
                         ,(if (eq op :lsr) `(logior #xfc00 (a64-u ,m 6 16))
                              `(logior (a64-u (mod (- ,m) 64) 6 16) (a64-u (- 63 ,m) 6 10)))))
               (:cset `(logior #x1a9f07e0 ,(reg d 0) (ash (logxor 1 (a64-cc ,n)) 12)))
               (:cinc `(logior #x1a800400 ,(reg d 0) ,(reg n 5) ,(reg n 16)
                               (ash (logxor 1 (a64-cc ,m)) 12)))
               (:csel `(logior ,sf #x1a800000 ,(reg d 0) ,(reg n 5) ,(reg m 16) (ash (a64-cc ,a) 12)))
               (:madd `(logior #x1b000000 ,(reg d 0) ,(reg n 5) ,(reg m 16) ,(reg a 10)))
               (:fcmp `(logior #x1e202000 ,(reg d 5) ,(reg n 16)))
               (:fmov `(logior ,(if (char= #\s (char (first tokens) 0)) #x1e270000 #x1e260000)
                               ,(reg d 0) ,(reg n 5)))
               (otherwise
                (unless (or dynamic (member op '(:add :adds :sub :subs :and :orr)))
                  (error "Unknown A64 template ~S" fmt))
                (if (search " s~D" fmt)
                    `(logior (ecase ,kind (:fadd #x1e202800) (:fmul #x1e200800))
                             ,(reg d 0) ,(reg n 5) ,(reg m 16))
                    `(a64-alu ,kind ,wide ,immediate ,d ,n ,m
                              (logior ,(cond ((equal a "lsr") #x400000)
                                             ((and b (equal d 31)) #x206000) (t 0))
                                      (a64-u ,(or b 0) 6 10))))))))))))

(defmacro a64-line (out fmt &rest args)
  ;; Evaluate operands once, including label allocation. The listing is
  ;; optional and never supplies input to the machine-code writer.
  (let ((vars (loop repeat (length args) collect (gensym))))
    `(let ,(mapcar #'list vars args)
       (when *a64-unit* ,(a64-template fmt (copy-list vars)))
       (when (or (not *a64-unit*) *a64-listing*)
         (format ,out ,fmt ,@vars) (terpri ,out)))))
