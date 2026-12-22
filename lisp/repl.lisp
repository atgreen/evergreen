;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; Native helpers loaded in EGCL-PACKAGES for interactive sessions only.
;;; New reader symbols must refer to the same packages as old compiled code.
(defun %extend-registry (rows)
  (dolist (row rows)
    (let* ((name (first row))
           (pkg (or (find-package name)
                    (make-package name :nicknames (second row) :use (third row)))))
      (when (sixth row) (setf (gethash (cons pkg t) (%registry-docs *registry*)) (sixth row)))
      (when (fifth row) (setf (%package-shadows pkg) (fifth row)))
      (dolist (item (fourth row))
        (when (second item)
          (setf (gethash (cdddr item) (%registry-homes *registry*)) pkg))
        (setf (%package-present-snapshot pkg) nil)
        (setf (gethash (first item) (%package-entries pkg)) (cddr item))))))

(declaim (special * ** *** *standard-output* *transcript* *reader-package*))
(defun %results (&rest results)
  (setf *** **)
  (setf ** *)
  (setf * (car results))
  ;; Preserve the package object in history. The CLI currently displays
  ;; its canonical name until the full Lisp printer is available.
  (values-list (mapcar (lambda (v) (if (packagep v) (package-name v) v)) results)))
