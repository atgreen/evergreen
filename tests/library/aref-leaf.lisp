;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;; T2 reads AREF elements with register operands: the layout dispatch,
;; displacement and index checks run inline. A double-float element is
;; boxed by a cold call that preserves the live registers, and failures
;; leave through the linked handler. Promote, then read every layout.
(progn (defun sum-elements (a n)
         ;; S, A and N stay live in registers across every read.
         (let ((s 0))
           (dotimes (i n s)
             (let ((x (aref a i)))
               (setf s (+ s (if (characterp x) (char-code x) x))))))) t)
(progn (defun pick (a i) (list i (aref a i) i)) t)
(defparameter *simple* (let ((v (make-array 8))) (dotimes (i 8 v) (setf (svref v i) (* i i)))))
(loop repeat 3000 for r = (sum-elements *simple* 8) finally (return r))
(loop repeat 3000 for r = (pick *simple* 3) finally (return r))
;; Give the compiler worker time to install the T2 bodies.
(sleep 1)
(loop repeat 3000 for r = (sum-elements *simple* 8) finally (return r))
(loop repeat 3000 for r = (pick *simple* 3) finally (return r))
(sum-elements *simple* 8)
(sum-elements "Hello, world" 12)
(sum-elements (coerce '(#\a #\LATIN_SMALL_LETTER_E_WITH_ACUTE #\GREEK_SMALL_LETTER_ALPHA) 'string) 3)
(sum-elements (make-array 5 :element-type '(unsigned-byte 8) :initial-contents '(1 2 3 250 255)) 5)
(sum-elements (make-array 6 :element-type 'bit :initial-contents '(1 0 1 1 0 1)) 6)
(sum-elements (make-array 3 :element-type 'double-float :initial-contents '(1.5d0 2.25d0 -0.75d0)) 3)
(let ((v (make-array 4 :adjustable t :fill-pointer 3 :initial-contents '(10 20 30 40))))
  (vector-push-extend 50 v)
  (list (sum-elements v 4) (pick v 3)))
(let* ((base (make-array 10 :initial-contents '(0 1 2 3 4 5 6 7 8 9)))
       (d (make-array 4 :displaced-to base :displaced-index-offset 5)))
  (list (sum-elements d 4) (pick d 0) (pick d 3)))
(pick (make-array 2 :element-type 'double-float :initial-contents '(3.5d0 -1d300)) 1)
(handler-case (pick *simple* 8) (error () :bounds))
(handler-case (pick *simple* -1) (error () :bounds))
(handler-case (pick *simple* :x) (error () :index))
(handler-case (pick 42 0) (error () :type))
;; AREF ignores the fill pointer.
(pick (make-array 3 :fill-pointer 1 :initial-element 7) 2)
