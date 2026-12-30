;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;; Several workers update both words of the same cell. The CDR is the
;; only path to the newest pair when the next collection starts.
(defun contend (cell collectp)
  (dotimes (i 10000)
    (egcl-ext:atomic-incf (car cell))
    (loop for old = (cdr cell)
          for new = (cons (1+ (car old)) nil)
          until (eq old (egcl-ext:cas (cdr cell) old new)))
    (when (and collectp (zerop (mod i 1000)))
      (egcl-ext:gc :full (zerop (mod i 3000)))))
  :done)
(let ((cell (cons 0 (list 0))))
  (egcl-ext:gc :full t)
  (let ((threads (loop for n below 4
                       collect (let ((collectp (zerop n)))
                                 (egcl-thread:make-thread
                                  (lambda () (contend cell collectp)))))))
    (format t "~S~%" (mapcar #'egcl-thread:join-thread threads)))
  (egcl-ext:gc :full t)
  (format t "~S~%" cell))
