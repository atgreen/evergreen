;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; Generalized references in the target compile-time environment.
(in-package #:egcl.xc)

(defun resolve-place (s place env)
  ;; As in Evergreen, stop at an explicit writer even if the reader
  ;; is itself a macro. Never run a compiler macro on a place.
  (loop repeat 128 do
    (when (consp place)
      (let* ((op (car place)) (writer (list (standard-name s "SETF") op))
             (expander (gethash op (session-place-expanders s))))
        (cond ((assoc writer (environment-local-functions env) :test #'equal)
               (return (values place nil)))
              (expander (return (values place expander)))
              ((or (gethash writer (session-functions s)) (gethash writer (session-helpers s)))
               (return (values place nil))))))
    (multiple-value-bind (next changed) (expansion-step place env nil)
      (unless changed (return (values place nil)))
      (setf place next))
    finally (error "Circular place expansion for ~S" place)))

(defun place-temps (args)
  (loop repeat (length args) collect (gensym "ARG")))

(defun values-place (s places env)
  ;; Each component receives one value. The remaining store variables
  ;; of a multi-store component are bound to NIL.
  (let ((temps nil) (inits nil) (stores nil) (writers nil) (readers nil)
        (values (standard-name s "VALUES")))
    (dolist (place places)
      (multiple-value-bind (vars forms news put get) (target-place s place env)
        (setf temps (append temps vars (cdr news))
              inits (append inits forms (make-list (length (cdr news)))))
        (push (or (car news) (gensym "IGNORED")) stores)
        (push put writers)
        (push get readers)))
    (values temps inits (nreverse stores)
            (cons values (nreverse writers)) (cons values (nreverse readers)))))

(defun resolved-expansion (s place expander env &optional public)
  (cond (expander (invoke-expander expander place env))
        ((and (consp place) (eq (car place) (standard-name s "VALUES")))
         (values-place s (cdr place) env))
        (t
         (unless (or (symbolp place) (and (consp place) (symbolp (car place))))
           (error "Invalid place ~S" place))
         (let* ((args (and (consp place) (cdr place)))
                (vars (place-temps args)) (store (gensym "STORE"))
                (saved (if (symbolp place) place (cons (car place) vars))))
           (values vars args (list store)
                   ;; Keep specialized stores for standard places. For
                   ;; user accessors expose the writer to code walkers.
                   (if (and public (consp place)
                            (not (eq (symbol-package (car place))
                                     (world-cl-package (session-world s)))))
                       `(,(standard-name s "FUNCALL")
                         (function (,(standard-name s "SETF") ,(car place))) ,store ,@vars)
                       (list (standard-name s "SETF") saved store))
                   saved)))))

(defun target-place (s place env &optional public)
  (multiple-value-bind (resolved expander) (resolve-place s place env)
    (resolved-expansion s resolved expander env public)))

(defun store-form (s stores rhs writer)
  (if (and stores (null (cdr stores)))
      `(let ((,(car stores) ,rhs)) ,writer)
      `(,(standard-name s "MULTIPLE-VALUE-BIND") ,stores ,rhs ,writer)))

(defun expand-assignment (s form env)
  (destructuring-bind (op &rest args) form
    (unless (= (length args) 2)
      (when (oddp (length args)) (error "Unpaired SETF place ~S" form))
      (return-from expand-assignment
        `(progn ,@(loop for (place value) on args by #'cddr collect (list op place value)))))
    (multiple-value-bind (place expander) (resolve-place s (first args) env)
      ;; Ordinary places terminate in Core's specialized stores. Avoid
      ;; allocating extra homes on every lexical assignment.
      (if (or expander (and (consp place) (eq (car place) (standard-name s "VALUES"))))
          (multiple-value-bind (vars inits stores writer)
              (resolved-expansion s place expander env)
            `(let* ,(mapcar #'list vars inits)
               ,(store-form s stores (second args) writer)))
          (if (eq place (first args)) form (list op place (second args)))))))

(defun expand-stack-place (s form env)
  ;; Evergreen lib/boot.lisp PUSH, PUSHNEW and POP. Evaluate the item before
  ;; the place and return the saved result independently of the writer.
  (let* ((newp (eq (car form) (standard-name s "PUSHNEW")))
         (pushp (or newp (eq (car form) (standard-name s "PUSH")))))
    (unless (if newp (>= (length form) 3) (= (length form) (if pushp 3 2)))
      (error "Invalid stack operation ~S" form))
    (multiple-value-bind (vars inits stores writer reader)
        (target-place s (if pushp (third form) (second form)) env)
      (let ((item (gensym "ITEM")) (result (gensym "LIST")))
        `(let* (,@(when pushp `((,item ,(second form))))
                ,@(mapcar #'list vars inits)
                (,result ,(cond (newp `(,(standard-name s "ADJOIN") ,item ,reader ,@(cdddr form)))
                               (pushp `(cons ,item ,reader))
                               (t reader))))
           ,(if pushp
                `(progn ,(store-form s stores result writer) ,result)
                `(prog1 (car ,result) ,(store-form s stores `(cdr ,result) writer))))))))

(defun expand-modification (s place env function args)
  (multiple-value-bind (vars inits stores writer reader) (target-place s place env)
    ;; CLHS 5.1.3: evaluate the place subforms and the other arguments
    ;; before reading the old value. Keep literal increments immediate.
    ;; A single lexical argument and a lexical place can be read
    ;; directly. Neither read can change the other binding.
    (let ((bindings nil) (values nil))
      (dolist (arg args)
        (if (or (known-constant-p s arg)
                (and (null (cdr args)) (symbolp reader) (symbolp arg)
                     (eq (second (variable-entry env reader)) :lexical)
                     (eq (second (variable-entry env arg)) :lexical)))
            (push arg values)
            (let ((tmp (gensym "ARG")))
              (push (list tmp arg) bindings)
              (push tmp values))))
      `(let* (,@(mapcar #'list vars inits) ,@(nreverse bindings))
         ,(store-form s stores (list* function reader (nreverse values)) writer)))))

(defun install-place-helpers (s)
  (let ((counter (standard-name s "*GENSYM-COUNTER*")))
    ;; Bind the target symbol under the session's PROGV. Host compiler
    ;; gensyms must neither consume nor reset this counter.
    #+(or sbcl egcl-host) (proclaim `(special ,counter))
    (pushnew counter (session-special-names s))
    (setf (gethash counter (session-compile-values s)) 0
          (gethash (standard-name s "GENSYM") (session-helpers s))
          ;; On target these are the same special. A host-style binding
          ;; would discard the increment when the helper returns.
          #+egcl #'gensym
          #-egcl (lambda (&optional (prefix "G"))
            (let ((*gensym-counter* (symbol-value counter)))
              (prog1 (gensym prefix) (setf (symbol-value counter) *gensym-counter*))))))
  (setf (gethash (standard-name s "GET-SETF-EXPANSION") (session-helpers s))
        (lambda (place &optional env)
          (let ((view (checked-environment s env)))
            (target-place (environment-session view) place view t)))))

(defun getf-expansion (s form env putf)
  (destructuring-bind (op place indicator &optional default) form
    (multiple-value-bind (vars forms stores writer reader) (target-place s place env)
      ;; Save the place subforms, indicator and default before the RHS.
      ;; Fetch the plist at store time so RHS changes to the place survive.
      (let ((key (gensym "KEY")) (fallback (gensym "DEFAULT")) (new (gensym "NEW")))
        (values (append vars (list key fallback)) (append forms (list indicator default))
                (list new)
                `(progn ,(store-form s stores `(,putf ,reader ,key ,new) writer) ,new)
                `(,op ,reader ,key ,fallback))))))

;;; Evergreen lib/boot.lisp ROTATEF. Bind each place's stores to its
;;; successor's values before any writer runs. Even a single place can
;;; have side effects in its subforms.
(defun expand-rotatef (s places env)
  (when places
    (let ((bindings nil) (stores nil) (writers nil) (readers nil))
      (dolist (place places)
        (multiple-value-bind (vars forms news put get) (target-place s place env)
          (setf bindings (append bindings (mapcar #'list vars forms)))
          (push news stores)
          (push put writers)
          (push get readers)))
      (let ((body `(progn ,@(nreverse writers) nil))
            (source (car (last readers))))
        ;; Wrap inside out, starting with the last place and first reader.
        (loop for names in stores for reader in readers do
          (setf body (store-form s names source body) source reader))
        `(let* ,bindings ,body)))))

;;; PSETF and PSETQ evaluate each place's subforms and then its value,
;;; left to right, before any store. Nest one binding per pair so the
;;; evaluation order follows the source exactly.
(defun expand-psetf (s form env)
  (let ((args (cdr form)))
    (when (oddp (length args)) (error "Unpaired ~S place ~S" (car form) form))
    (let ((pairs (loop for (place value) on args by #'cddr
                       collect (multiple-value-list (target-place s place env))
                       collect value))
          (writers nil))
      (loop for (parts value) on pairs by #'cddr
            do (push (fourth parts) writers))
      (let ((body `(progn ,@(nreverse writers) nil)))
        (loop for (value parts) on (reverse pairs) by #'cddr
              do (destructuring-bind (vars forms news put get) parts
                   (declare (ignore put get))
                   (setf body `(let* ,(mapcar #'list vars forms)
                                 ,(store-form s news value body)))))
        body))))

;;; SHIFTF reads every place left to right, then NEWVALUE, stores each
;;; successor's old value and returns the first place's old value.
(defun expand-shiftf (s form env)
  (let ((args (cdr form)))
    (when (< (length args) 2) (error "SHIFTF needs a place and a new value: ~S" form))
    (let ((bindings nil) (stores nil) (writers nil) (readers nil)
          (result (gensym "OLD")))
      (dolist (place (butlast args))
        (multiple-value-bind (vars forms news put get) (target-place s place env)
          (setf bindings (append bindings (mapcar #'list vars forms)))
          (push news stores)
          (push put writers)
          (push get readers)))
      (setf stores (nreverse stores) readers (nreverse readers))
      (let ((body `(progn ,@(nreverse writers) ,result))
            (sources (append (rest readers) (last args))))
        (loop for names in (reverse stores) for source in (reverse sources)
              do (setf body (store-form s names source body)))
        `(let* (,@bindings (,result ,(first readers))) ,body)))))

(defun byte-field-expansion (s form env)
  (destructuring-bind (op bytes place) form
    (multiple-value-bind (vars forms stores writer reader) (target-place s place env)
      ;; Evaluate the byte specifier first. Fetch the containing integer
      ;; after the new value, which may itself change the other bits.
      (let ((spec (gensym "BYTE")) (new (gensym "NEW"))
            (deposit (standard-name s (if (eq op (standard-name s "LDB")) "DPB" "DEPOSIT-FIELD"))))
        (values (cons spec vars) (cons bytes forms) (list new)
                `(progn ,(store-form s stores
                                     `(,deposit ,new ,spec ,reader) writer)
                        ,new)
                `(,op ,spec ,reader))))))

(defun install-place-macros (s)
  (dolist (name '("LDB" "MASK-FIELD"))
    (setf (gethash (standard-name s name) (session-place-expanders s))
          (lambda (form env) (byte-field-expansion s form env))))
  (setf (gethash (standard-name s "ROTATEF") (session-macros s))
        (lambda (form env) (expand-rotatef s (cdr form) env)))
  (dolist (name '("PSETF" "PSETQ"))
    (setf (gethash (standard-name s name) (session-macros s))
          (lambda (form env) (expand-psetf s form env))))
  (setf (gethash (standard-name s "SHIFTF") (session-macros s))
        (lambda (form env) (expand-shiftf s form env)))
  (let ((pkg (world-package-library (session-world s))))
    (when pkg
      (let ((setter (intern "%SET-READTABLE-CASE" pkg)))
        #+(or sbcl egcl-host)
        (setf (gethash setter (session-helpers s))
              (lambda (table mode) (setf (readtable-case table) mode)))
        (setf (gethash (standard-name s "READTABLE-CASE") (session-place-expanders s))
              (lambda (form env)
                (declare (ignore env))
                (destructuring-bind (op table) form
                  (let ((temp (gensym)) (store (gensym)))
                    (values (list temp) (list table) (list store)
                            (list setter temp store) (list op temp)))))))
      ;; Logical hosts belong to the target, so the host has no helper.
      (let ((setter (intern "%SET-LOGICAL-PATHNAME-TRANSLATIONS" pkg)))
        (setf (gethash (standard-name s "LOGICAL-PATHNAME-TRANSLATIONS") (session-place-expanders s))
              (lambda (form env)
                (declare (ignore env))
                (destructuring-bind (op host) form
                  (let ((temp (gensym)) (store (gensym)))
                    (values (list temp) (list host) (list store)
                            (list setter temp store) (list op temp)))))))
      ;; WITH-COMPILATION-UNIT in a compile-time helper: the host defers
      ;; no warnings.
      #+(or sbcl egcl-host)
      (setf (gethash (intern "%FINISH-COMPILATION-UNIT" pkg) (session-helpers s))
            (lambda (unit) (setf (car unit) nil)))
      (let ((putf (intern "%PUTF" pkg)))
        #+(or sbcl egcl-host)
        (setf (gethash putf (session-helpers s))
              (lambda (plist key value) (setf (getf plist key) value) plist))
        (setf (gethash (standard-name s "GETF") (session-place-expanders s))
              (lambda (form env) (getf-expansion s form env putf))))))
  ;; (SETF (THE TYPE PLACE) V) stores (THE TYPE V) into PLACE.
  (setf (gethash 'the (session-place-expanders s))
        (lambda (form env)
          (destructuring-bind (op type place) form
            (multiple-value-bind (vars inits stores writer reader) (target-place s place env)
              (values vars inits stores
                      `(let* ,(loop for store in stores collect (list store (list op type store)))
                         ,writer)
                      (list op type reader))))))
  ;; (SETF SUBSEQ) copies the new value with REPLACE, as CLHS specifies,
  ;; and returns it.
  (setf (gethash (standard-name s "SUBSEQ") (session-place-expanders s))
        (lambda (form env)
          (declare (ignore env))
          (destructuring-bind (op sequence start &optional end) form
            (let ((seq (gensym "SEQ")) (from (gensym "START")) (to (gensym "END"))
                  (store (gensym "NEW")))
              (values (list seq from to) (list sequence start end) (list store)
                      `(progn (,(standard-name s "REPLACE") ,seq ,store :start1 ,from :end1 ,to)
                              ,store)
                      (list op seq from to))))))
  ;; (SETF (APPLY #'F ARGS...) V) (CLHS 5.1.2.5). AREF, BIT and SBIT
  ;; store through the row-major index; any other F calls #'(SETF F).
  (setf (gethash (standard-name s "APPLY") (session-place-expanders s))
        (lambda (form env)
          (declare (ignore env))
          (destructuring-bind (op designator &rest arguments) form
            (let ((name (and (consp designator) (consp (cdr designator)) (null (cddr designator))
                             (member (car designator) (list 'quote (standard-name s "FUNCTION")))
                             (second designator)))
                  (vars (place-temps arguments)) (store (gensym "NEW")) (list (gensym "ARGS"))
                  (n (lambda (name) (standard-name s name))))
              (unless (and name (symbolp name) arguments)
                (error "Invalid APPLY place ~S" form))
              (values vars arguments (list store)
                      (if (member name (mapcar n '("AREF" "BIT" "SBIT")))
                          `(let ((,list (,(funcall n "LIST*") ,@vars)))
                             (,(funcall n "SETF")
                              (,(funcall n "ROW-MAJOR-AREF")
                               (car ,list)
                               (,(funcall n "APPLY") (function ,(funcall n "ARRAY-ROW-MAJOR-INDEX")) ,list))
                              ,store))
                          `(,op (function (,(funcall n "SETF") ,name)) ,store ,@vars))
                      `(,op (function ,name) ,@vars))))))
  (dolist (op '("PUSH" "PUSHNEW" "POP"))
    (setf (gethash (standard-name s op) (session-macros s))
          (lambda (form env) (expand-stack-place s form env))))
  ;; REMF splices the indicator's pair out of the plist, storing the
  ;; place only when the first pair goes. True when a pair was removed.
  (setf (gethash (standard-name s "REMF") (session-macros s))
        (lambda (form env)
          (destructuring-bind (op place indicator) form
            (declare (ignore op))
            (multiple-value-bind (vars inits stores writer reader) (target-place s place env)
              (let ((key (gensym "KEY")) (previous (gensym "PREVIOUS")) (tail (gensym "TAIL"))
                    (top (gensym "TOP")) (done (gensym "REMF"))
                    (n (lambda (name) (standard-name s name))))
                `(let* (,@(mapcar #'list vars inits) (,key ,indicator))
                   (,(funcall n "BLOCK") ,done
                    (let ((,previous nil) (,tail ,reader))
                      (,(funcall n "TAGBODY")
                       ,top
                       (if (not ,tail) (,(funcall n "RETURN-FROM") ,done nil))
                       (if (eq (car ,tail) ,key)
                           (,(funcall n "PROGN")
                            (if ,previous
                                (,(funcall n "RPLACD") (cdr ,previous) (cdr (cdr ,tail)))
                                (let ((,(first stores) (cdr (cdr ,tail)))) ,writer))
                            (,(funcall n "RETURN-FROM") ,done t)))
                       (,(funcall n "SETF") ,previous ,tail ,tail (cdr (cdr ,tail)))
                       (,(funcall n "GO") ,top))))))))))
  (dolist (name '("INCF" "DECF"))
    (setf (gethash (standard-name s name) (session-macros s))
          (lambda (form env)
            (destructuring-bind (op place &optional (delta 1)) form
              (expand-modification s place env
                                   (if (eq op (standard-name s "INCF")) '+ '-)
                                   (list delta)))))))

(defun host-place-form (s form env)
  ;; SBCL handles only the terminal store inside a compiled host helper.
  (let ((next (expansion-step form env nil)))
    (if (eq next form) (cons 'setf (cdr form)) next)))

(defun make-defsetf-expander (s args &optional name)
  (if (and (symbolp (car args)) (car args))
      (destructuring-bind (update &optional doc) args
        (declare (ignore doc))
        (lambda (place env)
          (declare (ignore env))
          (let ((vars (place-temps (cdr place))) (store (gensym "STORE")))
            (values vars (cdr place) (list store)
                    `(,update ,@vars ,store) (cons (car place) vars)))))
      (destructuring-bind (parameters stores &rest body) args
        (long-defsetf-expander
         (length stores)
         (build-expander s (long-defsetf-lambda-list parameters stores) body nil nil name)))))

(defun long-defsetf-lambda-list (parameters stores)
  ;; The writer is one expander over the store variables, then the
  ;; DEFSETF lambda list, so its declarations see both and its body has
  ;; the implicit block ACCESS-FN, as a macro's does.
  (append stores parameters))

(defun long-defsetf-expander (store-count builder)
  ;; BUILDER expands (ACCESS-FN store... argument...) to the writer form.
  (lambda (place env)
    ;; Leave literal keywords visible to the &KEY parser.
    (let* ((vars nil) (forms nil)
           (news (loop repeat store-count collect (gensym "STORE")))
           (arguments (loop for arg in (cdr place) collect
                        (if (keywordp arg) arg
                            (progn (push arg forms)
                                   (car (push (gensym "ARG") vars))))))
           (writer (funcall builder (list* (car place) (append news arguments)) env)))
      (values (nreverse vars) (nreverse forms) news writer (cons (car place) arguments)))))

(defun check-place-name (s name)
  (unless (and (symbolp name) (or (symbol-package name) (world-resident (session-world s)))
               (not (equal (symbol-home (session-world s) name) "COMMON-LISP")) (not (keywordp name)))
    (error "Invalid target SETF expander name ~S" name)))

#+egcl
(defun add-nested-place (name count builder)
  (let ((s (resident-session)))
    (check-place-name s name)
    (setf (gethash name (session-place-expanders s))
          (if count (long-defsetf-expander count builder) builder)))
  name)

(defun nested-place-form (s form)
  ;; Compile the expander where it is defined so it closes over lexicals.
  (destructuring-bind (op name parameters &rest body) form
    (let ((count nil))
      (when (eq op (standard-name s "DEFSETF"))
        (let ((stores (pop body)))
          (setf count (length stores)
                parameters (long-defsetf-lambda-list parameters stores))))
      `(,(intern "ADD-NESTED-PLACE" (lookup-package (session-world s) "EGCL.XC"))
        ',name ,count (function ,(expander-lambda s parameters body nil name))))))

(defun install-place-definition (s form loadp)
  (destructuring-bind (op name &rest args) form
    (check-place-name s name)
    (setf (gethash name (session-place-expanders s))
          (if (eq op (standard-name s "DEFSETF"))
              (make-defsetf-expander s args name)
              (build-expander s (first args) (rest args) nil nil name)))
    (when loadp (record-action s form))))

(defun modify-binder-lambda (s definition)
  ;; Adapt Evergreen's DEFINE-MODIFY-MACRO argument forwarding. Let
  ;; the ordinary expander binder evaluate optional defaults and bind
  ;; supplied-p flags, but forward only the positional arguments and rest.
  (destructuring-bind (parameters function &optional (doc nil docp)) definition
    (when docp (check-type doc string))
    (check-type function symbol)
    (let ((place (gensym "PLACE")) (vars nil) (rest nil) (optional nil))
      (loop for (spec . more) on parameters do
        (cond ((and (eq spec '&optional) (not optional)) (setf optional t))
              ((eq spec '&rest)
               (unless (and (= (length more) 1) (symbolp (car more)) (car more))
                 (error "Invalid &REST in modifying macro ~S" parameters))
               (setf rest (car more))
               (return))
              ((member spec lambda-list-keywords)
               (error "Invalid modifying macro parameter ~S" spec))
              ((symbolp spec) (push spec vars))
              ((and optional (consp spec) (symbolp (car spec))) (push (car spec) vars))
              (t (error "Invalid modifying macro parameter ~S" spec))))
      (expander-lambda s (cons place parameters)
                       `((list* ,place ,@(nreverse vars) ,rest)) nil))))

(defun wrap-modify-expander (s function bind)
  ;; A FASL stores the native binder. Resolve places in the loading session.
  (lambda (form env)
    (let ((arguments (funcall bind form env)))
      (expand-modification s (car arguments) env function (cdr arguments)))))

(defun build-modify-expander (s definition)
  (let ((form (modify-binder-lambda s definition)))
    (wrap-modify-expander s (second definition)
                          (compile-helper s (second form) (cddr form)))))
