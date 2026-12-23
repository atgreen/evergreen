;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(handler-case (funcall) (program-error () :caught))
(handler-case (apply) (program-error () :caught))
(let ((n 0)) (handler-case (apply (progn (incf n) #'list)) (program-error () n)))
(handler-case (funcall #'apply #'cons) (program-error () :caught))
