;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(defun read-current ()
  (declare (special current))
  current)

(defun set-current (word)
  (declare (special current))
  (setf current word))

(defun install-pair (value)
  (declare (special current))
  (setf current (cons value nil))
  0)

(defun note-current ()
  (declare (special trail))
  (setf trail (cons (read-current) trail)))

(defun leave-bound (current)
  (declare (special current))
  (unwind-protect (throw 1 (values current 20 30 40))
    (clean)
    (note-current)))

(defun observe-unwind (current trail)
  (declare (special current trail))
  (catch 1
    (unwind-protect (leave-bound 4)
      (clean)
      (note-current)))
  (values current trail))

(defun normal-shadow ()
  (let ((current 8))
    (declare (special current))
    (set-current 10)
    (values (read-current) current)))

(defun parallel-bind ()
  (let ((current 22) (other (read-current)))
    (declare (special current))
    (values current other)))

(defun sequential-bind ()
  (let* ((current 22) (other (read-current)))
    (declare (special current))
    (values current other)))

(defun nested-roots ()
  (let ((current nil) (saved nil))
    (declare (special current))
    (install-pair 33)
    (let ((current nil))
      (declare (special current))
      (install-pair 44)
      (clean)
      (setf saved (read-current)))
    (values (read-current) saved)))

(defun escape-unmatched (current)
  (declare (special current))
  (throw 99 current))

(defun lexical-unwind (current trail)
  (declare (special current trail))
  (tagbody
     (let ((current 6))
       (declare (special current))
       (unwind-protect (go done) (note-current)))
   done
     (note-current))
  (block finish
    (let ((current 7))
      (declare (special current))
      (unwind-protect (return-from finish nil)
        (clean)
        (note-current))))
  (note-current)
  trail)
