(in-package #:egcl.xc)

(defun condition-symbol (s name)
  (intern name (world-condition-package (session-world s))))

(defun expand-handler-case (s form)
  ;; The selected clause runs outside the handlers, after all cleanups.
  (let* ((done (gensym)) (escape (gensym)) (object (gensym)) (choice (gensym))
         (clauses (remove :no-error (cddr form) :key #'car))
         (success (assoc :no-error (cddr form)))
         (block (standard-name s "BLOCK")) (exit (standard-name s "RETURN-FROM"))
         (set (standard-name s "SETF"))
         (protected
           (list (standard-name s "HANDLER-BIND")
                 (loop for (type) in clauses for i from 0 for arg = (gensym)
                       collect `(,type (lambda (,arg)
                                         (,set ,object ,arg) (,set ,choice ,i)
                                         (,exit ,escape nil))))
                 (second form))))
    `(let ((,object nil) (,choice nil))
       (,block ,done
         (,block ,escape
           (,exit ,done
             ,(if success
                  (list (standard-name s "MULTIPLE-VALUE-CALL")
                        `(function (lambda ,@(cdr success))) protected)
                  protected)))
         ,@(loop for (nil vars . body) in clauses for i from 0
                 do (unless (member (length vars) '(0 1)) (error "Invalid handler variables"))
                 collect `(if (eq ,choice ,i)
                              (,exit ,done (let ,(when vars `((,(car vars) ,object)))
                                             ,@body))))))))

(defun install-condition-macros (s)
  (let ((stack (condition-symbol s "*HANDLERS*")))
    (setf (gethash (standard-name s "HANDLER-BIND") (session-macros s))
          (lambda (form env)
            (declare (ignore env))
            `(let ((,stack
                     (cons (list ,@(loop for (type fn) in (second form)
                                         collect `(cons ',type ,fn)))
                           (,(condition-symbol s "%HANDLERS")))))
               (declare (special ,stack))
               ,@(cddr form)))
          (gethash (standard-name s "HANDLER-CASE") (session-macros s))
          (lambda (form env) (declare (ignore env)) (expand-handler-case s form))
          (gethash (standard-name s "IGNORE-ERRORS") (session-macros s))
          (lambda (form env)
            (declare (ignore env))
            (let ((c (gensym)))
              `(,(standard-name s "HANDLER-CASE") (progn ,@(cdr form))
                 (,(standard-name s "ERROR") (,c) (,(standard-name s "VALUES") nil ,c))))))))

(defun register-condition (s form loadp)
  (destructuring-bind (op name parents slots &rest options) form
    (declare (ignore op))
    (let* ((w (session-world s))
           (root (standard-name s "CONDITION"))
           (bases (loop for parent in (or parents (unless (eq name root) (list root)))
                        collect (or (assoc parent (world-condition-plans w))
                                    (error "Unknown condition parent ~S" parent))))
           (classes (remove-duplicates (cons name (loop for base in bases append (second base)))
                                       :from-end t))
           (fields (loop for base in bases append (third base)))
           (defaults (append (cdr (assoc :default-initargs options))
                             (loop for base in bases append (fourth base))))
           (report (or (second (assoc :report options)) (some #'fifth bases))))
      (when (assoc name (world-condition-plans w)) (error "Duplicate condition ~S" name))
      (dolist (option options)
        (unless (member (car option) '(:default-initargs :report :documentation))
          (error "Unsupported condition option ~S" option)))
      (dolist (slot slots)
        (destructuring-bind (field &rest attributes) (if (symbolp slot) (list slot) slot)
          (loop for (key value) on attributes by #'cddr do
            (case key
              (:reader
               (when loadp
                 (let ((object (gensym)))
                   (install-definition s
                     `(,(standard-name s "DEFUN") ,value (,object)
                        (,(condition-symbol s "%SLOT") ,object ',field)) nil t))))
              ((:initarg :initform :documentation :type))
              (otherwise (error "Unsupported condition slot option ~S" key))))
          (when (> (count :initarg attributes) 1) (error "Multiple condition initargs"))
          (push (list field (getf attributes :initarg) (getf attributes :initform)) fields)))
      (push (list name classes (remove-duplicates fields :key #'car :from-end t) defaults report)
            (world-condition-plans w)))))

(defun seed-conditions (s)
  (dolist (spec '(("CONDITION") ("SERIOUS-CONDITION" "CONDITION")
                  ("ERROR" "SERIOUS-CONDITION") ("WARNING") ("STYLE-WARNING" "WARNING")
                  ("SIMPLE-CONDITION") ("TYPE-ERROR" "ERROR")
                  ("SIMPLE-ERROR" "SIMPLE-CONDITION" "ERROR")
                  ("SIMPLE-WARNING" "SIMPLE-CONDITION" "WARNING")
                  ("SIMPLE-TYPE-ERROR" "SIMPLE-CONDITION" "TYPE-ERROR")))
    (let ((keys (cond ((equal (car spec) "TYPE-ERROR") '(:datum :expected-type))
                      ((equal (car spec) "SIMPLE-CONDITION") '(:format-control :format-arguments)))))
      (register-condition s (list nil (standard-name s (car spec))
                                  (mapcar (lambda (name) (standard-name s name)) (cdr spec))
                                  (loop for key in keys collect (list key :initarg key))) nil))))

(defun emit-condition-constructors (s)
  ;; One dispatch table per linked unit. Resolve the class at run time so
  ;; MAKE-CONDITION also works with computed names and APPLY.
  (let ((type (gensym)) (args (gensym)) (def (standard-name s "DEFUN"))
        (dispatch (list (condition-symbol s "%REQUIRE") nil)))
    (loop for (name classes fields defaults report) in (reverse (world-condition-plans (session-world s)))
          for index from 0
          for ctor = (condition-symbol s (format nil "%CONDITION-~D" index))
          for params = (loop for (nil key init) in fields when key
                             collect (list (list key (gensym)) (getf defaults key init)))
          for values = (loop for (field key init) in fields
                             append (list (list 'quote field)
                                          (if key (second (car (assoc key params :key #'car))) init)))
          do (install-definition s
               `(,def ,ctor ,(when params `(&key ,@params))
                  (,(condition-symbol s "%NEW") ',classes ,(when values `(list ,@values))
                    ,(if (and report (symbolp report)) (list 'function report) report))) nil t)
             (setf dispatch `(if (eq ,type ',name)
                                 (,(standard-name s "APPLY") (function ,ctor) ,args)
                                 ,dispatch)))
    (install-definition s `(,def ,(condition-symbol s "%MAKE-CONDITION") (,type &rest ,args)
                             ,dispatch) nil t)))
