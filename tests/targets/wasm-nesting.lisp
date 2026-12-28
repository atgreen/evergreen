;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; Nest random control graphs with WASM-ASSEMBLE and say what each body
;;; must return. wasm-nesting.mjs runs the bodies.
;;; sbcl --script wasm-nesting.lisp ABI.LISP COUNT SEED OUTPUT
(load (second sb-ext:*posix-argv*))
(load "../../compiler/core.lisp")
(load "../../compiler/template.lisp")
(load "../../compiler/wasm.lisp")
(in-package #:egcl.abi)

;;; A program is a list of steps, each one of
;;;   (:label N) (:jump N) (:if BIT N) (:when BIT (:if BIT N) (:jump N))
;;;   (:work K) or (:site K).
;;; $VAL is a hash of the path and drives the tests. $T1 is the fuel.
(defun random-program (size)
  (let ((labels (1+ (random (max 1 (floor size 4))))) (steps nil))
    (flet ((test-bit () (random 24)) (target () (random labels)))
      (dotimes (i size)
        (push (ecase (random 7)
                ((0 1) (list :work (1+ (random 1000))))
                (2 (list :jump (target)))
                ((3 4) (list :if (test-bit) (target)))
                (5 (list :when (test-bit) (list :if (test-bit) (target))
                         (if (zerop (random 2)) (list :jump (target)) (list :work 7))))
                (6 (list :site (1+ (random 1000)))))
              steps))
      (dotimes (n labels)
        (let ((at (random (1+ (length steps)))))
          (setf steps (append (subseq steps 0 at) (list (list :label n)) (nthcdr at steps)))))
      steps)))

(defun mix (hash k) (ldb (byte 32 0) (+ (* 31 hash) k)))

(defun simulate (program hash site)
  "The value the body returns when it starts at SITE, or at the top."
  (let ((code (coerce program 'simple-vector)) (pc 0) (fuel 200))
    (when site
      (setf pc (1+ (nth site (loop for step across code for i from 0
                                   when (eq (car step) :site) collect i)))))
    (labels ((jump (n) (setf pc (position (list :label n) code :test #'equal))
               (when (minusp (decf fuel)) (return-from simulate hash)))
             (run (step)
               (destructuring-bind (op &optional a b &rest more) step
                 (ecase op
                   (:label nil)
                   ((:work :site) (setf hash (mix hash a)) nil)
                   (:jump (jump a) t)
                   (:if (when (logbitp a hash) (jump b) t))
                   (:when (when (logbitp a hash) (or (run b) (run (first more)))))))))
      (loop while (< pc (length code)) do
        (unless (run (svref code pc)) (incf pc)))
      hash)))

(defun emit-program (program)
  (let* ((c (make-wasm-code :runtime-ok t :frame 0)) (out (fresh-label))
         (names (make-hash-table)))
    (labels ((name (n) (or (gethash n names) (setf (gethash n names) (fresh-label))))
             (mix (k)
               (wasm c (:set $val (:and (:add (:mul $val 31) (:const k)) #xffffffff))))
             (fuel () (wasm c (:set $t1 (:sub $t1 1)) (:br-if out (:lt-s $t1 0))))
             (run (step)
               (destructuring-bind (op &optional a b &rest more) step
                 (ecase op
                   (:label (wasm c (:label (name a))))
                   (:work (mix a))
                   (:site (mix a) (wasm-resume-point c))
                   (:jump (fuel) (wasm c (:br (name a))))
                   (:if (wasm c (:when (:nonzero (:and $val (:const (ash 1 a))))
                                  (:lisp (fuel) (wasm c (:br (name b)))))))
                   (:when (wasm c (:when (:nonzero (:and $val (:const (ash 1 a))))
                                    (:lisp (run b) (run (first more))))))))))
      ;; Arguments: the hash, then -1 or a resume point.
      (wasm c (:set $val $a0) (:set $t1 200)
            (:when (:ge-s $a1 0) (:lisp (wasm-resume c)) (:lisp (octets c 0))))
      (mapc #'run program)
      (wasm c (:label out) (:return $val))
      (wasm-assemble c 0 0)
      (subseq (body-code-bytes c) 8 (pc c)))))

;; Drop steps for as long as the program still cannot be emitted.
(defun shrink (program)
  (flet ((fails (p) (handler-case (progn (emit-program p) nil)
                      (error (e) (not (search "Undefined" (princ-to-string e)))))))
    (loop for smaller = (loop for step in program
                              for p = (remove step program :test #'eq :count 1)
                              when (fails p) return p)
          while smaller do (setf program smaller))
    program))

(destructuring-bind (count seed output) (cddr sb-ext:*posix-argv*)
  (setf *random-state* (sb-ext:seed-random-state (parse-integer seed)))
  (with-open-file (out output :direction :output :if-exists :supersede)
    (dotimes (i (parse-integer count))
      (let* ((program (random-program (+ 3 (random 60))))
             (sites (count :site program :key #'car))
             (body (handler-case (emit-program program)
                     (error (e)
                       (format t "Cannot nest ~S~%~A~%" (shrink program) e)
                       (sb-ext:exit :code 1)))))
        ;; HEX, then HASH SITE RESULT for each run.
        (format out "~(~{~2,'0x~}~)" (coerce body 'list))
        (dotimes (k 6)
          (let ((hash (random (ash 1 32)))
                (site (when (and (plusp sites) (oddp k)) (random sites))))
            (format out " ~D ~D ~D" hash (or site -1) (simulate program hash site))))
        (terpri out)))))
