;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
;;; GitHub #2084. A binding whose name is also an operator is not a call.
(loop for > in '(1 2) collect >)
(loop for < in '(1 2) collect <)
(loop for >= in '(1 2) collect >=)
(loop for <= in '(1 2) collect <=)
(loop for (> b) in '((1 2) (3 4)) collect b)
(loop with > = 5 repeat 1 collect >)
(loop for ((> sp l1) lines (blank)) in '(((1 2 3) 4 (5))) collect (list > sp l1 lines blank))
(loop for (setq setf incf decf endp) in '((1 2 3 4 5)) collect (list setq setf incf decf endp))
(loop for > below 3 when (> > 0) collect >)
