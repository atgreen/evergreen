# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""COMPILE-FILE cases that CFFI needs: instance literals from macros
through MAKE-LOAD-FORM, readers of a class defined in EVAL-WHEN when the
FASL loads in the compiling session, and methods specialized on classes
that only the running image defines."""
from pathlib import Path
import re
import subprocess
import tempfile

egcl = Path(__file__).resolve().parents[2] / "target/release/egcl"


def run(forms, work, *, quiet=True):
    if quiet:
        forms = "(progn (setf *compile-verbose* nil) (values))\n" + forms
    proc = subprocess.run([egcl, "--no-userinit"], input=forms, text=True, cwd=work,
                          env=dict(PATH="/nonexistent", HOME=str(work)),
                          capture_output=True, check=True, timeout=120)
    assert proc.stderr == "", proc
    return proc.stdout.splitlines()


with tempfile.TemporaryDirectory() as tmp:
    work = Path(tmp).resolve()  # macOS: /var is a symlink; COMPILE-FILE reports truenames
    (work / "progress.lisp").write_text("(defun progress () 42)")
    progress = run("""(progn (compile-file "progress.lisp") :done)
(let ((*compile-verbose* nil)) (compile-file "progress.lisp" :verbose t) :done)
(progn (compile-file "progress.lisp" :verbose nil) :quiet)
(let ((*compile-verbose* nil)) (compile-file "progress.lisp") :quiet)
(progn (load "progress.fasl") (progress))
""", work, quiet=False)
    for offset in (0, 4):
        assert progress[offset] == f'; compiling file "{work}/progress.lisp"', progress
        assert progress[offset + 1] == f"; wrote {work}/progress.fasl", progress
        assert re.fullmatch(r"; compilation finished in \d+:\d\d:\d\d\.\d{3}", progress[offset + 2])
        assert progress[offset + 3] == ":DONE"
    assert progress[8:] == [":QUIET", ":QUIET", "42"], progress

    forms = run("""(progn (compile-file "progress.lisp" :print t) :done)
(let ((*compile-print* t)) (compile-file "progress.lisp") :done)
(let ((*compile-print* t)) (compile-file "progress.lisp" :print nil) :quiet)
""", work)
    assert forms == ["; processing (DEFUN PROGRESS ...)", ":DONE"] * 2 + [":QUIET"], forms

    (work / "forms.lisp").write_text("""(defpackage :cf-test (:use :cl))
