;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; One source for the host oracle and the native template fixtures.
(defun escape (tag)
  (throw tag (values 1 (cons 2 nil) 3 (cons 4 nil) 5)))

(defun protect (tag)
  (unwind-protect (escape tag)
    (clean)
    (catch tag (escape tag))
    (clean)))

(defun receive (tag)
  (catch tag (protect tag)))

(defun replace-exit (tag)
  (unwind-protect (escape tag)
    (clean)
    (throw tag (values 9 8 7 6))))

(defun replacement-exit (tag)
  (catch tag (replace-exit tag)))

(defun local-result (tag)
  (unwind-protect (values 11 22 33 44)
    (catch tag (escape tag))
    (clean)))

(defun abandon-result (tag)
  (catch tag (multiple-value-prog1 (values 9 8 7 6) (escape tag))))

(defun select-inner (tag)
  (catch tag (+ 10 (catch tag (escape tag)))))

(defun relocate-tag (tag)
  (catch tag (clean) (throw tag (values tag 8))))

(defun tag-order (tag)
  (catch tag (throw tag (setf tag 11))))

(defun compare-tags (a b)
  (catch a (throw b 37)))

(defun empty-exit (tag)
  (catch tag (unwind-protect (throw tag (values)) (clean))))

(defun cleanup-order (tag)
  (let ((x 1))
    (catch tag
      (unwind-protect
           (unwind-protect (throw tag 7) (setf x (+ x x)))
        (setf x (+ x 9))))
    x))

(defun block-exit ()
  (block out
    (unwind-protect (return-from out (values 10 20 30 (cons 40 nil)))
      (clean))
    -1))

(defun shadow-block ()
  (block same
    (+ 5 (block same (return-from same 7)))))

(defun go-order ()
  (let ((x 1) (again 1))
    (tagbody
     top
       (unwind-protect (go finish) (setf x (+ x 3)) (clean))
       (setf x 99)
     finish
       (if again (progn (setf again nil) (go top))))
    x))

(defun replace-go ()
  (block end
    (tagbody
       (unwind-protect (go bad)
         (return-from end 55))
     bad)
    99))
