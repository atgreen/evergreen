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
      (prog1
       (destructuring-bind (op first &rest forms) form
         (declare (ignore op))
         (let ((value (gensym)))
           `(let ((,value ,first)) ,@forms ,value))))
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

(defun expand-loop (s form &key host)
  ;; Reduce FOR IN/ON to one cursor and the existing polled WHILE loop.
  ;; Bind the iteration variable once so closures see subsequent steps.
  (flet ((word (x names) (and (symbolp x) (member (symbol-name x) names :test #'equal)))
         (op (name) (if host name (standard-name s (symbol-name name)))))
    ;; Keep direct polled loops for the two common seed shapes. Only
    ;; delegate to the counted lowerer when its exact grammar matches.
    (when (and (not host)
               (or (and (= (length form) 5) (word (second form) '("WHILE"))
                        (word (fourth form) '("DO")))
                   (and (= (length form) 9) (word (second form) '("FOR"))
                        (word (fourth form) '("BELOW")) (word (sixth form) '("DO"))
                        (word (eighth form) '("FINALLY")) (consp (ninth form))
                        (eq (car (ninth form)) (op 'return)))))
      (return-from expand-loop (cons *primitive-loop* (cdr form))))
    (unless (and (word (second form) '("FOR" "AS")) (word (fourth form) '("IN" "ON"))
                 (word (sixth form) '("DO" "DOING")) (every #'consp (nthcdr 6 form)))
      (let ((expanded (%expand-loop (cdr form) s host)))
        (return-from expand-loop (if host expanded (target-loop-form s (cdr form) expanded)))))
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

(defun expand-do-symbols (s form &key host)
  (destructuring-bind (op (var &optional (pkg (standard-name s "*PACKAGE*")) result) &rest body) form
    (unless (and (symbolp var) var (not (eq var t)) (not (keywordp var)))
      (error "Invalid symbol iteration variable ~S" var))
    (let* ((w (session-world s)) (tail (gensym "SYMBOLS")) (step (gensym "NEXT"))
           (external (eq op (standard-name s "DO-EXTERNAL-SYMBOLS")))
           (decls (loop while (and (consp (car body)) (eq (caar body) 'declare))
                        collect (pop body)))
           (snapshot (if host `(target-package-symbols ',w ,pkg ,external)
                         `(,(intern "%PACKAGE-SYMBOLS" (world-package-library w)) ,pkg ,external))))
      (flet ((name (sym) (if host sym (standard-name s (symbol-name sym)))))
        `(,(name 'block) nil
           (let ((,tail ,snapshot) (,var nil))
             ,@decls
             ;; A nested LOOP would catch RETURN before the result form.
             (,(name 'tagbody)
                ,step
                (if ,tail
                    (progn
                      (,(name 'setf) ,var (car ,tail))
                      (,(name 'setf) ,tail (cdr ,tail))
                      (,(name 'tagbody) ,@body)
                      (,(name 'go) ,step))))
             (,(name 'setf) ,var nil)
             ,result))))))

(defun expand-case (s form env)
  (declare (ignore env))
  (destructuring-bind (op keyform &rest clauses) form
    ;; Evergreen lib/boot.lisp: NIL names no keys, (NIL) names one.
    ;; A matched clause with no body returns NIL. Only CASE has defaults.
    (let ((key (gensym "KEY")) (keys nil) (branches nil))
      (loop for tail on clauses for (head . body) = (car tail) do
        (cond ((and (eq op 'case) (member head '(t otherwise)))
               (when (cdr tail) (error "CASE default must be last"))
               (push `(t ,@(or body '(nil))) branches))
              (head
               (let ((choices (if (listp head) head (list head))))
                 (dolist (choice choices) (push choice keys))
                 (push `((or ,@(loop for choice in choices collect `(eql ,key ',choice)))
                         ,@(or body '(nil))) branches)))))
      (unless (eq op 'case)
        (push `(t (,(standard-name s "ERROR") ',(standard-name s "TYPE-ERROR")
                   :datum ,key :expected-type '(,(standard-name s "MEMBER") ,@(nreverse keys))))
              branches))
      `(let ((,key ,keyform)) (cond ,@(nreverse branches))))))

(defun install-conditionals (s)
  (dolist (name '("CASE" "ECASE"))
    (setf (gethash (standard-name s name) (session-macros s))
          (lambda (form env) (expand-case s form env))))
  (dolist (op '("DO-SYMBOLS" "DO-EXTERNAL-SYMBOLS"))
    (setf (gethash (standard-name s op) (session-macros s))
          (lambda (form env) (declare (ignore env)) (expand-do-symbols s form))))
  ;; Evergreen lib/boot.lisp DOLIST, with target control names. Each
  ;; iteration binds a fresh cell and the result sees a final NIL.
  (setf (gethash (standard-name s "DOLIST") (session-macros s))
        (lambda (form env)
          (declare (ignore env))
          (destructuring-bind (op (var list &optional result) &body body) form
            (declare (ignore op))
            (let ((tail (gensym "TAIL")) (top (gensym)) (end (gensym))
                  (tagbody (standard-name s "TAGBODY")) (go (standard-name s "GO"))
                  (decls (loop while (and (consp (car body)) (eq (caar body) 'declare))
                               collect (pop body))))
              `(,(standard-name s "BLOCK") nil
                (let ((,tail ,list))
                  (,tagbody
                   ,top (if (not ,tail) (,go ,end))
                   (let ((,var (car ,tail))) ,@decls (,tagbody ,@body))
                   (,(standard-name s "SETF") ,tail (cdr ,tail))
                   (,go ,top)
                   ,end)
                  (let ((,var nil)) ,@decls ,result)))))))
  (setf (gethash (standard-name s "LOOP") (session-macros s))
        (lambda (form env) (declare (ignore env)) (expand-loop s form)))
  (setf (gethash (standard-name s "PUSH") (session-macros s))
        (lambda (form env) (expand-push s form env)))
  (dolist (name '("PROG1" "COND" "AND" "OR" "WHEN" "UNLESS" "RETURN" "ETYPECASE"))
    (setf (gethash (standard-name s name) (session-macros s))
          (lambda (form env) (declare (ignore env)) (expand-conditional s form)))))
