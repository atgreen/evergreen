;;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package :bench-app)

;; Count grid samples inside a counterclockwise convex polygon.
;; First rasterize in integer coordinates, then switch to subpixel samples.
(defun orientation (ax ay bx by x y)
  (- (* (- bx ax) (- y ay)) (* (- by ay) (- x ax))))

(defun inside-p (vertices x y)
  (let ((end (length vertices)))
    (do ((i 2 (+ i 2))) ((>= i end) t)
      (when (minusp (orientation (svref vertices (- i 2)) (svref vertices (1- i))
                                 (svref vertices i) (svref vertices (1+ i)) x y))
        (return nil)))))

(defun coverage (vertices offset)
  (let ((count 0))
    (dotimes (y 128 count)
      (dotimes (x 128)
        (when (inside-p vertices (+ x offset) (+ y offset))
          (incf count))))))

(defun integer-grid ()
  (unless (= 6144 (coverage #(16 32 111 32 111 95 16 95 16 32) 0))
    (error "Incorrect integer coverage")))

(defun run ()
  (dotimes (i 12)
    (unless (= 6144 (coverage #(16d0 32d0 112d0 32d0 112d0 96d0 16d0 96d0 16d0 32d0) 0.5d0))
      (error "Incorrect subpixel coverage"))))
