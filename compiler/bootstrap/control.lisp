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
         (cond ((eq op (standard-name s "ETYPECASE"))
                (unless (cdr form) (error "Missing ETYPECASE key"))
                (let ((key (gensym)))
                  `(let ((,key ,test))
                     (cond ,@(loop for (type . forms) in body
                                   collect `((,(standard-name s "TYPEP") ,key ',type)
                                             (progn ,@forms)))
                           (t (,(standard-name s "ERROR") ',(standard-name s "TYPE-ERROR")
                               :datum ,key :expected-type '(or ,@(mapcar #'car body))))))))
               ((eq op (standard-name s "RETURN"))
                (when body (error "Too many RETURN arguments"))
                (list (standard-name s "RETURN-FROM") nil test))
               ((null (cdr form)) (error "Missing conditional test"))
               ((eq op (standard-name s "WHEN")) `(if ,test (progn ,@body) nil))
               (t `(if ,test nil (progn ,@body)))))))))

(defun expand-host-etypecase (s form)
  (let ((key (gensym)))
    (flet ((test (type)
             (or (type-test-form s type key :host t)
                 `(error "Unsupported cross-host type ~S" ',type))))
      `(let ((,key ,(second form)))
         (cond ,@(loop for (type . body) in (cddr form)
                       collect `(,(test type) (progn ,@body)))
               (t (error 'type-error :datum ,key :expected-type '(or ,@(mapcar #'car (cddr form))))))))))

(defun expand-push (s form env)
  (destructuring-bind (op item place) form
    (declare (ignore op))
    (let* ((new (gensym))
           (expanded (expand-for-core place env :compiler-macros nil))
           (args (when (consp expanded) (cdr expanded)))
           (temps (loop repeat (length args) collect (gensym)))
           (saved (if (consp expanded) (cons (car expanded) temps) expanded)))
      `(let ((,new ,item) ,@(mapcar #'list temps args))
         (,(standard-name s "SETF") ,saved (cons ,new ,saved))))))

(defun expand-list-loop (s form &key host)
  ;; Reduce FOR IN/ON to one cursor and the existing polled WHILE loop.
  ;; Bind the iteration variable once so closures see subsequent steps.
  (flet ((word (x names) (and (symbolp x) (member (symbol-name x) names :test #'equal)))
         (op (name) (if host name (standard-name s (symbol-name name)))))
    (unless (and (word (second form) '("FOR" "AS")) (word (fourth form) '("IN" "ON")))
      (when host (error "Unsupported cross-host LOOP ~S" form))
      (return-from expand-list-loop (cons *primitive-loop* (cdr form))))
    (destructuring-bind (loop for var how source action &rest body) form
      (declare (ignore loop for))
      (unless (and (symbolp var) var (not (eq var t)) (not (keywordp var))
                   (word action '("DO" "DOING")) body (every #'consp body))
        (error "Unsupported list LOOP ~S" form))
      (let ((tail (gensym "TAIL")) (set (op 'setf)))
        `(,(op 'block) nil
           (let ((,tail ,source) (,var nil))
             (,(if host 'loop *primitive-loop*) :while ,tail :do
               (progn
                 (,set ,var ,(if (string= how "IN") `(car ,tail) tail))
                 ,@body
                 (,set ,tail (cdr ,tail))))))))))

(defun install-conditionals (s)
  (setf (gethash (standard-name s "LOOP") (session-macros s))
        (lambda (form env) (declare (ignore env)) (expand-list-loop s form)))
  (setf (gethash (standard-name s "PUSH") (session-macros s))
        (lambda (form env) (expand-push s form env)))
  (dolist (name '("COND" "AND" "OR" "WHEN" "UNLESS" "RETURN" "ETYPECASE"))
    (setf (gethash (standard-name s name) (session-macros s))
          (lambda (form env) (declare (ignore env)) (expand-conditional s form)))))
