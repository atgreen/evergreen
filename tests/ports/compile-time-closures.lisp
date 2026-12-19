;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; COMPILE-FILE releases its session's tables once the FASL is written,
;;; so a program built and saved in one process does not keep them
;;; (eg2-1c77). Code compiled at compile time outlives the session: here
;;; a closure kept in a global variable calls, by name, a function defined
;;; only at compile time, and tests and reads a structure defined in the
;;; file, including an instance of a structure that includes it (a layout
;;; the closure's code did not see). It runs after COMPILE-FILE returns,
;;; before and after loading the FASL. tests/ports/run.sh expects
;;; COMPILE-TIME-CLOSURES-PASS.
(defpackage :compile-time-closures-test (:use :cl))
(in-package :compile-time-closures-test)

(defvar *source* "target/compile-time-closures-source.lisp")
(defvar *fasl* (merge-pathnames "target/compile-time-closures.fasl"))
(with-open-file (out *source* :direction :output :if-exists :supersede)
  (write-string "(defpackage :ctc2-probe (:use :cl))
(in-package :ctc2-probe)
(eval-when (:compile-toplevel :load-toplevel :execute)
  (defstruct cell value)
  (defstruct (big-cell (:include cell)) extra))
(eval-when (:compile-toplevel)
  (defun twice (x) (* 2 x))
  (setf (get 'cell :probe)
        (lambda (c) (if (cell-p c) (funcall 'twice (cell-value c)) :not-a-cell))))
" out))

(defun probe (value)
  (let ((fn (get (find-symbol "CELL" "CTC2-PROBE") :probe))
        (make (find-symbol "MAKE-BIG-CELL" "CTC2-PROBE")))
    (list (funcall fn (if (fboundp make) (funcall make :value value) (vector value)))
          (funcall fn 'other))))

(let ((ok nil))
  (unwind-protect
       (let* ((failure (nth-value 2 (compile-file *source* :output-file *fasl*)))
              (before (probe 3)))
         (load *fasl*)
         (let ((after (probe 4)))
           (setf ok (and (not failure)
                         (equal before '(:not-a-cell :not-a-cell))
                         (equal after '(8 :not-a-cell))))
           (unless ok (format t "~S ~S ~S~%" failure before after))))
    (delete-file *source*)
    (when (probe-file *fasl*) (delete-file *fasl*)))
  (format t "~&COMPILE-TIME-CLOSURES-~:[FAIL~;PASS~]~%" ok))
