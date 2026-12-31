;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package :evergreen.python)

;;; A recursive descent parser for a large subset of the Python 3 grammar.
;;; Every node is a list (KIND LOCATION . FIELDS). LOCATION is a cons
;;; (LINE . COLUMN), so the compiler can report errors in the source.

(defvar *tokens*)
(defvar *position*)

(defvar *p-annotations* :none "the (name . expression) pairs of the def being read")
(defvar *p-context* :module ":MODULE, :CLASS or :FUNCTION: what the statements being read are in")
(defvar *p-class-annotated* nil "whether the class body being read annotates a name")

(defparameter +keywords+
  '("False" "None" "True" "and" "as" "assert" "async" "await" "break" "class"
    "continue" "def" "del" "elif" "else" "except" "finally" "for" "from" "global"
    "if" "import" "in" "is" "lambda" "nonlocal" "not" "or" "pass" "raise"
    "return" "try" "while" "with" "yield"))

(defun p-peek (&optional (offset 0))
  (aref *tokens* (min (+ *position* offset) (1- (length *tokens*)))))

(defun p-next-token () (prog1 (p-peek) (incf *position*)))

(defun p-here (&optional (tok (p-peek))) (cons (token-line tok) (token-column tok)))

(defun p-op-p (text &optional (tok (p-peek)))
  (and (eq (token-kind tok) :op) (string= (token-value tok) text)))

(defun p-keyword-p (text &optional (tok (p-peek)))
  (and (eq (token-kind tok) :name) (string= (token-value tok) text)))

