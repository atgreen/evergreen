;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(loop for name in '(cond setq and quote) collect (and (fboundp name) (progn (fdefinition name) (symbol-function name) t)))
(handler-case (fdefinition '(setf cond)) (undefined-function () :undefined))
(let ((n 0)) (fdefinition (progn (incf n) 'setq)) n)
