(in-package :cl-user)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun check-dummy-links ()
    (let* ((original 'dummy-source)
           (before (uiop/package::dummy-symbol original))
           (copy (uiop/package::get-dummy-symbol original)))
      (multiple-value-bind (same reason) (uiop/package::get-dummy-symbol original)
        (list (eq before nil) (eq copy same) (eq reason 'uiop/package::replaced-by)
              (eq (cdr (uiop/package::dummy-symbol copy)) original)
              (eq (car (uiop/package::dummy-symbol copy)) 'uiop/package::replacing)
              (eq (symbol-package copy) nil))))))

(defmacro host-dummy () (list 'quote (check-dummy-links)))

(defun main () (values (host-dummy) (check-dummy-links)))