(defun p-parse-fail (message &rest args)
  (let ((tok (p-peek)))
    ;; Running out of input inside a block means the REPL should read more.
    (when (loop for i from *position* below (length *tokens*)
                always (member (token-kind (aref *tokens* i)) '(:dedent :newline :eof)))
      (error 'incomplete-source))
    (apply #'syntax-fail (token-line tok) (token-column tok) message args)))

(defun p-expect-op (text)
  (if (p-op-p text) (p-next-token) (p-parse-fail "expected '~A'" text)))

(defun p-expect-keyword (text)
  (if (p-keyword-p text) (p-next-token) (p-parse-fail "expected '~A'" text)))

(defun p-accept-op (text) (when (p-op-p text) (p-next-token)))
(defun p-accept-keyword (text) (when (p-keyword-p text) (p-next-token)))

(defun p-expect-name ()
  (let ((tok (p-peek)))
    (unless (and (eq (token-kind tok) :name) (not (member (token-value tok) +keywords+ :test #'string=)))
      (p-parse-fail "invalid syntax"))
    (token-value (p-next-token))))

(defun parse-module (text)
  (let ((*tokens* (tokenize text)) (*position* 0) (body nil))
    (loop until (eq (token-kind (p-peek)) :eof) do
      (if (eq (token-kind (p-peek)) :newline) (p-next-token)
          (setf body (append body (p-statement)))))
    body))

;;; Statements. STATEMENT returns a list, since "a; b" is several.

(defun p-block-body ()
  (p-expect-op ":")
  (if (eq (token-kind (p-peek)) :newline)
      (progn
        (p-next-token)
        (unless (eq (token-kind (p-peek)) :indent)
          (p-parse-fail "expected an indented block"))
        (p-next-token)
        (let ((body nil))
          (loop until (member (token-kind (p-peek)) '(:dedent :eof)) do
            (if (eq (token-kind (p-peek)) :newline) (p-next-token)
                (setf body (append body (p-statement)))))
          (when (eq (token-kind (p-peek)) :eof) (error 'incomplete-source))
          (p-next-token)
          body))
      (p-simple-statements)))

(defun p-statement ()
  (let ((tok (p-peek)))
    (if (eq (token-kind tok) :name)
        (let ((word (token-value tok)))
          (cond ((string= word "if") (list (p-if-statement)))
                ((string= word "while") (list (p-while-statement)))
                ((string= word "for") (list (p-for-statement)))
                ((string= word "def") (list (p-def-statement nil)))
                ((string= word "class") (list (p-class-statement nil)))
                ((string= word "try") (list (p-try-statement)))
                ((string= word "with") (list (p-with-statement)))
                ((string= word "async") (list (p-async-statement nil)))
                ;; match is a keyword only where a match statement starts.
                ((and (string= word "match") (p-soft-keyword-statement-p "match"))
                 (list (p-match-statement)))
                (t (p-simple-statements))))
        (if (p-op-p "@") (list (p-decorated)) (p-simple-statements)))))

(defun p-decorated ()
  (let ((decorators nil))
    (loop while (p-accept-op "@") do
      (push (p-named-expression) decorators)
      (unless (eq (token-kind (p-next-token)) :newline) (p-parse-fail "expected newline after decorator")))
    (setf decorators (nreverse decorators))
    (cond ((p-keyword-p "def") (p-def-statement decorators))
          ((p-keyword-p "async") (p-async-statement decorators))
          ((p-keyword-p "class") (p-class-statement decorators))
          (t (p-parse-fail "expected def or class after decorator")))))

(defun p-simple-statements ()
  (let ((statements (list (p-simple-statement))))
    (loop while (p-accept-op ";") do
      (if (eq (token-kind (p-peek)) :newline) (return)
          (push (p-simple-statement) statements)))
    (unless (eq (token-kind (p-peek)) :newline)
      (if (eq (token-kind (p-peek)) :eof) (error 'incomplete-source) (p-parse-fail "invalid syntax")))
    (p-next-token)
    (nreverse statements)))

(defun p-name-list ()
  (let ((names (list (p-expect-name))))
    (loop while (p-accept-op ",") do (push (p-expect-name) names))
    (nreverse names)))

(defun p-dotted-name ()
  (let ((name (p-expect-name)))
    (loop while (p-accept-op ".") do (setf name (concatenate 'string name "." (p-expect-name))))
    name))

(defun p-simple-statement ()
  (let* ((tok (p-peek)) (loc (p-here tok)) (word (and (eq (token-kind tok) :name) (token-value tok))))
    (flet ((ends-p () (or (p-op-p ";") (member (token-kind (p-peek)) '(:newline :eof)))))
      (cond
        ((and (equal word "type") (p-type-alias-p)) (p-type-alias))
        ((equal word "pass") (p-next-token) (list :pass loc))
        ((equal word "break") (p-next-token) (list :break loc))
        ((equal word "continue") (p-next-token) (list :continue loc))
        ((equal word "return") (p-next-token)
         (list :return loc (unless (ends-p) (p-star-expressions))))
        ((equal word "global") (p-next-token) (list :global loc (p-name-list)))
        ((equal word "nonlocal") (p-next-token) (list :nonlocal loc (p-name-list)))
        ((equal word "del") (p-next-token)
         (let ((targets (list (p-target-expression))))
           (loop while (and (p-accept-op ",") (not (ends-p))) do (push (p-target-expression) targets))
           (list :del loc (nreverse targets))))
        ((equal word "assert") (p-next-token)
         (let ((test (p-expression)))
           (list :assert loc test (when (p-accept-op ",") (p-expression)))))
        ((equal word "raise") (p-next-token)
         (if (ends-p) (list :raise loc nil nil)
             (let ((exc (p-expression)))
               (list :raise loc exc (when (p-accept-keyword "from") (p-expression))))))
        ((equal word "import") (p-next-token)
         (let ((names nil))
           (loop do (let ((name (p-dotted-name)))
                      (push (cons name (when (p-accept-keyword "as") (p-expect-name))) names))
                 while (p-accept-op ","))
           (list :import loc (nreverse names))))
        ((equal word "from") (p-next-token)
         (let ((level 0))
           (loop while (or (p-op-p ".") (p-op-p "...")) do
             (incf level (length (token-value (p-next-token)))))
           (let ((module (if (p-keyword-p "import") "" (p-dotted-name))))
             (p-expect-keyword "import")
             (if (p-accept-op "*")
                 (list :from loc module :all level)
                 (let ((paren (p-accept-op "(")) (names nil))
                   (loop do (let ((name (p-expect-name)))
                              (push (cons name (when (p-accept-keyword "as") (p-expect-name))) names))
                         while (and (p-accept-op ",") (not (and paren (p-op-p ")")))))
                   (when paren (p-expect-op ")"))
                   (list :from loc module (nreverse names) level))))))
        (t (p-expression-statement))))))

(defparameter +augmented+
  '("+=" "-=" "*=" "/=" "//=" "%=" "**=" ">>=" "<<=" "&=" "|=" "^=" "@="))

(defun p-expression-statement ()
  (let* ((loc (p-here)) (first (if (p-keyword-p "yield") (p-yield-expression) (p-star-expressions t))))
    (cond
      ((and (eq (token-kind (p-peek)) :op) (member (token-value (p-peek)) +augmented+ :test #'string=))
       (let ((op (token-value (p-next-token))))
         (p-check-target first t)
         (list :augassign loc first (subseq op 0 (1- (length op)))
               (if (p-keyword-p "yield") (p-yield-expression) (p-star-expressions)))))
      ((p-op-p ":")
       (p-next-token)
       (p-check-target first t)
       (let* ((annotation (p-expression))
              (statement (list :annassign loc first annotation
                               (when (p-accept-op "=")
                                 (if (p-keyword-p "yield") (p-yield-expression) (p-star-expressions))))))
         (if (and (eq *p-context* :class) (eq (car first) :name))
             ;; In a class body the annotation is recorded.
             (progn
               (setf *p-class-annotated* t)
               (list :if loc (list :const loc :true)
                     (list statement
                           (list :assign loc
                                 (list (list :subscript loc (list :name loc "__annotations__")
                                             (list :const loc (third first))))
                                 (p-helper-call loc ".annotation" (list :lambda loc nil annotation))))
                     nil))
             statement)))
      ((p-op-p "=")
       (let ((targets (list first)) value)
         (loop while (p-accept-op "=") do
           (push (if (p-keyword-p "yield") (p-yield-expression) (p-star-expressions t)) targets))
         (setf value (pop targets))
         (dolist (target targets) (p-check-target target nil))
         (list :assign loc (nreverse targets) value)))
      (t (list :expr loc first)))))

(defun p-check-target (node single)
  (ecase (car node)
    ((:name :attr :subscript) t)
    ((:tuple :list)
     (when single (syntax-fail (car (second node)) (cdr (second node))
                               "illegal p-expression for augmented assignment"))
     (mapc (lambda (x) (p-check-target (if (eq (car x) :starred) (third x) x) nil)) (third node)))
    ((:const :binop :unary :boolop :compare :call :dict :set :ifexp :lambda :listcomp
      :setcomp :dictcomp :genexp :fstring :starred :yield :yield-from :await :walrus :slice)
     (let ((loc (second node)))
       (syntax-fail (car loc) (cdr loc) "cannot assign to ~A"
                    (case (car node)
                      (:const (if (member (third node) '(nil :true :false)) (p-const-text (third node)) "literal"))
                      (:call "function call") (:lambda "lambda")
                      (:ifexp "conditional expression")
                      (otherwise "expression")))))))

(defun p-const-text (value)
  (case value ((nil) "None") (:true "True") (:false "False")))

(defun p-if-statement ()
  (let ((loc (p-here)))
    (p-next-token)
    (let* ((test (p-named-expression)) (body (p-block-body)))
      (list :if loc test body
            (cond ((p-keyword-p "elif") (list (p-if-statement)))
                  ((p-accept-keyword "else") (p-block-body)))))))

(defun p-while-statement ()
  (let ((loc (p-here)))
    (p-next-token)
    (let* ((test (p-named-expression)) (body (p-block-body)))
      (list :while loc test body (when (p-accept-keyword "else") (p-block-body))))))

(defun p-for-statement ()
  (let ((loc (p-here)))
    (p-next-token)
    (let ((target (p-target-list)))
      (p-expect-keyword "in")
      (let* ((iter (p-star-expressions)) (body (p-block-body)))
        (list :for loc target iter body (when (p-accept-keyword "else") (p-block-body)))))))

(defun p-target-list ()
  ;; for a, b in ...  The targets stop before "in".
  (let* ((loc (p-here)) (first (p-target-expression)))
    (if (p-op-p ",")
        (let ((items (list first)))
          (loop while (and (p-accept-op ",") (not (p-keyword-p "in")) (not (p-op-p "=")))
                do (push (p-target-expression) items))
          (let ((node (list :tuple loc (nreverse items)))) (p-check-target node nil) node))
        (progn (p-check-target first nil) first))))

(defun p-target-expression ()
  (if (p-op-p "*")
      (let ((loc (p-here))) (p-next-token) (list :starred loc (p-bitwise-or)))
      (p-bitwise-or)))

(defun p-with-statement ()
  (let ((loc (p-here)) (items nil))
    (p-next-token)
    (loop do (let ((context (p-expression)))
               (push (cons context (when (p-accept-keyword "as")
                                     (let ((target (p-target-expression))) (p-check-target target nil) target)))
                     items))
          while (p-accept-op ","))
    (list :with loc (nreverse items) (p-block-body))))

(defun p-try-statement ()
  (let ((loc (p-here)) (handlers nil) (orelse nil) (final nil))
    (p-next-token)
    (let ((body (p-block-body)))
      (loop while (p-keyword-p "except") do
        (let ((hloc (p-here)))
          (p-next-token)
          (when (p-op-p "*") (p-parse-fail "except* is not supported"))
          (if (p-op-p ":")
              (push (list hloc nil nil (p-block-body)) handlers)
              (let ((type (p-expression)) (name nil))
                (when (p-accept-op ",")
                  (let ((more (list type)))
                    (loop do (push (p-expression) more) while (p-accept-op ","))
                    (setf type (list :tuple hloc (nreverse more)))))
                (when (p-accept-keyword "as") (setf name (p-expect-name)))
                (push (list hloc type name (p-block-body)) handlers)))))
      (setf handlers (nreverse handlers))
      (when (p-accept-keyword "else")
        (unless handlers (p-parse-fail "else without except"))
        (setf orelse (p-block-body)))
      (when (p-accept-keyword "finally") (setf final (p-block-body)))
      (unless (or handlers final) (p-parse-fail "expected 'except' or 'finally' block"))
      (list :try loc body handlers orelse final))))

;;; Annotations
;;;
;;; def f(x: int) -> str keeps its annotations as functions that are
;;; called when f.__annotations__ is first read, so they may name things
;;; defined later, as in CPython 3.14. They ride on the definition as
;;; one more decorator, the innermost, which records them and returns
;;; the function unchanged.
;;;
;;; In a class body, x: int stores into the dict __annotations__ at once.

(defun p-note-annotation (name expression)
  (when (listp *p-annotations*) (push (cons name expression) *p-annotations*))
  expression)

(defun p-annotation-decorator (loc annotations)
  (apply #'p-helper-call loc ".annotated"
         (loop for (name . expression) in annotations
               collect (list :tuple loc (list (list :const loc name)
                                              (list :lambda loc nil expression))))))

(defun p-parameters (closer)
  ;; Returns a list of (KIND NAME DEFAULT) with KIND one of :POSITIONAL,
  ;; :STAR, :KEYWORD and :DOUBLE-STAR.
  (let ((params nil) (seen-star nil) (seen-default nil))
    (loop until (p-op-p closer) do
      (cond
        ((p-accept-op "/")
         (when (or seen-star (null params)) (p-parse-fail "invalid syntax")))
        ((p-accept-op "**")
         (push (list :double-star (p-expect-name) nil) params)
         (when (and (string= closer ")") (p-op-p ":"))
           (p-next-token)
           (p-note-annotation (second (first params)) (p-expression)))
         (p-accept-op ",")
         (unless (p-op-p closer) (p-parse-fail "arguments cannot follow var-keyword argument"))
         (return))
        ((p-accept-op "*")
         (when seen-star (p-parse-fail "* argument may appear only once"))
         (setf seen-star t)
         (if (or (p-op-p ",") (p-op-p closer))
             (push (list :bare-star nil nil) params)
             (progn
               (push (list :star (p-expect-name) nil) params)
               (when (and (string= closer ")") (p-accept-op ":"))
                 ;; *args: *Ts is allowed here.
                 (p-note-annotation (second (first params))
                                    (if (p-accept-op "*")
                                        (let ((loc (p-here)))
                                          (list :subscript loc
                                                (list :tuple loc (list (list :starred loc (p-expression))))
                                                (list :const loc 0)))
                                        (p-expression)))))))
        (t
         (let ((name (p-expect-name)) (default nil))
           (when (and (string= closer ")") (p-accept-op ":")) (p-note-annotation name (p-expression)))
           (when (p-accept-op "=") (setf default (p-expression)))
           (cond (seen-star (push (list :keyword name default) params))
                 (t (when (and seen-default (not default))
                      (p-parse-fail "non-default argument follows default argument"))
                    (when default (setf seen-default t))
                    (push (list :positional name default) params))))))
      (unless (p-accept-op ",") (return)))
    (setf params (nreverse params))
    (when (and (find :bare-star params :key #'car)
               (not (find :keyword params :key #'car)))
      (p-parse-fail "named arguments must follow bare *"))
    (let ((names (loop for p in params when (second p) collect (second p))))
      (loop for (name . more) on names
            when (member name more :test #'string=)
              do (p-parse-fail "duplicate argument '~A' in function definition" name)))
    (remove :bare-star params :key #'car)))

;;; Type parameters (PEP 695): def f[T](...), class C[T](...) and
;;; type X[T] = .... A type parameter is in scope only inside the
;;; statement, so the statement is wrapped in a hidden function that
;;; takes the parameters and is called at once:
;;;
;;;   class C[T](B): ...     def .generic(T):
;;;                              class C(B, Generic[T]): ...
;;;                              C.__type_params__ = (T,)
;;;                              return C
;;;                          C = .generic(TypeVar("T"))
;;;
;;; Bounds, defaults and the value of a type alias are evaluated when
;;; first asked for, as in CPython, so they may name things defined later.

(defun p-type-parameters ()
  "After [: a list of (NAME KIND BOUND DEFAULT), KIND 0 for T, 1 for *Ts, 2 for **P."
  (let ((parameters nil))
    (loop until (p-op-p "]")
          do (let* ((kind (cond ((p-accept-op "*") 1) ((p-accept-op "**") 2) (t 0)))
                    (name (p-expect-name))
                    (bound (when (p-accept-op ":") (p-expression)))
                    (default (when (p-accept-op "=") (p-expression))))
               (push (list name kind bound default) parameters))
             (unless (p-accept-op ",") (return)))
    (p-expect-op "]")
    (when (null parameters) (p-parse-fail "type parameter list cannot be empty"))
    (nreverse parameters)))

(defun p-type-parameter-values (loc parameters)
  "The call arguments that make each type parameter."
  (flet ((thunk (expression)
           (if expression (list :lambda loc nil expression) (list :const loc nil))))
    (loop for (name kind bound default) in parameters
          collect (list :positional
                        (p-helper-call loc ".type-parameter" (list :const loc name) (list :const loc kind)
                                       (thunk bound) (thunk default))))))

(defun p-with-type-parameters (loc name parameters statements)
  "STATEMENTS, which define NAME, with PARAMETERS in scope."
  (let ((wrapper (third (p-hidden-name loc)))
        (names (mapcar #'first parameters)))
    (list :if loc (list :const loc :true)
          (list (list :def loc wrapper
                      (mapcar (lambda (n) (list :positional n nil)) names)
                      (append statements
                              (list (list :assign loc
                                          (list (list :attr loc (list :name loc name) "__type_params__"))
                                          (list :tuple loc (mapcar (lambda (n) (list :name loc n)) names)))
                                    (list :return loc (list :name loc name))))
                      nil)
                (list :assign loc (list (list :name loc name))
                      (list :call loc (list :name loc wrapper) (p-type-parameter-values loc parameters))))
          nil)))

(defun p-type-alias-p ()
  "Whether the statement at the cursor is type X = ... or type X[...] = ...."
  (and (p-keyword-p "type")
       (eq (token-kind (p-peek 1)) :name)
       (not (member (token-value (p-peek 1)) +keywords+ :test #'string=))
       (or (p-op-p "=" (p-peek 2)) (p-op-p "[" (p-peek 2)))))

(defun p-type-alias ()
  (let ((loc (p-here)))
    (p-next-token)
    (let* ((name (p-expect-name))
           (parameters (when (p-accept-op "[") (p-type-parameters))))
      (p-expect-op "=")
      (let* ((value (p-expression))
             (names (mapcar #'first parameters))
             (alias (p-helper-call loc ".type-alias" (list :const loc name)
                                   (list :tuple loc (mapcar (lambda (n) (list :name loc n)) names))
                                   (list :lambda loc nil value))))
        (list :assign loc (list (list :name loc name))
              (if parameters
                  ;; The value sees the parameters: bind them with a lambda.
                  (list :call loc
                        (list :lambda loc (mapcar (lambda (n) (list :positional n nil)) names) alias)
                        (p-type-parameter-values loc parameters))
                  alias))))))

(defun p-def-statement (decorators)
  (let ((loc (p-here)))
    (p-next-token)
    (let* ((name (p-expect-name))
           (type-parameters (when (p-accept-op "[") (p-type-parameters))))
      (p-expect-op "(")
      (let* ((annotations nil)
             (params (let ((*p-annotations* nil))
                       (prog1 (p-parameters ")")
                         (p-expect-op ")")
                         (when (p-accept-op "->") (p-note-annotation "return" (p-expression)))
                         (setf annotations (reverse *p-annotations*)))))
             (body (let ((*p-context* :function)) (p-block-body)))
             (definition (list :def loc name params body
                               (if annotations
                                   (append decorators (list (p-annotation-decorator loc annotations)))
                                   decorators))))
        (if type-parameters
            (p-with-type-parameters loc name type-parameters (list definition))
            definition)))))

;; async with and async for are rewritten here into statements the
;; compiler already has: try, while and await.

(defvar *hidden-names* 0)

(defun p-hidden-name (loc)
  (list :name loc (format nil ".async~D" (incf *hidden-names*))))

(defun p-helper-call (loc name &rest arguments)
  "A call of a runtime helper. Their names start with a dot, which no
program can write."
  (list :call loc (list :name loc name) (mapcar (lambda (a) (list :positional a)) arguments)))

(defun p-method-call (loc object name &rest arguments)
  (list :call loc (list :attr loc object name)
        (mapcar (lambda (a) (list :positional a)) arguments)))

(defun p-async-with (loc items body)
  "async with A as T: BODY, for the first of ITEMS, the rest nested."
  (destructuring-bind ((context . target) &rest more) items
    (let* ((manager (p-hidden-name loc)) (ok (p-hidden-name loc))
           (error (p-hidden-name loc))
           (none (list :const loc nil))
           (enter (list :await loc (p-method-call loc manager "__aenter__")))
           (body (if more (list (p-async-with loc more body)) body)))
      (list :if loc (list :const loc :true)
            (list (list :assign loc (list manager) context)
                  (list :assign loc (list ok) (list :const loc :true))
                  (if target (list :assign loc (list target) enter) (list :expr loc enter))
                  (list :try loc body
                        (list (list loc (list :name loc "BaseException") (third error)
                                    (list (list :assign loc (list ok) (list :const loc :false))
                                          (list :if loc
                                                (list :unary loc "not"
                                                      (list :await loc
                                                            (p-method-call loc manager "__aexit__"
                                                                           (list :attr loc error "__class__")
                                                                           error none)))
                                                (list (list :raise loc nil nil))
                                                nil))))
                        nil
                        (list (list :if loc ok
                                    (list (list :expr loc
                                                (list :await loc
                                                      (p-method-call loc manager "__aexit__" none none none))))
                                    nil))))
            nil))))

(defun p-async-for (loc target iterable body orelse)
  (let ((iterator (p-hidden-name loc)) (value (p-hidden-name loc)) (broke (p-hidden-name loc)))
    (list :if loc (list :const loc :true)
          (append
           (list (list :assign loc (list iterator) (p-method-call loc iterable "__aiter__"))
                 (list :assign loc (list broke) (list :const loc :true))
                 (list :while loc (list :const loc :true)
                       (append
                        (list (list :try loc
                                    (list (list :assign loc (list value)
                                                (list :await loc (p-method-call loc iterator "__anext__"))))
                                    (list (list loc (list :name loc "StopAsyncIteration") nil
                                                (list (list :assign loc (list broke) (list :const loc :false))
                                                      (list :break loc))))
                                    nil nil)
                              (list :assign loc (list target) value))
                        body)
                       nil))
           (when orelse (list (list :if loc (list :unary loc "not" broke) orelse nil))))
          nil)))

(defun p-async-statement (decorators)
  ;; async def is a def whose node ends in :ASYNC. Calling it makes a
  ;; coroutine.
  (p-next-token)
  (cond ((p-keyword-p "def") (append (p-def-statement decorators) (list :async)))
        ((p-keyword-p "with")
         (destructuring-bind (loc items body) (cdr (p-with-statement))
           (p-async-with loc items body)))
        ((p-keyword-p "for")
         (destructuring-bind (loc target iterable body orelse) (cdr (p-for-statement))
           (p-async-for loc target iterable body orelse)))
        (t (p-parse-fail "expected def, with or for after async"))))

(defun p-class-statement (decorators)
  (let ((loc (p-here)))
    (p-next-token)
    (let* ((name (p-expect-name))
           (type-parameters (when (p-accept-op "[") (p-type-parameters)))
           (bases nil))
      (when (p-accept-op "(")
        (setf bases (p-call-arguments))
        (p-expect-op ")"))
      (flet ((p-block-body ()
               ;; A body that annotates names starts with an empty
               ;; __annotations__, after its docstring.
               (let* ((*p-context* :class) (*p-class-annotated* nil)
                      (body (p-block-body)))
                 (if *p-class-annotated*
                     (let ((start (list :assign loc (list (list :name loc "__annotations__"))
                                        (list :dict loc nil)))
                           (first (first body)))
                       (if (and (eq (car first) :expr) (eq (car (third first)) :const)
                                (stringp (third (third first))))
                           (list* first start (rest body))
                           (cons start body)))
                     body))))
      (if type-parameters
          ;; A generic class also derives from Generic[T, ...].
          (let ((generic (list :positional
                               (apply #'p-helper-call loc ".generic-base"
                                      (mapcar (lambda (p) (list :name loc (first p))) type-parameters))))
                (keywords (remove :positional bases :key #'car))
                (positional (remove :positional bases :key #'car :test-not #'eq)))
            (p-with-type-parameters
             loc name type-parameters
             (list (list :class loc name (append positional (list generic) keywords) (p-block-body) decorators))))
          (list :class loc name bases (p-block-body) decorators))))))

;;; Expressions

(defun p-star-expressions (&optional allow-starred)
  ;; "a, b" without parentheses is a tuple.
  (let* ((loc (p-here)) (first (p-star-expression allow-starred)))
    (if (p-op-p ",")
        (let ((items (list first)))
          (loop while (p-accept-op ",") do
            (if (p-expression-start-p) (push (p-star-expression t) items) (return)))
          (list :tuple loc (nreverse items)))
        (progn
          (when (and (eq (car first) :starred) (not allow-starred))
            (syntax-fail (car loc) (cdr loc) "can't use starred p-expression here"))
          first))))

(defun p-star-expression (allow)
  (if (and allow (p-op-p "*"))
      (let ((loc (p-here))) (p-next-token) (list :starred loc (p-bitwise-or)))
      (p-named-expression)))

(defun p-expression-start-p ()
  (let ((tok (p-peek)))
    (case (token-kind tok)
      ((:number :string :fstring) t)
      (:name (or (not (member (token-value tok) +keywords+ :test #'string=))
                 (member (token-value tok) '("None" "True" "False" "not" "lambda" "await" "yield")
                         :test #'string=)))
      (:op (member (token-value tok) '("(" "[" "{" "-" "+" "~" "*" "...") :test #'string=)))))

(defun p-named-expression ()
  (if (and (eq (token-kind (p-peek)) :name) (p-op-p ":=" (p-peek 1)))
      (let ((loc (p-here)) (name (p-expect-name)))
        (p-next-token)
        (list :walrus loc name (p-expression)))
      (p-expression)))

(defun p-expression ()
  (if (p-keyword-p "lambda")
      (p-lambda-expression)
      (let* ((loc (p-here)) (body (p-disjunction)))
        (if (p-keyword-p "if")
            (progn
              (p-next-token)
              (let ((test (p-disjunction)))
                (p-expect-keyword "else")
                (list :ifexp loc test body (p-expression))))
            body))))

(defun p-expression-no-cond ()
  (if (p-keyword-p "lambda") (p-lambda-expression) (p-disjunction)))

(defun p-lambda-expression ()
  (let ((loc (p-here)))
    (p-next-token)
    (let ((params (p-parameters ":")))
      (p-expect-op ":")
      (list :lambda loc params (p-expression)))))

(defun p-disjunction ()
  (let* ((loc (p-here)) (left (p-conjunction)))
    (loop while (p-keyword-p "or") do
      (progn (p-next-token) (setf left (list :boolop loc "or" left (p-conjunction)))))
    left))

(defun p-conjunction ()
  (let* ((loc (p-here)) (left (p-inversion)))
    (loop while (p-keyword-p "and") do
      (progn (p-next-token) (setf left (list :boolop loc "and" left (p-inversion)))))
    left))

(defun p-inversion ()
  (if (p-keyword-p "not")
      (let ((loc (p-here))) (p-next-token) (list :unary loc "not" (p-inversion)))
      (p-comparison)))

(defun p-comparison-operator ()
  (let ((tok (p-peek)))
    (cond ((and (eq (token-kind tok) :op)
                (member (token-value tok) '("<" ">" "==" ">=" "<=" "!=") :test #'string=))
           (token-value (p-next-token)))
          ((p-keyword-p "in") (p-next-token) "in")
          ((and (p-keyword-p "not") (p-keyword-p "in" (p-peek 1))) (p-next-token) (p-next-token) "not in")
          ((p-keyword-p "is")
           (p-next-token)
           (if (p-accept-keyword "not") "is not" "is")))))

(defun p-comparison ()
  (let* ((loc (p-here)) (first (p-bitwise-or)) (rest nil))
    (loop for op = (p-comparison-operator) while op do (push (cons op (p-bitwise-or)) rest))
    (if rest (list :compare loc first (nreverse rest)) first)))

(defmacro binary-level (name next ops)
  `(defun ,name ()
     (let* ((loc (p-here)) (left (,next)))
       (loop while (and (eq (token-kind (p-peek)) :op)
                        (member (token-value (p-peek)) ',ops :test #'string=))
             do (let ((op (token-value (p-next-token))))
                  (setf left (list :binop loc op left (,next)))))
       left)))

(binary-level p-bitwise-or p-bitwise-xor ("|"))
(binary-level p-bitwise-xor p-bitwise-and ("^"))
(binary-level p-bitwise-and p-shift-expression ("&"))
(binary-level p-shift-expression p-sum ("<<" ">>"))
(binary-level p-sum p-term ("+" "-"))
(binary-level p-term p-factor ("*" "/" "//" "%" "@"))

(defun p-factor ()
  (if (and (eq (token-kind (p-peek)) :op) (member (token-value (p-peek)) '("+" "-" "~") :test #'string=))
      (let* ((loc (p-here)) (op (token-value (p-next-token))) (operand (p-factor)))
        ;; Fold -5 so it prints and hashes like a literal.
        (if (and (string= op "-") (eq (car operand) :const) (numberp (third operand))
)
            (list :const loc (- (third operand)))
            (list :unary loc op operand)))
      (p-power)))

(defun p-power ()
  (let* ((loc (p-here)) (base (p-await-primary)))
    (if (p-op-p "**")
        (progn (p-next-token) (list :binop loc "**" base (p-factor)))
        base)))

(defun p-await-primary ()
  (if (p-keyword-p "await")
      (let ((loc (p-here)))
        (p-next-token)
        (list :await loc (p-primary)))
      (p-primary)))

(defun p-primary ()
  (let* ((loc (p-here)) (node (p-atom-expression)))
    (loop
      (progn
        (cond ((p-accept-op ".") (setf node (list :attr loc node (p-expect-name))))
              ((p-accept-op "(")
               (let ((args (p-call-arguments)))
                 (p-expect-op ")")
                 (setf node (list :call loc node args))))
              ((p-accept-op "[")
               (let ((index (p-slices)))
                 (p-expect-op "]")
                 (setf node (list :subscript loc node index))))
              (t (return node)))))))

(defun p-slices ()
  (let* ((loc (p-here)) (first (p-slice-item)))
    (if (p-op-p ",")
        (let ((items (list first)))
          (loop while (and (p-accept-op ",") (not (p-op-p "]"))) do (push (p-slice-item) items))
          (list :tuple loc (nreverse items)))
        first)))

(defun p-slice-item ()
  (let ((loc (p-here)))
    (flet ((part () (unless (or (p-op-p ":") (p-op-p "]") (p-op-p ",")) (p-expression))))
      (let ((lower (part)))
        (if (p-accept-op ":")
            (let ((upper (part)))
              (list :slice loc lower upper (when (p-accept-op ":") (part))))
            (or lower (p-parse-fail "invalid syntax")))))))

(defun p-call-arguments ()
  ;; Returns a list of (:positional expr), (:star expr), (:keyword name expr)
  ;; and (:double-star expr).
  (let ((args nil) (keywords-seen nil))
    (loop until (p-op-p ")") do
      (cond ((p-accept-op "**") (push (list :double-star (p-expression)) args) (setf keywords-seen t))
            ((p-accept-op "*") (push (list :star (p-expression)) args))
            ((and (eq (token-kind (p-peek)) :name) (p-op-p "=" (p-peek 1)))
             (let ((name (p-expect-name)))
               (p-next-token)
               (when (find-if (lambda (a) (and (eq (car a) :keyword) (string= (second a) name))) args)
                 (p-parse-fail "keyword argument repeated: ~A" name))
               (push (list :keyword name (p-expression)) args)
               (setf keywords-seen t)))
            (t
             (let ((value (p-named-expression)))
               (when (p-keyword-p "for")
                 (setf value (list :genexp (second value) value (p-comprehension-clauses))))
               (when keywords-seen
                 (syntax-fail (car (second value)) (cdr (second value))
                              "positional argument follows keyword argument"))
               (push (list :positional value) args))))
      (unless (p-accept-op ",") (return)))
    (nreverse args)))

(defun p-comprehension-clauses ()
  (let ((clauses nil))
    (loop while (p-keyword-p "for") do
      (p-next-token)
      (let ((target (p-target-list)))
        (p-expect-keyword "in")
        (let ((iter (p-disjunction)) (ifs nil))
          (loop while (p-accept-keyword "if") do (push (p-expression-no-cond) ifs))
          (push (list target iter (nreverse ifs)) clauses))))
    (nreverse clauses)))

(defun p-yield-expression ()
  (let ((loc (p-here)))
    (p-next-token)
    (cond ((p-accept-keyword "from") (list :yield-from loc (p-expression)))
          ((or (p-op-p ")") (p-op-p "]") (p-op-p "}") (p-op-p "=") (member (token-kind (p-peek)) '(:newline :eof)))
           (list :yield loc nil))
          (t (list :yield loc (p-star-expressions))))))

(defun p-atom-expression ()
  (let* ((tok (p-peek)) (loc (p-here tok)))
    (case (token-kind tok)
      (:number (p-next-token) (list :const loc (token-value tok)))
      (:tstring
       ;; A template string (PEP 750) keeps its text and values apart.
       (p-next-token)
       (let ((strings nil) (fields nil) (pending ""))
         (dolist (part (parse-fstring (token-value tok) loc))
           (if (stringp part)
               (setf pending (concatenate 'string pending part))
               (destructuring-bind (expression conversion spec &optional source) part
                 (push pending strings)
                 (setf pending "")
                 (push (list :tuple loc
                             (list expression
                                   (list :const loc (or source ""))
                                   (list :const loc (and conversion (string conversion)))
                                   (if spec (list :fstring loc spec) (list :const loc ""))))
                       fields))))
         (push pending strings)
         (p-helper-call loc ".template"
                        (list :tuple loc (mapcar (lambda (s) (list :const loc s)) (nreverse strings)))
                        (list :tuple loc (nreverse fields)))))
      ((:string :fstring)
       ;; Adjacent literals concatenate.
       (let ((parts nil) (fstring nil) (bytes nil))
         (loop while (member (token-kind (p-peek)) '(:string :fstring)) do
           (let ((tok (p-next-token)))
             (when (eq (token-kind tok) :fstring) (setf fstring t))
             (if (stringp (token-value tok))
                 (push (if (eq (token-kind tok) :fstring)
                           (parse-fstring (token-value tok) (p-here tok))
                           (list (token-value tok)))
                       parts)
                 (progn (setf bytes t) (push (token-value tok) parts)))))
         (setf parts (nreverse parts))
         (cond (bytes
                (when (some #'listp parts) (syntax-fail (car loc) (cdr loc) "cannot mix bytes and nonbytes literals"))
                (list :const loc (apply #'concatenate '(vector (unsigned-byte 8)) parts)))
               (fstring (list :fstring loc (apply #'append parts)))
               (t (list :const loc (apply #'concatenate 'string (apply #'append parts)))))))
      (:name
       (let ((word (token-value tok)))
         (cond ((string= word "None") (p-next-token) (list :const loc nil))
               ((string= word "True") (p-next-token) (list :const loc :true))
               ((string= word "False") (p-next-token) (list :const loc :false))
               ((string= word "yield") (p-parse-fail "'yield' outside parentheses here"))
               ((member word +keywords+ :test #'string=) (p-parse-fail "invalid syntax"))
               (t (p-next-token) (list :name loc word)))))
      (:op
       (cond
         ((p-accept-op "...") (list :const loc :ellipsis))
         ((p-accept-op "(")
          (cond ((p-accept-op ")") (list :tuple loc nil))
                ((p-keyword-p "yield") (prog1 (p-yield-expression) (p-expect-op ")")))
                (t
                 (let ((first (p-star-expression t)))
                   (cond ((p-keyword-p "for")
                          (prog1 (list :genexp loc first (p-comprehension-clauses)) (p-expect-op ")")))
                         ((p-op-p ",")
                          (let ((items (list first)))
                            (loop while (and (p-accept-op ",") (not (p-op-p ")")))
                                  do (push (p-star-expression t) items))
                            (p-expect-op ")")
                            (list :tuple loc (nreverse items))))
                         (t (p-expect-op ")")
                            (when (eq (car first) :starred)
                              (syntax-fail (car loc) (cdr loc) "cannot use starred p-expression here"))
                            first))))))
         ((p-accept-op "[")
          (if (p-accept-op "]") (list :list loc nil)
              (let ((first (p-star-expression t)))
                (if (p-keyword-p "for")
                    (prog1 (list :listcomp loc first (p-comprehension-clauses)) (p-expect-op "]"))
                    (let ((items (list first)))
                      (loop while (and (p-accept-op ",") (not (p-op-p "]"))) do (push (p-star-expression t) items))
                      (p-expect-op "]")
                      (list :list loc (nreverse items)))))))
         ((p-accept-op "{") (p-brace-display loc))
         (t (p-parse-fail "invalid syntax"))))
      (otherwise (p-parse-fail "invalid syntax")))))

(defun p-brace-display (loc)
  (when (p-accept-op "}") (return-from p-brace-display (list :dict loc nil)))
  (flet ((entry ()
           (if (p-accept-op "**") (cons :double-star (p-bitwise-or))
               (let ((key (p-expression)))
                 (p-expect-op ":")
                 (cons key (p-expression))))))
    (if (or (p-op-p "**")
            ;; A dictionary has a colon after its first expression.
            (let ((*position* *position*))
              (p-expression)
              (p-op-p ":")))
        (let ((first (entry)))
          (if (and (p-keyword-p "for") (not (eq (car first) :double-star)))
              (prog1 (list :dictcomp loc (car first) (cdr first) (p-comprehension-clauses)) (p-expect-op "}"))
              (let ((items (list first)))
                (loop while (and (p-accept-op ",") (not (p-op-p "}"))) do (push (entry) items))
                (p-expect-op "}")
                (list :dict loc (nreverse items)))))
        (let ((first (p-star-expression t)))
          (if (p-keyword-p "for")
              (prog1 (list :setcomp loc first (p-comprehension-clauses)) (p-expect-op "}"))
              (let ((items (list first)))
                (loop while (and (p-accept-op ",") (not (p-op-p "}"))) do (push (p-star-expression t) items))
                (p-expect-op "}")
                (list :set loc (nreverse items))))))))

(defun parse-fstring (text loc)
  ;; Returns a list of strings and (EXPRESSION CONVERSION SPEC) parts.
  ;; SPEC is itself a list of such parts.
  (let ((i 0) (n (length text)))
    (labels ((fail (message) (syntax-fail (car loc) (cdr loc) "f-string: ~A" message))
             (parts (stop)
               (let ((out (make-string-output-stream)) (result nil))
                 (flet ((flush ()
                          (let ((s (get-output-stream-string out)))
                            (when (plusp (length s)) (push s result)))))
                   (loop
                     (when (>= i n)
                       (when stop (fail "expecting '}'"))
                       (return))
                     (let ((c (char text i)))
                       (cond ((and stop (char= c #\})) (return))
                             ((and (char= c #\{) (< (1+ i) n) (char= (char text (1+ i)) #\{))
                              (write-char #\{ out) (incf i 2))
                             ((and (char= c #\}) (< (1+ i) n) (char= (char text (1+ i)) #\}))
                              (write-char #\} out) (incf i 2))
                             ((char= c #\}) (fail "single '}' is not allowed"))
                             ((char= c #\{)
                              (incf i)
                              (flush)
                              (push (replacement) result))
                             (t (write-char c out) (incf i)))))
                   (flush)
                   (nreverse result))))
             (replacement ()
               ;; Find the end of the expression, respecting brackets and strings.
               (let ((start i) (depth 0) (quote-char nil))
                 (loop
                   (when (>= i n) (fail "expecting '}'"))
                   (let ((c (char text i)))
                     (cond (quote-char (cond ((char= c #\\) (incf i))
                                             ((char= c quote-char) (setf quote-char nil))))
                           ((find c "'\"") (setf quote-char c))
                           ((find c "([{") (incf depth))
                           ((and (find c ")]}") (plusp depth)) (decf depth))
                           ((and (zerop depth) (find c "}:!"))
                            (unless (and (char= c #\!) (< (1+ i) n) (char= (char text (1+ i)) #\=))
                              (return)))))
                   (incf i))
                 (let* ((source (subseq text start i))
                        (self-doc (let ((trimmed (string-right-trim " " source)))
                                    (and (plusp (length trimmed))
                                         (char= (char trimmed (1- (length trimmed))) #\=)
                                         (not (find (char trimmed (max 0 (- (length trimmed) 2))) "=!<>")))))
                        (expression-text (if self-doc
                                             (subseq source 0 (position #\= source :from-end t))
                                             source))
                        (expr (let ((*tokens* (handler-case (tokenize (format nil "(~A)" expression-text))
                                                (incomplete-source () (fail "invalid expression"))))
                                    (*position* 0))
                                (prog1 (p-star-expressions)
                                  (unless (eq (token-kind (p-peek)) :newline)
                                    (fail "invalid expression")))))
                        (conversion (when (and (< i n) (char= (char text i) #\!))
                                      (incf i)
                                      (prog1 (char text i) (incf i))))
                        (spec (when (and (< i n) (char= (char text i) #\:))
                                (incf i)
                                (parts t))))
                   (when (>= i n) (fail "expecting '}'"))
                   (incf i)
                   (relocate expr loc)
                   (if self-doc
                       (list :self-doc source (list expr (or conversion (unless spec #\r)) spec))
                       (list expr conversion spec))))))
      (let ((result (parts nil)))
        ;; Flatten self documenting parts into their text plus the field.
        (loop for part in result
              if (and (consp part) (eq (car part) :self-doc))
                append (list (second part) (third part))
              else collect part)))))

;; Expressions inside an f-string report the f-string's position.
(defun relocate (x loc)
  (when (and (consp x) (not (and (integerp (car x)) (integerp (cdr x)))))
    (when (and (keywordp (car x)) (consp (cdr x)) (consp (cadr x))
               (integerp (car (cadr x))) (integerp (cdr (cadr x))))
      (setf (cadr x) loc))
    (relocate (car x) loc)
    (relocate (cdr x) loc))
  x)
