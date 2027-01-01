;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;;; LOOP expansion into ordinary lexical bindings and control flow.
;;;; Drivers emit their tests and assignments in source order. A shared first
;;;; iteration flag lets each driver step at its own position on subsequent
;;;; passes, including the pass on which a later driver terminates.

;;; Adapted from Evergreen lib/loop.lisp (8c07e90a). The parser runs
;;; in the cross-compiler and emits either host or target control names.
(in-package #:egcl.xc)

(defun %loop-key (object)
  (and (symbolp object) (string-upcase (symbol-name object))))

(defun loop-snapshot (s host table statuses &optional (shape :keys))
  ;; SHAPE :KEYS or :VALUES snapshots one list. :PAIRS snapshots keys
  ;; and values together as K1 V1 K2 V2 ..., with no lookup per entry.
  (let ((w (session-world s)))
    (cond ((and (not statuses) host)
           (ecase shape
             (:keys `(loop for k being the hash-keys of ,table collect k))
             (:values `(loop for v being the hash-values of ,table collect v))
             (:pairs `(loop for k being the hash-keys of ,table using (hash-value v)
                            nconc (list k v)))))
          ((eq shape :pairs)
           `(,(intern "%TABLE-PAIRS" (world-hash-package w)) ,table))
          ((not statuses)
           `(,(standard-name s "COERCE")
             (,(intern "%TABLE-VALUES" (world-hash-package w)) ,table ,(eq shape :keys)) 'list))
          (host `(target-package-symbols ',w ,table ,(equal statuses '(:external))
                                         ,(not (member :inherited statuses))))
          (t `(,(intern "%PACKAGE-SYMBOLS" (world-package-library w))
               ,table ,(equal statuses '(:external)) ,(not (member :inherited statuses)))))))

(defun %expand-loop (clauses s host last-index)
  (let ((top (gensym "LOOP-TOP")) (end (gensym "LOOP-END")))
    (if (or (null clauses) (consp (car clauses)))
        `(block nil (tagbody ,top ,@clauses (go ,top)))
        (let ((remaining clauses) (bindings nil) (body nil)
              (initially nil) (finally nil) (block-name nil)
              (first (gensym "LOOP-FIRST")) (accumulators nil)
              (result nil) (boolean-result-p nil)
              (pending nil) (prechecks nil) (checks nil) (parallel nil) (it nil)
              (numeric-vars nil) (drivers 0) (leading-step nil)
              ;; MAIN is BODY as it was before the first action.
              (main nil) (main-started nil))
          (labels
              ((take ()
                 (unless remaining (error "Missing operand in LOOP: ~S" clauses))
                 (pop remaining))
               (key () (and remaining (%loop-key (car remaining))))
               (at (name) (equal (key) name))
               (value ()
                 (let ((form (take)))
                   (if (and it (equal (%loop-key form) "IT")) it form)))
               (bind (var value)
                 (when (assoc var bindings)
                   (definition-error s "Duplicate LOOP variable ~S" var))
                 (push (list var value) bindings)
                 var)
               (emit (form) (push form body))
               (read-type ()
                 (cond ((at "OF-TYPE") (take) (take))
                       ;; ANSI's simple-type-spec is FIXNUM, FLOAT, T or NIL; like SBCL,
                       ;; also accept a standard atomic type name without OF-TYPE.
                       ;; None of these names is a LOOP keyword, so the two cannot clash.
                       ((member (key) '("FIXNUM" "FLOAT" "T" "NIL"
                                        "ARRAY" "ATOM" "BASE-CHAR" "BASE-STRING" "BIGNUM" "BIT"
                                        "BIT-VECTOR" "CHARACTER" "COMPILED-FUNCTION" "COMPLEX"
                                        "CONS" "DOUBLE-FLOAT" "EXTENDED-CHAR" "FUNCTION"
                                        "HASH-TABLE" "INTEGER" "KEYWORD" "LIST" "LONG-FLOAT"
                                        "NULL" "NUMBER" "PACKAGE" "PATHNAME" "RANDOM-STATE"
                                        "RATIO" "RATIONAL" "READTABLE" "REAL" "SEQUENCE"
                                        "SHORT-FLOAT" "SIMPLE-ARRAY" "SIMPLE-BASE-STRING"
                                        "SIMPLE-BIT-VECTOR" "SIMPLE-STRING" "SIMPLE-VECTOR"
                                        "SINGLE-FLOAT" "STANDARD-CHAR" "STREAM" "STRING"
                                        "SYMBOL" "VECTOR")
                                :test #'equal)
                        (take))
                       (t t)))
               (default-value (type)
                 (cond ((subtypep type 'float) (coerce 0 type))
                       ((subtypep type 'number) 0)
                       ((subtypep type 'character) #\Space)
                       (t nil)))
               (default-pattern (pattern type)
                 (cond ((null pattern) nil)
                       ((symbolp pattern) (default-value type))
                       ((consp pattern)
                        (cons (default-pattern (car pattern) (if (consp type) (car type) type))
                              (default-pattern (cdr pattern) (if (consp type) (cdr type) type))))
                       (t (error "Invalid LOOP variable pattern ~S" pattern))))
               (bind-initial-pattern (pattern value)
                 (cond ((null pattern) nil)
                       ((symbolp pattern) (bind pattern value))
                       ((consp pattern)
                        (bind-initial-pattern (car pattern) `(car ,value))
                        (bind-initial-pattern (cdr pattern) `(cdr ,value)))
                       (t (error "Invalid LOOP variable pattern ~S" pattern))))
               (bind-pattern (pattern type)
                 (cond ((null pattern) nil)
                       ((symbolp pattern) (bind pattern (default-value type)))
                       ((consp pattern)
                        (bind-pattern (car pattern) (if (consp type) (car type) type))
                        (bind-pattern (cdr pattern) (if (consp type) (cdr type) type)))
                       (t (error "Invalid LOOP variable pattern ~S" pattern))))
               (assign (var value)
                 (if parallel
                     (let ((next (bind (gensym "LOOP-NEXT") nil)))
                       (push `(setq ,var ,next) pending)
                       (emit `(setq ,next ,value))
                       next)
                     (progn (emit `(setq ,var ,value)) var)))
               (assign-pattern (pattern value)
                 (cond ((null pattern) nil)
                       ((symbolp pattern) (assign pattern value))
                       (t (let ((whole (bind (gensym "LOOP-DESTRUCTURE") nil)))
                            (emit `(setq ,whole ,value))
                            (assign-pattern (car pattern) `(car ,whole))
                            (assign-pattern (cdr pattern) `(cdr ,whole))))))
               (forms ()
                 (let ((out nil))
                   (do () ((not (consp (car remaining))) (nreverse out))
                     (push (take) out))))
               (accumulate (kind value)
                 (let* ((named (when (at "INTO") (take) (take)))
                        (name (or named :implicit))
                        (entry (assoc name accumulators))
                        (family (cond ((member kind '("COLLECT" "APPEND" "NCONC") :test #'equal) :list)
                                      ((member kind '("SUM" "COUNT") :test #'equal) :sum)
                                      (t :extremum)))
                        (type (read-type)))
                   (when (and (not named) boolean-result-p)
                     (error 'program-error))
                   (unless entry
                     (let ((var (or named (gensym "LOOP-RESULT")))
                           (aux (gensym "LOOP-ACC")))
                       (bind var (if (eq family :sum)
                                     (if (subtypep type 'float) (coerce 0 type) 0)
                                     nil))
                       (unless (eq family :sum)
                         (bind aux (if (eq family :list) '(list nil) nil)))
                       ;; A list collector keeps its tail separately from the
                       ;; visible result, so references to that result stay live.
                       (let ((tail (when (eq family :list)
                                     (bind (gensym "LOOP-TAIL") aux))))
                         (setq entry (list name family var aux tail))
                         (push entry accumulators))
                       (unless named (setq result var))))
                   (unless (eq family (second entry))
                     (error "Incompatible LOOP accumulation for ~S" name))
                   (let ((var (third entry)) (aux (fourth entry)) (tail (fifth entry)))
                     (cond
                       ((eq family :list)
                        (let ((part (gensym "LOOP-PART")))
                          (if (equal kind "COLLECT")
                              ;; A fresh one-element list is its own last cons:
                              ;; no LAST walk, and a SETF of the tail's CDR
                              ;; compiles to a store where RPLACD was a full call
                              ;; of a Lisp function per element.
                              `(let ((,part (list ,value)))
                                 (setf (cdr ,tail) ,part)
                                 (setq ,tail ,part ,var (cdr ,aux)))
                              `(let ((,part ,(if (equal kind "APPEND")
                                                 `(copy-list ,value) value)))
                                 (when ,part
                                   (setf (cdr ,tail) ,part)
                                   (setq ,tail (last ,part) ,var (cdr ,aux)))))))
                       ((equal kind "COUNT") `(when ,value (incf ,var)))
                       ((equal kind "SUM") `(incf ,var ,value))
                       (t (let ((next (gensym "LOOP-VALUE")))
                            `(let ((,next ,value))
                               (if ,aux
                                   (setq ,var (,(if (equal kind "MAXIMIZE") 'max 'min) ,var ,next))
                                   (setq ,var ,next ,aux t)))))))))
               (action ()
                 (let ((clause (%loop-key (take))))
                   (cond
                     ((member clause '("DO" "DOING") :test #'equal)
                      `(progn ,@(forms)))
                     ((equal clause "RETURN") `(return-from ,block-name ,(value)))
                     ((member clause '("WHEN" "IF" "UNLESS") :test #'equal)
                      (let ((test (value)) (yes nil) (no nil)
                            (saved-it it) (test-value (gensym "LOOP-CONDITION")))
                        (setq it test-value)
                        (push (action) yes)
                        (setq it nil)
                        (do () ((not (at "AND"))) (take) (push (action) yes))
                        (when (at "ELSE")
                          (take) (push (action) no)
                          (do () ((not (at "AND"))) (take) (push (action) no)))
                        (when (at "END") (take))
                        (setq it saved-it)
                        `(let ((,test-value ,test))
                           (if ,(if (equal clause "UNLESS") `(not ,test-value) test-value)
                               (progn ,@(nreverse yes)) (progn ,@(nreverse no))))))
                     ((member clause '("COLLECT" "COLLECTING" "APPEND" "APPENDING"
                                        "NCONC" "NCONCING" "SUM" "SUMMING" "COUNT" "COUNTING"
                                        "MAXIMIZE" "MAXIMIZING" "MINIMIZE" "MINIMIZING") :test #'equal)
                      (let ((canonical (or (cdr (assoc clause
                                                     '(("COLLECTING" . "COLLECT") ("APPENDING" . "APPEND")
                                                       ("NCONCING" . "NCONC") ("SUMMING" . "SUM")
                                                       ("COUNTING" . "COUNT") ("MAXIMIZING" . "MAXIMIZE")
                                                       ("MINIMIZING" . "MINIMIZE")) :test #'equal)) clause)))
                        (accumulate canonical (value))))
                     ((member clause '("ALWAYS" "NEVER" "THEREIS") :test #'equal)
                      (when (assoc :implicit accumulators) (error 'program-error))
                      (setq boolean-result-p t)
                      (let ((value (take)))
                        (if (equal clause "THEREIS")
                            (let ((temp (gensym "LOOP-TEST")))
                              `(let ((,temp ,value)) (when ,temp (return-from ,block-name ,temp))))
                            (progn (setq result t)
                                   `(when ,(if (equal clause "ALWAYS") `(not ,value) value)
                                      (return-from ,block-name nil))))))
                     (t (error "Unsupported LOOP action ~S" clause)))))
               (driver ()
                 (incf drivers)
                 (let* ((var (take)) (type (read-type)) (mode (%loop-key (take))))
                   (cond
                     ((equal mode "BEING")
                      (when (member (key) '("EACH" "THE") :test #'equal) (take))
                      (let* ((path (%loop-key (take)))
                             (keys (member path '("HASH-KEY" "HASH-KEYS") :test #'equal))
                             (hashp (or keys (member path '("HASH-VALUE" "HASH-VALUES") :test #'equal)))
                             (statuses (cond
                                         ((member path '("SYMBOL" "SYMBOLS") :test #'equal)
                                          '(:internal :external :inherited))
                                         ((member path '("PRESENT-SYMBOL" "PRESENT-SYMBOLS") :test #'equal)
                                          '(:internal :external))
                                         ((member path '("EXTERNAL-SYMBOL" "EXTERNAL-SYMBOLS") :test #'equal)
                                          '(:external))))
                             (cursor (gensym "LOOP-ENTRIES"))
                             (table (gensym "LOOP-CONTAINER"))
                             (other nil) (shape nil))
                        (unless (or hashp statuses)
                          (error "Unsupported LOOP iteration path ~S" path))
                        (let ((domain
                                (cond ((member (key) '("OF" "IN") :test #'equal)
                                       (take) (take))
                                      (statuses (if host `(world-current ',(session-world s))
                                                    (standard-name s "*PACKAGE*")))
                                      (t (error "Missing hash table in LOOP")))))
                          (bind table domain)
                          (setq shape (cond (statuses :keys) ((at "USING") :pairs)
                                            (keys :keys) (t :values)))
                          ;; Bootstrap iterators use snapshots, keeping the
                          ;; current entry valid while its owner is mutated.
                          (bind cursor (loop-snapshot s host table statuses shape)))
                        (when (at "USING")
                          (take)
                          (let ((using (take)))
                            (unless (and hashp (consp using) (consp (cdr using)) (null (cddr using))
                                         (equal (%loop-key (car using))
                                                (if keys "HASH-VALUE" "HASH-KEY")))
                              (error "Invalid LOOP hash USING clause: ~S" using))
                            (setq other (cadr using))
                            (bind-pattern other t)))
                        (bind-pattern var type)
                        (emit `(unless ,cursor (go ,end)))
                        (let ((key `(car ,cursor))
                              (val (if (eq shape :pairs) `(cadr ,cursor) `(car ,cursor))))
                          (assign-pattern var (if (or keys statuses) key val))
                          (when other (assign-pattern other (if keys val key))))
                        (emit `(setq ,cursor ,(if (eq shape :pairs) `(cddr ,cursor) `(cdr ,cursor))))))
                     ((member mode '("IN" "ON" "ACROSS") :test #'equal)
                      (let* ((sequence (bind (gensym "LOOP-SEQUENCE") (take)))
                             (index (gensym "LOOP-INDEX")) (step ''cdr)
                             ;; ON over a plain variable tracks the cursor
                             ;; itself: the variable starts at the whole list,
                             ;; so INITIALLY sees it, and it holds the
                             ;; terminating atom once the list is exhausted, so
                             ;; FINALLY sees that. A destructuring pattern
                             ;; instead keeps the parts of the last real cons —
                             ;; the terminating atom is never destructured.
                             (cursor-var (and (equal mode "ON") var (symbolp var) var)))
                        (when (at "BY")
                          (take)
                          (setq step (bind (gensym "LOOP-LIST-STEP") (take))))
                        (if cursor-var
                            (bind cursor-var sequence)
                            (bind-pattern var type))
                        (if (equal mode "ACROSS")
                            (progn
                              (bind index 0)
                              (emit `(unless ,first (incf ,index)))
                              (emit `(when (>= ,index (length ,sequence)) (go ,end)))
                              (assign-pattern var `(aref ,sequence ,index)))
                            (progn
                              (emit `(unless ,first
                                       (setq ,sequence ,(if (equal step ''cdr) `(cdr ,sequence)
                                                            `(funcall ,step ,sequence)))))
                              ;; A plain ON variable is tested after its AND
                              ;; group steps, so the other variables advance
                              ;; once more (SBCL); IN, ACROSS and a destructured
                              ;; ON stop before the group steps.
                              (let ((test `(when (,(if (equal mode "ON") 'atom 'endp) ,sequence)
                                             ,@(when cursor-var `((setq ,cursor-var ,sequence)))
                                             (go ,end))))
                                (if cursor-var (push test checks) (emit test)))
                              (assign-pattern var (if (equal mode "IN") `(car ,sequence) sequence))))))
                     ((equal mode "=")
                      (let* ((init (take)) (step init))
                        (when (at "THEN") (take) (setq step (take)))
                        (bind-pattern var type)
                        (assign-pattern var `(if ,first ,init ,step))))
                     ((member mode '("FROM" "UPFROM" "DOWNFROM" "BELOW" "ABOVE" "TO" "UPTO" "DOWNTO" "BY") :test #'equal)
                      ;; NIL suppresses the user binding, but arithmetic
                      ;; iteration still needs a private counter.
                      (unless var (setq var (gensym "LOOP-COUNTER")))
                      (push var numeric-vars)
                      (let ((start 0) (bound nil) (boundary nil) (stride 1)
                            (down nil))
                        (push (intern mode :keyword) remaining)
                        ;; Bind each supplied form as it is encountered:
                        ;; arithmetic options can appear in any order.
                        (do () ((not (member (key) '("FROM" "UPFROM" "DOWNFROM" "BELOW" "ABOVE" "TO" "UPTO" "DOWNTO" "BY") :test #'equal)))
                          (let* ((option (%loop-key (take)))
                                 (value (bind (gensym "LOOP-OPTION") (take))))
                            (cond
                              ((member option '("FROM" "UPFROM" "DOWNFROM") :test #'equal)
                               (setq start value)
                               (when (equal option "DOWNFROM") (setq down t)))
                              ((equal option "BY") (setq stride value))
                              (t
                               (setq bound value boundary option)
                               (when (member option '("ABOVE" "DOWNTO") :test #'equal)
                                 (setq down t))))))
                        (bind var start)
                        ;; A leading arithmetic driver already has its initial
                        ;; value. Step it on the back edge, before any other
                        ;; driver runs again. AND needs simultaneous stores.
                        (let* ((step `(,(if down '- '+) ,var ,stride))
                               (comparison (cond ((equal boundary "BELOW") '>=)
                                                 ((equal boundary "ABOVE") '<=)
                                                 (down '<) (t '>))))
                          (cond
                            ((and last-index boundary)
                             ;; Test the proposed index before committing any
                             ;; of the parallel stores. Reversing a completed
                             ;; step would lose precision for float strides.
                             (let ((next (assign var `(if ,first ,var ,step))))
                               (push `(when (,comparison ,next ,bound) (go ,end)) prechecks)))
                            (t
                             (if (and (= drivers 1) (null body) (not (at "AND")))
                                 (setq leading-step `(setq ,var ,step))
                                 (assign var `(if ,first ,var ,step)))
                             (when boundary
                               (push `(when (,comparison ,var ,bound) (go ,end)) checks)))))))
                     (t (error "Unsupported LOOP driver ~S" mode))))))
            (do () ((null remaining))
              (cond
                ((at "NAMED") (take) (setq block-name (take)))
                ((member (key) '("FOR" "AS") :test #'equal)
                 (take)
                 ;; Buffer user-variable stores until the whole group has
                 ;; computed its next values. Driver-private state stays local.
                 (let ((prior-bindings bindings) (driver-count 1))
                   (setq parallel t pending nil prechecks nil checks nil numeric-vars nil)
                   (driver)
                   (do () ((not (at "AND")))
                     (take) (incf driver-count) (driver))
                   (when (and (> driver-count 1) (= (length numeric-vars) driver-count))
                     ;; Every arithmetic initializer in an AND group sees the
                     ;; bindings outside that group. The final expansion uses
                     ;; LET*, so put all private option/next temporaries before
                     ;; the group's user bindings, preserving source order.
                     ;; Distinct FOR groups and mixed drivers retain their order.
                     (let ((user-bindings nil) (private-bindings nil))
                       (do ((tail bindings (cdr tail))) ((eq tail prior-bindings))
                         (if (member (caar tail) numeric-vars :test #'eq)
                             (push (car tail) user-bindings)
                             (push (car tail) private-bindings)))
                       ;; BIND collects in reverse order; the outer NREVERSE
                       ;; will place private initializers before user bindings.
                       (setq bindings (append (nreverse user-bindings)
                                              (nreverse private-bindings)
                                              prior-bindings))))
                   (setq parallel nil)
                   (do ((tests (nreverse prechecks) (cdr tests))) ((null tests))
                     (emit (car tests)))
                   (do ((stores (nreverse pending) (cdr stores))) ((null stores))
                     (emit (car stores)))
                   (do ((tests (nreverse checks) (cdr tests))) ((null tests))
                     (emit (car tests)))
                   (setq pending nil checks nil)))
                ((at "WITH")
                 (take)
                 (let ((group nil))
                   (do ((more t)) ((not more))
                     (let* ((var (take)) (type (read-type))
                            (value (if (at "=") (progn (take) (take)) `(quote ,(default-pattern var type))))
                            (temp (bind (gensym "LOOP-WITH") value)))
                       (push (list var temp) group))
                     (if (at "AND") (take) (setq more nil)))
                   (do ((vars (nreverse group) (cdr vars))) ((null vars))
                     (bind-initial-pattern (caar vars) (cadar vars)))))
                ((at "REPEAT")
                 (take)
                 (let ((count (bind (gensym "LOOP-COUNT") (take)))
                       (forms nil))
                   (push `(when (<= ,count 0) (go ,end)) forms)
                   (push `(decf ,count) forms)
                   ;; REPEAT is a termination test that may follow main
                   ;; clauses, but it still runs with the drivers, before
                   ;; the first action: the body runs COUNT times.
                   (if (not main-started)
                       (setq body (append forms body))
                       (let ((cell (do ((tail body (cdr tail)))
                                       ((eq (cdr tail) main) tail))))
                         (setf (cdr cell) (append forms main) main (cdr cell))))))
                ((member (key) '("WHILE" "UNTIL") :test #'equal)
                 (let ((whilep (at "WHILE")))
                   (take)
                   (let ((test (take))) (emit `(when ,(if whilep `(not ,test) test) (go ,end))))))
                ((at "INITIALLY") (take) (setq initially (append initially (forms))))
                ((at "FINALLY") (take) (setq finally (append finally (forms))))
                (t (unless main-started
                     (setq main body main-started t))
                   (emit (action)))))
            (let* ((flag (unless (and leading-step (= drivers 1)) first))
                   (execution
                    `(macrolet ((,(standard-name s "LOOP-FINISH") () '(go ,end)))
                       ,@initially
                       (tagbody ,top ,@(nreverse body)
                         ,@(when flag `((setq ,flag nil)))
                         ,@(when leading-step (list leading-step))
                         (go ,top) ,end)
                       ,@finally
                       ,result)))
              `(block ,block-name
                 (let* (,@(when flag `((,flag t))) ,@(nreverse bindings)) ,execution))))))))

(defun target-loop-form (s clauses expansion)
  ;; Translate only generated syntax. In particular a source expression
  ;; inside DO or USING may carry its own lexical bindings and quoted data.
  (let ((source (make-hash-table :test #'eq)))
    (labels ((remember (x)
               (when (and (consp x) (not (gethash x source)))
                 (setf (gethash x source) t)
                 (remember (car x)) (remember (cdr x))))
             (op (name) (standard-name s (symbol-name name)))
             (walk (x)
               (cond ((gethash x source) x)
                     ((member x '(block return-from tagbody go when unless macrolet
                                  gethash length aref funcall copy-list last min max)) (op x))
                     ((atom x) x)
                     ;; A binding such as (> NIL) is not a call to >.
                     ;; Only the initializer and body contain forms.
                     ((eq (car x) 'let*)
                      `(let* ,(loop for (var init) in (second x)
                                    collect (list var (walk init)))
                         ,@(mapcar #'walk (cddr x))))
                     ((eq (car x) 'setq)
                      `(progn ,@(loop for (var value) on (cdr x) by #'cddr
                                      collect `(,(op 'setf) ,var ,(walk value)))))
                     ((eq (car x) 'setf)
                      (destructuring-bind (set (cdr tail) value) x
                        (declare (ignore set cdr))
                        `(,(intern "%WRITE-CDR" (world-package-library (session-world s)))
                          ,tail ,(walk value))))
                     ((member (car x) '(incf decf))
                      `(,(op 'setf) ,(second x)
                        (,(if (eq (car x) 'incf) '+ '-) ,(second x)
                         ,(if (cddr x) (walk (third x)) 1))))
                     ((eq (car x) 'endp) `(not ,(second x)))
                     ;; FOR bounds may be any reals (CLHS 6.1.2.1.1). Compare them
                     ;; directly; only a world without the number library falls
                     ;; back to the fixnum-difference test.
                     ((and (member (car x) '(< > <= >=)) (world-number-package (session-world s)))
                      `(,(op (car x)) ,(walk (second x)) ,(walk (third x))))
                     ((member (car x) '(< > <= >=))
                      (let ((a (second x)) (b (third x)))
                        (when (member (car x) '(< <=)) (rotatef a b))
                        `(,(op 'typep) (- ,(walk a) ,(walk b))
                          '(integer ,(if (member (car x) '(> <)) 1 0) 4611686018427387903))))
                     (t (mapcar #'walk x)))))
      (remember clauses)
      (walk expansion))))
