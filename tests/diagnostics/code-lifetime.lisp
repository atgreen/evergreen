;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(defvar *saved-adders* nil)

(defun check-adders ()
  (dolist (pair *saved-adders*)
    (assert (= (funcall (cdr pair) 1) (1+ (car pair))))))

(defun compile-adders (start count)
  (dotimes (i count)
    (let* ((n (+ start i))
           (f (compile nil `(lambda (x) (+ x ,n)))))
      (assert (= (funcall f 1) (1+ n)))
      (when (and (< start 3000) (= i 23))
        (push (cons n f) *saved-adders*))))
  (compile 'latest-adder `(lambda (x) (+ x ,start)))
  (assert (= (latest-adder 5) (+ 5 start))))

(defun sample-code (batch)
  (egcl-ext:gc :full t)
  (check-adders)
  (let ((snapshot (egcl-ext:memory-snapshot)))
    (format t "SAMPLE ~D ~D ~D ~D ~D~%" batch
            (getf snapshot :code-bodies)
            (getf snapshot :native-code-bytes)
            (getf snapshot :jit-metadata-bytes)
            (getf snapshot :live-at-last-major-bytes)))
  (finish-output)
  (read-line))

(compile-adders 0 100)
(sample-code 0)
(loop for batch from 1 to 6
      do (compile-adders (* batch 1000) 1000)
         (sample-code batch))
(assert (= (length *saved-adders*) 3))
(assert (= (latest-adder 1) 6001))
(write-line "PASS saved adders")
