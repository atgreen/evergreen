;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; Only the primary value determines which arm to take.
(defun check-eq-arms (x y)
  (let ((n 0))
    (list (if (if (eq (progn (incf n) x) y) t (progn (incf n) (values nil t)))
              :hit :miss)
          n)))
(list (check-eq-arms :a :a) (check-eq-arms :a :b))

;;; The right operand can change the original left variable.
(defun check-eq-write (x)
  (if (if (eq x (progn (setf x :changed) x)) t (eq x :old)) :hit :miss))
(list (check-eq-write :old) (check-eq-write :changed))

(defun check-eq-keys (ch)
  (case ch
    ((#\Space #\Tab #\λ #\Newline #\Page) :space)
    (otherwise :other)))
(mapcar #'check-eq-keys '(#\Tab #\A #\λ #\Page nil))

(defun check-eq-literals (x)
  (if (if (eq :a x) t (eq x :b)) 1 0))
(mapcar #'check-eq-literals '(:a :b :c))

(defun check-eq-fallback (x)
  (declare (notinline eq))
  (if (if (eq :a x) t (eq x :b)) 1 0))
(mapcar #'check-eq-fallback '(:a :b :c))
