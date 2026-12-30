;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;; The out-of-line <, >, <= and >= entries, reached through function objects.
(mapcar (lambda (f) (list (funcall f 1) (funcall f 1 2) (funcall f 2 1) (funcall f 2 2))) (list #'< #'> #'<= #'>=))
(mapcar (lambda (f) (list (apply f '(1 2 3)) (apply f '(3 2 1)) (apply f '(1 1 2)) (apply f '(2 1 1)) (apply f '(1 3 2)))) (list #'< #'> #'<= #'>=))
(mapcar (lambda (f) (list (funcall f 1/2 0.75 1d0) (funcall f (expt 2 70) 1.5 -1/3))) (list #'< #'> #'<= #'>=))
(sort (list 3 1/2 2.5 -1 (expt 2 64)) #'<)
(sort (list 3 1/2 2.5 -1 (expt 2 64)) #'>=)
(handler-case (funcall #'< #c(1 2)) (type-error () :type-error))
(handler-case (funcall #'>= 1 'a) (type-error () :type-error))
(handler-case (apply #'<= 1 2 '(x)) (type-error () :type-error))
