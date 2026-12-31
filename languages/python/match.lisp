;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package :evergreen.python)

;;; The match statement (PEP 634).
;;;
;;; The parser reads each case pattern into a small tree and rewrites the
;;; statement into nodes the compiler already has: the subject goes in a
;;; hidden name, and each case is an if whose test is an expression that
;;; checks the pattern and binds its names with := as it goes. Sequence,
;;; mapping and class patterns ask a helper for the parts to look at.
;;; The helpers are builtins whose names start with a dot, which no
;;; program can spell.
;;;
;;; A name bound by a pattern that then fails stays bound, as PEP 634
;;; allows.

;;; Patterns
;;;   (:wild)  (:capture NAME)  (:value NODE)  (:same NODE)
;;;   (:or PATTERN...)  (:as PATTERN NAME)
;;;   (:sequence BEFORE STAR AFTER)     STAR is NIL, T for *_ or a name
;;;   (:mapping ((KEY-NODE . PATTERN)...) REST)
;;;   (:class CLASS-NODE (PATTERN...) ((NAME . PATTERN)...))

(defun p-soft-keyword-statement-p (word)
  "Whether the statement at the cursor is a match or case clause: the
word, then anything, then a colon that ends the line."
  (and (p-keyword-p word)
       (let ((next (p-peek 1)))
         (not (or (member (token-kind next) '(:newline :eof))
                  (and (eq (token-kind next) :op)
                       (member (token-value next) '("=" "." "," ")" "]" "}" ":" ";" "+=" "-=" "*=" "/=" "|=")
                               :test #'string=)))))
       (loop for i from 1
             for tok = (p-peek i)
             do (case (token-kind tok)
                  (:eof (return nil))
                  (:newline
                   (return (and (p-op-p ":" (p-peek (1- i)))
                                (or (string= word "case")
                                    ;; match x: is followed by an indented case.
                                    (and (eq (token-kind (p-peek (1+ i))) :indent)
                                         (p-keyword-p "case" (p-peek (+ i 2))))))))))))

(defun p-match-statement ()
  (let ((loc (p-here)))
    (p-next-token)
    (let* ((subject-node (p-star-expressions))
           (subject (p-hidden-name loc))
           (cases nil))
      (p-expect-op ":")
      (unless (eq (token-kind (p-next-token)) :newline) (p-parse-fail "expected a new line after match"))
      (unless (eq (token-kind (p-next-token)) :indent) (p-parse-fail "expected an indented block"))
      (loop until (member (token-kind (p-peek)) '(:dedent :eof)) do
        (cond ((eq (token-kind (p-peek)) :newline) (p-next-token))
              ((p-keyword-p "case")
               (let ((case-loc (p-here)))
                 (p-next-token)
                 (let* ((pattern (p-open-pattern))
                        (guard (when (p-accept-keyword "if") (p-named-expression)))
                        (body (p-block-body))
                        (test (p-pattern-test pattern subject case-loc)))
                   (push (list case-loc
                               (if guard (list :boolop case-loc "and" test guard) test)
                               body)
                         cases))))
              (t (p-parse-fail "expected 'case'"))))
      (when (eq (token-kind (p-peek)) :eof) (error 'incomplete-source))
      (p-next-token)
      (let ((chain nil))
        (dolist (clause cases)
          (destructuring-bind (case-loc test body) clause
            (setf chain (list (list :if case-loc test body chain)))))
        (list :if loc (list :const loc :true)
              (cons (list :assign loc (list subject) subject-node) chain)
              nil)))))

(defun p-open-pattern ()
  "A case's pattern: a, b without brackets is a sequence pattern."
  (let ((first (p-star-pattern)))
    (if (p-op-p ",")
        (let ((items (list first)))
          (loop while (and (p-accept-op ",") (not (p-keyword-p "if")) (not (p-op-p ":")))
                do (push (p-star-pattern) items))
          (p-sequence-pattern (nreverse items)))
        (progn (when (eq (car first) :star) (p-parse-fail "a starred name needs a sequence pattern"))
               first))))

(defun p-star-pattern ()
  (if (p-accept-op "*")
      (let ((name (p-expect-name))) (list :star (if (string= name "_") t name)))
      (p-pattern)))

(defun p-sequence-pattern (items)
  (let ((star (position :star items :key #'car)))
    (when (and star (find :star items :key #'car :start (1+ star)))
      (p-parse-fail "multiple starred names in sequence pattern"))
    (if star
        (list :sequence (subseq items 0 star) (second (nth star items)) (subseq items (1+ star)))
        (list :sequence items nil nil))))

(defun p-pattern ()
  (let ((pattern (p-or-pattern)))
    (if (p-accept-keyword "as")
        (let ((name (p-expect-name)))
          (when (string= name "_") (p-parse-fail "cannot use '_' as a target"))
          (list :as pattern name))
        pattern)))

(defun p-or-pattern ()
  (let ((first (p-closed-pattern)))
    (if (p-op-p "|")
        (let ((alternatives (list first)))
          (loop while (p-accept-op "|") do (push (p-closed-pattern) alternatives))
          (cons :or (nreverse alternatives)))
        first)))

(defun p-pattern-items (close)
  (let ((items nil))
    (loop until (p-op-p close)
          do (push (p-star-pattern) items)
             (unless (p-accept-op ",") (return)))
    (p-expect-op close)
    (nreverse items)))

(defun p-literal-pattern ()
  "A number, with a sign and an imaginary part, or strings."
  (let* ((loc (p-here)) (negative (p-accept-op "-"))
         (tok (p-peek)))
    (unless (eq (token-kind tok) :number) (p-parse-fail "invalid pattern"))
    (p-next-token)
    (let ((node (list :const loc (if negative (- (token-value tok)) (token-value tok)))))
      (loop while (or (p-op-p "+") (p-op-p "-"))
            do (let ((op (token-value (p-next-token))) (imaginary (p-peek)))
                 (unless (eq (token-kind imaginary) :number) (p-parse-fail "invalid pattern"))
                 (p-next-token)
                 (setf node (list :binop loc op node (list :const loc (token-value imaginary))))))
      (list :value node))))

(defun p-closed-pattern ()
  (let* ((tok (p-peek)) (loc (p-here tok)))
    (case (token-kind tok)
      (:number (p-literal-pattern))
      ((:string :fstring)
       (when (eq (token-kind tok) :fstring) (p-parse-fail "patterns may not be f-strings"))
       (list :value (p-atom-expression)))
      (:op
       (cond ((p-op-p "-") (p-literal-pattern))
             ((p-accept-op "(")
              ;; () and (a, b) are sequences. (p) is p itself.
              (if (p-accept-op ")")
                  (list :sequence nil nil nil)
                  (let ((first (p-star-pattern)))
                    (if (p-op-p ",")
                        (progn (p-next-token)
                               (p-sequence-pattern (cons first (p-pattern-items ")"))))
                        (progn (p-expect-op ")")
                               (if (eq (car first) :star) (p-sequence-pattern (list first)) first))))))
             ((p-accept-op "[") (p-sequence-pattern (p-pattern-items "]")))
             ((p-accept-op "{")
              (let ((entries nil) (rest nil))
                (loop until (p-op-p "}")
                      do (if (p-accept-op "**")
                             (setf rest (p-expect-name))
                             (let ((key (p-mapping-key)))
                               (p-expect-op ":")
                               (push (cons key (p-pattern)) entries)))
                         (unless (p-accept-op ",") (return)))
                (p-expect-op "}")
                (list :mapping (nreverse entries) rest)))
             (t (p-parse-fail "invalid pattern"))))
      (:name
       (let ((word (token-value tok)))
         (cond ((member word '("None" "True" "False") :test #'string=)
                (list :same (p-atom-expression)))
               ((member word +keywords+ :test #'string=) (p-parse-fail "invalid pattern"))
               (t
                (p-next-token)
                (let ((node (list :name loc word)) (dotted nil))
                  (loop while (p-accept-op ".")
                        do (setf node (list :attr loc node (p-expect-name)) dotted t))
                  (cond ((p-accept-op "(") (p-class-pattern node))
                        (dotted (list :value node))
                        ((string= word "_") (list :wild))
                        (t (list :capture word))))))))
      (t (p-parse-fail "invalid pattern")))))

(defun p-mapping-key ()
  (let ((pattern (p-closed-pattern)))
    (unless (member (car pattern) '(:value :same)) (p-parse-fail "mapping pattern keys must be literals or dotted names"))
    (second pattern)))

(defun p-class-pattern (class)
  (let ((positional nil) (keywords nil))
    (loop until (p-op-p ")")
          do (if (and (eq (token-kind (p-peek)) :name) (p-op-p "=" (p-peek 1)))
                 (let ((name (p-expect-name)))
                   (p-next-token)
                   (push (cons name (p-pattern)) keywords))
                 (progn (when keywords (p-parse-fail "positional patterns follow keyword patterns"))
                        (push (p-pattern) positional)))
             (unless (p-accept-op ",") (return)))
    (p-expect-op ")")
    (list :class class (nreverse positional) (nreverse keywords))))

;;; From a pattern to the expression that tests it

(defun p-conjunction-of (loc tests)
  (let ((tests (remove-if (lambda (test) (and (eq (car test) :const) (eq (third test) :true))) tests)))
    (cond ((null tests) (list :const loc :true))
          ((null (cdr tests)) (first tests))
          (t (reduce (lambda (a b) (list :boolop loc "and" a b)) tests)))))

(defun p-bind (loc name value)
  "An expression that binds NAME to VALUE and is true."
  (list :boolop loc "or" (list :walrus loc name value) (list :const loc :true)))

(defun p-parts-test (loc parts patterns)
  "Test PATTERNS against the items of the tuple the hidden name PARTS holds."
  (loop for pattern in patterns for i from 0
        collect (p-pattern-test pattern (list :subscript loc parts (list :const loc i)) loc)))

(defun p-pattern-test (pattern subject loc)
  (ecase (car pattern)
    (:wild (list :const loc :true))
    (:capture (p-bind loc (second pattern) subject))
    (:value (list :compare loc subject (list (cons "==" (second pattern)))))
    (:same (list :compare loc subject (list (cons "is" (second pattern)))))
    (:or (reduce (lambda (a b) (list :boolop loc "or" a b))
                 (mapcar (lambda (p) (p-pattern-test p subject loc)) (cdr pattern))))
    (:as (p-conjunction-of loc (list (p-pattern-test (second pattern) subject loc)
                                     (p-bind loc (third pattern) subject))))
    (:sequence
     (destructuring-bind (before star after) (cdr pattern)
       (let* ((parts (p-hidden-name loc))
              ;; The items before the star, the starred list, the items after.
              (fetch (list :compare loc
                           (list :walrus loc (third parts)
                                 (p-helper-call loc ".match-sequence" subject
                                                (list :const loc (length before))
                                                (list :const loc (length after))
                                                (list :const loc (if star :true :false))))
                           (list (cons "is not" (list :const loc nil)))))
              (star-test (when (stringp star)
                           (list (p-bind loc star
                                         (list :subscript loc parts (list :const loc (length before))))))))
         (p-conjunction-of
          loc (append (list fetch)
                      (p-parts-test loc parts before)
                      star-test
                      (loop for p in after for i from (+ (length before) (if star 1 0))
                            collect (p-pattern-test p (list :subscript loc parts (list :const loc i)) loc)))))))
    (:mapping
     (destructuring-bind (entries rest) (cdr pattern)
       (let* ((parts (p-hidden-name loc))
              (fetch (list :compare loc
                           (list :walrus loc (third parts)
                                 (p-helper-call loc ".match-mapping" subject
                                                (list :tuple loc (mapcar #'car entries))
                                                (list :const loc (if rest :true :false))))
                           (list (cons "is not" (list :const loc nil))))))
         (p-conjunction-of
          loc (append (list fetch)
                      (p-parts-test loc parts (mapcar #'cdr entries))
                      (when rest
                        (list (p-bind loc rest
                                      (list :subscript loc parts (list :const loc (length entries)))))))))))
    (:class
     (destructuring-bind (class positional keywords) (cdr pattern)
       (let* ((parts (p-hidden-name loc))
              (fetch (list :compare loc
                           (list :walrus loc (third parts)
                                 (p-helper-call loc ".match-class" subject class
                                                (list :const loc (length positional))
                                                (list :tuple loc
                                                      (mapcar (lambda (k) (list :const loc (car k))) keywords))))
                           (list (cons "is not" (list :const loc nil))))))
         (p-conjunction-of
          loc (append (list fetch)
                      (p-parts-test loc parts (append positional (mapcar #'cdr keywords))))))))))

;;; The helpers

(defun match-sequence (subject before after star)
  "The items a sequence pattern looks at, or None: BEFORE items, then a
list of the starred ones when STAR, then AFTER items."
  (let* ((value (native-value subject))
         (items (cond ((simple-vector-p value) value)
                      ((py-list-p value) (py-list-items value))
                      ((or (stringp value) (typep value '(vector (unsigned-byte 8)))) nil)
                      ((py-range-p value) (coerce (iterate-list value) 'simple-vector))
                      ((and (py-object-p subject)
                            (let ((sequence (ignore-abc "Sequence")))
                              (and sequence (truthy (py-isinstance subject sequence)))))
                       (coerce (iterate-list subject) 'simple-vector))
                      (t nil))))
    (when items
      (let ((n (length items)) (star (truthy star)))
        (when (if star (>= n (+ before after)) (= n before))
          (let ((out (make-array (+ before after (if star 1 0)))))
            (replace out items :end2 before)
            (when star
              (setf (svref out before)
                    (make-list-from (coerce (subseq items before (- n after)) 'list))))
            (replace out items :start1 (+ before (if star 1 0)) :start2 (- n after))
            out))))))

(defun ignore-abc (name)
  "The class collections.abc.NAME when that module has been imported."
  (let ((module (gethash "_collections_abc" *modules*)))
    (and module
         (let ((class (lookup-attribute module name)))
           (and (not (eq class +unbound+)) class)))))

(defun match-mapping (subject keys rest)
  "The values of KEYS in a mapping, then the other entries when REST, or None."
  (let* ((value (native-value subject))
         (mapping-p (or (py-dict-p value)
                        (py-namespace-p subject)
                        (and (py-object-p subject)
                             (let ((mapping (ignore-abc "Mapping")))
                               (and mapping (truthy (py-isinstance subject mapping))))))))
    (when mapping-p
      (let ((out (make-array (+ (length keys) (if (truthy rest) 1 0))))
            (missing (list nil)))
        (loop for key across keys for i from 0
              do (let ((v (if (py-dict-p value)
                              (multiple-value-bind (v found) (dict-get value key) (if found v missing))
                              (py-call (py-getattr subject "get") key missing))))
                   (when (eq v missing) (return-from match-mapping nil))
                   (setf (svref out i) v)))
        (when (truthy rest)
          (let ((others (make-dict)))
            (update-dict others subject)
            (loop for key across keys do (dict-delete others key))
            (setf (svref out (length keys)) others)))
        out))))

(defparameter +self-matching-types+
  '("bool" "bytearray" "bytes" "dict" "float" "frozenset" "int" "list" "set" "str" "tuple"))

(defun match-class (subject class positional keywords)
  "The attributes a class pattern looks at, or None: POSITIONAL of them
named by the class's __match_args__, then those named KEYWORDS."
  (unless (py-type-p class) (type-fail "called match pattern must be a class"))
  (when (truthy (py-isinstance subject class))
    (let ((out (make-array (+ positional (length keywords)))) (names nil))
      (when (plusp positional)
        (if (and (= positional 1)
                 (some (lambda (name) (subtype-p class (builtin-type name))) +self-matching-types+)
                 (eq (type-lookup class "__match_args__") +unbound+))
            ;; int(x), str(x) and the like match the subject itself.
            (setf names (list nil))
            (let ((arguments (type-lookup class "__match_args__")))
              (when (eq arguments +unbound+) (setf arguments (vector)))
              (unless (simple-vector-p arguments)
                (type-fail "~A.__match_args__ must be a tuple (got ~A)" (py-type-name class) (type-name arguments)))
              (when (> positional (length arguments))
                (type-fail "~A() accepts ~D positional sub-pattern~:P (~D given)"
                           (py-type-name class) (length arguments) positional))
              (setf names (coerce (subseq arguments 0 positional) 'list)))))
      (loop for name in (append names (coerce keywords 'list)) for i from 0
            do (if (null name)
                   (setf (svref out i) subject)
                   (let ((value (lookup-attribute subject name)))
                     (when (eq value +unbound+)
                       (let ((hook (and (py-object-p subject) (special-method subject "__getattr__"))))
                         (setf value
                               (if hook
                                   (python-handler-case (call-method hook subject name)
                                     (py-raised (c)
                                       (if (instancep (delivered (raised-exception c)) (builtin-type "AttributeError"))
                                           +unbound+
                                           (resignal c))))
                                   +unbound+))))
                     (when (eq value +unbound+) (return-from match-class nil))
                     (setf (svref out i) value))))
      out)))

(defun define-match-helpers ()
  (bind-builtin ".match-sequence" #'match-sequence)
  (bind-builtin ".match-mapping" #'match-mapping)
  (bind-builtin ".match-class" #'match-class))
