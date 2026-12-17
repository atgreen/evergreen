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

(defun main ()
  (values (do-count 3.5d0) (loop-count 16) (tag-count 4)
          (starts-high 6) (skips 8) (changes 10) (alternate-entry 7 t) (early 16)
          (let ((x 0)) (dotimes (k 512 x) (incf x (sampled 16 t))))))
