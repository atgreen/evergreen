;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
;;; Mapping functions reject atoms and dotted lists with a TYPE-ERROR that
;;; names the offending value; failed library checks report their datum.
(handler-case (maplist #'list 5) (type-error (e) (list :te (type-error-datum e) (type-error-expected-type e))))
(handler-case (maplist #'list '(1 2 . 3)) (type-error (e) (list :te (type-error-datum e) (type-error-expected-type e))))
(handler-case (mapl #'list '(1 . 3)) (type-error (e) (list :te (type-error-datum e) (type-error-expected-type e))))
(handler-case (mapcon #'list 'a) (type-error (e) (list :te (type-error-datum e) (type-error-expected-type e))))
(handler-case (maplist #'list '(1 2) 7) (type-error (e) (list :te (type-error-datum e) (type-error-expected-type e))))
(handler-case (maplist #'list '(1 2) '(1 . 7)) (type-error (e) (list :te (type-error-datum e) (type-error-expected-type e))))
(handler-case (mapcar #'list 5) (type-error (e) (list :te (type-error-datum e) (type-error-expected-type e))))
(handler-case (mapcar #'list '(1 . 5)) (type-error (e) (list :te (type-error-datum e) (type-error-expected-type e))))
(handler-case (mapcan #'list 5) (type-error (e) (list :te (type-error-datum e) (type-error-expected-type e))))
(handler-case (mapc #'list 5) (type-error (e) (list :te (type-error-datum e) (type-error-expected-type e))))
(maplist #'list '(1 2) '(a b c))
(mapl #'list nil)
(mapcon #'copy-list '(1 2 3))
(handler-case (byte 8 -1) (type-error (e) (type-error-datum e)))
(handler-case (funcall 'byte 'a 0) (type-error (e) (type-error-datum e)))
