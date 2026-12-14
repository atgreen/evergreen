(in-package #:egcl.xc)

;; Count expansion at the source site inside the native loop. Lowering
;; both SSA variants from this core must never invoke the expander again.
(let* ((s (new-session))
       (key (standard-name s "TYPEP"))
       (table (session-compiler-macros s))
       (transform (gethash key table))
       (count 0))
  (setf (gethash key table)
        (lambda (form env) (incf count) (funcall transform form env)))
  (with-input-from-string (in "(defun probe (n)
                                 (let ((count 0))
                                   (dotimes (i n count)
                                     (if (typep i '(integer 3 7))
                                         (setf count (+ count 1)) nil))))")
    (let* ((core (lower-seed s (read-target (session-world s) in) nil))
           (ops (core-function-operations core)))
      (assert (= 1 count (count :fixnum-test ops :key #'second)))
      (assert (not (find :call ops :key #'second)))
      (egcl.abi::emit-baseline 1 1 1 (core-function-homes core) ops)
      (optimize-body core 1 1)
      (specialize core 1 1 nil)
      (assert (= 1 count)))))

;; A single predicate site serves both traversal paths. Neither backend
;; should expand the callback or the scan again.
(let* ((s (new-session)) (table (session-compiler-macros s))
       (calls 0) (key (standard-name s "ODDP")) (parity (gethash key table)))
  (setf (gethash key table)
        (lambda (form env) (incf calls) (funcall parity form env)))
  (with-input-from-string (in "(defun tally (xs) (count-if #'oddp xs))")
    (let* ((core (lower-seed s (read-target (session-world s) in) nil))
           (ops (core-function-operations core)))
      (assert (= 1 calls (count :logand ops :key #'second)))
      (assert (not (find :call ops :key #'second)))
      (egcl.abi::emit-baseline 1 1 1 (core-function-homes core) ops)
      (optimize-body core 1 1)
      (specialize core 1 1 nil)
      (assert (= 1 calls)))))

;; Simulate a unit that has already installed both arithmetic adapters.
;; Taking a function value still needs its slot. Direct arithmetic in
;; saved and returned value contexts must use the ordinary Core ops.
(let* ((s (new-session))
       (slots (list (cons '+ 0) (cons '- 1))))
  (flet ((operations (source)
           (with-input-from-string (in source)
             (mapcar #'second (core-function-operations
                               (lower-seed s (read-target (session-world s) in) slots))))))
    (let ((ops (operations "(defun sum (x)
                              #'+
                              (multiple-value-list (- x 1 2))
                              (+ x 1 2 3))")))
      (assert (= 1 (count :function ops)))
      (assert (= 2 (count :sub ops)))
      (assert (= 3 (count :add ops)))
      (assert (not (intersection ops '(:call :save-call :forward-call)))))
    (assert (member :save-call (operations "(defun indirect (x) (funcall #'+ x 1))")))
    (assert (member :save-call (operations "(defun named (x) (declare (notinline +)) (+ x 1))")))))
