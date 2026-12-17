;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(defun do-count (n)
  (do ((i 0 (1+ i))) ((>= i n) i)))

(defun loop-count (n)
  (loop for i below n finally (return i)))

(defun tag-count (n)
  (let ((i 0))
    (tagbody
     again
       (if (eq i n) (return-from tag-count i))
       (setq i (+ i 1))
       (go again))))

(defun starts-high (n)
  (do ((i 3 (1+ i))) ((>= i n) i)))

(defun skips (n)
  (do ((i 0 (+ i 2))) ((>= i n) i)))

(defun changes (n)
  (do ((i 0 (1+ i))) ((>= i n) i)
    (when (eq i 1) (setq i 5))))

(defun alternate-entry (n skip)
  (let ((i 0))
    (tagbody
       (when skip (go step))
     again
       (when (>= i n) (go done))
     step
       (incf i)
       (go again)
     done)
    i))

(defun sampled (n again)
  (do ((i 0 (1+ i))) ((>= i n) i)
    (when (and (eq i 0) again) (sampled 2 nil))))

(defun early (n)
  (do ((i 0 (1+ i))) ((>= i n) i)
    (when (eq i 3) (return-from early i))))

(defun reverse-eq (n)
  (let ((i 7))
    (tagbody
     again
       (if (eq n i) (return-from reverse-eq i))
       (incf i 3)
       (go again))))

(defun wide (n)
  (do ((i 4611686018427387855 (+ i 3))) ((>= i n) i)))

(defun stride-sampled (n again)
  (do ((i 20 (+ i 5))) ((>= i n) i)
    (when (and (eq i 20) again) (stride-sampled 25 nil))))

(defun beyond-fixnum (n)
  (do ((i 4611686018427387855 (+ i 3))) ((>= i n) i)))

(defun too-high (n)
  (do ((i 4611686018427387900 (+ i 3))) ((>= i n) i)))

(defun two-runs ()
  (let ((short (do ((i 100 (+ i 10))) ((>= i 130) i))))
    (do ((j 1 (+ j 2))) ((>= j 33) (+ short j)))))

(defun crosses-zero (n)
  (do ((i -5 (+ i 2))) ((>= i n) i)))

(defun negative-start (n)
  (do ((i -1 (+ i 2))) ((>= i n) i)))

(defun descending (n)
  (do ((i 6 (- i 3))) ((>= n i) i)))

(defun long-descent (n)
  (do ((i 20 (- i 5))) ((>= n i) i)))

(defun descending-eq (n)
  (let ((i -100))
    (tagbody
     again
       (if (eq n i) (return-from descending-eq i))
       (decf i 10)
       (go again))))

(defun wide-negative (n)
  (do ((i -4611686018427387856 (- i 3))) ((>= n i) i)))

(defun below-fixnum (n)
  (do ((i -4611686018427387856 (- i 3))) ((>= n i) i)))

(defun too-low (n)
  (do ((i -4611686018427387900 (- i 3))) ((>= n i) i)))

(defun main ()
  (values (do-count 3.5d0) (loop-count 16) (tag-count 4)
          (starts-high 6) (skips 8) (changes 10) (alternate-entry 7 t) (early 16)
          (let ((x 0)) (dotimes (k 512 x) (incf x (sampled 16 t))))
          (reverse-eq 7) (wide 4611686018427387867)
          (let ((x 0)) (dotimes (k 512 x) (incf x (stride-sampled 100 t))))
          (beyond-fixnum (+ 4611686018427387903 1)) (too-high 0) (two-runs)
          (crosses-zero 3) (negative-start -1) (descending -3) (long-descent -60)
          (descending-eq -140) (wide-negative -4611686018427387868)
          (below-fixnum (1- -4611686018427387904)) (too-low 0)))
