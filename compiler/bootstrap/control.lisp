(in-package #:egcl.xc)

(defun expand-conditional (s form)
  (labels ((clauses (rows)
             (when rows
               (destructuring-bind (test &rest body) (car rows)
                 (if body
                     `(if ,test (progn ,@body) ,(clauses (cdr rows)))
                     (let ((value (gensym)))
                       `(let ((,value ,test)) (if ,value ,value ,(clauses (cdr rows)))))))))
           (short (args conjunction)
             (cond ((null args) conjunction)
                   ((null (cdr args)) (car args))
                   (conjunction `(if ,(car args) ,(short (cdr args) t) nil))
                   (t (let ((value (gensym)))
                        `(let ((,value ,(car args)))
                           (if ,value ,value ,(short (cdr args) nil))))))))
    (case (car form)
      (cond (clauses (cdr form)))
      ((and or) (short (cdr form) (eq (car form) 'and)))
      (otherwise
       (destructuring-bind (op &optional test &rest body) form
         (cond ((eq op (standard-name s "RETURN"))
                (when body (error "Too many RETURN arguments"))
                (list (standard-name s "RETURN-FROM") nil test))
               ((null (cdr form)) (error "Missing conditional test"))
               ((eq op (standard-name s "WHEN")) `(if ,test (progn ,@body) nil))
               (t `(if ,test nil (progn ,@body)))))))))

(defun install-conditionals (s)
  (dolist (name '("COND" "AND" "OR" "WHEN" "UNLESS" "RETURN"))
    (setf (gethash (standard-name s name) (session-macros s))
          (lambda (form env) (declare (ignore env)) (expand-conditional s form)))))
