;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;; T2 keeps values that live across a call in colored spill slots, not
;; their homes. The call's root map must name those slots, so heap values
;; survive collections inside the callee and are reloaded intact.
(progn (defun churn (n) (let (l) (dotimes (i n (length l)) (push (make-list 8 :initial-element i) l)))) t)
(progn (defun keep-across (a b n)
         (let* ((x (list a b)) (y (cons b a)) (z (make-string 3 :initial-element #\k))
                (k (churn n)) (w (vector x y)))
           (churn n)
           (list x y z k (svref w 0) (churn n) (car y) (cdr y) (length z)))) t)
(loop repeat 2000 for r = (keep-across 1 2 4) finally (return r))
;; Give the compiler worker time to install the T2 body.
(sleep 1)
(loop repeat 2000 for r = (keep-across 1 2 4) finally (return r))
(keep-across 'p 'q 20000)
(keep-across "s" 1/2 50000)
;; The same values cross several calls and a loop around another call.
(progn (defun chain-across (v n)
         (let ((head (list :head v)) (acc nil))
           (dotimes (i n)
             (push (churn 50) acc)
             (setf head (cons i head)))
           (list (length acc) (subseq head 0 3) (car (last head)) (cadr (last head 2))))) t)
(loop repeat 300 for r = (chain-across :v 5) finally (return r))
(chain-across "value" 400)
