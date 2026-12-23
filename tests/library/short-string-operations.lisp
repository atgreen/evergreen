;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; Compare the buffer boundaries, non-ASCII fallback and result ownership.
(loop for n in '(0 1 15 16 17 63 64 65 1025) always (let ((s (make-string-output-stream))) (dotimes (i n) (write-char (if (oddp i) #\λ #\A) s)) (let ((out (get-output-stream-string s))) (write-char #\z s) (and (= (length out) n) (loop for i below n always (char= (char out i) (if (oddp i) #\λ #\A))) (string= "z" (get-output-stream-string s)) (string= "" (get-output-stream-string s))))))
(let ((s (make-string-input-stream (copy-seq "x  Aλz") 1 5))) (list (char-code (peek-char nil s)) (char-code (peek-char t s)) (peek-char #\A s) (read-char s) (char-code (read-char s)) (peek-char nil s nil :eof) (read-char s nil :eof)))
(let ((s (make-string-input-stream (copy-seq "hello")))) (close s) (handler-case (read-char s) (stream-error () :closed)))
(let ((s (make-string-output-stream))) (close s) (handler-case (write-char #\A s) (stream-error () :closed)))
(loop for n in '(0 1 4 63 64 65) always (let* ((s (make-string n :initial-element #\a)) (up (string-upcase s)) (part (subseq s 0)) (joined (apply #'concatenate 'string (list "" s "")))) (when (plusp n) (setf (char s 0) #\x)) (and (every (lambda (c) (char= c #\A)) up) (every (lambda (c) (char= c #\a)) part) (string= joined part) (= (length up) (length part) n))))
(list (string-upcase "aBλz") (string-downcase "ABC" :start 1) (subseq "aλb" 1 2) (subseq (copy-seq "a😀b") 1 2))
(let ((s (make-array 8 :element-type 'character :initial-element #\b :fill-pointer 3))) (list (subseq s 1) (string-upcase s) (apply #'concatenate 'string (list "" s ""))))
(loop for args in '((-1 2) (1 0) (0 4) (1 1.0)) collect (handler-case (subseq "abc" (first args) (second args)) (error () :error)))
;;; Identity hits and exhaustion, NIL entries, a slow tail, and boxed numbers.
(let* ((p (cons #\a #\b)) (xs (list nil p (cons #\a #\b)))) (list (eq p (assoc #\a xs)) (eq p (rassoc #\b xs)) (rassoc #\a xs) (assoc nil xs)))
(loop for n in '(0 1 63 64 65 200) always (let* ((p (cons :x :y)) (xs (append (make-list n :initial-element '(1 . 2)) (list p)))) (and (eq p (assoc :x xs)) (eq p (rassoc :y xs)) (not (rassoc 0 xs)))))
(let ((x (expt 2 87))) (rassoc (1+ x) (list (cons :big (1+ x)))))
