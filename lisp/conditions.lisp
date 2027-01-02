;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; All handler state belongs to the current dynamic environment. Read it
;;; through %HANDLERS, %RESTARTS and %ASSOCIATIONS: a thread does not
;;; inherit the main thread's bindings, and there they are unbound.
(declaim (special *handlers* *restarts* *associations* *unhandling* *worker-unhandled*))

(defstruct (%condition (:constructor %new (classes fields report)) (:copier nil))
  classes fields report)

(defun %match (object type)
  (if (eq type t) t
      (if (%condition-p object)
          (let ((classes (%condition-classes object)))
            (loop while classes do
              (if (eq (car classes) type) (return-from %match t)
                  (setf classes (cdr classes))))
            nil)
          nil)))

(defun %condition-name-p (type)
  (dolist (name (%condition-names))
    (when (eq name type) (return t))))

;;; A computed type is resolved at the point of the call. Unknown
;;; type specifiers must not silently fail a handler's match.
(defun %basic-typep (object type &optional environment)
  ;; An environment, NIL or one a macro received with &ENVIRONMENT, adds no
  ;; type definitions this global lookup does not already see.
  (declare (ignore environment))
  (cond ((eq type t) t)
        ((null type) nil)
        ((%condition-name-p type) (%match object type))
        ((eq type 'symbol) (symbolp object))
        ((eq type 'character) (characterp object))
        ((eq type 'string) (stringp object))
        ((eq type 'list) (listp object))
        ((eq type 'cons) (consp object))
        ((eq type 'function) (functionp object))
        ((or (eq type 'unsigned-byte) (equal type '(unsigned-byte))
             (equal type '(unsigned-byte *)))
         (typep object '(integer 0)))
        ((or (eq type 'signed-byte) (equal type '(signed-byte))
             (equal type '(signed-byte *)))
         (typep object 'integer))
        (t (error "Unsupported runtime type specifier ~S" type))))

(defun %argument (args keys)
  (loop while args do
    (let ((names keys))
      (loop while names do
        (if (eq (car args) (car names)) (return-from %argument (cdr args))
            (setf names (cdr names))))
      (setf args (cdr (cdr args)))))
  nil)

(defun %index (fields name)
  (let ((i 0))
    (loop while (not (eq i (length fields))) do
      (if (eq name (svref fields i)) (return-from %index (+ i 1))
          (setf i (+ i 2))))
    (%require nil)))

(defun %raw-slot (object name)
  (let ((fields (%condition-fields object)))
    (svref fields (%index fields name))))

(defun %slot-boundp (object name)
  (not (eq (%raw-slot object name) '%unbound)))

(defun %standard-slot-unbound (next class object name)
  (declare (ignore next class))
  (error 'unbound-slot :instance object :name name))

(defun %slot-value (object name)
  (let ((value (%raw-slot object name)))
    (if (eq value '%unbound)
        (values (slot-unbound (class-of object) object name))
        value)))

(defun %set-slot (object name value)
  (let ((fields (%condition-fields object)))
    (setf (svref fields (%index fields name)) value)))

(defun %slot-makunbound (object name)
  (%set-slot object name '%unbound)
  object)

(defun %stream-error-stream (c) (%slot-value c :stream))
(defun %print-not-readable-object (c) (%slot-value c :object))
(defun %cell-error-name (c) (%slot-value c :name))
(defun %unbound-slot-instance (c) (%slot-value c :instance))
(defun %file-error-pathname (c) (%slot-value c :pathname))
(defun %package-error-package (c) (%slot-value c :package))
(defun %arithmetic-error-operation (c) (%slot-value c :operation))
(defun %arithmetic-error-operands (c) (%slot-value c :operands))
(defun %type-error-datum (c) (%slot-value c :datum))
(defun %type-error-expected-type (c) (%slot-value c :expected-type))
(defun %simple-condition-format-control (c) (%slot-value c :format-control))
(defun %simple-condition-format-arguments (c) (%slot-value c :format-arguments))

;;; The reader signals one condition that is both a READER-ERROR and a
;;; PACKAGE-ERROR when a package or external symbol is missing, as SBCL
;;; does. Merge the two standard instances' classes and fields.
(defun %reader-package-error (package name)
  (let* ((reader (make-condition 'reader-error :stream nil))
         (owner (make-condition 'package-error :package package))
         (classes (%condition-classes reader))
         (left (%condition-fields reader)) (right (%condition-fields owner))
         (fields (make-array (+ (length left) (length right)))))
    (dolist (class (%condition-classes owner))
      (unless (loop for c in classes thereis (eq c class))
        (setf classes (append classes (list class)))))
    (dotimes (i (length left)) (setf (svref fields i) (svref left i)))
    (dotimes (i (length right)) (setf (svref fields (+ i (length left))) (svref right i)))
    (%new classes fields
          (if name
              (format nil "Symbol ~S is not external in package ~A" name
                      (if (packagep package) (package-name package) package))
              (format nil "Package ~A does not exist" package)))))

;; Read the dynamic binding once, defaulting to NIL for an unbound cell.
(defun %handlers () (%read-cell '*handlers* nil))

(declaim (special *break-on-signals*))

(defun %dispatch (condition)
  ;; CLHS SIGNAL: enter the debugger first when the condition is of type
  ;; *BREAK-ON-SIGNALS*. Bind it to NIL so the break does not recurse.
  (let ((type (%read-cell '*break-on-signals* nil)))
    (when (and type (typep condition type))
      (let ((*break-on-signals* nil))
        (break "~A~%(*BREAK-ON-SIGNALS* is ~S)" condition type))))
  ;; HANDLER-BIND clusters contain (test . function) pairs. HANDLER-CASE
  ;; clusters start with :CASE followed by the tests in source order.
  ;; Each fresh cluster identifies its own dynamic invocation.
  (let ((clusters (%handlers)))
    (loop while clusters do
      (let* ((cluster (car clusters)) (*handlers* (cdr clusters))
             (casep (eq (car cluster) :case))
             (handlers (if casep (cdr cluster) cluster)) (index 0))
        (loop while handlers do
          ;; A SATISFIES predicate can itself signal. Keep the whole
          ;; cluster hidden during both matching and handler invocation.
          (let* ((pair (car handlers)) (test (if casep pair (car pair))))
            (when (if (functionp test) (funcall test condition) (%match condition test))
              (if casep (throw cluster (values condition index))
                  (funcall (cdr pair) condition)))
            (incf index)
            (setf handlers (cdr handlers))))
        (setf clusters (cdr clusters))))
    nil))

(defun %coerce-condition (datum args default)
  (if (%condition-p datum)
      (progn (%require (not args)) datum)
      (if (symbolp datum)
          (apply #'%make-condition datum args)
          (%make-condition default :format-control datum :format-arguments args))))

;;; The runtime calls this, nested at the failing call site, for errors
;;; compiled code detects. KIND 0: a body entered with the wrong number of
;;; arguments, from its caller (CLHS 3.5.1.2, 3.5.1.3). 1: LENGTH of a
;;; non-sequence. 2: an invalid inline array size.
(defun %signal-runtime-error (kind &optional datum)
  (case kind
    (1 (error 'type-error :datum datum :expected-type 'sequence))
    (2 (error 'type-error :datum datum :expected-type '(integer 0 4294967293)))
    (3 (error 'type-error :datum datum :expected-type 'integer))
    (4 (error 'type-error :datum datum :expected-type 'list))
    ;; 16 + a pending runtime code that reached a frame with handlers.
    (18 (let ((condition (make-condition 'type-error :datum nil :expected-type t)))
          (setf (%condition-report condition) "A value had the wrong type")
          (error condition)))
    (19 (error 'storage-condition))
    ;; s390x, ppc64le and wasm64 inline float operations record the IEEE fault first.
    (20 #+(or s390x ppc64le wasm64) (case (egcl-prim:float-control 2)
                  (1 (error 'floating-point-invalid-operation))
                  (4 (error 'division-by-zero))
                  (8 (error 'floating-point-overflow)))
        (error 'arithmetic-error))
    (21 (error 'control-error))
    (23 (error 'unbound-variable :name nil))
    (25 (error 'undefined-function :name nil))
    #+wasm64 (32 (break "Interrupted"))
    (t (let ((condition (make-condition 'program-error)))
         (setf (%condition-report condition) "Invalid number of arguments")
         (error condition)))))

(defun %with-report (condition text)
  (setf (%condition-report condition) text)
  condition)

;;; A PROGRAM-ERROR reporting TEXT, for calls with the wrong arguments.
(defun %program-error (text)
  (error (%with-report (make-condition 'program-error) text)))

(defun %signal (datum &rest args)
  (%dispatch (%coerce-condition datum args 'simple-condition)))

(defun %declared-type-error (datum expected)
  ;; The built-in TYPE-ERROR has exactly these two initargs. Match the
  ;; generated constructor, including its treatment of absent values.
  (let ((condition (%new '(type-error error serious-condition condition)
                         (vector :datum (unless (eq datum '%unbound) datum)
                                 :expected-type (unless (eq expected '%unbound) expected))
                         nil)))
    (%dispatch condition)
    (%invoke-debugger condition)))

(defun %list-type-error (datum)
  (error 'type-error :datum datum :expected-type 'list))

(defun %sequence-type-error (datum)
  (error 'type-error :datum datum :expected-type 'sequence))

;;; Check the exponent bits without repeating the failing operation.
;;; An infinity or NaN supplied by the caller is not evidence of overflow.
(defun %finite-real-p (x)
  (cond ((typep x 'single-float)
         (not (eq (logand (egcl-prim:single-bits x) #x7f800000) #x7f800000)))
        ((typep x 'double-float)
         (not (eq (logand (egcl-prim:double-high x) #x7ff00000) #x7ff00000)))
        (t (rationalp x))))

;;; Only called on the cold edge of a binary arithmetic operation.
(defun %numeric-error (op x y)
  (unless (numberp x) (error 'type-error :datum x :expected-type 'number))
  (unless (numberp y) (error 'type-error :datum y :expected-type 'number))
  ;; The runtime restores the host FP mode before this normal Lisp call.
  (case (egcl-prim:float-control 1)
    (1 (error 'floating-point-invalid-operation :operation op :operands (list x y)))
    (4 (error 'division-by-zero :operation op :operands (list x y)))
    (8 (error 'floating-point-overflow :operation op :operands (list x y))))
  (when (and (or (floatp x) (floatp y)) (%finite-real-p x) (%finite-real-p y))
    (error 'floating-point-overflow :operation op :operands (list x y)))
  (error 'arithmetic-error :operation op :operands (list x y)))

(defun %real-error (x y)
  (error 'type-error :datum (if (realp x) y x) :expected-type 'real))

(defun %logand-error (x y)
  (error 'type-error :datum (if (integerp x) y x) :expected-type 'integer))

(defun %add-error (x y) (%numeric-error '+ x y))
(defun %sub-error (x y) (%numeric-error '- x y))
(defun %product-error (x y) (%numeric-error '* x y))
(defun %divide-error (x y)
  (when (and (eq y 0) (rationalp x))
    (error 'division-by-zero :operation '/ :operands (list x y)))
  (%numeric-error '/ x y))
(defun %rational-error (operation x)
  ;; A valid ratio may store an i64 component wider than a fixnum.
  (when (rationalp x)
    (error 'arithmetic-error :operation operation :operands (list x)))
  (error 'type-error :datum x :expected-type 'rational))

(defun %numerator-error (x) (%rational-error 'numerator x))
(defun %denominator-error (x) (%rational-error 'denominator x))

(defun %index-error (owner index storep value)
  (when (and storep (array-in-bounds-p owner index))
    (error 'type-error :datum value :expected-type (array-element-type owner)))
  ;; Displacement and fill pointers do not change the array dimension.
  (error 'type-error :datum index :expected-type (list 'integer 0 (list (array-total-size owner)))))

(defun %aref-error (owner index &optional (value nil storep))
  (unless (arrayp owner)
    (error 'type-error :datum owner :expected-type 'array))
  (%index-error owner index storep value))

(defun %char-error (owner index &optional (value nil storep))
  (unless (stringp owner)
    (error 'type-error :datum owner :expected-type 'string))
  (%index-error owner index storep value))

(defun %schar-error (owner index &optional (value nil storep))
  (unless (simple-string-p owner)
    (error 'type-error :datum owner :expected-type 'simple-string))
  (%index-error owner index storep value))

(defun %svref-error (owner index &optional (value nil storep))
  (unless (simple-vector-p owner)
    (error 'type-error :datum owner :expected-type 'simple-vector))
  (%index-error owner index storep value))

(defun %character-type-error (datum)
  (error 'type-error :datum datum :expected-type 'character))

(defun %code-type-error (datum)
  (error 'type-error :datum datum :expected-type '(integer 0 #x10ffff)))

(defun %report (condition)
  ;; A user PRINT-OBJECT method reports the condition (CLHS 9.1.3).
  (when (and (fboundp '%user-print-method-p) (funcall '%user-print-method-p condition))
    (return-from %report
      (let ((stream (make-string-output-stream)) (*print-escape* nil))
        (funcall 'print-object condition stream)
        (get-output-stream-string stream))))
  (when (and (%match condition 'floating-point-overflow) (not (%condition-report condition)))
    (return-from %report (format nil "Floating-point overflow in ~S"
                                 (cons (%arithmetic-error-operation condition)
                                       (%arithmetic-error-operands condition)))))
  (when (and (%match condition 'division-by-zero) (not (%condition-report condition)))
    (return-from %report (format nil "Division by zero in ~S"
                                 (cons (%arithmetic-error-operation condition)
                                       (%arithmetic-error-operands condition)))))
  (when (%match condition 'unbound-slot)
    (return-from %report (format nil "Unbound slot ~S" (%cell-error-name condition))))
  (when (%match condition 'unbound-variable)
    (return-from %report (format nil "Unbound variable ~S" (%cell-error-name condition))))
  (when (%match condition 'undefined-function)
    (return-from %report (format nil "Undefined function ~S" (%cell-error-name condition))))
  (when (and (not (%condition-report condition)) (%match condition 'file-error)
             (not (%match condition 'simple-condition)))
    ;; Reporting must work even when the signaler omitted :PATHNAME.
    (let ((path (%raw-slot condition :pathname)))
      (when (and path (not (eq path '%unbound)))
        (return-from %report (format nil "FILE-ERROR: ~S" path)))))
  (when (and (not (%condition-report condition)) (%match condition 'package-error)
             (not (%match condition 'simple-condition)))
    ;; The slot holds a package, or a designator that names none.
    (let ((package (%raw-slot condition :package)))
      (unless (eq package '%unbound)
        (return-from %report
          (cond ((packagep package)
                 (format nil "Package error in ~A" (package-name package)))
                ((or (stringp package) (symbolp package) (characterp package))
                 (format nil "The name ~S does not designate any package." (string package)))
                (t (format nil "~S does not designate any package." package)))))))
  (when (and (not (%condition-report condition)) (%match condition 'type-error)
             (not (%match condition 'simple-condition)))
    (return-from %report (format nil "The value ~S is not of type ~S"
                                 (%type-error-datum condition)
                                 (%type-error-expected-type condition))))
  (let ((report (%condition-report condition)))
    (if report
        (if (stringp report) report
            (let ((stream (make-string-output-stream)))
              (funcall report condition stream)
              (get-output-stream-string stream)))
        (if (%match condition 'simple-condition)
            (let ((control (%simple-condition-format-control condition)))
              (if control
                  (apply #'format nil control (%simple-condition-format-arguments condition))))))))

(defun %warning-label ()
  ;; Yellow when the REPL colours; the painter loads later, with the bundle.
  (let ((paint (find-symbol "%REPL-PAINT" "EGCL-EXT")))
    (if (and paint (fboundp paint)) (funcall paint :warning "WARNING:") "WARNING:")))

(defun %warn (datum &rest args)
  (let ((c (%coerce-condition datum args 'simple-warning)))
    (unless (%match c 'warning)
      (error 'type-error :datum c :expected-type 'warning))
    (restart-case (signal c)
      (muffle-warning () :report "Skip this warning." (return-from %warn nil)))
    (let ((text (format nil "~A ~A~%" (%warning-label) (or (%report c) (car (%condition-classes c)))))
          ;; *ERROR-OUTPUT* when the streams library is present (CLHS WARN);
          ;; found at run time, so units without it still link.
          (out (find-symbol "*ERROR-OUTPUT*" "COMMON-LISP"))
          (write (find-symbol "WRITE-STRING" "COMMON-LISP")))
      (if (and out write (boundp out) (symbol-value out) (fboundp write))
          (funcall write text (symbol-value out))
          (%write-diagnostic text)))
    nil))

;; Unwind before snapshotting. Keep the closure in a traced global and
;; use a fixed native entry to reestablish dynamic handler state.
(declaim (special *saved-toplevel*))

;;; A restored image starts in the process's directory, not the one it
;;; was saved in, as SBCL reinitializes the variable at startup. Found at
;;; run time, so programs without the pathname library still link.
(defun %restore-default-pathname ()
  (let ((getcwd (find-symbol "GETCWD" "EGCL-EXT"))
        (pathname (find-symbol "PATHNAME" "COMMON-LISP"))
        (variable (find-symbol "*DEFAULT-PATHNAME-DEFAULTS*" "COMMON-LISP")))
    (when (and getcwd pathname variable (fboundp getcwd) (fboundp pathname))
      (let ((directory (funcall getcwd)))
        (when directory (set variable (funcall pathname directory)))))))

(defun %resume-image (&optional step)
  (let ((*handlers* nil) (*restarts* nil) (*associations* nil))
    (catch '%unhandled
      (unless (eql step 2)
        ;; Invalidate native addresses before any user hook can observe
        ;; them, even when the hook was pushed after loading the FFI.
        (when (boundp 'egcl-ext::*restore-foreign-state*)
          (funcall (symbol-value 'egcl-ext::*restore-foreign-state*)))
        (%restore-default-pathname)
        (dolist (hook egcl-ext:*init-hooks*) (funcall hook)))
      ;; Compiler images receive a step argument. Ordinary saved
      ;; applications retain their zero-argument toplevel and discard results.
      (if step
          (if (eql 1 (funcall *saved-toplevel* step)) 1 (values))
          (progn
            (when *saved-toplevel* (funcall *saved-toplevel*))
            (values))))))

(defun %save-image (filename executable toplevel &optional report)
  (setf *saved-toplevel* toplevel)
  ;; Save only what is live: without a full collection first, an image
  ;; kept whatever garbage the young and old spaces held (a sixth of a
  ;; saved ocicl session).
  (egcl-prim:request-gc t)
  (if report
      (throw '%unhandled (values '%unhandled filename executable #'%resume-image report))
      (throw '%unhandled (values '%unhandled filename executable #'%resume-image))))

;; Two values distinguish exit from a condition (three) or save (four, or
;; five with the file for a size report).
(defun %exit (&optional (code 0))
  (throw '%unhandled (values '%unhandled (if (typep code 'fixnum) code 0))))

(defun %exit-with-code (&key (code 0))
  "Unwind the main thread to the toplevel and exit with the low byte of CODE."
  (unless (typep code 'fixnum)
    (error 'type-error :datum code :expected-type 'fixnum))
  (%exit code))

;;; The hook may transfer to a restart while the signaling context is
;;; still active. A normal return continues to the batch debugger.
;;; EGCL-EXT:*INVOKE-DEBUGGER-HOOK* runs first, as SBCL's does, even
;;; inside BREAK, which binds *DEBUGGER-HOOK* to NIL.
(declaim (special egcl-ext:*invoke-debugger-hook*))
(defun %invoke-debugger (condition)
  (let ((hook (and (boundp 'egcl-ext:*invoke-debugger-hook*) egcl-ext:*invoke-debugger-hook*)))
    (when hook
      (let ((egcl-ext:*invoke-debugger-hook* nil))
        (funcall hook condition hook))))
  (let ((hook *debugger-hook*))
    (when hook
      (let ((*debugger-hook* nil))
        (funcall hook condition hook))))
  ;; Inside EGCL-PRIM::%CALL-ON-WORKER, hand the condition to the caller,
  ;; which signals it again in its own dynamic environment.
  (let ((box (%read-cell '*worker-unhandled* nil)))
    (when box
      (setf (car box) condition)
      (throw box box)))
  ;; The terminal REPL installs this while evaluating a form. Keep standalone
  ;; units independent of the frame, thread and fiber inspection code.
  (let ((debugger (%read-cell 'egcl-ext::*terminal-debugger* nil)))
    (when debugger (funcall debugger condition)))
  (unless (%match condition 'error)
    (%no-debugger condition))
  ;; A failed throw below is itself a runtime error, which may be signalled
  ;; here again. Return instead, so the runtime keeps its error code.
  (when (%read-cell '*unhandling* nil)
    (return-from %invoke-debugger nil))
  (let ((*unhandling* t))
    ;; Only the main thread's toplevel catches %UNHANDLED. A thread made by
    ;; MAKE-THREAD catches this keyword at its base and fails its join.
    (unless (%main-thread-p)
      (throw :egcl-thread-unhandled :egcl-thread-unhandled))
    (throw '%unhandled
      (values '%unhandled (car (%condition-classes condition)) (%report condition)))))

;;; A failed library precondition TEST of several conjuncts. VALUES were
;;; checked against TYPES in order: signal a TYPE-ERROR for the first that
;;; fails, else report the first value.
(defun %requirement-failure (test types &rest values)
  (let ((rest values))
    (loop while (and types rest) do
      (unless (typep (car rest) (car types))
        (error 'type-error :datum (car rest) :expected-type (car types)))
      (setf types (cdr types) rest (cdr rest))))
  (error 'simple-type-error :datum (car values) :expected-type nil
         :format-control "Requirement ~S failed" :format-arguments (list test)))

;;; The base of a synchronous worker (EGCL-PRIM::%CALL-ON-WORKER). An
;;; unhandled condition is stored in BOX, and BOX is returned instead of
;;; THUNK's primary value, so that the waiting caller signals it again.
(defun %worker-call (box thunk)
  (catch box
    (let ((*worker-unhandled* box))
      (funcall thunk))))

(defun %main-thread-p ()
  (let ((current (find-symbol "CURRENT-THREAD" "EGCL-THREAD"))
        (all (find-symbol "ALL-THREADS" "EGCL-THREAD")))
    (or (null current) (null all) (not (fboundp current)) (not (fboundp all))
        ;; A compiler worker cannot name its thread; keep the old path there.
        (handler-case (eq (funcall current) (car (funcall all)))
          (serious-condition () t)))))

;;; Outside the interactive REPL, offer a minimal terminal restart menu.
;;; Otherwise, or when none is chosen, signal an error, so that BREAK or
;;; INVOKE-DEBUGGER at the REPL returns to the prompt as an error does.
;;; Streams are found at run time, so units without them still link.
(defun %no-debugger (condition)
  (let* ((report (%report condition))
         (text (format nil "Debugger invoked on ~A~@[: ~A~]" (car (%condition-classes condition))
                       (and report (plusp (length report)) report)))
         (in (find-symbol "*STANDARD-INPUT*" "COMMON-LISP"))
         (out (find-symbol "*ERROR-OUTPUT*" "COMMON-LISP"))
         (tty (find-symbol "INTERACTIVE-STREAM-P" "COMMON-LISP"))
         (restarts (compute-restarts condition)))
    (when (and restarts in out tty (boundp in) (boundp out) (fboundp tty)
               (funcall tty (symbol-value in)))
      (let ((out (symbol-value out)))
        (format out "~&~A~%Restarts:~%" text)
        (loop for r in restarts for i from 0
              do (format out "  ~D: [~A] ~A~%" i (%restart-name r)
                         (if (%restart-report r) (%restart-text r) "")))
        (format out "Choose a restart, or press Enter to return to the top level: ")
        (finish-output out)
        (let* ((line (read-line (symbol-value in) nil ""))
               (n (parse-integer line :junk-allowed t)))
          (when (and n (< -1 n (length restarts)))
            (invoke-restart-interactively (nth n restarts))))))
    (error 'simple-error :format-control "~A" :format-arguments (list text))))

(defun %error (datum &rest args)
  (let ((condition (%coerce-condition datum args 'simple-error)))
    (%dispatch condition)
    (%invoke-debugger condition)))

;;; Restart objects have identity independent of the names that shadow
;;; one another. Association scopes never mutate these shared objects.
(defstruct (%restart (:constructor %new-restart (name action test report interactive))
                     (:copier nil))
  name action test report interactive)

(defun %restarts () (%read-cell '*restarts* nil))
(defun %associations () (%read-cell '*associations* nil))

(defun %restart-text (restart)
  (let ((report (%restart-report restart)))
    (cond ((stringp report) report)
          (report (let ((stream (make-string-output-stream)))
                    (funcall report stream)
                    (get-output-stream-string stream)))
          ((%restart-name restart) (princ-to-string (%restart-name restart)))
          (t "#<RESTART>"))))

(defun %associated (restart condition)
  (let ((unrestricted t))
    (loop for link in (%associations) do
      (loop for item in (cdr link) do
        (when (eq item restart)
          (when (eq condition (car link)) (return-from %associated t))
          (setf unrestricted nil))))
    unrestricted))

(defun %search-restarts (name condition all)
  (let ((matches nil))
    (loop for cluster in (%restarts) do
      (loop for item in cluster do
        (when (and (or all (eq item name) (and name (eq name (%restart-name item))))
                   (or (not condition) (%associated item condition))
                   (or (not (%restart-test item)) (funcall (%restart-test item) condition)))
          (unless all (return-from %search-restarts item))
          (push item matches))))
    (let ((result nil))
      (loop for item in matches do (push item result))
      result)))

(defun %compute-restarts (&optional condition)
  (%search-restarts nil condition t))

(defun %find-restart (name &optional condition)
  (%search-restarts name condition nil))

(defun %active (designator)
  ;; A handler can select an object using a condition-specific test.
  ;; Do not repeat that test with NIL when invoking the selected object.
  (if (%restart-p designator)
      (loop for cluster in (%restarts) do
        (loop for item in cluster do
          (when (eq item designator) (return-from %active item))))
      (let ((item (%find-restart designator)))
        (when item (return-from %active item))))
  (error 'control-error))

(defun %run-restart (action args)
  ;; RESTART-BIND installs a function. RESTART-CASE installs a private
  ;; catch tag for one clause or (tag . index) for multiple clauses.
  (if (consp action)
      (if (car action)
          (throw (car action) (values (cdr action) args))
          (throw action args))
      (apply action args)))

(defun %invoke-restart (designator &rest args)
  (%run-restart (%restart-action (%active designator)) args))

(defun %invoke-restart-interactively (designator)
  (let* ((item (%active designator)) (input (%restart-interactive item)))
    (%run-restart (%restart-action item) (if input (funcall input)))))

(defun %store-value (value &optional condition)
  (let ((item (%find-restart 'store-value condition)))
    (when item (%invoke-restart item value))))

(defun %use-value (value &optional condition)
  (let ((item (%find-restart 'use-value condition)))
    (when item (%invoke-restart item value))))

(defun %continue (&optional condition)
  (let ((item (%find-restart 'continue condition)))
    (when item (%invoke-restart item))))

(defun %muffle-warning (&optional condition)
  (let ((item (%find-restart 'muffle-warning condition)))
    (unless item (error 'control-error))
    (%invoke-restart item)))

(defun %abort (&optional condition)
  (let ((item (%find-restart 'abort condition)))
    (when item (%invoke-restart item))
    (error 'control-error)))

(defun %check-type-error (datum type description)
  (let ((condition
          (if description
              (make-condition 'simple-type-error :datum datum :expected-type type
                              :format-control "Expected ~A" :format-arguments (list description))
              (make-condition 'type-error :datum datum :expected-type type))))
    (restart-case (error condition)
      (store-value (value) :report "Supply a replacement value." value))))

(defun %cerror (continue-control datum &rest args)
  (%cerror-condition continue-control (%coerce-condition datum args 'simple-error) args))

(defun %cerror-condition (continue-control condition args)
  (let ((text (apply #'format nil continue-control args)))
    (restart-case (error condition)
      (continue () :report (lambda (stream) (write-string text stream)) nil))))

;;; Method combinations report bad methods and qualifiers as simple errors.
(defun %invalid-method-error (method control &rest args)
  (error 'simple-error :format-control "Invalid method ~S: ~A"
                       :format-arguments (list method (apply #'format nil control args))))

(defun %method-combination-error (control &rest args)
  (error 'simple-error :format-control "Method combination error: ~A"
                       :format-arguments (list (apply #'format nil control args))))

(defun %break (&optional (control "Break") &rest args)
  (let ((*debugger-hook* nil)
        (condition (make-condition 'simple-condition :format-control control
                                                     :format-arguments args)))
    (restart-case (%invoke-debugger condition)
      (continue () :report "Return from BREAK." nil))))
