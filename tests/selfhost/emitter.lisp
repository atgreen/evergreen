;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package #:egcl.abi)

(defun main ()
  ;; Exercise extension bits, the SIB byte for R12, signed displacement
  ;; boundaries, a fixed-width helper offset and an indirect register call.
  (let ((code (make-body-code)))
    (x64 code (:mov :rdi :r15)
              (:lea :r9 (:disp8 :r12 -128))
              (:mov :rax (:disp32 :r15 176))
              (:call :r11)
              (:call (:disp8 :rsp 127)))
    (assert (= (pc code) 22))
    (loop for byte in '(#x4c #x89 #xff #x4d #x8d #x4c #x24 #x80
                        #x49 #x8b #x87 #xb0 0 0 0 #x41 #xff #xd3
                        #xff #x54 #x24 #x7f)
          for i from 0 do (assert (= byte (aref (body-code-bytes code) i)))))
  (let ((code (make-body-code)) (slow (fresh-label)))
    (x64 code (:or :rax :r11) (:cmp :rdx :rcx) (:sub :rcx :rdx) (:add :r11 :rcx)
              (:jcc :overflow slow) (:jcc :less slow) (:jcc :greater-equal slow))
    (assert (= (pc code) 30))
    (loop for byte in '(#x4c #x09 #xd8 #x48 #x39 #xca #x48 #x29 #xd1 #x49 #x01 #xcb
                        #x0f #x80 0 0 0 0 #x0f #x8c 0 0 0 0 #x0f #x8d 0 0 0 0)
          for i from 0 do (assert (= byte (aref (body-code-bytes code) i)))))
  ;; Offset zero is bound. Grow the index with numeric labels and
  ;; preserve the identity of two symbols with the same spelling.
  (let* ((*gensym-counter* 42)
         (code (make-body-code)) (a (fresh-label)) (b (fresh-label)))
    (assert (= *gensym-counter* 42))
    (assert (not (eq a b)))
    (assert (and (null (symbol-package a)) (null (symbol-package b))))
    (mark-label code a)
    (dotimes (i 512)
      (octets code 0)
      (mark-label code i))
    (mark-label code b)
    (assert (eql (gethash a (body-code-labels code)) 0))
    (assert (eql (gethash b (body-code-labels code)) 512))
    (assert (not (gethash a (body-code-labels (make-body-code)))))
    (dotimes (i 512)
      (assert (eql (gethash i (body-code-labels code)) (1+ i)))))
  ;; Fill the first buffer exactly, grow past a copy block, then
  ;; copy a partial prefix into a destination with guard bytes.
  (let ((out (make-body-code))
        (dest (make-array 4102 :element-type '(unsigned-byte 8) :initial-element 77)))
    (dotimes (i 32) (octets-4 out 0 1 2 3))
    (assert (= (pc out) 128))
    (assert (= (length (body-code-bytes out)) 128))
    (dotimes (i 993) (octets-4 out 0 1 2 3))
    (assert (= (pc out) 4100))
    (assert (eq dest (copy-code-prefix dest 1 (body-code-bytes out) (pc out))))
    (assert (= (aref dest 0) 77))
    (assert (= (aref dest 4101) 77))
    (dotimes (i 4100) (assert (= (aref dest (1+ i)) (logand i 3)))))
  ;; Cross the initial capacity in the middle of each short write.
  (dolist (width '(2 3 4 5))
    (let ((out (make-body-code)))
      (dotimes (i 127) (octets out i))
      (ecase width
        (2 (octets-2 out 255 0))
        (3 (octets-3 out 255 0 128))
        (4 (octets-4 out 255 0 128 1))
        (5 (octets-5 out 255 0 128 1 254)))
      (assert (= (pc out) (+ 127 width)))
      (assert (= (aref (body-code-bytes out) 126) 126))
      (dotimes (i width)
        (assert (= (aref (body-code-bytes out) (+ 127 i))
                   (nth i '(255 0 128 1 254)))))))
  ;; Compare truncation and sign extension with an independent LDB
  ;; for every emitted byte, including widths beyond a target fixnum.
  (dolist (n '(0 1 -1 255 -256 256 -257 4294967295
               -4611686018427387904 4611686018427387903))
    (dotimes (width 10)
      (let ((out (make-body-code)))
        (little out n width)
        (assert (= (pc out) width))
        (dotimes (i width)
          (assert (= (aref (body-code-bytes out) i) (ldb (byte 8 (* 8 i)) n)))))))
  (let ((code (make-body-code)))
    (octets code #x48 #x83 #xc0 #x02)
    (little code #x1234abcd 4)
    (little code -2 8)
    ;; Use host bignums as an independent oracle for the tagged bytes.
    (dolist (pair '((-4611686018427387904 0) (4611686018427387903 0)
                    (4611686018427387903 -4611686018427387904)
                    (2147483648 1) (0 -1)))
      #+sbcl (little code (* 2 (- (car pair) (second pair))) 8)
      #+egcl (little-tagged-difference code (car pair) (second pair)))
    ;; Share one stub across both sites. The buffer must grow twice.
    (emit-profile code +profile-call+ 7)
    (emit-profile code +profile-call+ 8)
    (emit-profile-stubs code)
    (resolve-short-fixups code (lambda () (error "Profile jump out of reach")))
    (values
     (pc code)
     (loop for i from 0 below (pc code) collect (aref (body-code-bytes code) i))
     ;; Normalize uninterned labels by their bound offsets.
     (loop for (offset kind value) in (body-code-fixups code)
           collect (list offset kind
                         (if (typep value 'fixnum) value
                             (gethash value (body-code-labels code)))))
     (length (body-code-profile-stubs code))
     (list (*) (* 2 3 -4) (* -3 -7) (* -4611686018427387904 1)
           (ldb (byte 8 60) -1) (ldb (byte 8 64) 1)
           (ldb (byte 0 2) -1) (ldb (byte 8 56) -4611686018427387904))
     (let ((x 5)) (list (+) (+ 3) (- 4) (+ x (setf x 6) x) (- x 1 2)))
     (let ((*gensym-counter* 17))
       (list (symbol-name (gensym "L")) (symbol-name (gensym 8))
             (symbol-name (gensym)) *gensym-counter*)))))
