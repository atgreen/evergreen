;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(block out (catch 'inside (return-from out (values 1 2 3 4 5))) :wrong)
(block out (catch 'inside (return-from out (values))) :wrong)
(block out (catch 'one (catch 'two (return-from out (values :left :right)))) :wrong)
(block out (catch 'one (return-from out (throw 'one :caught))) :continued)
(catch 'same (block out (catch 'same (return-from out :next))) (throw 'same :outer))
(let ((n 0)) (tagbody next (catch 'inside (incf n) (when (< n 3) (go next)))) n)
(catch 'outer (tagbody (catch 'a (catch 'b (go end))) (throw 'outer :bad) end) (throw 'outer :good))
(let ((clean nil)) (list (block out (catch 'tag (unwind-protect (return-from out :exit) (setq clean t)))) clean))
(let ((x 42)) (declare (special x)) (list (block out (catch 'tag (let ((x 7)) (declare (special x)) (return-from out x)))) x))
(block out (catch 'inner (funcall (lambda () (return-from out :captured)))) :wrong)
(let ((n 0)) (multiple-value-list (block out (catch 'a (catch 'b (return-from out (unwind-protect (values 2 3) (incf n))))))))
(let ((n 0)) (catch 'outer (block out (catch 'inner (return-from out (throw 'outer (incf n))))) :bad))
