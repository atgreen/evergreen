;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(prin1-to-string (list "a" #\b 1/2 'x :k))
(princ-to-string (list "a" #\b 1/2 'x))
(write-to-string "q")
(write-to-string "q" :escape nil)
(prin1-to-string (vector 1 "two" #\3 (list 4 5)))
(princ-to-string (vector 1 "two" #\3))
(prin1-to-string (list (vector) (vector 'a (vector 'b))))
(prin1-to-string (make-array 4 :element-type 'bit :initial-contents '(1 0 1 1)))
(prin1-to-string (complex 1 2))
(prin1-to-string (complex 1/2 -3))
(with-output-to-string (s) (prin1 "x" s) (print 'y s) (write 'z :stream s) (write "w" :stream s :escape nil))
(prin1 42)
(print "p")
(write 7)
