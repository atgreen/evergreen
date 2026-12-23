;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; Loaded into both the bootstrap world and the target sequence library.
(defun %size (n)
  (%require (typep n '(integer 0 4294967293)))
  n)

(defun %lookup-case (c pairs)
  ;; Each key is followed by its mapping. The shared step list works
  ;; in both directions because only reversible pairs are admitted.
  (let ((code (char-code c)) (low -2))
    (dolist (step (%case-steps))
      (let ((i (+ low step)))
        (when (typep (- (length pairs) i) '(integer 1 1114111))
          (let ((key (char-code (char pairs i))))
            (when (eq key code) (return-from %lookup-case (char pairs (+ i 1))))
            (when (typep (- code key) '(integer 1 1114111)) (setf low i))))))
    c))

(defun %char-upcase (c)
  (let ((code (char-code c)))
    (cond ((typep code '(integer 97 122))
           (values (code-char (- code 32))))
          ((typep code '(integer 0 127)) c)
          (t (%lookup-case c (%uppercase-pairs))))))

(defun %char-downcase (c)
  (let ((code (char-code c)))
    (cond ((typep code '(integer 65 90))
           (values (code-char (+ code 32))))
          ((typep code '(integer 0 127)) c)
          (t (%lookup-case c (%lowercase-pairs))))))

(defun %string-equal (left right &key (start1 0) end1 (start2 0) end2)
  (let* ((a (string left)) (b (string right))
         (stop1 (or end1 (length a))) (stop2 (or end2 (length b))))
    (%size (- (length a) (%size stop1)))
    (%size (- (length b) (%size stop2)))
    (unless (eq (%size (- stop1 (%size start1))) (%size (- stop2 (%size start2))))
      (return-from %string-equal nil))
    (loop while (not (eq start1 stop1)) do
      (progn
        (unless (eq (%char-upcase (char a start1)) (%char-upcase (char b start2)))
          (return-from %string-equal nil))
        (setf start1 (+ start1 1) start2 (+ start2 1))))
    t))

(defun %convert-case (designator start end upper)
  (let* ((text (string designator)) (n (length text)) (stop (or end n)))
    #+egcl
    (when (and (eq start 0) (eq stop n))
      (let ((copy (if upper (egcl-prim:try-string-slice :uppercase text 0 n)
                           (egcl-prim:try-string-slice :lowercase text 0 n))))
        (when copy (return-from %convert-case copy))))
    (%size (- n (%size stop)))
    (%size (- stop (%size start)))
    ;; A case mapping can widen a Latin-1 character, e.g. ÿ to Ÿ.
    (let ((result (replace (make-string n) text)))
      (loop while (not (eq start stop)) do
        (setf (char result start) (if upper (%char-upcase (char text start))
                                     (%char-downcase (char text start)))
              start (+ start 1)))
      result)))

(defun %string-upcase (designator &key (start 0) end)
  (%convert-case designator start end t))

(defun %string-downcase (designator &key (start 0) end)
  (%convert-case designator start end nil))