(in-package :cf-test)
(eval-when (:compile-toplevel :load-toplevel :execute)
  (defclass thing () ((name :initarg :name :reader thing-name)))
  (defmethod make-load-form ((x thing) &optional env)
    (declare (ignore env))
    `(make-instance 'thing :name ',(thing-name x))))
(defmacro literal-thing (name) (make-instance 'thing :name name))
(defun thing-1 () (thing-name (literal-thing :alpha)))
(defun thing-2 () (literal-thing :beta))
(eval-when (:compile-toplevel :load-toplevel :execute)
  (defclass early () ((slot :initform 7 :reader early-slot))))
(defun early-value () (early-slot (make-instance 'early)))
(defmethod operation-tag ((o asdf:compile-op)) :compile)
""")
    # Compile and load in one session, then load the FASL in a fresh one.
    assert run("""(progn (compile-file "forms.lisp") (load "forms.fasl") :loaded)
(list (cf-test::thing-1) (eq (cf-test::thing-2) (cf-test::thing-2)) (cf-test::early-value))
""", work) == [":LOADED", "(:ALPHA T 7)"]
    (work / "forms.lisp").unlink()
    assert run("""(progn (load "forms.fasl") :loaded)
(list (cf-test::thing-1) (cf-test::early-value) (cf-test::operation-tag (asdf:make-operation 'asdf:compile-op)))
""", work) == [":LOADED", "(:ALPHA 7 :COMPILE)"]

    # Chunga stores both directions of a header-name dictionary as constants.
    (work / "headers.lisp").write_text("""
(defconstant +headers+
  (let ((h (make-hash-table :test 'equal)))
    (setf (gethash "zulu" h) :zulu (gethash "alpha" h) :alpha)
    h))
(defconstant +names+
  (let ((h (make-hash-table :test 'eq)))
    (setf (gethash :zulu h) "zulu" (gethash :alpha h) "alpha")
    h))
(defun header-roundtrip (s) (gethash (gethash s +headers+) +names+))
""")
    run('(compile-file "headers.lisp")\n', work)
    (work / "headers.lisp").unlink()
    assert run("""(load "headers.fasl")
(list (header-roundtrip "alpha") (header-roundtrip "zulu") (header-roundtrip "missing"))
""", work) == ["T", '("alpha" "zulu" NIL)']

    # MGL-PAX registers a named update function with short DEFSETF.
    (work / "setter.lisp").write_text("""
(defun first-item (x) (car x))
(defun put-first-item (x value) (setf (car x) value))
(defsetf first-item put-first-item "Update the first item.")
""")
    run('(compile-file "setter.lisp")\n', work)
    (work / "setter.lisp").unlink()
    assert run("""(load "setter.fasl")
(let ((cell (list 1))) (list (setf (first-item cell) 2) (first-item cell)))
""", work) == ["T", "(2 2)"]

    (work / "readtables.lisp").write_text("""
(defgeneric classify-table (x))
(defmethod classify-table (x) :other)
(defmethod classify-table ((x readtable)) :reader)
""")
    run('(compile-file "readtables.lisp")\n', work)
    assert run("""(load "readtables.fasl")
(list (eq (class-of *readtable*) (find-class 'readtable))
      (classify-table (copy-readtable nil)) (classify-table nil))
""", work) == ["T", "(T :READER :OTHER)"]

    (work / "package-literal.lisp").write_text("""
(defpackage :egcl-literal-probe (:use :cl))
(in-package :egcl-literal-probe)
(defun current-package-literal () (and (eq #.*package* '#.*package*) #.*package*))
""")
    run('(compile-file "package-literal.lisp")\n', work)
    assert run("""(load "package-literal.fasl")
(eq (egcl-literal-probe::current-package-literal) (find-package :egcl-literal-probe))
""", work) == ["T", "T"]

    # LOCAL-TIME computes month offsets at read time and defines a
    # parameter inside a macro-generated conditional at load time.
    (work / "offsets.lisp").write_text("""
(defun month-lengths () #.(coerce #(31 28) '(simple-array fixnum (*))))
(defun install-offset (x)
  (when x (defparameter *offset* (+ x 1))))
""")
    run('(compile-file "offsets.lisp")\n', work)
    assert run("""(load "offsets.fasl")
(progn (install-offset nil) (boundp '*offset*))
(install-offset 3)
(list *offset* (month-lengths) (coerce '(31 28) '(simple-array fixnum (2))))
(let ((spec (list 'simple-array 'fixnum (list '*))))
  (typep (coerce '(1 2) spec) spec))
""", work) == ["T", "NIL", "*OFFSET*", "(4 #(31 28) #(31 28))", "T"]
    assert run("""(coerce #(1000000000 1) '(simple-array (integer 0 1000000000) (2)))
""", work) == ["#(1000000000 1)"]
    bad = subprocess.run([egcl, "--no-init", "--eval",
                          "(coerce '(1 2) '(simple-array (integer 0 1000000000) (3)))"],
                         cwd=work, capture_output=True, text=True, timeout=30)
    # A failed library precondition reports the requirement that failed.
    assert bad.returncode and any(word in bad.stderr.lower() for word in ("type error", "type-error", "requirement")), bad

    # UIOP creates packages through already-compiled library code.
    (work / "uiop-package.lisp").write_text("""
(uiop:define-package #:egcl-api-test (:use #:cl) (:nicknames #:egcl-api) (:export #:answer))
(in-package #:egcl-api-test)
(defun answer () 42)
""")
    run('(compile-file "uiop-package.lisp")\n', work)
    assert run("""(load "uiop-package.fasl")
(egcl-api:answer)
(eq (find-package :egcl-api-test) (find-package :egcl-api))
""", work) == ["T", "42", "T"]

    # CL-TAR assembles inherited entry properties using APPEND. Keep
    # the combination across a fresh load and a hot method replacement.
    (work / "properties.lisp").write_text("""
(defclass property-base () ())
(defclass property-child (property-base) ())
(defgeneric inherited-properties (x) (:method-combination append))
(defmethod inherited-properties append ((x property-base))
  (values '(:base) :ignored))
(defmethod inherited-properties append ((x property-child))
  (assert (not (next-method-p)))
  '(:child))
(defmethod inherited-properties :around ((x property-child))
  (cons :around (call-next-method)))
(defgeneric reverse-properties (x) (:method-combination append :most-specific-last))
(defmethod reverse-properties append ((x property-base)) '(:base))
(defmethod reverse-properties append ((x property-child)) '(:child))
(defun property-results ()
  (let ((child (make-instance 'property-child)))
    (list (inherited-properties child)
          (reverse-properties child)
          (multiple-value-list (inherited-properties (make-instance 'property-base))))))
""")
    expected = "((:AROUND :CHILD :BASE) (:BASE :CHILD) ((:BASE)))"
    assert run('(load "properties.lisp")\n(property-results)\n', work) == ["T", expected]
    run('(compile-file "properties.lisp")\n', work)
    (work / "properties.lisp").unlink()
    assert run("""(load "properties.fasl")
(let ((x (make-instance 'property-child)))
  (dotimes (i 200) (inherited-properties x))
  (property-results))
(handler-case (eval '(defmethod inherited-properties ((x property-child)) nil))
  (error () :rejected))
(property-results)
(progn (defmethod inherited-properties append ((x property-child)) (list :new)) :updated)
(property-results)
""", work) == ["T", expected, ":REJECTED", expected, ":UPDATED",
               "((:AROUND :NEW :BASE) (:BASE :CHILD) ((:BASE)))"]

    # CL-TAR loads its derived archive before the base class. Split a
    # diamond across two FASLs and load both in a fresh process.
    (work / "child.lisp").write_text("""
(defclass future-child (future-left future-right) ((own :initform 3 :reader own)))
(defvar *child* (find-class 'future-child))
(defgeneric child-values (obj))
(defmethod child-values ((obj future-child)) (list (base obj) (own obj) (side obj)))
""")
    (work / "parents.lisp").write_text("""
(defclass future-left (future-base) ())
(defclass future-right (future-base) ((side :initform 5 :reader side)))
(defclass future-base () ((base :initform 7 :reader base)))
""")
    # One compilation unit, as ASDF compiles a system: the child's calls to
    # the parents' readers are not undefined by its end.
    run('(with-compilation-unit () (compile-file "child.lisp") (compile-file "parents.lisp"))\n', work)
    assert run("""(load "child.fasl")
(handler-case (make-instance 'future-child) (error () :pending))
(load "parents.fasl")
(list (eq *child* (find-class 'future-child)) (child-values (make-instance 'future-child)))
(progn (defclass cycle-a (cycle-b) ()) :declared)
(handler-case (eval '(defclass cycle-b (cycle-a) ())) (error () :cycle))
""", work) == ["T", ":PENDING", "T", "(T (7 3 5))", ":DECLARED", ":CYCLE"]

    # CL-TAR uses APPLY on CALL-NEXT-METHOD. Also check lexical lifetime,
    # replacement arguments and a DEFMETHOD closing over an outer LET.
    (work / "next.lisp").write_text("""
(defgeneric advance (x &rest more))
(defmethod advance (x &rest more) (list x more))
(defmethod advance ((x integer) &rest more)
  (list (funcall #'next-method-p)
        (apply #'call-next-method (1+ x) more)
        #'call-next-method))
(defun check-advance ()
  (let ((saved (advance 1 :x)))
    (list (first saved) (second saved) (funcall (third saved)))))
(let ((n 5))
  (defmethod advance ((x string) &rest more)
    (list n (funcall #'next-method-p) (apply #'call-next-method x more))))
""")
    run('(compile-file "next.lisp")\n', work)
    assert run("""(load "next.fasl")
(check-advance)
(advance "a" :b)
""", work) == ["T", "(T (2 (:X)) (1 (:X)))", '(5 T ("a" (:B)))']

    # A creation dependency must precede every effect of the creation
    # form. A back-reference in the initializer waits for the dependent.
    (work / "dependencies.lisp").write_text("""(defvar *events* nil)
(defclass link () ((id :initarg :id) (left :initarg :left) (right)))
(defmethod make-load-form ((x link) &optional env)
  (declare (ignore env))
  (with-slots (id left right) x
    (values `(progn (push ',id *events*)
                    (make-instance 'link :id ',id :left ',left))
            `(progn (push (list ',id) *events*)
                    (setf (slot-value ',x 'right) ',right)))))
(defparameter *a* (make-instance 'link :id :a :left nil))
(defparameter *b* (make-instance 'link :id :b :left *a*))
(defparameter *c* (make-instance 'link :id :c :left *b*))
(setf (slot-value *a* 'right) *c* (slot-value *b* 'right) *c*
      (slot-value *c* 'right) nil)
""")
    for first in ("a", "c"):
        (work / "links.lisp").write_text(f"(defparameter *root* #.*{first}*)")
        run('(load "dependencies.lisp")\n(compile-file "links.lisp")\n', work)
        assert run("""(load "dependencies.lisp")
(load "links.fasl")
(reverse *events*)
""", work) == ["T", "T", "(:A :B :C (:C) (:B) (:A))"]

    # The macro sees the file's class identity before LOAD. Compiling
    # alone must leave the live class registry untouched.
    (work / "class-env.lisp").write_text("""(defclass file-local () ())
(defmacro class-env (&environment env)
  (let ((c (find-class 'file-local nil env)))
    `(list ,(eq c (find-class 'file-local t env)) ',(class-name c)
           ,(typep nil 'file-local env))))
(defparameter *class-env* (class-env))
""")
    assert run("""(progn (compile-file "class-env.lisp") (find-class 'file-local nil))
(load "class-env.fasl")
*class-env*
""", work) == ["NIL", "T", "(T FILE-LOCAL NIL)"]

    (work / "slotbase.lisp").write_text("""(defstruct (save-item (:constructor build-item (id &aux (value (1+ id)))))
  (id 0 :read-only t) (value 0))
(defmethod make-load-form ((x save-item) &optional environment)
  (make-load-form-saving-slots x :environment environment))
(defmacro sample-item ()
  (let ((x (build-item 7)))
    (with-slots (value) x (setf value 13))
    x))
(setf (macro-function 'alias-item) (macro-function 'sample-item))
""")

    (work / "slotuse.lisp").write_text("""(defun get-sample () (alias-item))
""")
    run('(compile-file "slotbase.lisp")\n', work)
    # Claim the layout used at compile time. Loading must relocate both
    # the constructor and the exact row ID, including on a second load.
    assert run("""(defstruct before-item id)
(load "slotbase.fasl")
(defparameter *saved-item* (build-item 3))
(load "slotbase.fasl")
(list (type-of (make-before-item)) (type-of *saved-item*)
      (eq (class-of *saved-item*) (find-class 'save-item)))
""", work) == ["BEFORE-ITEM", "T", "*SAVED-ITEM*", "T", "(BEFORE-ITEM SAVE-ITEM T)"]
    run('(load "slotbase.fasl")\n(compile-file "slotuse.lisp")\n', work)
    assert run("""(load "slotbase.fasl")
(load "slotuse.fasl")
(let ((x (get-sample)))
  (list (save-item-id x) (save-item-value x) (slot-exists-p x 'id)
        (slot-boundp x 'value) (eq x (get-sample))))
(handler-case (setf (slot-value (build-item 3) 'id) 5) (error () :readonly))
(handler-case (slot-makunbound (get-sample) 'value) (error () :bound))
""", work) == ["T", "T", "(7 13 T T T)", ":READONLY", ":BOUND"]
    assert run("""(defmacro local-probe (&environment env)
  (let ((f (macro-function 'hook env))) (if f (funcall f '(hook) env) :none)))
(defmacro hook () 10)
(list (local-probe) (macrolet ((hook () 20)) (local-probe))
      (flet ((hook () 30)) (local-probe)))
""", work) == ["LOCAL-PROBE", "HOOK", "(10 20 :NONE)"]

    (work / "declaration.lisp").write_text("""(egcl-cltl2:define-declaration budget (spec env)
  (declare (ignore env))
  (values :declare (cons 'budget (1+ (second spec)))))
""")
    run('(compile-file "declaration.lisp")\n', work)
    assert run("""(load "declaration.fasl")
(defmacro check-budget (&environment env)
  (egcl-cltl2:declaration-information
   'budget (egcl-cltl2:augment-environment env :declare '((budget 41)))))
(check-budget)
""", work) == ["T", "CHECK-BUDGET", "42"]

    # Alexandria's conditions combine SIMPLE-ERROR with a more specific
    # condition class. Exercise both parents across two source-free loads.
    base = work / "condition-base.lisp"
    base.write_text("""(defpackage :condition-base (:use :cl) (:export :bad-input))
(in-package :condition-base)
(define-condition bad-input (simple-error reader-error) ()
  (:default-initargs :format-control "bad ~A" :format-arguments (list (+ 40 2))))
""")
    assert run('(progn (compile-file "condition-base.lisp") :compiled)\n', work) == [":COMPILED"]
    base.unlink()
    child = work / "condition-child.lisp"
    child.write_text("""(define-condition bad-token (condition-base:bad-input)
  ((token :initarg :token :reader bad-token-name))
  (:default-initargs :token (string-downcase "EOF"))
  (:report (lambda (c out)
             (format out "~A: " (bad-token-name c))
             (apply #'format out (simple-condition-format-control c)
                                 (simple-condition-format-arguments c)))))
(defun fail-token (stream) (error 'bad-token :stream stream))
""")
    assert run("""(load "condition-base.fasl")
(progn (compile-file "condition-child.lisp") :compiled)
""", work) == ["T", ":COMPILED"]
    child.unlink()
    result = run("""(load "condition-base.fasl")
(load "condition-child.fasl")
(handler-case (fail-token *standard-input*)
  (condition-base:bad-input (c)
    (list (typep c 'simple-error) (typep c 'reader-error)
          (eq (stream-error-stream c) *standard-input*) (princ-to-string c))))
(handler-case (error 'bad-token :token "x" :format-arguments '(7))
  (reader-error (c) (princ-to-string c)))
""", work)
    assert result == ["T", "T", '(T T T "eof: bad 42")', '"x: bad 7"'], result

    (work / "restarts.lisp").write_text("""(define-condition wildcard () ())
(defun try-match ()
  (restart-case (signal 'wildcard) (resume (answer) answer)))
""")
    run('(compile-file "restarts.lisp")\n', work)
    assert run("""(load "restarts.fasl")
(try-match)
(handler-bind ((wildcard (lambda (c) (invoke-restart (find-restart 'resume c) 42))))
  (try-match))
""", work) == ["T", "NIL", "42"]

    (work / "sized.lisp").write_text("""(defun pair-string (s)
  (declare (type (string 2) s))
  (char s 1))
(defun number-kind (x)
  (typecase x (float :float) (rational :rational) (otherwise :other)))
(defun floats (x)
  (typecase x (short-float :single) (long-float :double) (otherwise :other)))
(defun sizes (x)
  (list (typep x '(string 2)) (typep x '(simple-string 2)) (typep x '(string *))))
""")
    run('(compile-file "sized.lisp")\n', work)
    assert run("""(load "sized.fasl")
(pair-string "ab")
(sizes "xy")
(sizes "xyz")
(sizes (make-array 2 :element-type 'character :fill-pointer 1))
(sizes #(1 2))
(list (floats 1.0) (floats 1d0) (floats 1))
(mapcar (function number-kind) (list 1.0 1d0 1/2 1 (ash 1 80) nil))
""", work) == ["T", "#\\b", "(T T T)", "(NIL NIL T)", "(T NIL T)", "(NIL NIL NIL)",
               "(:SINGLE :DOUBLE :OTHER)", "(:FLOAT :FLOAT :RATIONAL :RATIONAL :RATIONAL :OTHER)"]

    (work / "dispatch.lisp").write_text(r"""(eval-when (:compile-toplevel :execute)
  (defun local-dispatch (stream char number)
    (declare (ignore char))
    (if number (1+ number) (read stream t nil t)))
  (defun enable-dispatch ()
    (assert (fboundp 'local-dispatch))
    (assert (eq (symbol-function 'local-dispatch) #'local-dispatch))
    (set-dispatch-macro-character #\# #\L #'local-dispatch))
  (setf *readtable* (copy-readtable *readtable*))
  (enable-dispatch))
(defun read-result (x) `(#41L #L(,x)))
""")
    run('(compile-file "dispatch.lisp")\n', work)
    assert run("""(load "dispatch.fasl")
(read-result 17)
(fboundp 'local-dispatch)
""", work) == ["T", "(42 (17))", "NIL"]

    (work / "cons.lisp").write_text("""(defun pair-values ()
  (multiple-value-call #'cons (values 11 22)))
""")
    run('(compile-file "cons.lisp")\n', work)
    assert run("""(load "cons.fasl")
(pair-values)
(funcall #'cons 1 2)
""", work) == ["T", "(11 . 22)", "(1 . 2)"]

    # Load in a new process. The second file must reuse all three
    # dispatcher shapes even after collection, with fresh literal pools.
    for name, value, args in (("first-entry", 10, ""), ("second-entry", 20, "x y z")):
        (work / f"{name}.lisp").write_text(f"""
(defmethod {name} ((x integer)) (+ x {value}))
(defmethod (setf {name}) (v (x integer)) (list {value} v x))
(defmethod {name}-rest ({args}) (list {value} {args}))
""")
        run(f'(compile-file "{name}.lisp")\n', work)
    entries = run("""(load "first-entry.fasl")
(progn (setf (fdefinition 'egcl.xc::compile-generic-entry)
             (lambda (&rest args) (declare (ignore args)) (error "Redundant lowering")))
       (egcl-ext:gc :full t) :ready)
(load "second-entry.fasl")
(list (first-entry 1) (second-entry 2) (first-entry-rest) (second-entry-rest 1 2 3))
(list (funcall #'(setf first-entry) 3 4) (funcall #'(setf second-entry) 5 6))
""", work)
    assert entries == ["T", ":READY", "T", "(11 22 (10) (20 1 2 3))",
                       "((10 3 4) (20 5 6))"], entries

# FASL references use global identities, even when the loading package
# gives both the library's full name and its short name other meanings.
with tempfile.TemporaryDirectory() as tmp:
    work = Path(tmp).resolve()  # macOS: /var is a symlink; COMPILE-FILE reports truenames
    (work / "local.lisp").write_text("""(defpackage :ln-lib (:use) (:export :item))
(defpackage :ln-client (:use :cl) (:local-nicknames (:n :ln-lib)))
(in-package :ln-client)
(defun saved-item () 'n:item)
""")
    assert run('(progn (compile-file "local.lisp") :ok)\n', work) == [":OK"]
    forms = run("""(defpackage :wrong (:use) (:export :item))
(defpackage :observer (:use :cl) (:local-nicknames (:n :wrong) (:ln-lib :wrong)))
(in-package :observer)
(load "local.fasl")
(in-package :cl-user)
(eq (ln-client::saved-item) 'ln-lib:item)
(egcl-ext:remove-package-local-nickname :n :ln-client)
(load "local.fasl")
(let ((*package* (find-package :ln-client))) (eq (read-from-string "n:item") 'ln-lib:item))
""", work)
    assert forms[-4:] == ["T", "T", "T", "T"], forms
