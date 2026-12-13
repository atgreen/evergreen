(in-package #:egcl.xc)

;; Each source session compiles its own method bodies. Only the linked
;; unit knows the complete set of methods and their final precedence.
(defstruct generic-plan name arity order methods)

(defun mop-symbol (s name)
  (intern name (world-mop-package (session-world s))))

(defun ensure-generic-plan (s name args)
  (when (intersection args lambda-list-keywords)
    (error "Unsupported generic lambda list ~S" args))
  (let* ((w (session-world s))
         (plan (find name (world-generics w) :key #'generic-plan-name :test #'equal)))
    (unless plan
      (setf plan (make-generic-plan :name name :arity (length args)
                                   :order (loop for i below (length args) collect i)))
      (push plan (world-generics w)))
    (unless (= (generic-plan-arity plan) (length args))
      (error "Incongruent method lambda list for ~S" name))
    (setf (gethash name (session-functions s)) t)
    plan))

(defun method-specializer (s spec)
  (cond ((and (consp spec) (eq (car spec) 'eql) (= (length spec) 2))
         (let ((form (second spec)))
           (unless (known-constant-p s form) (error "Nonconstant EQL specializer ~S" form))
           (list 'eql (cond ((consp form) (second form))
                            ((symbolp form) (gethash form (session-constants s) form))
                            (t form)))))
        ((or (eq spec t) (assoc spec (world-condition-plans (session-world s)))
             (member spec (mapcar (lambda (name) (standard-name s name))
                                   '("SYMBOL" "NULL" "CONS" "LIST" "STRING" "CHARACTER"
                                     "INTEGER" "FUNCTION" "VECTOR" "SIMPLE-VECTOR"))))
         spec)
        (t (error "Unsupported class specializer ~S" spec))))

(defun method-environment (s next)
  ;; The continuation is lexical. A nested closure can retain it after
  ;; the original method returns, including across another generic call.
  (let ((env (copy-environment (checked-environment s *source-environment*))))
    (push (cons (standard-name s "CALL-NEXT-METHOD")
                (lambda (form environment)
                  (declare (ignore environment))
                  (list* (mop-symbol s "%CALL-NEXT") next (cdr form))))
          (environment-macros env))
    (push (cons (standard-name s "NEXT-METHOD-P")
                (lambda (form environment)
                  (declare (ignore environment))
                  (when (cdr form) (error "NEXT-METHOD-P expects no arguments"))
                  `(not (not ,next))))
          (environment-macros env))
    env))

(defun register-method (s name tail)
  (let* ((qualifier (if (and (car tail) (atom (car tail))) (pop tail) :primary))
         (parameters (pop tail))
         (args (loop for p in parameters collect (if (consp p) (first p) p)))
         (plan (ensure-generic-plan s name args))
         (specs (loop for p in parameters
                      collect (if (consp p)
                                  (destructuring-bind (var type) p
                                    (declare (ignore var))
                                    (method-specializer s type))
                                  t)))
         (w (session-world s))
         (body (mop-symbol s (format nil "%METHOD-~D" (incf (world-method-count w)))))
         (next (gensym))
         (*source-environment* (method-environment s next)))
    (unless (member qualifier '(:primary :before :after :around))
      (error "Unsupported method qualifier ~S" qualifier))
    (when (and (stringp (first tail)) (rest tail)) (pop tail))
    (let ((decls (loop while (and (consp (car tail)) (eq (caar tail) 'declare))
                       collect (pop tail))))
      (install-definition s
        `(,(standard-name s "DEFUN") ,body (,next ,@args)
          ,@decls
          (,(standard-name s "BLOCK") ,(if (consp name) (second name) name) ,@tail)) nil t))
    ;; Qualifiers and ordered specializers identify a method. Keep the
    ;; private body identity distinct even when replacing a prior method.
    (setf (generic-plan-methods plan)
          (cons (list* qualifier body specs)
                (remove-if (lambda (row) (and (eq qualifier (first row))
                                              (equal specs (cddr row))))
                           (generic-plan-methods plan))))))

(defun register-generic (s form)
  (destructuring-bind (op name args &rest options) form
    (declare (ignore op))
    (let* ((plan (ensure-generic-plan s name args))
           (order (or (cdr (assoc :argument-precedence-order options)) args)))
      (unless (and (every #'symbolp args) (= (length args) (length (remove-duplicates args)))
                   (= (length order) (length args)) (null (set-exclusive-or args order)))
        (error "Invalid argument precedence order for ~S" name))
      (setf (generic-plan-order plan)
            (mapcar (lambda (arg) (position arg args)) order))
      (dolist (option options)
        (case (car option)
          (:method (register-method s name (cdr option)))
          ((:documentation :argument-precedence-order))
          (otherwise (error "Unsupported generic option ~S" option)))))))

(defun emit-generic-entries (s)
  (dolist (plan (reverse (world-generics (session-world s))))
    (let ((args (loop repeat (generic-plan-arity plan) collect (gensym)))
          (name (generic-plan-name plan)))
      (install-definition s
        `(,(standard-name s "DEFUN")
          ,(if (eq name (standard-name s "PRINT-OBJECT")) (mop-symbol s "%PRINT-OBJECT") name)
          ,args
           (,(mop-symbol s "%DISPATCH") ',name ',(generic-plan-methods plan)
             ',(generic-plan-order plan) ,(when args `(list ,@args)))) nil t))))
