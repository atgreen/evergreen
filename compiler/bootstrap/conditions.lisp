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

;; Keep direct definitions. Flattening parent defaults before computing
;; precedence lets a shared ancestor outrank a more specific sibling.
(defstruct condition-plan parents precedence slots defaults report)

(defun class-precedence (name parents direct-parents)
  ;; Topologically order local precedence constraints. Break ties by
  ;; walking the already emitted subclasses right to left (CLHS 4.3.5).
  (let ((remaining nil) (result nil))
    (labels ((bases (class) (if (eq class name) parents (funcall direct-parents class)))
             (visit (class)
               (unless (member class remaining)
                 (push class remaining)
                 (mapc #'visit (bases class)))))
      (visit name)
      (loop while remaining do
        (let ((ready remaining))
          (dolist (class remaining)
            (setf ready (set-difference ready (bases class))))
          ;; A parent's local ordering still constrains its children
          ;; in the sort after the parent itself has been emitted.
          (dolist (class result)
            (let ((pending (remove-if-not (lambda (x) (member x remaining)) (bases class))))
              (setf ready (set-difference ready (cdr pending)))))
          (let ((next (if (null (cdr ready)) (car ready)
                          (loop for class in result
                                thereis (find-if (lambda (x) (member x ready)) (bases class))))))
            (unless next (error "Inconsistent class precedence for ~S" name))
            (push next result)
            (setf remaining (remove next remaining)))))
      (nreverse result))))

(defun condition-accessor (s field name writer)
  (let ((object (gensym)) (value (gensym)))
    (install-definition s
      `(,(standard-name s "DEFUN") ,name ,(if writer (list value object) (list object))
         ,(if writer
              `(,(condition-symbol s "%SET-SLOT") ,object ',field ,value)
              `(,(condition-symbol s "%SLOT-VALUE") ,object ',field))) nil t)))

(defun condition-slot (s slot loadp)
  (destructuring-bind (field &rest attrs) (if (symbolp slot) (list slot) slot)
    (unless (and (symbolp field) (evenp (length attrs)))
      (error "Malformed condition slot ~S" slot))
    (loop for (key value) on attrs by #'cddr do
      (case key
        ((:reader :writer :accessor)
         (when loadp
           (condition-accessor s field value (eq key :writer))
           (when (eq key :accessor)
             (condition-accessor s field (list (standard-name s "SETF") value) t))))
        (:allocation
         (unless (eq value :instance) (error "Unsupported condition slot allocation ~S" value)))
        ((:initarg :initform :documentation :type))
        (otherwise (error "Unsupported condition slot option ~S" key))))
    (cons field (copy-list attrs))))

(defun compile-condition-forms (s plan ordinal)
  ;; Compile nonliteral defaults and report bodies while the declaring
  ;; file's macros, specials and constants are still in scope. A subclass
  ;; in another file inherits the call, never the source expression.
  (let ((index 0))
    (labels ((helper (args body)
               (let ((name (condition-symbol s (format nil "%FORM-~D-~D" ordinal (incf index)))))
                 (install-definition s
                   (list* (standard-name s "DEFUN") name args body) nil t)
                 name))
             (initial (form)
               (if (or (keywordp form) (eq form t) (null form)
                       (and (atom form) (not (symbolp form)))
                       (and (consp form) (eq (car form) 'quote)))
                   form
                   (list (helper nil (list form))))))
      (loop for pair on (condition-plan-defaults plan) by #'cddr
            do (setf (second pair) (initial (second pair))))
      (loop for (nil . attrs) in (condition-plan-slots plan) do
        (loop for pair on attrs by #'cddr when (eq (first pair) :initform)
              do (setf (second pair) (initial (second pair)))))
      (let ((report (condition-plan-report plan)))
        (when (consp report)
          (unless (eq (first report) 'lambda) (error "Invalid condition report ~S" report))
          (setf (condition-plan-report plan) (helper (second report) (cddr report))))))))

(defun register-condition (s form loadp)
  (destructuring-bind (op name parents slots &rest options) form
    (declare (ignore op))
    (let* ((w (session-world s))
           (root (standard-name s "CONDITION"))
           (bases (or parents (unless (eq name root) (list root))))
           (plans (if loadp (world-condition-plans w)
                      (append (session-compile-conditions s) (world-condition-plans w))))
           (defaults (cdr (assoc :default-initargs options))))
      (when (assoc name plans) (error "Duplicate condition ~S" name))
      (unless (and (symbolp name) (evenp (length defaults))
                   (= (length slots) (length (remove-duplicates slots :key
                                             (lambda (x) (if (consp x) (car x) x)))))
                   (= (length bases) (length (remove-duplicates bases))))
        (error "Invalid condition definition ~S" name))
      (dolist (option options)
        (unless (member (car option) '(:default-initargs :report :documentation))
          (error "Unsupported condition option ~S" option)))
      (let* ((order (class-precedence
                     name bases
                     (lambda (base)
                       (condition-plan-parents
                        (or (cdr (assoc base plans))
                            (error "Unknown condition parent ~S" base))))))
             (plan (make-condition-plan
                    :parents bases :precedence order :defaults (copy-list defaults)
                    :report (second (assoc :report options))
                    :slots (loop for slot in slots collect (condition-slot s slot loadp)))))
        (if loadp
            (progn
              (push (cons name plan) (world-condition-plans w))
              (compile-condition-forms s plan (length plans)))
            (push (cons name plan) (session-compile-conditions s)))))))

(defun seed-conditions (s)
  (dolist (spec '(("CONDITION") ("SERIOUS-CONDITION" "CONDITION")
                  ("ERROR" "SERIOUS-CONDITION") ("WARNING") ("STYLE-WARNING" "WARNING")
                  ("SIMPLE-CONDITION") ("TYPE-ERROR" "ERROR") ("PACKAGE-ERROR" "ERROR")
                  ("CELL-ERROR" "ERROR") ("UNBOUND-VARIABLE" "CELL-ERROR")
                  ("SIMPLE-ERROR" "SIMPLE-CONDITION" "ERROR")
                  ("SIMPLE-WARNING" "SIMPLE-CONDITION" "WARNING")
                  ("SIMPLE-TYPE-ERROR" "SIMPLE-CONDITION" "TYPE-ERROR")))
    (let ((keys (cond ((equal (car spec) "TYPE-ERROR") '(:datum :expected-type))
                      ((equal (car spec) "CELL-ERROR") '(:name))
                      ((equal (car spec) "PACKAGE-ERROR") '(:package))
                      ((equal (car spec) "SIMPLE-CONDITION") '(:format-control :format-arguments)))))
      (register-condition s (list nil (standard-name s (car spec))
                                  (mapcar (lambda (name) (standard-name s name)) (cdr spec))
                                  (loop for key in keys collect (list key :initarg key :initform nil))) t))))

(defun condition-constructor (s plans name ctor)
  (let* ((classes (condition-plan-precedence (cdr (assoc name plans))))
         (order (loop for class in classes collect (cdr (assoc class plans))))
         (slots (loop for plan in order append (condition-plan-slots plan)))
         (fields (remove-duplicates (mapcar #'car slots) :from-end t))
         (defaults (loop for plan in order append (condition-plan-defaults plan)))
         (report (some #'condition-plan-report order))
         (args (gensym)) (aliases nil)
         (absent (list 'quote (condition-symbol s "%UNBOUND")))
         (keys (remove-duplicates
                (append (loop for (key) on defaults by #'cddr collect key)
                        (loop for (nil . attrs) in slots append
                          (loop for (option key) on attrs by #'cddr
                                when (eq option :initarg) collect key))) :from-end t))
         ;; Bind each initarg once even if it initializes several slots.
         (params (loop for key in keys collect
                   (list (list key (gensym)) (getf defaults key absent)))))
    (labels ((param (key) (second (car (assoc key params :key #'car))))
             (value (field)
               (let* ((attrs (loop for (slot . attributes) in slots
                                   when (eq slot field) append attributes))
                      (init (getf attrs :initform absent))
                      (names (remove-duplicates
                              (loop for (option key) on attrs by #'cddr
                                    when (eq option :initarg) collect key))))
                 (cond ((null names) init)
                       ((null (cdr names))
                        (let ((var (param (car names))))
                          `(if (eq ,var ,absent) ,init ,var)))
                       (t
                        ;; Explicit aliases compete in caller order. Only
                        ;; when none occur can the first default win.
                        (setf aliases t)
                        (let ((cell (gensym))
                              (default (loop for (key) on defaults by #'cddr
                                             when (member key names) return (param key))))
                          `(let ((,cell (,(condition-symbol s "%ARGUMENT") ,args ',names)))
                             (if ,cell (car ,cell) ,(or default init)))))))))
      (let ((values (loop for field in fields append (list (list 'quote field) (value field)))))
        `(,(standard-name s "DEFUN") ,ctor (,@(when aliases `(&rest ,args)) &key ,@params)
           (,(condition-symbol s "%NEW") ',classes (,(standard-name s "VECTOR") ,@values)
            ,(if (and report (symbolp report)) (list 'function report) report)))))))

(defun emit-condition-constructors (s)
  (let ((type (gensym)) (args (gensym)) (def (standard-name s "DEFUN"))
        (plans (world-condition-plans (session-world s)))
        (dispatch (list (condition-symbol s "%REQUIRE") nil)))
    (loop for (name) in (reverse plans)
          for index from 0
          for ctor = (condition-symbol s (format nil "%CONDITION-~D" index))
          do (install-definition s (condition-constructor s plans name ctor) nil t)
             (setf dispatch `(if (eq ,type ',name)
                                 (,(standard-name s "APPLY") (function ,ctor) ,args)
                                 ,dispatch)))
    (install-definition s `(,def ,(condition-symbol s "%MAKE-CONDITION") (,type &rest ,args)
                             ,dispatch) nil t)))
