;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(defpackage :evergreen.core
  (:use :cl)
  (:export #:install #:*tier* #:parse-tier
           #:*body* #:*core-name* #:builder-locals #:home #:emit #:result #:literal
           #:lexical-home #:lexical-names #:compile-body #:close-body #:closure #:binary-add
           #:*argument-count* #:*rest-arguments* #:tail-invoke
           #:guarded-fixnum-operation #:guarded-double-operation #:*pack-homes*
           #:guarded-binding #:failure-slot #:float-special #:ordered-test #:fixnum-comparison
           #:body-name #:*source-position* #:*debugging* #:launch #:parse-options #:run-program #:greet #:show-prompt #:interact))
(in-package :evergreen.core)

(defvar *tier* :auto)

;; A frontend that makes many short-lived temporaries can ask for every
;; frame to be packed. Entry clears each tagged slot, so a smaller frame
;; is cheaper to enter.
(defvar *pack-homes* nil)

(defun float-special (x)
  ;; Inspect the representation without a comparison that could trap
  ;; on NaN. Answers :NAN, :INFINITY or NIL.
  (when (floatp x)
    (if (typep x 'double-float)
        (let ((high (egcl-prim:double-high x)))
          (when (= (ldb (byte 11 20) high) 2047)
            (if (zerop (logior (ldb (byte 20 0) high) (egcl-prim:double-low x)))
                :infinity :nan)))
        (let ((bits (egcl-prim:single-bits x)))
          (when (= (ldb (byte 8 23) bits) 255)
            (if (zerop (ldb (byte 23 0) bits)) :infinity :nan))))))

(defun default-tier ()
  ;; A port with no optimizing tier has nothing to promote a hot body to.
  (if (eq egcl.abi::*machine-target* :ppc64le) :t1 :auto))

(defun parse-tier (argument)
  (cond ((string-equal argument "T1") :t1)
        ((string-equal argument "T2") :t2)
        ((string-equal argument "auto") (default-tier))
        (t (error "Expected --tier t1, t2 or auto"))))

(defvar *installed-bodies* -1)
;; Operation numbers and source positions for the body being installed,
;; and the names of its leading arguments.
(defvar *body-marks* nil)
(defvar *body-arguments* nil)

;; What a profile, a Core dump or a tiering trace calls the body being
;; compiled. A frontend binds it around each function it compiles.
(defvar *core-name*)

(defun body-name (name location)
  ;; NAME is the function's own name or what kind of function it is.
  (format nil "~A@~A" name location))

;; True while a debugger wants structured names and source tables, as
;; the resident compiler asks before it records them.
(defvar *debugging* nil)

;; Where the source of the code being emitted is, as FILE:LINE:COLUMN. A
;; frontend binds it around each expression while *DEBUGGING*.
(defvar *source-position* nil)

(defun split-position (position)
  ;; The file, line and column of FILE:LINE:COLUMN. The file can hold
  ;; colons of its own.
  (let* ((column (position #\: position :from-end t))
         (line (and column (position #\: position :from-end t :end column))))
    (when line
      (let ((row (parse-integer position :start (1+ line) :end column :junk-allowed t))
            (at (parse-integer position :start (1+ column) :junk-allowed t)))
        (when (and row at) (values (subseq position 0 line) row at))))))

(defun publish-debug-source (fn name marks arguments)
  ;; The same record the resident compiler publishes for a Common Lisp
  ;; function: the file, its argument names, a row for each operation
  ;; that starts a new source position, and its locals. MARKS pairs
  ;; operation numbers with positions, in ascending order.
  (let ((file nil) (rows nil))
    (loop for (id . position) in marks do
      (multiple-value-bind (path line column) (split-position position)
        (when path
          (unless file (setf file path))
          (when (equal file path) (push (vector id line column) rows)))))
    (when rows
      (let ((end (position #\@ name)))
        (egcl-prim::library-helper "%NATIVE-BODY" fn
                                   (vector "evergreen" (subseq name 0 end) nil)))
      (egcl-prim::library-helper "%NATIVE-BODY" fn
                                 (vector file (coerce arguments 'simple-vector)
                                         (coerce (nreverse rows) 'simple-vector) (vector))))))

(defun install (core literals &optional (links #()))
  ;; Use the same four link pools as resident EGCL. The frontend has
  ;; already resolved every binding, so it only needs literal roots.
  (let* ((auto (eq *tier* :auto))
         (pools (vector links #() #() literals))
         (egcl.abi::*profile-t1*
           (and auto (or (loop for (id op) in (egcl.xc::core-function-operations core)
                               when (member op '(:add :sub :rational-product)) collect id)
                         :heat)))
         (bytes (case *tier*
                  (:t2
                   (case egcl.abi::*machine-target*
                     ;; A body T2 cannot lower, such as one whose frame
                     ;; would be too large, runs in T1.
                     (:x64 (handler-case
                               (egcl.xc::emit-assigned-x64
                                (egcl.xc::build-assigned-machine core 1 1 :target :x64))
                             (egcl.xc::t2-decline (condition)
                               (when (egcl-ext:getenv "EGCL_TRACE_LIVE")
                                 (format *error-output* "live: forced T2 kept a body in T1: ~A~%"
                                         condition))
                               (egcl.xc::emit-core-t1 core 1 1 nil 'egcl.xc::emit-double-loop))))
                     (:wasm64 (egcl.xc::emit-assigned-wasm64
                               (egcl.xc::build-assigned-machine core 1 1 :target :wasm64)))
                     (otherwise (error "Forced language T2 requires x86-64 or wasm64"))))
                  (otherwise (egcl.xc::emit-core-t1 core 1 1 nil 'egcl.xc::emit-double-loop))))
         (input (if auto
                    (egcl.xc::live-helper-pools pools (egcl.xc::packed-core-fields core))
                    pools)))
    ;; EGCL_DUMP_CORE=1 prints each body's Core and object for inspection.
    (when (egcl-ext:getenv "EGCL_DUMP_CORE")
      (format t "CORE ~A arity ~D homes ~D~%" (egcl.xc::core-function-name core)
              (egcl.xc::core-function-arity core) (egcl.xc::core-function-homes core))
      (dolist (op (egcl.xc::core-function-operations core)) (format t "  ~S~%" op))
      (format t "OBJECT ")
      (loop for byte across bytes do (format t "~D " byte))
      (terpri))
    ;; The Wasm emitter produces an octet buffer. Pass its bounds directly,
    ;; as the resident compiler does, without boxing every byte.
    (let ((fn (if (eq egcl.abi::*machine-target* :wasm64)
                  (egcl-prim:install-code bytes input 0 (length bytes))
                  (egcl-prim:install-code (coerce bytes 'simple-vector) input))))
      ;; EGCL_PERF_MAP=1 labels each body in installation order, which is
      ;; also the order EGCL_DUMP_CORE prints them in.
      (when (egcl-ext:getenv "EGCL_PERF_MAP")
        (egcl-prim::library-helper
         "%NATIVE-BODY" fn
         (vector (format nil "~A#~D" *core-name* (incf *installed-bodies*)))))
      (when *body-marks*
        (publish-debug-source fn (princ-to-string *core-name*) *body-marks* *body-arguments*))
      fn)))

;; Each home is a numbered temporary holding one tagged value. The
;; frontend decides whether a binding holds a cell or the value itself.
(defstruct builder arity minimum rest-p homes ops literals locals parent captures links marks arguments)
(defvar *body* nil)
(defun home ()
  (prog1 (builder-homes *body*) (incf (builder-homes *body*))))

(defun emit (&rest op)
  (push op (builder-ops *body*))
  ;; Note where the source position changes, for a debugger's line table.
  (when (and *source-position*
             (not (eq *source-position* (cdar (builder-marks *body*)))))
    (push (cons op *source-position*) (builder-marks *body*))))

(defun result (op &rest operands)
  (let ((dst (home)))
    (apply #'emit op dst operands)
    dst))

(defun failure-slot (function)
  ;; A generic arithmetic operation given this slot calls FUNCTION with
  ;; its two operands when they are not numbers it can combine. FUNCTION
  ;; must signal: the operation does not resume. This is how a frontend
  ;; keeps its own message and source location while T1 profiles the
  ;; operation and T2 specialises it.
  (prog1 (length (builder-links *body*))
    (setf (builder-links *body*) (append (builder-links *body*) (list function)))))

(defun literal (value)
  (if (null value) (result :nil)
      (let ((index (length (builder-literals *body*))))
        (push value (builder-literals *body*))
        (result :literal index))))

(defun install-body ()
  (let* ((arity (builder-arity *body*))
         (ops (loop for op in (nreverse (builder-ops *body*)) for id from 1
                    collect (cons id op)))
         (core (egcl.xc::make-core-function :name *core-name* :arity arity
                  :minimum (builder-minimum *body*) :rest-p (builder-rest-p *body*)
                  :homes (builder-homes *body*) :operations ops
                  ;; Let T1 jump where the frontend asked for a tail call.
                  :tail-calls (loop for (op next) on ops
                                    when (and (eq (second op) :save-invoke)
                                              (eq (second next) :return-saved))
                                      collect (first op))))
         (pool (coerce (nreverse (builder-literals *body*)) 'simple-vector)))
    ;; A sparse x64 root mask can describe the first 64 slots. Try
    ;; EGCL's local packing pass for larger frames after capture lifting.
    ;; Pack before installation so T1 and T2 agree on slots during OSR.
    (when (or *pack-homes* (> (builder-homes *body*) 64))
      (egcl.xc::pack-local-homes core))
    (let ((*body-marks*
            ;; Number each mark by the operation it was noted at. The
            ;; prologue was spliced in afterwards, so search by identity.
            (sort (loop for (op . position) in (builder-marks *body*)
                        for numbered = (find op ops :key #'cdr :test #'eq)
                        when numbered collect (cons (car numbered) position))
                  #'< :key #'car))
          (*body-arguments* (builder-arguments *body*)))
      (evergreen.core:install core pool (coerce (builder-links *body*) 'simple-vector)))))

;; Inspect scope without capturing the values of every surrounding name.
(defun lexical-names ()
  (loop for body = *body* then (builder-parent body) while body
        append (mapcar #'car (builder-locals body))))

;; Request just the homes needed by this function. A reference from a
;; grandchild also asks the intermediate closure to forward the value.
(defun lexical-home (name)
  (or (cdr (assoc name (builder-locals *body*)))
      (when (builder-parent *body*)
        (let ((outer (let ((*body* (builder-parent *body*))) (lexical-home name))))
          (when outer
            (let ((dst (home)))
              (push (cons outer dst) (builder-captures *body*))
              (push (cons name dst) (builder-locals *body*))
              dst))))))


;; A body that accepts a range of argument counts reads the count it
;; was given from the first home and any arguments past its positional
;; ones, as a list, from the second. Both are NIL in a fixed body.
(defvar *argument-count* nil)
(defvar *rest-arguments* nil)

(defun drain-rest ()
  ;; The entry leaves the extra arguments in a packet. Draining it from
  ;; the end lets CONS restore their order. T1 recognizes this exact
  ;; loop at the start of a body, so keep it first and in this shape.
  (let ((list (literal nil)))
    (egcl.xc::emit-packet-drain #'emit list (home) (home))
    list))

(defun compile-body (arity generate &key (optional 0) rest arguments)
  ;; ARITY arguments are required. OPTIONAL more may follow in the next
  ;; homes, and REST admits any number after those. An omitted optional
  ;; home holds no Lisp value: test *ARGUMENT-COUNT* before reading one.
  ;; ARGUMENTS names the leading ones for a debugger.
  (let* ((ranged (or rest (plusp optional)))
         (positional (+ arity optional))
         ;; A ranged entry keeps the tagged count after the arguments.
         (frame (if ranged (1+ positional) positional))
         ;; The ABI places the incoming closure environment right after
         ;; the arguments, before we know which cells will be captured.
         (*body* (make-builder :arity frame :parent *body*
                               :minimum (and ranged arity) :rest-p (and rest t)
                               :arguments arguments
                               :homes (if *body* (1+ frame) frame)))
         (*argument-count* (and ranged positional))
         (*rest-arguments* (and rest (drain-rest))))
    ;; A direct-style body may already have returned on every path.
    (let ((value (funcall generate)))
      (cond ((not (eq value :done)) (emit :return value))
            ;; T1 requires the final operation to leave the body. A loop
            ;; can end in its backward jump, so close it with a dead return.
            ((eq (first (first (builder-ops *body*))) :jump)
             (emit :return (literal nil)))))
    ;; :ENVIRONMENT must be the very first operation. Extract captured
    ;; values before executing the body in which we discovered them.
    (let ((captures (builder-captures *body*)))
      (when captures
        (let ((body (builder-ops *body*)))
          (setf (builder-ops *body*) nil)
          (egcl.xc::emit-environment-prologue #'emit frame (mapcar #'cdr captures))
          (setf (builder-ops *body*) (nconc body (builder-ops *body*)))))
      (values (install-body) captures))))

(defun close-body (function captures)
  (let ((fn (literal function)))
    (if (null captures) fn
        (egcl.xc::emit-closure #'emit #'result fn (mapcar #'car captures) (literal nil)))))

(defun closure (arity generate &rest keys)
  (multiple-value-bind (function captures) (apply #'compile-body arity generate keys)
    (close-body function captures)))

(defun tail-invoke (function &rest arguments)
  ;; Replace this frame with the call when its arguments fit in the
  ;; registers a jump can carry. Answers :DONE either way.
  (if (<= (length arguments) 6)
      (progn (apply #'emit :save-invoke nil function arguments)
             (emit :return-saved))
      (emit :return (apply #'result :invoke function arguments)))
  :done)

(defun builtin-add-p (function x y location)
  (when (eq function #'+)
    (unless (and (numberp x) (numberp y))
      (error "~A: + requires numeric operands" location))
    t))

(defun binary-add (homes location fallback)
  ;; Operands and the binding were evaluated once in source order. The
  ;; binding can be replaced even after the caller was compiled. Keep
  ;; user-defined functions on the frontend's call path. The location
  ;; stays rooted in the literal pool through GC and tier changes.
  (destructuring-bind (fn x y) homes
    (let ((other (gensym)) (done (gensym)) (dst (home)))
      (emit :branch-nil (result :invoke (literal #'builtin-add-p) fn x y (literal location)) other)
      (emit :add dst x y)
      (emit :jump done)
      (emit :label other)
      (emit :copy dst (funcall fallback))
      (emit :label done)
      dst)))

(defun guarded-pair (x y check fast slow)
  ;; Both paths consume the same evaluated operands.
  (let ((other (gensym)) (done (gensym)) (dst (home)) (truth (literal t)))
    (funcall check x truth other)
    (funcall check y truth other)
    (emit :copy dst (funcall fast))
    (emit :jump done)
    (emit :label other)
    (emit :copy dst (funcall slow))
    (emit :label done)
    dst))

(defun guarded-fixnum-operation (x y fast slow)
  ;; Arithmetic must still handle overflow when both inputs fit in a word.
  (flet ((check (value truth other)
           (emit :branch-nil (result :fixnum-test value truth most-negative-fixnum
                                     most-positive-fixnum) other)))
    (guarded-pair x y #'check fast slow)))

(defun guarded-double-operation (x y finite fast slow)
  ;; Some frontends handle unordered comparisons in their own numeric
  ;; library. Reject the all-ones exponent before comparing in that case.
  (let ((mask (and finite (literal #x7ff00000))))
    (flet ((check (value truth other)
             (emit :branch-nil (result :tag-test value truth :double-float) other)
             (when finite
               (emit :branch-eq (result :logand (result :double-high value) mask) mask other))))
      (guarded-pair x y #'check fast slow))))

;; This emitter takes a value a frontend has already evaluated into a
;; home, and thunks that emit its two outcomes. It knows nothing of the
;; frontend's syntax, its bindings or how it calls a procedure.

(defun guarded-binding (value expected fast slow)
  ;; VALUE is a binding read when the frontend's rules say to read it.
  ;; FAST runs when it is still the object EXPECTED, SLOW otherwise.
  (let ((hit (gensym)) (done (gensym)) (dst (home)))
    (emit :branch-eq value (literal expected) hit)
    (emit :copy dst (funcall slow))
    (emit :jump done)
    (emit :label hit)
    (emit :copy dst (funcall fast))
    (emit :label done)
    dst))


(defun fixnum-comparison (op x y true false)
  ;; OP is "=", "<", ">", "<=" or ">=" on two homes already known to
  ;; hold fixnums, which compare as machine words. The answer is the
  ;; value TRUE or FALSE. Try this before ORDERED-TEST, which compares
  ;; any two reals.
  (let ((yes (gensym)) (done (gensym)) (dst (home)))
    (cond ((equal op "=") (emit :branch-eq x y yes))
          ((equal op "<") (emit :exit-lt x y yes))
          ((equal op ">") (emit :exit-lt y x yes))
          ((equal op "<=") (emit :exit-ge y x yes))
          ((equal op ">=") (emit :exit-ge x y yes)))
    (emit :copy dst (literal false))
    (emit :jump done)
    (emit :label yes)
    (emit :copy dst (literal true))
    (emit :label done)
    dst))

(defun ordered-test (op x y handler true false)
  ;; OP is "<", ">", "<=" or ">=" on two evaluated homes. The answer is
  ;; the home TRUE or FALSE names. An unordered pair is false, as IEEE
  ;; 754 and both Scheme and Clojure require. HANDLER reports operands
  ;; that are not real numbers. x86-64 only: :IEEE-COMPARE has no other
  ;; emitter yet.
  (let* ((swap (member op '(">" ">=") :test #'equal))
         (order (result :ieee-compare (if swap y x) (if swap x y) (failure-slot handler)))
         (bound (literal (if (member op '("<" ">") :test #'equal) 0 1)))
         (no (gensym)) (done (gensym)) (dst (home)))
    (emit :exit-ge order bound no)
    (emit :copy dst true)
    (emit :jump done)
    (emit :label no)
    (emit :copy dst false)
    (emit :label done)
    dst))


;;; The application driver. Each language supplies its reader, its
;;; evaluator and any options of its own.

(defun launch (step body)
  ;; A freshly restored image hands control back to the runtime once
  ;; (STEP 1) so it can listen for hot functions before user code runs.
  (egcl.xc::enter-compiler-step)
  (if (eql step 1) 1
      (progn
        ;; Inexact arithmetic propagates infinities and NaNs. Change
        ;; only the application's thread, after restoring the image.
        (egcl-ext:set-float-traps nil)
        (let ((*tier* (default-tier)) (egcl.xc::*sample-helper-operands* (eql step 2))
              (*debugging* (and (egcl-prim::library-helper "%NATIVE-BODY" nil 10) t)))
          (funcall body)))))

(defun parse-options (args invalid &optional extra)
  ;; Answers the program file, its arguments and whether --noinform was
  ;; given. Parsing ends at the file: later option-looking strings belong
  ;; to the program. EXTRA is offered each other argument with a function
  ;; that takes the next one, and answers true if it consumed the option.
  (let ((file nil) (noinform nil))
    (loop while args for arg = (pop args) do
      (cond ((equal arg "--noinform") (setf noinform t))
            ((equal arg "--tier")
             (handler-case (setf *tier* (parse-tier (pop args)))
               (error () (funcall invalid arg))))
            ((equal arg "--") (setf file (pop args)) (return))
            ((and extra (funcall extra arg (lambda () (pop args)))))
            ((and (> (length arg) 1) (char= (char arg 0) #\-)) (funcall invalid arg))
            (t (setf file arg) (return))))
    (values file args noinform)))

(defun run-program (file run &optional after)
  ;; RUN receives a stream, its name and whether it is a REPL.
  (if file
      (handler-case
          (progn
            (if (equal file "-")
                (funcall run *standard-input* "<stdin>" nil)
                (with-open-file (stream file) (funcall run stream file nil)))
            (when after (funcall after)))
        (error (condition)
          (format *error-output* "~A: ~A~%" file condition)
          (egcl-ext:exit :code 1)))
      (funcall run *standard-input* "<stdin>" t)))

(defun greet (language stream repl noinform)
  ;; True for a REPL at a terminal, after showing its banner.
  (when (and repl (interactive-stream-p stream))
    (unless noinform
      (format t "Evergreen ~A ~A (~A, ~A)~%" language
              (lisp-implementation-version) (string-downcase (machine-type)) (software-type))
      (write-line "Copyright (C) 2026 Anthony Green.")
      (write-line "Licensed under the GNU GPL version 3 or later, with the Classpath Exception. No warranty.")
      (terpri)
      (write-line "Type :quit or press Ctrl-D to exit.")
      (terpri)
      (finish-output))
    t))

(defun show-prompt (continuation text)
  (write-string (if continuation (egcl-ext::%repl-paint :dim "... ")
                    (egcl-ext::%repl-paint :prompt text))
                *error-output*)
  (finish-output *error-output*))

(defun interact (name repl read evaluate location)
  ;; READ answers the next form, or NIL to stop. EVALUATE receives the
  ;; form and a function that names the form now running, for a form
  ;; that stands for several. An error ends a program but not a REPL.
  (loop
    (let ((node nil))
      (handler-case
          (progn
            (setf node (funcall read))
            (unless node (return))
            (funcall evaluate node (lambda (form) (setf node form))))
        (error (condition)
          (let ((text (princ-to-string condition)))
            (when (and node (not (eql 0 (search name text))))
              (format *error-output* "~A: " (funcall location node)))
            (format *error-output* "~A~%" text))
          (unless repl (egcl-ext:exit :code 1)))))))
