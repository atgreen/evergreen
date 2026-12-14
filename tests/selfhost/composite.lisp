;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun composite-probe ()
    (let* ((a (make-string-output-stream))
           (b (make-string-output-stream))
           (fan (make-broadcast-stream a (make-broadcast-stream b)))
           (first (make-string-input-stream " λ"))
           (second (make-string-input-stream "b
c"))
           (in (make-concatenated-stream (make-string-input-stream "") first second
                                         (make-string-input-stream "de")))
           (buffer (copy-seq ".....")))
      (list (with-open-stream (empty (make-concatenated-stream))
              (read-char empty nil :eof))
            (with-open-stream (empty (make-broadcast-stream))
              (write-string "discard" empty) (finish-output empty))
            (typep in 'concatenated-stream) (typep fan 'broadcast-stream)
            (length (broadcast-stream-streams fan))
            (eql (peek-char t in) #\λ) (eq first (car (concatenated-stream-streams in)))
            (multiple-value-list (read-line in))
            (read-sequence buffer in :start 1) buffer
            (read-char in nil :end) (concatenated-stream-streams in)
            (multiple-value-list (with-open-stream (s in) (values (input-stream-p s) 2)))
            (open-stream-p in) (open-stream-p first)
            (catch 'done
              (with-open-stream (s fan)
                (write-string "ok" s)
                (force-output s)
                (throw 'done :exit)))
            (open-stream-p fan) (open-stream-p a)
            (get-output-stream-string a) (get-output-stream-string b)))))
(defmacro compile-composite (&optional before after)
  (declare (ignore before))
  "Check declarations on either side of the docstring."
  (declare (ignore after))
  (list 'quote (composite-probe)))
(defun main () (values (compile-composite) (composite-probe)))
