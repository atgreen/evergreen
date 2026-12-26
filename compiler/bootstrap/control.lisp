;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package #:egcl.xc)

(defun expand-typecase (s form &key host)
  (destructuring-bind (op expression &rest clauses) form
    (let ((key (gensym)) (strict (eq op (standard-name s "ETYPECASE"))))
      (flet ((test (type)
               (if host
                   (or (type-test-form s type key :host t)
                       `(error "Unsupported cross-host type ~S" ',type))
                   `(,(standard-name s "TYPEP") ,key ',type))))
        `(let ((,key ,expression))
           (cond
             ,@(loop for ((type . body) . rest) on clauses
                     for default = (and (not strict)
                                        (or (eq type 'otherwise) (and (eq type t) (null rest))))
                     when (and default rest) do (error "Non-final TYPECASE default")
                     collect `(,(if default t (test type)) (progn ,@body)))
             ,@(when strict
                 `((t (,(if host 'error (standard-name s "ERROR"))
                       ',(if host 'type-error (standard-name s "TYPE-ERROR"))
                       :datum ,key :expected-type '(or ,@(mapcar #'car clauses))))))))))))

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
         (cond ((member op (list (standard-name s "TYPECASE") (standard-name s "ETYPECASE")))
                (expand-typecase s form))
               ((eq op (standard-name s "RETURN"))
                (when body (error "Too many RETURN arguments"))
                (list (standard-name s "RETURN-FROM") nil test))
               ((null (cdr form)) (error "Missing conditional test"))
               ((eq op (standard-name s "WHEN")) `(if ,test (progn ,@body) nil))
               (t `(if ,test nil (progn ,@body)))))))))

(defun loop-last-index-p (s)
  ;; The bootstrap and older hosts can lack the user-facing setting.
  (let ((var (and (world-resident (session-world s))
                  (find-symbol "*LOOP-FINAL-INDEX*" "EGCL-EXT"))))
    (and var (boundp var)
         (ecase (symbol-value var)
           (:exhausted nil)
           (:last t)))))

(defun expand-loop (s form &key host &aux (last-index (loop-last-index-p s)))
  ;; Reduce FOR IN/ON to one cursor and the existing polled WHILE loop.
  ;; Bind the iteration variable once so closures see subsequent steps.
  (flet ((word (x names) (and (symbolp x) (member (symbol-name x) names :test #'equal)))
         (op (name) (if host name (standard-name s (symbol-name name)))))
    ;; Keep direct polled loops for the two common seed shapes. Only
    ;; delegate to the counted lowerer when its exact grammar matches.
    (when (and (not host)
               (or (and (= (length form) 5) (word (second form) '("WHILE"))
                        (word (fourth form) '("DO")))
                   (and (not last-index) (= (length form) 9) (word (second form) '("FOR"))
                        (word (fourth form) '("BELOW")) (word (sixth form) '("DO"))
                        (word (eighth form) '("FINALLY")) (consp (ninth form))
                        (eq (car (ninth form)) (op 'return)))))
      (return-from expand-loop (cons *primitive-loop* (cdr form))))
    (unless (and (third form) (symbolp (third form))
                 (word (second form) '("FOR" "AS")) (word (fourth form) '("IN" "ON"))
                 (word (sixth form) '("DO" "DOING")) (every #'consp (nthcdr 6 form)))
      (let ((expanded (%expand-loop (cdr form) s host last-index)))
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
  (let ((all (eq (car form) (standard-name s "DO-ALL-SYMBOLS"))))
    ;; DO-ALL-SYMBOLS (VAR [RESULT]) has no package form.
    (when all
      (destructuring-bind (op (var &optional result) &rest body) form
        (setf form `(,op (,var nil ,result) ,@body))))
  (destructuring-bind (op (var &optional (pkg (standard-name s "*PACKAGE*")) result) &rest body) form
    (unless (and (symbolp var) var (not (eq var t)) (not (keywordp var)))
      (error "Invalid symbol iteration variable ~S" var))
    (let* ((w (session-world s)) (tail (gensym "SYMBOLS")) (step (gensym "NEXT"))
           (external (eq op (standard-name s "DO-EXTERNAL-SYMBOLS")))
           (decls (loop while (and (consp (car body)) (eq (caar body) 'declare))
                        collect (pop body)))
           (snapshot (cond
                       (all
                        ;; Every symbol present in some registered package.
                        (let ((each (gensym "PACKAGE")) (found (gensym "FOUND")))
                          `(let ((,found nil))
                             (,(standard-name s "DOLIST") (,each (,(standard-name s "LIST-ALL-PACKAGES")))
                              (,(standard-name s "SETF") ,found
                               (,(standard-name s "NCONC")
                                (,(intern "%PACKAGE-SYMBOLS" (world-package-library w)) ,each nil t)
                                ,found)))
                             ,found)))
                       (host `(target-package-symbols ',w ,pkg ,external))
                       (t `(,(intern "%PACKAGE-SYMBOLS" (world-package-library w)) ,pkg ,external)))))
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
             ,result)))))))

(defvar *load-time-value-cells* nil)

(defun expand-load-time-value (s form value)
  ;; COMPILE, EVAL and LOAD of source evaluate FORM once, now, in the
  ;; global environment (CLHS 3.2.2.2). A compiled file evaluates it when
  ;; the file is loaded, before the top-level form that contains it.
  ;; Another expansion of the same form shares its cell. Compile-time
  ;; code in a file, and the bootstrap, evaluate it on first use.
  (let* ((resident (world-resident (session-world s)))
         (file (and resident (session-native-file-p s)))
         (cells (and resident
                     (or *load-time-value-cells*
                         (setf *load-time-value-cells*
                               (make-hash-table :test 'eq :weakness :key)))))
         (cell (and cells (gethash form cells)))
         (fresh (null cell)))
    (when fresh
      (setf cell (if file
                     ;; A loaded file's actions and functions share only
                     ;; interned symbols: name the cell by the file and
                     ;; the action that initializes it.
                     (intern (format nil "%LOAD-TIME-VALUE ~A ~D"
                                     (namestring *compile-file-truename*)
                                     (length (session-actions s)))
                             (lookup-package (session-world s) "EGCL"))
                     (make-symbol "LOAD-TIME-VALUE")))
      (when cells (setf (gethash form cells) cell)))
    (let ((quoted (list 'quote cell)))
      (cond ((not resident))
            (file
             (when fresh
               (record-action s (funcall (session-load-initializer s)
                                         `(,(standard-name s "SET") ,quoted ,value)
                                         (1+ (length (session-actions s)))))))
            (t
             (unless (boundp cell) (set cell (evaluate-source value)))
             (return-from expand-load-time-value
               `(,(standard-name s "SYMBOL-VALUE") ,quoted))))
      `(if (,(standard-name s "BOUNDP") ,quoted)
           (,(standard-name s "SYMBOL-VALUE") ,quoted)
           (,(standard-name s "SET") ,quoted ,value)))))

(defun expand-with-hash-table-iterator (s form)
  ;; Snapshot the keys, as LOOP's hash path does, and look each value up
  ;; when it is reached. A key removed since the snapshot is skipped, so
  ;; REMHASH of the current entry is safe. The iterator returns MORE,
  ;; KEY and VALUE.
  (destructuring-bind (op (name table) &body body) form
    (declare (ignore op))
    (unless (and (symbolp name) name)
      (error "Invalid WITH-HASH-TABLE-ITERATOR ~S" form))
    (flet ((n (name) (standard-name s name)))
      (let ((keys (gensym "KEYS")) (index (gensym "INDEX")) (hash (gensym "TABLE"))
            (next (gensym "NEXT")) (key (gensym "KEY")) (value (gensym "VALUE"))
            (found (gensym "FOUND")) (top (gensym "TOP")))
        `(let* ((,hash ,table)
                (,keys (,(intern "%TABLE-VALUES" (world-hash-package (session-world s))) ,hash t))
                (,index 0))
           (,(n "FLET") ((,next ()
                          (,(n "BLOCK") ,next
                           (,(n "TAGBODY")
                            ,top
                            (if (,(n ">=") ,index (,(n "LENGTH") ,keys))
                                (,(n "RETURN-FROM") ,next nil))
                            (let ((,key (,(n "SVREF") ,keys ,index)))
                              (,(n "SETF") ,index (+ ,index 1))
                              (,(n "MULTIPLE-VALUE-BIND") (,value ,found) (,(n "GETHASH") ,key ,hash)
                                (if ,found
                                    (,(n "RETURN-FROM") ,next (,(n "VALUES") t ,key ,value)))))
                            (,(n "GO") ,top)))))
            (,(n "MACROLET") ((,name () '(,next)))
             ,@body)))))))

(defun expand-ctypecase (s form env)
  ;; As CCASE: save the place once, test its current value, and on a
  ;; miss offer STORE-VALUE, then test the replacement.
  (destructuring-bind (op keyplace &rest clauses) form
    (declare (ignore op))
    (multiple-value-bind (vars inits stores writer reader) (target-place s keyplace env)
      (let* ((retry (gensym "RETRY")) (done (gensym "DONE")) (key (gensym "KEY"))
             (type (cons (standard-name s "OR") (mapcar #'car clauses)))
             (correction (list (condition-symbol s "%CHECK-TYPE-ERROR") key
                               (list 'quote type) nil)))
        `(let* ,(mapcar #'list vars inits)
           (,(standard-name s "BLOCK") ,done
             (,(standard-name s "TAGBODY")
               ,retry
               (let ((,key ,reader))
                 (,(standard-name s "RETURN-FROM") ,done
                   (cond ,@(loop for (type . body) in clauses
                                 collect `((,(standard-name s "TYPEP") ,key ',type) (progn ,@body)))
                         (t ,(store-form s stores correction writer)
                            (,(standard-name s "GO") ,retry))))))))))))

(defun expand-with-package-iterator (s form)
  ;; Snapshot the accessible symbols of each package before BODY runs,
  ;; as DO-SYMBOLS does. The iterator returns MORE, SYMBOL, STATUS and
  ;; PACKAGE, the status as FIND-SYMBOL reports it.
  (destructuring-bind (op (name packages &rest types) &body body) form
    (declare (ignore op))
    (unless (and (symbolp name) types
                 (every (lambda (type) (member type '(:internal :external :inherited))) types))
      (error 'program-error))
    (let ((entries (gensym "ENTRIES")) (entry (gensym "ENTRY"))
          (status (gensym "STATUS")) (package (gensym "PACKAGE"))
          (snapshot (intern "%PACKAGE-ITERATOR" (world-package-library (session-world s))))
          (values (standard-name s "VALUES")))
      `(let ((,entries (,snapshot ,packages
                         ,@(loop for type in '(:internal :external :inherited)
                                 collect (not (null (member type types)))))))
         (,(standard-name s "MACROLET")
          ((,name ()
            ;; One final VALUES lets MULTIPLE-VALUE-BIND consume the
            ;; requested results directly. CAR and CDR of NIL stay NIL.
            '(let* ((,entry ,entries) (,status (cdr ,entry)) (,package (cdr ,status)))
               (setq ,entries (cdr ,package))
               (,values (if ,entry t nil) (car ,entry) (car ,status) (car ,package)))))
          ,@body)))))

(defun expand-case (s form env)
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
      (when (eq op (standard-name s "CCASE"))
        ;; Save place arguments once. Re-read the value after STORE-VALUE
        ;; because the writer may normalize or reject the replacement.
        (multiple-value-bind (vars inits stores writer reader) (target-place s keyform env)
          (let* ((retry (gensym "RETRY")) (done (gensym "DONE"))
                 (type (cons (standard-name s "MEMBER") (nreverse keys)))
                 (correction (list (condition-symbol s "%CHECK-TYPE-ERROR") key
                                   (list 'quote type) nil)))
            (return-from expand-case
              `(let* ,(mapcar #'list vars inits)
                 (,(standard-name s "BLOCK") ,done
                   (,(standard-name s "TAGBODY")
                     ,retry
                     (let ((,key ,reader))
                       (,(standard-name s "RETURN-FROM") ,done
                         (cond ,@(nreverse branches)
                               (t ,(store-form s stores correction writer)
                                  (,(standard-name s "GO") ,retry))))))))))))
      (unless (eq op 'case)
        (push `(t (,(standard-name s "ERROR") ',(standard-name s "TYPE-ERROR")
                   :datum ,key :expected-type '(,(standard-name s "MEMBER") ,@(nreverse keys))))
              branches))
      `(let ((,key ,keyform)) (cond ,@(nreverse branches))))))

;;; Like Evergreen's portable binder, lower patterns into LET*. Each
;;; cursor names one list tail so nested patterns never reevaluate input.
(defun expand-destructuring-bind (s form)
  (destructuring-bind (op pattern value &body body) form
    (declare (ignore op))
    (let ((bindings nil) (names nil)
          ;; A mismatch is a PROGRAM-ERROR (CLHS 3.5.1.x), as for a call.
          (fail `(,(standard-name s "ERROR")
                  (,(standard-name s "QUOTE") ,(standard-name s "PROGRAM-ERROR")))))
      (labels ((temp (init)
                 (let ((name (gensym "TAIL")))
                   (push (list name init) bindings)
                   name))
               (bind-name (name init)
                 (when (or (not (symbolp name)) (known-constant-p s name)
                           (member name lambda-list-keywords) (member name names))
                   (error "Invalid destructuring variable ~S" name))
                 (push name names)
                 (push (list name init) bindings))
               (bind-part (part init)
                 (if (and part (symbolp part))
                     (bind-name part init)
                     (unpack part (temp init))))
               (check-tail (tail)
                 (temp `(if (,(standard-name s "CONSP") ,tail) ,tail ,fail)))
               (options (spec)
                 (if (symbolp spec) (list spec) spec))
               (bind-keys (specs tail)
                 ;; Reuse the native keyword scanner. Only it handles the
                 ;; argument list. Defaults see earlier pattern bindings.
                 (let* ((allow (eq (car (last specs)) '&allow-other-keys))
                        (params nil) (pairs nil) (parts nil))
                   (dolist (spec (if allow (butlast specs) specs))
                     (destructuring-bind (head &optional init flag) (options spec)
                       (destructuring-bind (key part)
                           (if (consp head) head (list (target-symbol (session-world s) "KEYWORD" (symbol-name head)) head))
                         (let ((arg (gensym)) (present (gensym)))
                           (push `((,key ,arg) nil ,present) params)
                           (push `(cons ,present ,arg) pairs)
                           (push (list part init flag) parts)))))
                   (let ((rows (temp `(,(standard-name s "APPLY")
                                        (function (lambda (&key ,@(nreverse params)
                                                            ,@(when allow '(&allow-other-keys)))
                                                    (list ,@(nreverse pairs))))
                                        ,tail))))
                     (loop for (part init flag) in (nreverse parts) do
                       (let ((pair (temp `(car ,rows))))
                         (bind-part part `(if (car ,pair) (cdr ,pair) ,init))
                         (when flag (bind-name flag `(car ,pair)))
                         (setf rows (temp `(cdr ,rows))))))))
               (unpack (parts tail)
                 (when (and (consp parts) (eq (car parts) '&whole))
                   (pop parts)
                   (bind-part (pop parts) tail))
                 (loop while (and (consp parts) (not (member (car parts) lambda-list-keywords)))
                       do (let ((cell (check-tail tail)))
                            (bind-part (pop parts) `(car ,cell))
                            (setf tail (temp `(cdr ,cell)))))
                 (when (and (consp parts) (eq (car parts) '&optional))
                   (pop parts)
                   (loop while (and (consp parts) (not (member (car parts) lambda-list-keywords)))
                         do (destructuring-bind (part &optional init flag) (options (pop parts))
                              (bind-part part `(if ,tail (car ,tail) ,init))
                              (when flag (bind-name flag `(if ,tail t nil)))
                              (setf tail (temp `(cdr ,tail))))))
                 (let ((rest nil))
                   (when (and (consp parts) (member (car parts) '(&rest &body)))
                     (pop parts)
                     (unless (consp parts) (error "Missing rest pattern"))
                     (bind-part (pop parts) tail)
                     (setf rest t))
                   (cond ((and (consp parts) (eq (car parts) '&key))
                          (pop parts)
                          (let ((keys (loop while (and (consp parts) (not (eq (car parts) '&aux)))
                                            collect (pop parts))))
                            (bind-keys keys tail)))
                         ((and (not rest) parts (symbolp parts))
                          (bind-name parts tail)
                          (setf parts nil))
                         ((not rest) (temp `(if ,tail ,fail nil)))))
                 (when (and (consp parts) (eq (car parts) '&aux))
                   (pop parts)
                   (loop while (consp parts) do
                     (destructuring-bind (name &optional init) (options (pop parts))
                       (bind-name name init))))
                 (when parts (error "Invalid destructuring pattern ~S" parts))))
        (unless (listp pattern) (error "Expected a destructuring lambda list ~S" pattern))
        (unpack pattern (temp value))
        `(let* ,(nreverse bindings) ,@body)))))

;;; Adapt Evergreen lib/boot.lisp's DO and DO* expansion. The target
;;; has no PSETQ yet, so capture parallel steps in fresh lexical homes.
(defun expand-do (s form)
  (destructuring-bind (op bindings (test &rest results) &body body) form
    (let ((sequential (eq op (standard-name s "DO*")))
          (top (gensym "TOP")) (end (gensym "END"))
          (initial nil) (temps nil) (stores nil)
          (decls (loop while (and (consp (car body)) (eq (caar body) 'declare))
                       collect (pop body))))
      (dolist (binding bindings)
        (destructuring-bind (var &optional init (step nil given))
            (if (symbolp binding) (list binding) binding)
          (unless (symbolp var) (error "Invalid DO variable ~S" var))
          (push (list var init) initial)
          (when given
            (let ((value (if sequential step (gensym "STEP"))))
              (unless sequential (push (list value step) temps))
              (push (list (standard-name s "SETF") var value) stores)))))
      `(,(standard-name s "BLOCK") nil
        (,(if sequential 'let* 'let) ,(nreverse initial)
          ,@decls
          (,(standard-name s "TAGBODY")
           ,top (if ,test (,(standard-name s "GO") ,end))
           ,@body
           ,@(if temps `((let ,(nreverse temps) ,@(nreverse stores))) (nreverse stores))
           (,(standard-name s "GO") ,top)
           ,end)
          (progn ,@results))))))

;;; Adapted from Evergreen lib/boot.lisp, Copyright (C) 2026 Anthony Green.
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
;;; PPRINT-LOGICAL-BLOCK (CLHS 22.4). The body runs in a closure over the
;;; pretty stream and the list state; PPRINT-POP and
;;; PPRINT-EXIT-IF-LIST-EXHAUSTED leave its block when the block ends.
(defun expand-logical-block (s form)
  (destructuring-bind (op (stream object &key (prefix nil prefixp)
                                              (per-line-prefix nil per-line-p)
                                              (suffix nil suffixp)) &body body) form
    (declare (ignore op))
    (let* ((streams (world-stream-package (session-world s)))
           (var (cond ((null stream) (standard-name s "*STANDARD-OUTPUT*"))
                      ((eq stream t) (standard-name s "*TERMINAL-IO*"))
                      (t stream)))
           (obj (gensym "OBJECT")) (param (gensym "STREAM")) (state (gensym "STATE"))
           (block-name (gensym "BLOCK")) (value (gensym "VALUE")) (done (gensym "DONE")))
      ;; Omitted affixes use NIL internally. Explicit NIL is not a string.
      (flet ((affix (value supplied)
               (when supplied
                 (let ((v (gensym "AFFIX")))
                   `(let ((,v ,value))
                      (if (,(standard-name s "STRINGP") ,v) ,v
                          (,(standard-name s "ERROR") ',(standard-name s "TYPE-ERROR")
                           :datum ,v :expected-type ',(standard-name s "STRING"))))))))
        (setf prefix (affix prefix prefixp)
              per-line-prefix (affix per-line-prefix per-line-p)
              suffix (affix suffix suffixp)))
      `(let ((,obj ,object))
         (,(intern "%PP-LOGICAL-BLOCK" streams) ,var ,obj ,prefix ,per-line-prefix ,suffix
          (lambda (,param ,state)
            (declare (ignorable ,state))
            (let ((,var ,param))
              (declare (ignorable ,var))
              (block ,block-name
                (macrolet ((,(standard-name s "PPRINT-POP") ()
                             '(multiple-value-bind (,value ,done)
                                  (,(intern "%PP-POP" streams) ,state ,var)
                                (if ,done (return-from ,block-name nil) ,value)))
                           (,(standard-name s "PPRINT-EXIT-IF-LIST-EXHAUSTED") ()
                             '(if (,(intern "%PP-EXHAUSTED-P" streams) ,state)
                                  (return-from ,block-name nil))))
                  ,@body)))))))))

(defun expand-unreadable (s form)
  (destructuring-bind (op (object stream &rest options) &body body) form
    (declare (ignore op))
    (let ((obj (gensym)) (raw (gensym)) (out (gensym)) (show-type (gensym)) (show-id (gensym))
          (fmt (standard-name s "FORMAT"))
          (hash (intern "%KEY-HASH" (world-hash-package (session-world s)))))
      (let ((bindings nil) (seen nil))
        (loop for tail on options by #'cddr
              for (key value) = tail do
          (unless (cdr tail) (error "Missing PRINT-UNREADABLE-OBJECT option value"))
          (let ((var (ecase key (:type show-type) (:identity show-id))))
            (push (list (if (member var seen) (gensym) var) value) bindings)
            (push var seen)))
        (dolist (var (list show-type show-id))
          (unless (member var seen) (push (list var nil) bindings)))
        `(let* ((,obj ,object) (,raw ,stream)
                (,out (if ,raw (if (eq ,raw t) ,(standard-name s "*TERMINAL-IO*") ,raw)
                          ,(standard-name s "*STANDARD-OUTPUT*")))
                ,@(nreverse bindings))
           (if ,(standard-name s "*PRINT-READABLY*")
               (,(standard-name s "ERROR") ',(standard-name s "PRINT-NOT-READABLE") :object ,obj))
           (,fmt ,out "#<")
           (if ,show-type
               (,fmt ,out "~A " (,(standard-name s "TYPE-OF") ,obj)))
           ,@body
           ;; An identity hash remains stable when a young object moves.
           (if ,show-id
               (progn
                 (if ,(if body t `(if ,show-type nil t)) (,fmt ,out " "))
                 (,fmt ,out "~X" (,hash ,obj))))
           (,fmt ,out ">")
           nil)))))

(defun source-load-bindings (s path truename)
  (when path
    (list (list (standard-name s "*LOAD-PATHNAME*") (list (standard-name s "PATHNAME") path))
          (list (standard-name s "*LOAD-TRUENAME*") (list (standard-name s "PATHNAME") truename)))))

(defun io-bindings (s standard)
  (flet ((cl-name (name) (standard-name s name)))
    (append
     (list (list (cl-name "*READTABLE*") (list (cl-name "COPY-READTABLE") nil))
           (list (cl-name "*READ-DEFAULT-FLOAT-FORMAT*")
                 (list 'quote (cl-name "SINGLE-FLOAT")))
           (list (cl-name "*PRINT-PPRINT-DISPATCH*") (list (cl-name "MAKE-HASH-TABLE"))))
     ;; The image starts with its own random state, which
     ;; WITH-STANDARD-IO-SYNTAX leaves alone.
     (unless standard
       (list (list (cl-name "*RANDOM-STATE*") (list (cl-name "MAKE-RANDOM-STATE") t))
             (list (cl-name "*MACROEXPAND-HOOK*") (list 'quote (cl-name "FUNCALL")))))
     (loop for (name value) in (if standard *io-defaults* *initial-special-defaults*)
           collect (list (cl-name name)
                         (if (and (not standard) (equal name "*PRINT-READABLY*")) nil value))))))

(defun standard-io-form (s forms)
  `(let ((,(standard-name s "*PACKAGE*")
          (,(standard-name s "FIND-PACKAGE") "COMMON-LISP-USER"))
         ,@(io-bindings s t))
     ,@forms))

(defun compilation-unit-form (s form)
  (destructuring-bind (op options &rest body) form
    (declare (ignore op))
    (let ((unit (target-symbol (session-world s) "EGCL" "*COMPILATION-UNIT*" t))
          (override nil) (bindings nil))
      ;; Evaluate all option forms in source order. The first occurrence
      ;; determines the value even when later occurrences have effects.
      (loop while options do
        (unless (and (consp options) (eq (car options) :override)
                     (consp (cdr options)))
          (error "Invalid WITH-COMPILATION-UNIT options ~S" options))
        (let ((key (gensym)))
          (push (list key (second options)) bindings)
          (unless override (setf override key)))
        (setf options (cddr options)))
      ;; The outermost unit signals the warnings deferred to it on exit.
      (let ((fresh (gensym "UNIT"))
            (finish (let ((pkg (world-package-library (session-world s))))
                      (and pkg (intern "%FINISH-COMPILATION-UNIT" pkg)))))
        `(let ,(nreverse bindings)
           (let ((,fresh (if (and (not ,override) (,(standard-name s "BOUNDP") ',unit)
                                  ;; The REPL's implicit unit does not count.
                                  (not (,(standard-name s "NTH") 5 (,(standard-name s "SYMBOL-VALUE") ',unit))))
                             nil
                             ;; As NEW-COMPILATION-UNIT makes it.
                             (list nil nil nil (list 0 0) nil nil))))
             (,(standard-name s "PROGV") '(,unit)
              (list (or ,fresh (,(standard-name s "SYMBOL-VALUE") ',unit)))
              ,(if finish
                   `(,(standard-name s "MULTIPLE-VALUE-PROG1") (let () ,@body)
                     (,(standard-name s "WHEN") ,fresh (,finish ,fresh)))
                   `(let () ,@body)))))))))

;; Adapt Evergreen's WITH-SLOTS and WITH-ACCESSORS. Each name expands
;; to a place, so stores use the same expansion as explicit slot access.
(defun expand-instance-bindings (s form)
  (destructuring-bind (op bindings instance &body body) form
    (let ((object (gensym "INSTANCE"))
          (slots (eq op (standard-name s "WITH-SLOTS"))))
      `(let ((,object ,instance))
         (,(standard-name s "SYMBOL-MACROLET")
          ,(mapcar (lambda (binding)
                     (destructuring-bind (var target)
                         (if (and slots (symbolp binding)) (list binding binding) binding)
                       (unless (and (symbolp var) (symbolp target))
                         (error "Invalid instance binding in ~S" op))
                       (list var (if slots
                                     (list (standard-name s "SLOT-VALUE") object (list 'quote target))
                                     (list target object)))))
                   bindings)
          ,@body)))))

(defun install-conditionals (s)
  (dolist (spec '(("EGCL-FIBER" "FIBER" "SCHEDULER-GROUP") ("EGCL-THREAD" "MUTEX" "CONDITION-VARIABLE" "THREAD")))
    (let ((pkg (lookup-package (session-world s) (car spec))))
      (when pkg
        (dolist (type (cdr spec))
          (let ((predicate (intern (concatenate 'string type "-P") pkg)))
            (setf (gethash (intern type pkg) (session-types s))
                  (lambda (form env)
                    (declare (ignore env))
                    (unless (null (cdr form)) (error "Unexpected type arguments"))
                    (list (standard-name s "SATISFIES") predicate))))))))
  (let ((pkg (lookup-package (session-world s) "EGCL-FIBER")))
    (when pkg
      (setf (gethash (intern "WITH-FIBER-PINNED" pkg) (session-macros s))
            (lambda (form env)
              (declare (ignore env))
              (destructuring-bind (op (&optional (fiber (list (intern "CURRENT-FIBER" pkg)))) &body body) form
                (declare (ignore op))
                (let ((saved (gensym "FIBER")))
                  `(let ((,saved ,fiber))
                     (,(intern "FIBER-PIN" pkg) ,saved)
                     (,(standard-name s "UNWIND-PROTECT")
                      (progn ,@body)
                      (,(intern "FIBER-UNPIN" pkg) ,saved)))))))))
  (let ((pkg (lookup-package (session-world s) "EGCL-THREAD")))
    (when pkg
      (setf (gethash (intern "WITH-MUTEX" pkg) (session-macros s))
            (lambda (form env)
              (declare (ignore env))
              (destructuring-bind (op (mutex &rest options) &body body) form
                (declare (ignore op))
                (let ((lock (gensym "MUTEX")))
                  `(let ((,lock ,mutex))
                     (if (,(intern "GRAB-MUTEX" pkg) ,lock ,@options)
                         (,(standard-name s "UNWIND-PROTECT")
                          (progn ,@body)
                          (,(intern "RELEASE-MUTEX" pkg) ,lock))
                         nil))))))
      ;; (BARRIER (KIND) FORM*), as SB-THREAD:BARRIER: a memory barrier of
      ;; KIND, then FORMs. KIND is :COMPILER, :READ, :WRITE, :MEMORY or
      ;; :DATA-DEPENDENCY. The runtime operation orders compiled code too.
      (setf (gethash (intern "BARRIER" pkg) (session-macros s))
            (lambda (form env)
              (declare (ignore env))
              (destructuring-bind (op (kind) &body forms) form
                (declare (ignore op))
                (let ((order (position (and (symbolp kind) (symbol-name kind))
                                       '("COMPILER" "READ" "WRITE" "MEMORY" "DATA-DEPENDENCY")
                                       :test #'equal)))
                  (unless (and order (keywordp kind))
                    (error "Unknown barrier kind ~S: use :COMPILER, :READ, :WRITE, :MEMORY or :DATA-DEPENDENCY"
                           kind))
                  `(progn (,(target-symbol (session-world s) "EGCL-PRIM" "ATOMIC-OPERATION") 3 ,order)
                          ,@forms)))))))
  (dolist (name '("WITH-ACCESSORS" "WITH-SLOTS"))
    (setf (gethash (standard-name s name) (session-macros s))
          (lambda (form env) (declare (ignore env)) (expand-instance-bindings s form))))
  ;; Sample before formatting, so output allocation and CPU time stay
  ;; outside the measured interval. MULTIPLE-VALUE-PROG1 preserves even
  ;; zero values without converting them to a list.
  (setf (gethash (standard-name s "TIME") (session-macros s))
        (lambda (form env)
          (declare (ignore env))
          (destructuring-bind (op expression) form
            (declare (ignore op))
            (let ((clock (target-symbol (session-world s) "EGCL-PRIM" "CLOCK"))
                  (real (gensym)) (cpu (gensym)) (bytes (gensym)) (gc (gensym)))
              `(let ((,gc (,clock 6)) (,bytes (,clock 5))
                     (,cpu (,clock 1)) (,real (,clock 0)))
                 (,(standard-name s "MULTIPLE-VALUE-PROG1") ,expression
                   (,(standard-name s "FORMAT") ,(standard-name s "*TRACE-OUTPUT*")
                    "~&~D us elapsed, ~D us CPU, ~D us GC, ~D bytes allocated~%"
                    (- (,clock 0) ,real) (- (,clock 1) ,cpu)
                    (- (,clock 6) ,gc) (- (,clock 5) ,bytes))))))))
  (setf (gethash (standard-name s "WITH-COMPILATION-UNIT") (session-macros s))
        (lambda (form env) (declare (ignore env)) (compilation-unit-form s form)))
  (setf (gethash (standard-name s "WITH-STANDARD-IO-SYNTAX") (session-macros s))
        (lambda (form env) (declare (ignore env)) (standard-io-form s (cdr form))))
  (setf (gethash (standard-name s "DEFINE-METHOD-COMBINATION") (session-macros s))
        (lambda (form env) (declare (ignore env)) (expand-define-method-combination s form)))
  ;; FORMATTER (CLHS 22.4): a function of a stream and arguments that
  ;; returns the arguments the control string did not use.
  (setf (gethash (standard-name s "FORMATTER") (session-macros s))
        (lambda (form env)
          (declare (ignore env))
          (destructuring-bind (op control) form
            (declare (ignore op))
            (let ((stream (gensym "STREAM")) (args (gensym "ARGS")))
              `(lambda (,stream &rest ,args)
                 (,(intern "%FORMATTER-RUN" (world-stream-package (session-world s)))
                  ,stream ,control ,args))))))
  (setf (gethash (standard-name s "PPRINT-LOGICAL-BLOCK") (session-macros s))
        (lambda (form env) (declare (ignore env)) (expand-logical-block s form)))
  (setf (gethash (standard-name s "PRINT-UNREADABLE-OBJECT") (session-macros s))
        (lambda (form env) (declare (ignore env)) (expand-unreadable s form)))
  (dolist (op '("DO" "DO*"))
    (setf (gethash (standard-name s op) (session-macros s))
          (lambda (form env) (declare (ignore env)) (expand-do s form))))
  (setf (gethash (standard-name s "DESTRUCTURING-BIND") (session-macros s))
        (lambda (form env) (declare (ignore env)) (expand-destructuring-bind s form)))
  ;; As in Evergreen lib/boot.lisp, distinguish the two result protocols
  ;; at expansion time. Keep a private binding for cleanup on every exit.
  (setf (gethash (standard-name s "WITH-OUTPUT-TO-STRING") (session-macros s))
        (lambda (form env)
          (declare (ignore env))
          (destructuring-bind (op (var &optional string-form &rest keys) &body body) form
            (declare (ignore op))
            (let* ((stream (gensym "STREAM"))
                   (package (world-stream-package (session-world s)))
                   (open (if string-form
                             `(,(intern "%OPEN-ON-STRING" package) ,string-form ,@keys)
                             `(,(standard-name s "MAKE-STRING-OUTPUT-STREAM") ,@keys)))
                   (run `(let ((,var ,stream)) ,@body)))
              `(let ((,stream ,open))
                 (,(standard-name s "UNWIND-PROTECT")
                  ,(if string-form run
                       `(progn ,run
                               (,(standard-name s "VALUES")
                                (,(standard-name s "GET-OUTPUT-STREAM-STRING") ,stream))))
                  (,(intern "%CLOSE-OUTPUT" package) ,stream)))))))
  ;; Preserve the original stream for cleanup even when VAR is reassigned.
  ;; As in Evergreen lib/boot.lisp, abort only on non-local departure.
  (dolist (name '("WITH-OPEN-FILE" "WITH-OPEN-STREAM"))
    (setf (gethash (standard-name s name) (session-macros s))
          (lambda (form env)
            (declare (ignore env))
            (destructuring-bind (op (var source &rest options) &body body) form
              (let ((stream (gensym)) (abort (gensym))
                    (init (if (eq op (standard-name s "WITH-OPEN-FILE"))
                              `(,(standard-name s "OPEN") ,source ,@options)
                              (progn (when options (error "Invalid WITH-OPEN-STREAM binding"))
                                     source))))
                `(let ((,stream ,init) (,abort t))
                   (,(standard-name s "UNWIND-PROTECT")
                    (,(standard-name s "MULTIPLE-VALUE-PROG1")
                     (let ((,var ,stream)) ,@body)
                     (,(standard-name s "SETF") ,abort nil))
                    (if ,stream (,(standard-name s "CLOSE") ,stream :abort ,abort)))))))))
  ;; Evergreen's WITH-INPUT-FROM-STRING evaluates source, start and
  ;; end once and updates the caller's place only on normal return.
  (setf (gethash (standard-name s "WITH-INPUT-FROM-STRING") (session-macros s))
        (lambda (form env)
          (declare (ignore env))
          (destructuring-bind (op (var string &key (start 0) end index) &body body) form
            (declare (ignore op))
            (let* ((stream (gensym))
                   (package (world-input-package (session-world s)))
                   (run `(let ((,var ,stream)) ,@body)))
              `(let ((,stream (,(standard-name s "MAKE-STRING-INPUT-STREAM") ,string ,start ,end)))
                 (,(standard-name s "UNWIND-PROTECT")
                  ,(if index
                       `(,(standard-name s "MULTIPLE-VALUE-PROG1") ,run
                         (,(standard-name s "SETF") ,index
                          (,(intern "%INPUT-CURSOR" package) ,stream)))
                       run)
                  (,(intern "%CLOSE-INPUT" package) ,stream)))))))
  (install-place-macros s)
  (dolist (name '("PROG" "PROG*"))
    (setf (gethash (standard-name s name) (session-macros s))
          (lambda (form env)
            (declare (ignore env))
            (destructuring-bind (op bindings &rest body) form
              (let ((binder (if (eq op (standard-name s "PROG")) 'let 'let*))
                    (decls (loop while (and (consp (car body)) (eq (caar body) 'declare))
                                 collect (pop body))))
                `(,(standard-name s "BLOCK") nil
                   (,binder ,bindings ,@decls
                     (,(standard-name s "TAGBODY") ,@body))))))))
  (dolist (name '("CASE" "ECASE" "CCASE"))
    (setf (gethash (standard-name s name) (session-macros s))
          (lambda (form env) (expand-case s form env))))
  (dolist (op '("DO-SYMBOLS" "DO-EXTERNAL-SYMBOLS"))
    (setf (gethash (standard-name s op) (session-macros s))
          (lambda (form env) (declare (ignore env)) (expand-do-symbols s form))))
  ;; CLHS defines MULTIPLE-VALUE-SETQ as (VALUES (SETF (VALUES . VARS) FORM)),
  ;; so symbol macros among VARS assign through their expansions.
  (setf (gethash (standard-name s "MULTIPLE-VALUE-SETQ") (session-macros s))
        (lambda (form env)
          (declare (ignore env))
          (destructuring-bind (op vars value) form
            (declare (ignore op))
            (unless (and (listp vars) (every #'symbolp vars))
              (error "Invalid MULTIPLE-VALUE-SETQ variables ~S" vars))
            ;; With no variables the result is still the primary value.
            (if vars
                `(,(standard-name s "VALUES")
                  (,(standard-name s "SETF") (,(standard-name s "VALUES") ,@vars) ,value))
                `(,(standard-name s "VALUES") ,value)))))
  ;; LOAD-TIME-VALUE keeps FORM's value in a private symbol cell.
  ;; READ-ONLY-P is advisory.
  (setf (gethash (standard-name s "LOAD-TIME-VALUE") (session-macros s))
        (lambda (form env)
          (declare (ignore env))
          (destructuring-bind (op value &optional read-only-p) form
            (declare (ignore op read-only-p))
            (expand-load-time-value (or *active-compile-session* s) form value))))
  (setf (gethash (standard-name s "WITH-PACKAGE-ITERATOR") (session-macros s))
        (lambda (form env) (declare (ignore env)) (expand-with-package-iterator s form)))
  (setf (gethash (standard-name s "WITH-HASH-TABLE-ITERATOR") (session-macros s))
        (lambda (form env) (declare (ignore env)) (expand-with-hash-table-iterator s form)))
  (setf (gethash (standard-name s "DO-ALL-SYMBOLS") (session-macros s))
        (lambda (form env) (declare (ignore env)) (expand-do-symbols s form)))
  (setf (gethash (standard-name s "CTYPECASE") (session-macros s))
        (lambda (form env) (expand-ctypecase s form env)))
  (setf (gethash (standard-name s "PROG2") (session-macros s))
        (lambda (form env)
          (declare (ignore env))
          (destructuring-bind (op first second &rest forms) form
            (declare (ignore op))
            `(progn ,first (prog1 ,second ,@forms)))))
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
  (dolist (name '("PROG1" "COND" "AND" "OR" "WHEN" "UNLESS" "RETURN" "TYPECASE" "ETYPECASE"))
    (setf (gethash (standard-name s name) (session-macros s))
          (lambda (form env) (declare (ignore env)) (expand-conditional s form)))))
