;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
;;; CLOSE :ABORT T deletes a file the stream created, and a normal close
;;; replaces or appends (GitHub #1003). SBCL loses the old file on an
;;; aborted :SUPERSEDE, so tests/asdf/close-abort.py checks that case.
(progn
  (defun close-test-path (label) (format nil "/tmp/egcl-close-abort-~(~a~).txt" label))
  (defun close-test-contents (path)
    (if (probe-file path) (with-open-file (s path) (or (read-line s nil) :empty)) :no-file))
  (defun close-test (label if-exists abort)
    (let ((path (close-test-path label)))
      (when (probe-file path) (delete-file path))
      (unless (eq if-exists :new)
        (with-open-file (s path :direction :output :if-exists :supersede) (write-line "old" s)))
      (ignore-errors
        (let ((s (if (eq if-exists :new) (open path :direction :output)
                     (open path :direction :output :if-exists if-exists))))
          (unwind-protect (progn (write-line "new" s) (when abort (error "boom")))
            (close s :abort abort))))
      (prog1 (close-test-contents path) (when (probe-file path) (delete-file path)))))
  t)
(mapcar (lambda (mode) (close-test (string mode) mode t)) '(:new :rename-and-delete))
(mapcar (lambda (mode) (close-test (string mode) mode nil)) '(:new :supersede :rename-and-delete))
(list (close-test "append-abort" :append t) (close-test "append" :append nil))
