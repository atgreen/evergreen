;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(let ((a (make-random-state))) (dotimes (i 13) (random 64 a)) (let ((b (with-standard-io-syntax (read-from-string (write-to-string a :readably t))))) (loop repeat 120 always (= (random 1000 a) (random 1000 b)))))
(let ((x 4) (ys '(5 6))) `#(,x ,@ys #((,x) ,@ys)))
(let ((*print-array* nil) (*print-readably* nil)) (subseq (prin1-to-string #*110) 0 2))
(let ((*print-array* nil)) (read-from-string (write-to-string #*110 :readably t)))
(let ((*print-readably* nil)) (prin1-to-string #\Space))
