;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package #:egcl.xc)

(let* ((s (new-session))
       (low (gethash (standard-name s "MOST-NEGATIVE-FIXNUM") (session-constants s)))
       (high (gethash (standard-name s "MOST-POSITIVE-FIXNUM") (session-constants s))))
  (assert (equal (list 0 high) (target-fixnum-interval s '(and fixnum (integer 0 *)))))
  (assert (equal (list low 7) (target-fixnum-interval s '(and (integer * (8)) fixnum))))
  (assert (equal '(2 9) (target-fixnum-interval s '(and fixnum (integer (1) *) (integer * 9)))))
  (dolist (spec '((integer 0 *) (and integer (integer 0 *)) (and fixnum (satisfies oddp))
                  (and fixnum (integer 4 3)) (and fixnum (integer bogus 3))))
    (assert (null (target-fixnum-interval s spec)))))

;; LET* may hoist the next private copy and symbol, but a special read
;; must observe the preceding group. Restores cannot cross a label.
(assert
 (equal (group-special-bindings
         '((1 :bind-symbol 1 0) (2 :copy 3 2) (3 :symbol 4 22) (4 :bind-symbol 4 3)
           (5 :read-special 5 22) (6 :symbol 6 33) (7 :bind-symbol 6 5)
           (8 :unbind-special) (9 :unbind-special) (10 :label done) (11 :unbind-special)))
        '((2 :copy 3 2) (3 :symbol 4 22) (4 :bind-symbols 1 0 4 3)
          (5 :read-special 5 22) (6 :symbol 6 33) (7 :bind-symbol 6 5)
          (8 :unbind-specials 2) (10 :label done) (11 :unbind-special))))

;; A file shares stable operator identities across body sessions only.
(let* ((s (new-session))
       (prim (lookup-package (session-world s) "EGCL-PRIM"))
       (pin (find-symbol "PINNED-SYMBOL-INDEX" prim))
       (groups (lowering-operators s pin)))
  (let ((ops (operator-groups-control-operators groups)))
    (assert (equal ops (mapcar (lambda (name) (standard-name s name))
                               '("BLOCK" "RETURN-FROM" "TAGBODY" "GO" "PROGV" "CATCH" "THROW"
                                 "UNWIND-PROTECT" "MULTIPLE-VALUE-PROG1" "MULTIPLE-VALUE-CALL"))))
    (assert (not (member (make-symbol "GO") ops))))
  (let ((ops (operator-groups-numeric-primitives groups)))
    (assert (eq :ash-right (cdr (assoc *ash-right* ops))))
    (assert (eq :u16le (cdr (assoc (find-symbol "U16LE" prim) ops))))
    (assert (not (assoc (make-symbol "U16LE") ops))))
  (setf (session-operator-groups s) groups)
  (assert (eq groups (lowering-operators (copy-session s) pin)))
  (assert (not (eq groups (lowering-operators s (make-symbol "OTHER-PIN")))))
  (assert (not (eq groups (lowering-operators (new-session) pin)))))

(let ((s (new-session)))
  (flet ((ops (source &optional slots)
           (with-input-from-string (in source)
             (mapcar #'second
                     (core-function-operations
                      (lower-seed s (read-target (session-world s) in) slots))))))
    ;; A primitive WHILE consumes only the truth of its test. Keep the
    ;; loop poll, and let the comparison branch straight to the exit.
    (let ((scan (ops "(defun scan (i end) (loop while (< i end) do (setq i (+ i 1))))")))
      (assert (= 1 (count :poll scan) (count :branch-real-ge scan)))
      (assert (not (member :branch-nil scan))))
    ;; First optional is missing exactly at the minimum. A later
    ;; optional can also be missing when earlier inputs were omitted.
    (let ((simple (ops "(defun f (x &optional y) y)"))
          (many (ops "(defun f (&optional (x 1 xp) (y 2) &rest z) (if xp x y))")))
      (assert (= 1 (count :branch-eq simple)))
      (assert (not (intersection '(:exit-ge :jump) simple)))
      (assert (= 1 (count :branch-eq many)))
      (assert (= 1 (count :exit-ge many))))
    ;; Peeling the outer pair exposes a second field-only use.
    (assert (not (member :cons (ops "(defun f (a b) (cdr (car (cons (cons a b) nil))))"))))
    (assert (= 1 (count :cons (ops "(defun f (a b) (car (cons (cons a b) nil)))"))))
    ;; Projected arguments can only read the register prefix. With six
    ;; positional parameters a packed call has no prefix left for rest.
    (dolist (source '("(defun f (&rest x) (declare (dynamic-extent x)) (car (cdr x)))"
                      "(defun f (&rest x) (declare (dynamic-extent x)) 7)"
                      "(defun f (a b) (let ((p (cons a b))) (declare (dynamic-extent p)) (cdr p)))"
                      "(defun f (a b) (flet ((g (x) (+ x a))) (declare (dynamic-extent (function g))) (g b)))"
                      "(defun f (a b) (let ((g #'(lambda (x) (+ x a)))) (declare (dynamic-extent g)) (funcall g b)))"))
      (assert (not (intersection (ops source) '(:cons :closure :pop-value :invoke)))))
    (dolist (source '("(defun f (a b c d e f &rest x) (declare (dynamic-extent x)) (car x))"
                      "(defun f (&rest x) (declare (dynamic-extent x)) (eq x (cdr x)))"
                      "(defun f (&rest x) (declare (dynamic-extent x)) (setq x nil) (car x))"
                      "(defun f (a b) (let ((p (cons a b))) (declare (dynamic-extent p)) (eq p p)))"))
      (assert (member :cons (ops source))))
    ;; Follow both sides of a join. A single unknown input or escape
    ;; through another alias must preserve every incoming allocation.
    (dolist (source '("(defun f (a &rest x) (let ((y (if a x x))) (car (cdr y))))"
                      "(defun f (a b) (let* ((p (if a (cons a b) (cons b a))) (q p)) (values (car q) (cdr p))))"
                      "(defun f (a b) (flet ((g (x) (+ x a))) (g b)))"
                      "(defun f (a b) (let ((g #'(lambda (x) (+ x a)))) (funcall g b)))"))
      (assert (not (intersection (ops source) '(:cons :closure :pop-value :invoke)))))
    (dolist (source '("(defun f (a b) (car (if a (cons a b) b)))"
                      "(defun f (a &rest x) (car (if a x (cdr x))))"
                      "(defun f (a &rest x) (car (if a x a)))"
                      "(defun f (x) (let* ((p (cons x nil)) (q p)) (values (car p) q)))"
                      "(defun f (x) (let ((p (cons x nil))) (eq p p)))"))
      (assert (member :cons (ops source))))
    ;; Only the returning arm exposes the virtual pair. Repeated
    ;; references on that arm must share a single materialization.
    (let ((codes (ops "(defun f (x) (let ((p (cons x nil))) (if x (values p p) (car p))))")))
      (assert (= 1 (count :cons codes)))
      (assert (< (position :branch-nil codes) (position :cons codes)))
      (assert (not (member :car codes))))
    ;; Known results bind directly into fresh homes, in each arm of a
    ;; branch too. A cleanup or another shared label still needs a
    ;; packet at the merge.
    (dolist (source '("(defun f () (car (tagbody start)))"
                      "(defun f (x) (multiple-value-bind (a b c) (values x x) (values b c a)))"
                      "(defun f () (multiple-value-bind (a) (values) a))"
                      "(defun f (x) (multiple-value-bind (a) (if x (values x) (values)) a))"
                      "(defun f (x) (multiple-value-bind (a b) (let ((y (car x))) (if y (if x (values y x) (values)))) (eq a b)))"))
      (assert (not (intersection (ops source) '(:save-values :bind-values)))))
    (dolist (source '("(defun f (x) (multiple-value-bind (a) (block nil (if x (values x) (values))) a))"
                      "(defun f (x) (declare (notinline values)) (multiple-value-bind (a) (if x (values x) (values)) a))"
                      "(defun f (x) (multiple-value-bind (a) (unwind-protect (values x) (car x)) a))"))
      (assert (member :bind-values (ops source))))
    ;; An arm that calls uses the packet, and only that arm.
    (let ((code (ops "(defun f (x) (multiple-value-bind (a b) (if x (values x 1) (g x)) (eq a b)))"
                     (lambda (name) (when (equal (symbol-name name) "G") (cons name 0))))))
      (assert (= 1 (count :bind-values code) (count :save-call code)))
      (assert (not (member :save-values code))))
    (dolist (form '("(defun f (x) (tagbody a (if x (go b)) (go a) b))"
                    "(defun f (x) (block b (if x (return-from b (values x x x x))) nil))"
                    "(defun f (x) (return-from f x))"
                    "(defun f (x) (block b (tagbody a (if x (return-from b x)) (go a))))"))
      (let ((code (ops form)))
        (assert (not (member :save-values code)))
        (assert (member :return code))
        (assert (not (intersection code '(:push-block :push-tags :pop-target :go :return-from))))))
    (let ((code (ops "(defun f (x) (if x (return-from f (g x)) (values)))"
                     (lambda (name) (cons name 0)))))
      (assert (member :forward-call code))
      (assert (not (member :save-call code))))
    (assert (member :save-values
                    (ops "(defun f (x) (block b (multiple-value-prog1 (values x) (car x))))")))
    (assert (member :jump (ops "(defun f () (tagbody start (go start)))")))
    (assert (member :save-values
                    (ops "(defun f (x) (block b (unwind-protect (return-from b x) (car x))))")))
    (let ((code (ops "(defun f (x) (car (block b (return-from b x))))")))
      (assert (member :copy code))
      (assert (not (member :save-values code))))
    (let ((code (ops "(defun f (x) (if (eql x (quote :key)) 1 2))")))
      (assert (not (member :branch-nil code)))
      (assert (= 1 (count :branch-eq code)))
      (assert (not (member :call code))))
    (assert (member :poll (ops "(defun f () (tagbody start (go start)))")))
    (assert (member :go (ops "(defun f () (tagbody (unwind-protect (go end) nil) end))")))
    (assert (member :go (ops "(defun f () (tagbody (multiple-value-prog1 1 (go end)) end))")))
    ;; Local exits pop each intervening catch. A cleanup or extra
    ;; pending packet still needs the dynamic unwinder.
    (let ((code (ops "(defun f () (block b (catch 1 (catch 2 (return-from b 3)))))")))
      (assert (search '(:pop-catch :pop-catch :jump) code))
      (assert (not (intersection code '(:push-block :return-from)))))
    (let ((code (ops "(defun f () (tagbody (catch 1 (go end)) end))")))
      (assert (search '(:pop-catch :jump) code))
      (assert (not (intersection code '(:push-tags :go)))))
    ;; A local exit restores bindings in stack order, before its jump.
    (let ((code (ops "(defun f (x) (block b (let ((a x)) (declare (special a))
                         (catch x (let ((a 9)) (declare (special a))
                                    (return-from b (values a x)))))))")))
      (assert (search '(:unbind-special :pop-catch :unbind-special :jump) code))
      (assert (not (intersection code '(:push-block :return-from)))))
    (let ((code (ops "(defun f (x) (tagbody (let ((a x)) (declare (special a)) (go end)) end))")))
      (assert (search '(:unbind-special :jump) code))
      (assert (not (intersection code '(:push-tags :go)))))
    (let ((code (ops "(defun f (x) (block b (let ((a x)) (declare (special a))
                         (unwind-protect (return-from b a) (setq a nil)))))")))
      (assert (member :return-from code)))
    (dolist (source '("(defun f () (block b (catch 1 (unwind-protect (return-from b 2) nil))))"
                      "(defun f () (block b (catch 1 (multiple-value-prog1 3 (return-from b 2)))))"))
      (assert (member :return-from (ops source))))))

(let* ((s (new-session)) (env (environment s)))
  (flet ((parse (text)
           (with-input-from-string (in text) (read-target (session-world s) in))))
    (dolist (text '("(eql n -4611686018427387904)" "(eql 4611686018427387903 n)"
                    "(funcall #'eql n #\\A)" "(eql #\\A n)"
                    "(eql n 'foo)" "(eql :key n)" "(eql n nil)" "(eql t n)"
                    "(funcall #'eql n ':key)" "(eql '42 n)" "(eql n '#\\A)"))
      (let* ((form (parse text))
             (definition (list (parse "defun") (parse "probe") (list (parse "n")) form))
             (ops (core-function-operations (lower-seed s definition nil))))
        (assert (find :branch-eq ops :key #'second))
        (assert (not (find :call ops :key #'second)))
        (assert (eq form (expand-for-core form (environment s :shadowed '(eql)))))
        (assert (eq form (expand-for-core form (environment s :notinline '(eql)))))
        (assert (eq form (expand-for-core form (environment s :shadowed '(eq)))))
        (assert (eq form (expand-for-core form env :compiler-macros nil)))))
    (dolist (form '((eql x y) (eql x 1.0d0) (eql 1/2 x) (eql x 4611686018427387904)
                    (eql x '1.0d0) (eql '1/2 x) (eql x '4611686018427387904)
                    (eql (quote) x) (eql x (quote a b)) (eql -4611686018427387905 x) (eql 0) (eql 0 x y)))
      (assert (eq form (expansion-step form env t))))))

(let* ((s (new-session)) (env (environment s))
       (names (list (standard-name s "ASH"))))
  (flet ((parse (text)
           (with-input-from-string (in text) (read-target (session-world s) in))))
    (dolist (text '("(ash n -8)" "(funcall #'ash n -62)"))
      (let* ((form (parse text))
             (core (lower-seed s (list (parse "defun") (parse "probe") (list (parse "n")) form) nil))
             (ops (core-function-operations core)))
        (assert (= 1 (count :ash-right ops :key #'second)))
        (assert (not (find :call ops :key #'second)))
        (assert (eq form (expand-for-core form (environment s :shadowed names))))
        (assert (eq form (expand-for-core form (environment s :notinline names))))
        (assert (eq form (expand-for-core form env :compiler-macros nil)))))
    (dolist (text '("(ash n)" "(ash n -1 t)" "(ash n x)" "(ash n 0)" "(ash n 1)"
                    "(ash n -63)" "(ash n -4611686018427387904)"))
      (let ((form (parse text))) (assert (eq form (expansion-step form env t)))))))

;; Simple string stream calls can bypass keyword parsing. Preserve
;; evaluation order by leaving reordered or repeated options alone.
(let* ((s (new-session)) (w (session-world s)) (env (environment s))
       (out (define-package w "EGCL-STREAMS" :use '("CL")))
       (open (intern "%OPEN-BUFFERED" out))
       (write (intern "%WRITE-STRING-TO" out)))
  (setf (world-stream-package w) out)
  (flet ((parse (source)
           (with-input-from-string (in source) (read-target w in))))
    (assert (equal (list open) (expand-for-core (parse "(make-string-output-stream)") env)))
    (dolist (case '(("(write-string x y)" 0 nil)
                    ("(funcall #'write-string x y :start 1)" 1 nil)
                    ("(write-string x y :end 3)" 0 3)
                    ("(write-string x y :start 1 :end 3)" 1 3)))
      (let ((form (parse (first case))))
        (assert (equal (expand-for-core form env)
                       (list write (parse "x") (parse "y") (second case) (third case))))))
    (dolist (source '("(write-string x)" "(write-string x y :end 3 :start 1)"
                      "(write-string x y :start 1 :start 2)" "(write-string x y k 1)"
                      "(write-string x y :start)" "(make-string-output-stream :element-type t)"))
      (let ((form (parse source))) (assert (eq form (expand-for-core form env)))))
    (dolist (source '("(write-string x y)" "(make-string-output-stream)"))
      (let* ((form (parse source)) (names (list (car form))))
        (assert (eq form (expand-for-core form (environment s :notinline names))))
        (assert (eq form (expand-for-core form (environment s :shadowed names))))))))

;; Count expansion at the source site inside the native loop. Lowering
;; both SSA variants from this core must never invoke the expander again.
(let* ((s (new-session))
       (key (standard-name s "TYPEP"))
       (table (session-compiler-macros s))
       (transform (gethash key table))
       (count 0))
  (setf (gethash key table)
        (lambda (form env) (incf count) (funcall transform form env)))
  (with-input-from-string (in "(defun probe (n)
                                 (let ((count 0))
                                   (dotimes (i n count)
                                     (if (typep i '(integer 3 7))
                                         (setf count (+ count 1)) nil))))")
    (let* ((core (lower-seed s (read-target (session-world s) in) nil))
           (ops (core-function-operations core)))
      (assert (= 1 count (count :fixnum-test ops :key #'second)))
      (assert (not (find :call ops :key #'second)))
      (egcl.abi::emit-baseline 1 1 1 (core-function-homes core) ops)
      (emit-assigned-x64 (build-assigned-machine core 1 1 :target :x64))
      (assert (= 1 count)))))

;; A single predicate site serves both traversal paths. Neither backend
;; should expand the callback or the scan again.
(let* ((s (new-session)) (table (session-compiler-macros s))
       (calls 0) (key (standard-name s "ODDP")) (parity (gethash key table)))
  (setf (gethash key table)
        (lambda (form env) (incf calls) (funcall parity form env)))
  (with-input-from-string (in "(defun tally (xs) (count-if #'oddp xs))")
    (let* ((core (lower-seed s (read-target (session-world s) in) nil))
           (ops (core-function-operations core)))
      (assert (= 1 calls (count :logand ops :key #'second)))
      (assert (not (find :call ops :key #'second)))
      (egcl.abi::emit-baseline 1 1 1 (core-function-homes core) ops)
      (emit-assigned-x64 (build-assigned-machine core 1 1 :target :x64))
      (assert (= 1 calls)))))

;; Simulate a unit that has already installed both arithmetic adapters.
;; Taking a function value still needs its slot. Direct arithmetic in
;; saved and returned value contexts must use the ordinary Core ops.
(let* ((s (new-session))
       (slots (list (cons '+ 0) (cons '- 1) (cons 'eq 2))))
  (flet ((operations (source)
           (with-input-from-string (in source)
             (mapcar #'second (core-function-operations
                               (lower-seed s (read-target (session-world s) in) slots))))))
    (let ((ops (operations "(defun sum (x)
                              #'+
                              (multiple-value-list (- x 1 2))
                              (+ x 1 2 3))")))
      (assert (= 1 (count :function ops)))
      (assert (= 2 (count :sub ops)))
      (assert (= 3 (count :add ops)))
      (assert (not (intersection ops '(:call :save-call :forward-call)))))
    ;; A callable EQ slot must not turn a direct comparison into a tail
    ;; call. NOTINLINE and explicit function designators retain the slot.
    (dolist (source '("(defun same (x y) (eq x y))"
                      "(defun saved (x y) (multiple-value-prog1 (eq x y) x))"))
      (let ((ops (operations source)))
        (assert (= 1 (count :branch-eq ops)))
        (assert (not (intersection ops '(:call :save-call :forward-call))))))
    (assert (member :save-call (operations "(defun named-eq (x) (declare (notinline eq)) (eq x x))")))
    (assert (member :save-call (operations "(defun indirect-eq (x) (funcall #'eq x x))")))
    (assert (member :save-call (operations "(defun indirect (x) (funcall #'+ x 1))")))
    (assert (member :save-call (operations "(defun named (x) (declare (notinline +)) (+ x 1))")))))

(let* ((s (new-session)) (env (environment s)))
  (loop for name in '("1+" "1-") for binary in '(+ -) do
    (let* ((op (standard-name s name)) (form (list op 'x)))
      (assert (equal (list binary 'x 1) (expand-for-core form env)))
      (assert (eq form (expand-for-core form (environment s :notinline (list op)))))
      (assert (eq form (expand-for-core form (environment s :shadowed (list op)))))
      (assert (eq form (expand-for-core form env :compiler-macros nil)))
      (dolist (bad (list (list op) (list op 1 2)))
        (assert (eq bad (expand-for-core bad env)))))))

;; A plain byte vector can bypass ELT. Keep a real fallback and
;; respect NOTINLINE even when the source is compiled on the host.
(let* ((s (new-session)) (slots (list (cons (standard-name s "ELT") 0)))
       (egcl.abi::*machine-target* :x64))
  (flet ((ops (text)
           (with-input-from-string (in text)
             (mapcar #'second (core-function-operations
                               (lower-seed s (read-target (session-world s) in) slots))))))
    (let ((fast (ops "(defun fetch (v i) (elt v i))"))
          (slow (ops "(defun fetch-slow (v i) (declare (notinline elt)) (elt v i))")))
      (assert (= 1 (count :vector-call fast)))
      (assert (= 1 (count :call fast)))
      (assert (not (member :vector-call slow)))
      (assert (member :save-call slow)))))

;; The host compiler can also run without the target numeric library.
(let* ((s (new-session)) (w (session-world s)) (env (environment s)))
  (flet ((parse (text) (with-input-from-string (in text) (read-target w in))))
    (let ((form (parse "(= x y)")))
      (assert (eq form (expansion-step form env t))))
    (setf (world-number-package w) (define-package w "EGCL-NUMBERS" :use '("CL")))
    ;; An inlined branch still needs a real call for non-fixnums.
    (let* ((op (standard-name s "ZEROP"))
           (slots (list (cons (library-binding s op) 1))))
      (flet ((ops (text)
               (mapcar #'second (core-function-operations (lower-seed s (parse text) slots)))))
        (let ((fast (ops "(defun zero-branch (x) (if (zerop x) 1 2))"))
              (slow (ops "(defun named-zero (x) (declare (notinline zerop)) (if (zerop x) 1 2))")))
          (assert (= 1 (count :fixnum-test fast) (count :branch-eq fast)
                     (count :call fast) (count :call slow)))
          (assert (not (member :fixnum-test slow))))))
    (dolist (text '("(mod x 256)" "(funcall #'mod x 256)"))
      (let* ((form (parse text)) (fast (expand-for-core form env)))
        (assert (eq 'let (car fast)))
        (assert (equal (third (third fast)) (list (standard-name s "LOGAND") (caaadr fast) 255)))
        (dolist (op '("MOD" "LOGAND"))
          (let ((names (list (standard-name s op))))
            (assert (eq form (expand-for-core form (environment s :notinline names))))
            (assert (eq form (expand-for-core form (environment s :shadowed names))))))))
    (dolist (text '("(mod x 0)" "(mod x -8)" "(mod x 1 2)" "(floor x)" "(rem x '3)"
                    "(floor x 0)" "(truncate x 1)" "(rem x -3)" "(floor x 1073741824)" "(truncate x 2.0)"))
      (let ((form (parse text))) (assert (eq form (expansion-step form env t)))))
    ;; A variable divisor binds a sentinel, so the general call stays one.
    (dolist (text '("(mod x y)" "(rem x (f y))" "(funcall #'floor x y)" "(truncate x y)"))
      (let* ((form (parse text)) (fast (expansion-step form env t)) (name (call-name s form)))
        (if (x64-target-p)
            (let ((general (fourth (third fast))))
              (assert (eq 'let* (first fast)))
              (assert (equal general (list name (caaadr fast) *divisor*)))
              (assert (eq general (expansion-step general env t))))
            (assert (eq form fast)))
        (assert (eq form (expand-for-core form (environment s :notinline (list name)))))))
    ;; The general call keeps the sentinel, so it is not transformed again.
    (dolist (text '("(abs x)" "(logbitp i x)" "(logcount x)" "(funcall #'integer-length x)"))
      (let* ((form (parse text)) (fast (expansion-step form env t))
             (name (call-name s form))
             (general (list* name (append (when (equal text "(logbitp i x)") (list (caaadr fast)))
                                          (list *measured*)))))
        (if (or (x64-target-p) (not (member (symbol-name name) '("LOGCOUNT" "INTEGER-LENGTH") :test #'equal)))
            (progn (assert (member (car fast) '(let let*)))
                   (assert (equal general (car (last (if (equal text "(abs x)") (fourth (third fast)) (third fast))))))
                   (assert (eq general (expansion-step general env t))))
            (assert (eq form fast)))
        (assert (eq form (expand-for-core form (environment s :notinline (list name)))))
        (assert (eq form (expand-for-core form (environment s :shadowed (list name)))))))
    ;; A short Latin-1 literal is compared inline. The general call keeps
    ;; its argument order and is not transformed again.
    (let ((package (world-sequence-package w)))
      (setf (world-sequence-package w) (or package (define-package w "EGCL-SEQUENCES" :use '("CL"))))
      (dolist (text '("(string= x \"abc\")" "(equal \"abc\" (f x))" "(funcall #'string= x \"\")"))
        (let* ((form (parse text)) (fast (expansion-step form env t)) (name (call-name s form))
               (args (if (eq (car form) (standard-name s "FUNCALL")) (cddr form) (cdr form))))
          (if (x64-target-p)
              (let ((general (fourth (fourth (third fast)))))
                (assert (eq 'let* (first fast)))
                (assert (equal (map 'list #'char-code (find-if #'stringp args))
                               (second (second (second (second (second fast)))))))
                (assert (equal general (cons name (substitute-if-not *measured* #'stringp args))))
                (assert (eq general (expansion-step general env t))))
              (assert (eq form fast)))
          (assert (eq form (expand-for-core form (environment s :notinline (list name)))))
          (assert (eq form (expand-for-core form (environment s :shadowed (list name)))))))
      (dolist (form (list (parse "(string= x y)") (parse "(string= \"a\" \"a\")")
                          (parse "(string= x \"a\" :end1 1)") (parse "(equal x)")
                          (list (standard-name s "STRING=") 'x (make-string 17 :initial-element #\a))
                          (list (standard-name s "EQUAL") 'x (string (code-char 955)))))
        (assert (eq form (expansion-step form env t))))
      (setf (world-sequence-package w) package))
    ;; Bit idioms use the inline fixnum operations. The general call has
    ;; private operands, so it is not transformed again.
    (loop for (text . general) in `(("(lognot x)" "LOGNOT" ,*left-bits*) ("(signum x)" "SIGNUM" ,*left-bits*)
                                    ("(expt 2 x)" "EXPT" 2 ,*left-bits*)
                                    ("(funcall #'logandc2 x y)" "LOGANDC2" ,*left-bits* ,*right-bits*)
                                    ("(lognor x 3)" "LOGNOR" ,*left-bits* ,*right-bits*))
          for form = (parse text) for fast = (expansion-step form env t)
          for name = (standard-name s (first general)) for call = (cons name (rest general)) do
            (assert (eq 'let (first fast)))
            (assert (labels ((inside (x) (or (equal x call) (and (consp x) (or (inside (car x)) (inside (cdr x)))))))
                      (inside fast)))
            (assert (eq call (expansion-step call env t)))
            (dolist (op (list name (standard-name s "LOGAND")))
              (assert (eq form (expansion-step form (environment s :notinline (list op)) t)))
              (assert (eq form (expansion-step form (environment s :shadowed (list op)) t)))))
    (assert (eq 'let (first (expansion-step (parse "(dpb x (byte 8 4) y)") env t))))
    (dolist (text '("(expt 3 x)" "(expt x 2)" "(expt 2 x y)" "(lognot)" "(logandc2 x)" "(dpb x y z)"
                    "(dpb x (byte 0 1) y)" "(dpb x (byte 8 54) y)" "(dpb x (byte n 0) y)"))
      (let ((form (parse text))) (assert (eq form (expansion-step form env t)))))
    ;; Only x86-64 has a template for division by a constant.
    (loop for (text name . kinds) in '(("(mod x 3)" "MOD" :mod) ("(rem x 8)" "REM" :rem)
                                       ("(funcall #'floor x 7)" "FLOOR" :floor :mod)
                                       ("(truncate x 10)" "TRUNCATE" :truncate :rem))
          for form = (parse text) for fast = (expansion-step form env t) do
            (if (x64-target-p)
                (let* ((value (caaadr fast)) (test (third fast)) (hit (third test))
                       (results (if (rest kinds) (rest hit) (list hit))))
                  (assert (equal kinds (mapcar #'second results)))
                  (assert (every (lambda (result) (eq value (fourth result))) results))
                  (assert (equal (fourth test)
                                 (list (standard-name s name) value (list 'quote (third (first results)))))))
                (assert (eq form fast)))
            (let ((names (list (standard-name s name))))
              (assert (eq form (expand-for-core form (environment s :notinline names))))
              (assert (eq form (expand-for-core form (environment s :shadowed names))))))
    (dolist (text '("(ldb (byte 8 8) x)" "(funcall #'ldb (byte 8 8) x)"))
      (let ((form (parse text)))
        (let* ((fast (expand-for-core form env)) (value (caaadr fast)))
          (assert (eq 'let (first fast)))
          (assert (equal (third (third fast))
                         (list (standard-name s "LOGAND") (list *ash-right* value 8) 255)))
          (assert (equal (fourth (third fast))
                         (list (standard-name s "LDB") ''(8 . 8) value))))
        (dolist (op '("BYTE" "LDB"))
          (let ((names (list (standard-name s op))))
            (assert (eq form (expand-for-core form (environment s :notinline names))))
            (assert (eq form (expand-for-core form (environment s :shadowed names))))))))
    (let* ((form (parse "(ldb (byte 8 0) x)"))
           (fast (expand-for-core form env))
           (mask (standard-name s "LOGAND")))
      (assert (eq 'let (first fast)))
      (assert (equal (third (third fast)) (list mask (caaadr fast) 255)))
      (dolist (other (list (environment s :shadowed (list mask))
                           (environment s :notinline (list mask))))
        (assert (equal (expand-for-core form other)
                       (list (standard-name s "LDB") ''(8 . 0) (parse "x"))))))
    (let ((form (parse "(ldb (byte x 0) y)")))
      (assert (eq 'let* (car (expand-for-core form env))))
      (dolist (op '("BYTE" "LDB" "LOGAND" "SVREF"))
        (let ((names (list (standard-name s op))))
          (assert (eq form (expand-for-core form (environment s :shadowed names))))
          (assert (eq form (expand-for-core form (environment s :notinline names)))))))
    (dolist (text '("(ldb (byte x 1) y)" "(ldb (byte -1 0) y)" "(ldb (byte 8 -1) y)"))
      (let ((form (parse text))) (assert (eq form (expansion-step form env t)))))
    (dolist (op '("<" ">" "<=" ">="))
      (let ((names (list (standard-name s op))))
        (dolist (pattern '("(~A x y z)" "(funcall #'~A x y z)"))
          (let ((form (parse (format nil pattern op))))
            (assert (eq 'let (car (expand-for-core form env))))
            (assert (eq form (expand-for-core form (environment s :shadowed names))))
            (assert (eq form (expand-for-core form (environment s :notinline names))))))))
    (setf (world-sequence-package w) (define-package w "EGCL-SEQUENCE" :use '("CL")))
    (dolist (op '("*" "MIN" "MAX" "/=" "CHAR/=" "CHAR-NOT-EQUAL"))
      (let ((names (list (standard-name s op))))
        (dolist (pattern '("(~A x y)" "(funcall #'~A x y)"))
          (let ((form (parse (format nil pattern op))))
            (assert (not (eq form (expansion-step form env t))))
            (assert (eq form (expand-for-core form (environment s :shadowed names))))
            (assert (eq form (expand-for-core form (environment s :notinline names))))))
        (let ((form (parse (format nil "(~A x y z)" op))))
          (assert (eq form (expansion-step form env t))))))
    ;; x64 checks the integer contract at the product. Other targets
    ;; still call ASH on a miss without recursively expanding it.
    (dolist (egcl.abi::*machine-target* '(:x64 :aarch64))
      (let* ((form (parse "(ash x 8)"))
             (expanded (expand-for-core form env)))
        (if (eq egcl.abi::*machine-target* :x64)
            (assert (equal expanded (list *integer-product* (second form) 256)))
            (let ((fallback (fourth (third expanded))))
              (assert (eq (car fallback) (standard-name s "ASH")))
              (assert (eq fallback (expand-for-core fallback env)))))))
    (dolist (pattern '("(ash x 0)" "(funcall #'ash x 0)" "(ash x y)" "(funcall #'ash x y)"))
      (let* ((form (parse pattern))
             (names (list (standard-name s "ASH"))))
        (assert (eq 'let (car (expand-for-core form env))))
        (assert (eq form (expand-for-core form (environment s :shadowed names))))
        (assert (eq form (expand-for-core form (environment s :notinline names))))))
    (dolist (op '("=" "LOGIOR" "LOGXOR"))
      (let ((names (list (standard-name s op)))
            (helper (cond ((equal op "LOGIOR") *binary-logior*)
                          ((equal op "LOGXOR") *binary-logxor*))))
        (dolist (pattern '("(~A x y)" "(funcall #'~A x y)"))
          (let ((form (parse (format nil pattern op))))
            (if (equal op "=")
                (progn
                  (assert (eq 'let (car (expand-for-core form env))))
                  (assert (eq form (expand-for-core form (environment s :shadowed '(eq)))))
                  (assert (eq form (expand-for-core form (environment s :notinline '(eq))))))
                (assert (equal (expand-for-core form env) (list helper (parse "x") (parse "y")))))
            (assert (eq form (expand-for-core form (environment s :shadowed names))))
            (assert (eq form (expand-for-core form (environment s :notinline names))))
            (assert (eq form (expand-for-core form env :compiler-macros nil)))))
        (unless (equal op "=")
          (dolist (pattern '("(~A x 3)" "(funcall #'~A 3 x)"))
            (let* ((form (parse (format nil pattern op)))
                   (expanded (expand-for-core form env)))
              (assert (eq helper (car expanded)))
              (dolist (name (list '+ (standard-name s "LOGAND")))
                (assert (eq helper (car (expand-for-core form (environment s :shadowed (list name))))))
                (assert (eq helper (car (expand-for-core form (environment s :notinline (list name)))))))
              (assert (eq form (expand-for-core form (environment s :notinline names)))))))
        (let ((form (parse (format nil "(~A x y z)" op))))
          (if (equal op "=")
              (assert (eq form (expansion-step form env t)))
              (assert (eq 'let (car (expand-for-core form env))))))
        (let ((form (parse (format nil "(~A x)" op))))
          (if (equal op "=")
              (assert (eq form (expansion-step form env t)))
              (let* ((expanded (expand-for-core form env))
                     (value (caaadr expanded))
                     (branch (third expanded)))
                (assert (eq 'let (car expanded)))
                (assert (eq value (third branch)))
                (assert (equal (fourth branch)
                               (list (intern "%BIT-OPERAND" (world-number-package w)) value))))))
        (dolist (pattern '("(~A)" "(~A x y z a b c d)"))
          (let ((form (parse (format nil pattern op))))
            (assert (eq form (expansion-step form env t)))))))))

;; Only the compiler's own library session knows the resident lookup.
(let* ((s (new-session)) (w (session-world s)) (env (environment s))
       (pkg (define-package w "EGCL.XC" :use '("CL")))
       (lookup (intern "STANDARD-NAME" pkg))
       (resolved (intern "RESIDENT-STANDARD-NAME" pkg))
       (other (new-session))
       (argument (list 'progn 1 2))
       (form (list lookup argument "TYPEP"))
       (name (standard-name s "TYPEP")))
  (install-standard-name-transform s pkg)
  (let ((result (expand-for-core form env)))
    (assert (equal result (list resolved argument (list 'quote name))))
    (assert (eq (second result) argument)))
  (assert (equal (expand-for-core (list lookup argument "NIL") env)
                 (list resolved argument (list 'quote nil))))
  (assert (eq form (expand-for-core form (environment s :notinline (list lookup)))))
  (assert (eq form (expand-for-core form (environment s :shadowed (list lookup)))))
  (assert (eq form (expand-for-core form (environment (new-session w)))))
  (dolist (arg (list name "NO-SUCH-CL-NAME"))
    (let ((call (list lookup argument arg)))
      (assert (eq call (expand-for-core call env)))))
  (assert (not (eq name (standard-name other "TYPEP"))))
  (assert (eq (resident-standard-name other name) (standard-name other "TYPEP")))
  (setf (world-resident w) t)
  (assert (eq (resident-standard-name s name) name)))
