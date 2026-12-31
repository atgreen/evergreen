# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Exercise the saved ASDF executable in a different directory with no tools."""
import os
from pathlib import Path
import pty
import re
import shutil
import subprocess
import tempfile
import tomllib
import zlib

here = Path(__file__).resolve().parent
binary = here.parents[1] / "target/release/egcl"

with tempfile.TemporaryDirectory() as directory:
    work = Path(directory)
    env = dict(PATH="/nonexistent", HOME=directory,
               XDG_CONFIG_DIRS=str(work / "etc"), XDG_DATA_DIRS=str(work / "share"))
    for name in ["egcl-asdf-probe.asd", "package.lisp", "consumer.lisp"]:
        shutil.copyfile(here / name, work / name)

    # Batch forms share the installed ASDF image. Read the next form
    # only after the prior one has created packages and definitions.
    def cli(*args, stdin=""):
        return subprocess.run([binary, *args], cwd=work, env=env, text=True,
                              input=stdin, capture_output=True, timeout=30)

    # A reader error inside a pasted form must not turn its remaining
    # subforms into top-level input. Resume at the very next form.
    rejected = cli("--no-init", stdin=r'''(+ 1 2) (let* ((x missing-reader-pkg:bad)
       (y 42)) ; )
  (list ")" #\) '|)| #| ) #| ) |# |#)
  #.(write-line "read-time")
  (write-line "leftover")) (+ 40 2)
(+ 20 3)
''')
    assert rejected.returncode == 0 and rejected.stdout.splitlines() == ["3", "42", "23"], rejected
    assert rejected.stderr.splitlines() == ["Package MISSING-READER-PKG does not exist"], rejected

    # The bad vector is still open at EOF. Its error was already reported.
    truncated = cli("--no-init", stdin="#(missing-reader-pkg:bad\n(print :leftover)\n")
    assert (truncated.returncode, truncated.stdout, truncated.stderr) == (0, "", rejected.stderr), truncated

    batch = cli("--no-init", "--eval", '(defpackage :batch (:use :cl))',
                "-e", '(defparameter batch::*x* 40) (values (+ batch::*x* 2) (asdf:asdf-version))',
                stdin='(error "unexpected stdin")')
    assert batch.returncode == 0 and not batch.stderr, batch
    assert batch.stdout.splitlines()[-2:] == ["42", '"3.3.7"'], batch
    (work / "setup.lisp").write_text('(write-line "loaded")')
    loaded = cli("--load", "setup.lisp", stdin='(error "unexpected stdin")')
    assert (loaded.returncode, loaded.stdout, loaded.stderr) == (0, "loaded\n", ""), loaded
    # The separator ends batch parsing even for option-looking arguments.
    (work / "argv.lisp").write_text('(write (last (egcl-ext:raw-command-line-arguments) 5))')
    for action in [("--load", "argv.lisp"), ("-e", "(last (egcl-ext:raw-command-line-arguments) 5)")]:
        argv = cli("--no-init", *action, "--", "", "λ snow", "--eval", "(uiop:quit 7)")
        assert (argv.returncode, argv.stdout.strip(), argv.stderr) == (
            0, '("--" "" "λ snow" "--eval" "(uiop:quit 7)")', ""), argv
    path = work / 'setup "two".lisp'
    path.write_text('(in-package :batch) (defparameter *answer* (+ 2 cl-user::*seed*))')
    ordered = cli("--no-init", "--eval", "(defparameter *seed* 40) (defpackage :batch (:use :cl))",
                  "--load", path.name, "--load", "setup.lisp", "-e", "batch::*answer*")
    assert ordered.returncode == 0 and not ordered.stderr, ordered
    assert ordered.stdout.splitlines()[-2:] == ["loaded", "42"], ordered
    assert cli("--load").returncode == 1
    missing = cli("--load", "missing.lisp", "--eval", "(uiop:quit 42)")
    assert missing.returncode == 1 and missing.stderr, missing
    nested = work / "nested.lisp"
    nested.write_text('(with-open-file (s "absent-dependency.txt") (read-line s))')
    failed_load = cli("--load", str(nested), "--eval", "(uiop:quit 42)")
    assert failed_load.returncode == 1 and "absent-dependency.txt" in failed_load.stderr, failed_load
    (work / "outer.lisp").write_text('(load "broken.lisp")')
    for form in ['(error "failed")', '(missing-function 42)', '(incomplete']:
        (work / "broken.lisp").write_text('(values "λ")\n; comment\n  ' + form)
        failure = cli("--load", "outer.lisp")
        assert failure.returncode == 1 and "broken.lisp:3:3: " in failure.stderr, failure
    (work / "caught.lisp").write_text('(ignore-errors (error "handled"))')
    caught = cli("--load", "caught.lisp", "-e", "(+ 40 2)")
    assert (caught.returncode, caught.stdout, caught.stderr) == (0, "42\n", ""), caught
    registry = ('(asdf:initialize-source-registry (list :source-registry '
                '(list :directory (uiop:getcwd)) :ignore-inherited-configuration))')
    quit_result = cli("--no-init", "--eval", registry, "--eval", "(uiop:quit 17)")
    assert quit_result.returncode == 17 and not quit_result.stderr, quit_result
    default_exit = cli("--no-init", stdin='(exit)\n(error "unreachable")\n')
    assert (default_exit.returncode, default_exit.stdout, default_exit.stderr) == (0, "", ""), default_exit
    explicit_exit = cli("--no-init", "--eval",
                        '(unwind-protect (egcl-ext:exit :code 293) (write-string "cleanup"))',
                        "--eval", '(error "unreachable")')
    assert (explicit_exit.returncode, explicit_exit.stdout, explicit_exit.stderr) == (37, "cleanup", ""), explicit_exit
    bad_exit = cli("--no-init", "--eval", "(handler-case (exit :code nil) (type-error () :caught))")
    assert (bad_exit.returncode, bad_exit.stdout, bad_exit.stderr) == (0, ":CAUGHT\n", ""), bad_exit
    failed = cli("--eval", '(error "stop here")', "--eval", "(uiop:quit 42)")
    assert failed.returncode == 1 and "stop here" in failed.stderr, failed
    assert cli("--no-init", "--eval").returncode != 0
    assert cli("--eval", "(").returncode != 0
    init = work / "cli-init.lisp"
    init.write_text('(write-line "startup")')
    quiet = cli("--userinit", str(init), "--no-init", stdin="(+ 1 2)\n")
    assert quiet.returncode == 0 and quiet.stdout.splitlines() == ["3"], quiet

    # The same movable executable must still dispatch runtime flags.
    standalone = work / "renamed-egcl"
    shutil.copy2(binary, standalone)
    version = subprocess.run([standalone, "--version"], cwd=work, env=env, input="",
                             text=True, capture_output=True, check=True, timeout=10)
    manifest = tomllib.loads((here.parents[1] / "Cargo.toml").read_text())
    expected = manifest["workspace"]["package"]["version"]
    assert version.stdout.strip() == f"Evergreen Common Lisp {expected}", version
    for flags in ([], ["--repl"]):
        result = subprocess.run([standalone, *flags], cwd=work, env=env, text=True,
                                input="(lisp-implementation-version)\n(asdf:asdf-version)\n", capture_output=True,
                                check=True, timeout=10)
        assert result.stdout.splitlines() == [f'"{expected}"', '"3.3.7"'], result
        assert not result.stderr, result

    # An explicit suffix leaves the counter alone. Both direct calls
    # and FUNCALL must update the caller's innermost dynamic binding.
    counter = subprocess.run(
        [standalone], cwd=work, env=env, text=True, capture_output=True,
        input='(let ((*gensym-counter* 999)) '
              '(let ((a (gensym "λ")) (b (gensym 999)) (c (funcall #\'gensym))) '
              '(list (symbol-name a) (symbol-name b) (symbol-name c) '
              '*gensym-counter* (symbol-package c) (eq b (gensym 999)))))\n'
              '(let ((*gensym-counter* 0)) (list (symbol-name (gensym "")) '
              '(let ((*gensym-counter* 10)) (symbol-name (gensym))) '
              '(symbol-name (gensym))))\n',
        check=True, timeout=10)
    assert counter.stdout.splitlines() == [
        '("λ999" "G999" "G1000" 1001 NIL NIL)', '("0" "G10" "G1")'], counter

    # Exercise every change of decimal width and the final fixnum.
    suffixes = [10**k + delta for k in range(19) for delta in (-1, 0, 1)]
    suffixes.extend([2**62 - 1, 2**62, 10**19, 10**60 + 1])
    names = subprocess.run(
        [standalone], cwd=work, env=env, text=True, capture_output=True,
        input="".join(f"(symbol-name (gensym {n}))\n" for n in suffixes),
        check=True, timeout=10)
    assert names.stdout.splitlines() == [f'"G{n}"' for n in suffixes], names

    large_counter = subprocess.run(
        [standalone], cwd=work, env=env, text=True, capture_output=True,
        input='(let ((*gensym-counter* 4611686018427387903)) '
              '(list (symbol-name (gensym)) (symbol-name (gensym "λ")) '
              '(symbol-name (gensym 10000000000000000000)) *gensym-counter*))\n'
              '(let ((*gensym-counter* 10000000000000000000)) '
              '(symbol-name (gensym "X")))\n',
        check=True, timeout=10)
    assert large_counter.stdout.splitlines() == [
        '("G4611686018427387903" "λ4611686018427387904" "G10000000000000000000" 4611686018427387905)',
        '"X10000000000000000000"'], large_counter

    # Alternate register-only results with a scratch tail. Grow the
    # scratch vector while both kinds of saved results are suspended.
    packets = subprocess.run([standalone], cwd=work, env=env, text=True, input="""
(multiple-value-list (multiple-value-prog1 (values 1 2 3 4 5) (values 10)))
(multiple-value-list (multiple-value-prog1 (values 42) (values 1 2 3 4 5 6)))
(multiple-value-list (multiple-value-prog1 (values) (values 1 2 3 4 5 6)))
(multiple-value-list (multiple-value-prog1 (values 1 2 3 4) (values 1 2 3 4 5 6 7 8)))
""", capture_output=True, check=True, timeout=10)
    assert packets.stdout.splitlines() == ["(1 2 3 4 5)", "(42)", "NIL", "(1 2 3 4)"], packets
    assert not packets.stderr, packets

    def diagnostics(stderr):
        # A compiler diagnostic (docs/diagnostics.md) as "KIND: message";
        # its place, source line, notes and the unit's summary dropped.
        lines, out, i = stderr.splitlines(), [], 0
        while i < len(lines):
            line = lines[i]
            caught = re.fullmatch(r"; caught ([A-Z-]+):", line)
            if caught and i + 1 < len(lines):
                out.append(f"{caught.group(1)}: {lines[i + 1][4:]}")
                i += 2
            elif (line.startswith(("; in ", ";   ", "; compilation unit finished"))
                  or re.fullmatch(r"; .* line \d+, column \d+:", line)):
                i += 1
            else:
                out.append(line)
                i += 1
        return out

    def run(forms, *, quiet=True, warnings=()):
        if quiet:
            forms = "(progn (setf *compile-verbose* nil) (values))\n" + forms
        if os.uname().machine == "s390x":
            # Checks that emit a body themselves name the x86-64 emitters.
            forms = re.sub(r"egcl\.xc::emit-(selected-stack|assigned)(-x64)?(?=[ )])",
                           r"egcl.xc::emit-\1-s390x", forms)
        p = subprocess.run([binary], cwd=work, env=env, text=True, input=forms,
                           capture_output=True, timeout=90)
        assert p.returncode == 0 and diagnostics(p.stderr) == list(warnings), p
        return p.stdout.splitlines()

    # The compiler sees a condition before a caller can muffle it. The
    # enclosing handler still suppresses output (run checks stderr).
    assert run("""
(multiple-value-bind (fn w e)
    (handler-bind ((warning #'muffle-warning))
      (compile nil '(lambda () (macrolet ((m () (warn "full") 1)) (m)))))
  (list (funcall fn) w e))
(multiple-value-bind (fn w e)
    (handler-bind ((warning #'muffle-warning)) (compile nil '(lambda () %cw-undefined-4)))
  (list (functionp fn) w e))
(cdr (multiple-value-list
       (compile nil '(lambda () (macrolet ((m () (signal 'style-warning) 1)) (m))))))
(cdr (multiple-value-list
       (handler-bind ((error (lambda (c) (continue c))))
         (compile nil '(lambda () (macrolet ((m () (cerror "Continue" "error") 1)) (m)))))))
""") == ["(1 T T)", "(T T T)", "(T NIL)", "(T T)"]
    for diagnostic, expected in [
        ("(warn 'style-warning)", "(T T NIL)"),
        ('(warn "plain")', "(T T T)"),
        ("(handler-bind ((warning #'muffle-warning)) (warn 'style-warning))", "(T NIL NIL)"),
    ]:
        (work / "diagnostic.lisp").write_text(f"(eval-when (:compile-toplevel) {diagnostic})")
        assert run("""
(multiple-value-bind (file w e)
    (handler-bind ((warning #'muffle-warning)) (compile-file "diagnostic.lisp"))
  (list (pathnamep file) w e))
""") == [expected], diagnostic

    # A malformed defining macro must not evaluate its operands as a
    # function call. Ordinary calls still signal wrong arity at run time.
    assert run("""
(defun malformed-class (form)
  (handler-case (progn (funcall (compile nil form)) :unexpected)
    (program-error () :bad-definition)))
(malformed-class '(lambda () (defclass %invalid-a () (x x))))
(malformed-class '(lambda () (defclass %invalid-b () ((x :initform 0 :initform 1)))))
(malformed-class '(lambda () (defclass %invalid-c () () (:default-initargs :x 1 :x 2))))
(let ((f (compile nil '(lambda () (car nil nil)))))
  (handler-case (funcall f) (program-error () :bad-arity)))
(list (find-class '%invalid-a nil) (find-class '%invalid-b nil) (find-class '%invalid-c nil))
""", warnings=["WARNING: CAR is called with 2 arguments, but it takes exactly 1 argument."]) == ["MALFORMED-CLASS", ":BAD-DEFINITION", ":BAD-DEFINITION", ":BAD-DEFINITION",
         ":BAD-ARITY", "(NIL NIL NIL)"]

    # LOOP chooses the bound check at macroexpansion, including the
    # counted-loop fast path. A FASL retains the compiling policy.
    (work / "indices.lisp").write_text("""
(defun range-end (n)
  (loop for i below n do (progn) finally (return i)))
""")
    assert run("""
egcl-ext:*loop-final-index*
(let ((egcl-ext:*loop-final-index* :last))
  (compile-file "indices.lisp" :verbose nil :print nil) :done)
(load "indices.fasl")
(list (range-end 5) (range-end 0)
      (loop for i below 5 do (progn) finally (return i)))
(let ((egcl-ext:*loop-final-index* :last))
  (funcall (compile nil '(lambda () (loop for i from 10 downto 0 by 3 finally (return i))))))
(let ((egcl-ext:*loop-final-index* :last))
  (eval '(let ((calls 0) last)
           (list (loop for i from (incf calls) to (progn (incf calls) 9)
                       by (progn (incf calls) 3) do (setq last (lambda () i))
                       finally (return i))
                 (funcall last) calls))))
(defun last-index (form) (let ((egcl-ext:*loop-final-index* :last)) (eval form)))
(last-index '(loop for i from 10 above 0 finally (return i)))
(last-index '(loop for i from 1/2 below 2 by 1/2 finally (return i)))
(last-index '(loop for i from 8 below 5 finally (return i)))
(last-index '(loop for i below 4 and j from 3 downto 2 finally (return (list i j))))
(last-index '(loop for i below 9 when (= i 4) do (loop-finish) finally (return i)))
(handler-case (let ((egcl-ext:*loop-final-index* :other))
                (macroexpand '(loop for i below 2 finally (return i))))
  (type-error () :bad))
""") == [":EXHAUSTED", ":DONE", "T", "(4 0 5)", "1", "(7 7 3)", "LAST-INDEX",
         "1", "3/2", "8", "(1 2)", "4", ":BAD"]

    # Check the interactive and FASL paths, including zero values,
    # a dynamically redirected report, and an allocation across a GC.
    report = r"(\d+) us elapsed, (\d+) us CPU, (\d+) us GC, (\d+) bytes allocated"
    # Grow past several buffer boundaries and end on an escaped quote.
    rows = run(r"""
(defun read-long-string (n)
  (let* ((prefix (make-string n :initial-element #\λ))
         (source (concatenate 'string "\"" prefix "\\\"\"!")))
    (multiple-value-bind (s end) (read-from-string source)
      (and (string= prefix s :end2 n) (eql (char s n) #\")
           (eql (char source end) #\!)))))
(read-long-string 16)
(read-long-string 4097)
(handler-case (read-from-string "\"abc\\") (end-of-file () :eof))
""")
    assert rows[1:] == ["T", "T", ":EOF"], rows
    rows = run("""
(defun peel (x y) (cdr (car (cons (cons x y) nil))))
(defun peel-many (n) (let ((s 0)) (dotimes (i n s) (incf s (peel 0 i)))))
(time (peel-many 10000))
(defun share (x) (let ((p (cons x nil))) (cons p p)))
(let ((p (share 1))) (egcl-ext:gc :full t) (setf (car (car p)) 42) (car (cdr p)))
(defun capture (x) (let ((p (car (cons (cons x nil) nil)))) (lambda () p)))
(let ((f (capture 1))) (setf (car (funcall f)) 42) (egcl-ext:gc :full t) (car (funcall f)))
""")
    assert re.fullmatch(report, rows[2]).group(4) == "0", rows
    assert rows[3:] == ["49995000", "SHARE", "42", "CAPTURE", "42"], rows
    rows = run("(cl:time (+ 2 3))\n(time (values))\n(time (values 11 22 33))\n")
    assert len(rows) == 7 and rows[1] == "5" and rows[4:] == ["11", "22", "33"], rows
    assert all(re.fullmatch(report, rows[i]) for i in [0, 2, 3]), rows
    (work / "timed.lisp").write_text("""
(defun timed-list (x)
  (time (progn (egcl-ext:gc :full t) (list x x x))))
(defun timed-once ()
  (let ((n 0))
    (let ((text (with-output-to-string (*trace-output*) (time (incf n)))))
      (list n (not (null (search "bytes allocated" text)))))))
""")
    run('(compile-file "timed.lisp")')
    rows = run('(load "timed.fasl")\n(timed-list 3)\n(timed-once)\n')
    assert rows[0] == "T" and rows[2:] == ["(3 3 3)", "(1 T)"], rows
    match = re.fullmatch(report, rows[1])
    assert match and int(match[3]) > 0 and int(match[4]) >= 48, rows

    shutil.copyfile(here / "port-extensions.lisp", work / "port-extensions.lisp")
    assert run('(load "port-extensions.lisp")\n') == ["T"]

    # named-readtables jumps back to a keyword tag in a PROG.
    assert run("""(let ((x 7))
  (list (prog ((x 1) (y x))
          (declare (type fixnum x))
          :again (incf x) (when (< x 3) (go :again)) (return (list x y)))
        (prog* ((x 1) (y x)) (return y))
        (prog () :end)))
""") == ["((3 7) 1 NIL)"]

    # CCASE must correct the place without repeating its argument side effects.
    assert run("""(let ((n 0) (pair (list :bad)))
  (list (handler-bind ((type-error (lambda (c) (store-value nil c))))
          (multiple-value-list
           (ccase (car (progn (incf n) pair))
             ((nil) (values 1 2))
             ((:keep-last t) 3))))
        n (car pair)))
""") == ["((1 2) 1 NIL)"]
    assert run("(let ((x t)) (ccase x ((nil) 1) (t 2)))\n") == ["2"]

    # Old EVAL-WHEN names still occur in with-user-abort. The reader
    # needs the helper before it reads the following #. expression.
    (work / "situations.lisp").write_text("""
(eval-when (compile load eval)
  (defun legacy-parent () 'egcl-ext:interrupt-condition))
(define-condition legacy-abort (#.(legacy-parent)) ())
(eval-when (load)
  (defun legacy-result ()
    (list (eval-when (eval) 42) (eval-when (compile) 1)
          (handler-case (signal 'legacy-abort)
            (egcl-ext:interrupt-condition () t)))))
""")
    run('(compile-file "situations.lisp")')
    assert run('(load "situations.fasl")\n(legacy-result)\n') == ["T", "(42 NIL T)"]
    assert run('(eval-when (eval) 17)\n') == ["17"]

    assert run("""(format nil "~2f ~2f ~0,0f" 1.1 1.9 0.01)
(format nil "~4F ~10F" 123.456d0 1d10)
(format nil "~5e ~,15,,0e ~,2,,0e" 1.0 3.3261985051274734d201 9.99)
""") == ['"1.0 2.0 0."', '"123.0 10000000000.0"', '"1.e+0 0.332619850512747d+202 0.10e+2"']

    # #nA loses specialized element types and dimensions past a zero axis.
    assert run("""(loop for a in (list (make-array '(2 2) :element-type 'bit)
                     (make-array '(0 3)) (make-array '(2 0)))
  collect (handler-case (array-dimensions (read-from-string (write-to-string a :readably t)))
            (print-not-readable (c) (eq a (print-not-readable-object c)))))
(loop for words in '("#(1)" "#56(1 55)" "#56(-1 1)" "#56(0)" "#56(1)")
  collect (handler-case (random-state-p (read-from-string
                          (format nil "#S(RANDOM-STATE :WORDS ~A)" words)))
            (error () :rejected)))
""") == ["(T T (2 0))", "(:REJECTED :REJECTED :REJECTED :REJECTED T)"]

    # EGCL specializes NIL vectors, including empty string stream results.
    assert run("""(let ((s (make-string-output-stream :element-type nil)))
  (list (stream-element-type s) (array-element-type (get-output-stream-string s))
        (handler-case (write-char #\\a s) (type-error () :rejected))
        (handler-case (write-string "abc" s) (type-error () :rejected))))
""") == ["(NIL NIL :REJECTED :REJECTED)"]

    (work / "docs.lisp").write_text("""
(defvar *doc-var* 1 "var")
(defparameter *doc-param* 2 "param")
(defconstant +doc-constant+ 3 "constant")
(defun doc-file-function () "file" 42)
(defmacro doc-file-macro (x &rest args) "macro" (declare (ignore args)) x)
""")
    assert run("""(progn (compile-file "docs.lisp" :verbose nil)
                          (documentation '*doc-var* 'variable))
(documentation 'doc-file-function 'function)
(load "docs.fasl")
(mapcar (lambda (s) (documentation s 'variable)) '(*doc-var* *doc-param* +doc-constant+))
(list (documentation 'doc-file-function 'function) (documentation #'doc-file-function t)
      (documentation 'doc-file-macro 'function) (doc-file-macro 42))
""") == ["NIL", "NIL", "T", '("var" "param" "constant")', '("file" "file" "macro" 42)']

    (work / "methods.lisp").write_text("""
(defclass file-method (standard-method) ((tag :reader file-tag :initform 7)))
(defgeneric file-gf (x) (:method-class file-method) (:method ((x t)) :base))
(defmethod file-gf ((x integer)) (1+ x))
""")
    run('(compile-file "methods.lisp" :verbose nil)')
    assert run("""(load "methods.fasl")
(loop for m in (egcl-mop:generic-function-methods #'file-gf)
  always (and (eq (class-of m) (egcl-mop:generic-function-method-class #'file-gf))
              (eq (class-name (class-of m)) 'file-method) (= (file-tag m) 7)))
(let ((m (find-method #'file-gf nil (list (find-class 'integer)))))
  (list (egcl-mop:method-lambda-list m) (funcall (egcl-mop:method-function m) '(41) nil)))
(handler-case (eval '(defgeneric bad-method-gf (x) (:method-class integer)))
  (error () (fboundp 'bad-method-gf)))
""") == ["T", "T", "((X) 42)", "NIL"]

    # ASDF embeds live class objects in generated DEFSYSTEM forms.
    assert run("""(let* ((class (find-class 'standard-object))
                     (items (list class)))
                (list (eq class (eval class))
                      (eq class (eval (list 'quote class)))
                      (eq class (eval (list 'when t (list 'quote class))))
                      (eq items (eval (list 'when t (list 'quote items))))))
""") == ["(T T T T)"]

    shutil.copyfile(here / "function-cells.lisp", work / "function-cells.lisp")
    run('(compile-file "function-cells.lisp")')
    assert run('(load "function-cells.fasl")\n') == ["T"]

    shutil.copyfile(here / "crypto.lisp", work / "crypto.lisp")
    assert run('(load "crypto.lisp")\n') == ["T"]
    shutil.copyfile(here / "funcallable.lisp", work / "funcallable.lisp")
    assert run('(load "funcallable.lisp")\n') == ["T"]

    shutil.copyfile(here / "gc-ports.lisp", work / "gc-ports.lisp")
    assert run('(load "gc-ports.lisp")\n') == ["T"]

    # Compare the native chipz adapter with independently compressed data.
    def vector(data):
        return "#(" + " ".join(map(str, data)) + ")"

    def compressed(data, bits, level=6):
        encoder = zlib.compressobj(level, wbits=bits)
        return encoder.compress(data) + encoder.flush()

    payload = b"EGCL" * 4096
    raw = compressed(payload, -15)
    wrapped = compressed(payload, 15)
    member = compressed(payload, 31)
    stored = compressed(b"abc", -15, 0)
    # Dynamic codes longer than the decoder's 10-bit table: rare bytes in
    # a skewed sample. Then a run copied with a 1-byte period.
    def skewed(count, seed=7):
        for _ in range(count):
            seed = (seed * 1103515245 + 12345) % 2**31
            yield (seed >> 8) % 4096 * (seed >> 20) % 4096 // 64 % 256 if seed % 7 == 0 else seed % 3
    sample = bytes(skewed(12000)) + b"x" * 3000
    rare = compressed(sample, -15, 9)
    checksum = sum((i + 1) * x for i, x in enumerate(sample)) % 1000000007
    forms = f"""
(egcl-ext:octets-to-string (egcl-ext:inflate {vector(stored)}))
(defparameter *expected* (egcl-ext:inflate {vector(raw)} :deflate))
(list (length *expected*) (aref *expected* 0) (aref *expected* 16383))
(equalp *expected* (egcl-ext:inflate {vector(wrapped)} :zlib))
(length (egcl-ext:inflate {vector(member + member)} :gzip))
(length (egcl-ext:inflate '(3 0)))
(let ((v (egcl-ext:inflate {vector(rare)} :deflate)))
  (list (length v) (mod (loop for x across v for i from 1 sum (* i x)) 1000000007)))
(defun bad-stream (bytes kind)
  (handler-case (egcl-ext:inflate bytes kind) (stream-error () :invalid)))
(bad-stream #(7) :deflate)
(bad-stream {vector(wrapped[:-1] + bytes([wrapped[-1] ^ 1]))} :zlib)
(bad-stream {vector(member[:-1])} :gzip)
(handler-case (egcl-ext:inflate #(0) :bad) (type-error () :bad-format))
"""
    assert run(forms) == ['"abc"', '*EXPECTED*', '(16384 69 76)', 'T', '32768', '0',
                          f"({len(sample)} {checksum})",
                          'BAD-STREAM', ':INVALID', ':INVALID', ':INVALID', ':BAD-FORMAT']

    assert run(r"""(list (char-code #\Null) (char-code #\nul) (char-code #\Linefeed))
""") == ["(0 0 10)"]

    # Nested definitions execute at load time and respect the surrounding guard.
    (work / "guarded.lisp").write_text("""
(unless (boundp '+guarded+)
  (defconstant +guarded+ (coerce '(42) '(vector (unsigned-byte 16)))))
(when (boundp 'never-bound) (defconstant +absent+ (error "unreachable")))
""")
    run('(compile-file "guarded.lisp")')
    assert run("""(load "guarded.fasl")
(defparameter *saved-guarded* +guarded+)
(load "guarded.fasl")
(list (eq *saved-guarded* +guarded+) (aref +guarded+ 0) (boundp '+absent+) (constantp '+guarded+))
(coerce '(1 4294967295) '(vector (unsigned-byte 32)))
""") == ["T", "*SAVED-GUARDED*", "T", "(T 42 NIL T)", "#(1 4294967295)"]

    (work / "early-layout.lisp").write_text("""
(eval-when (:compile-toplevel :load-toplevel :execute)
  (defstruct early-layout value))
""")
    run('(compile-file "early-layout.lisp")')
    assert run("""(load "early-layout.fasl")
(let ((item (make-early-layout :value 17)))
  (list (typep item 'early-layout) (early-layout-value item)))
""") == ["T", "(T 17)"]

    # Preserve the private positional slot in both a lifted closure and
    # a rest entry at the boundary between register and stack arguments.
    (work / "forward.lisp").write_text("""
(defun make-relay (fn) (lambda (&rest xs) (apply fn xs)))
(defun relay-sixth (fn a b c d &rest xs) (list a b c d (apply fn xs)))
""")
    run('(compile-file "forward.lisp")')
    assert run("""(load "forward.fasl")
(funcall (make-relay #'list) nil)
(relay-sixth #'list 1 2 3 4)
(relay-sixth #'list 1 2 3 4 5)
(relay-sixth #'list 1 2 3 4 5 6 7)
""") == ["T", "(NIL)", "(1 2 3 4 NIL)", "(1 2 3 4 (5))", "(1 2 3 4 (5 6 7))"]

    # The FASL resolver must see the loading session's current helpers.
    (work / "designator.lisp").write_text("(defun resolve-late (fn arg) (funcall fn arg))")
    run('(compile-file "designator.lisp")')
    assert run("""(load "designator.fasl")
(defun late (x) (+ x 1))
(resolve-late 'late 3)
(resolve-late 'late 3)
(defparameter *h* (egcl.xc::session-helpers (egcl.xc::resident-session)))
(progn (setf (gethash 'late *h*) (lambda (x) (values x :new))) nil)
(multiple-value-list (resolve-late 'late 3))
(remhash 'late *h*)
(resolve-late 'late 3)
(fmakunbound 'late)
(handler-case (resolve-late 'late 3) (undefined-function (e) (cell-error-name e)))
(defun late (x) (+ x 2))
(resolve-late 'late 3)
""") == ["T", "LATE", "4", "4", "*H*", "NIL", "(3 :NEW)", "T", "4",
         "LATE", "LATE", "LATE", "5"]

    # Force the session helper table across page boundaries. Look up
    # uninterned symbols through a FASL caller, then replace a present
    # NIL value. Replacement must invalidate even a cached NIL override.
    assert run("""(load "designator.fasl")
(defparameter *h* (egcl.xc::session-helpers (egcl.xc::resident-session)))
(defparameter *keys* (make-array 3000))
(dotimes (i (length *keys*) t)
  (let ((sym (gensym)))
    (setf (aref *keys* i) sym (gethash sym *h*) (if (oddp i) #'1+ #'1-))))
(dotimes (i (length *keys*) :pass)
  (assert (= (resolve-late (aref *keys* i) 10) (if (oddp i) 11 9))))
(defun placeholder (x) (+ x 5))
(progn (setf (gethash 'placeholder *h*) nil) (resolve-late 'placeholder 8))
(progn (setf (gethash 'placeholder *h*) #'1-) (resolve-late 'placeholder 8))
(progn (remhash 'placeholder *h*) (resolve-late 'placeholder 8))
""") == ["T", "*H*", "*KEYS*", "T", ":PASS", "PLACEHOLDER", "13", "7", "13"]

    # A restored session must remember the embedded compiler's DEFVARs.
    # An ordinary lexical binding would be invisible in the reader function.
    assert run("""(defun read-ties () egcl.xc::*prefer-ties*)
(let ((egcl.xc::*prefer-ties* :probe)) (read-ties))
""") == ["READ-TIES", ":PROBE"]

    proclaimed = run("""(proclaim '(inline bool->int int->bool))
(funcall #'cl:proclaim (list 'special 'runtime-value))
(defun read-runtime-value () runtime-value)
(let ((runtime-value 37)) (read-runtime-value))
""")
    assert proclaimed == ["NIL", "NIL", "READ-RUNTIME-VALUE", "37"], proclaimed

    callback = run("""(defun locate (fn v i)
  (declare (type (function (vector fixnum) (or null fixnum)) fn))
  (funcall fn v i))
(list (locate (lambda (v i) (position i v)) #(4 5) 5)
      (locate (lambda (v i) (position i v)) #(4 5) 6))
""")
    assert callback == ["LOCATE", "(1 NIL)"], callback

    # Tail calls bind in parallel, can change arity and preserve values.
    # Escaping functions, special bindings and non-tail uses keep closures.
    local = run("""
(defun swap (n a b)
  (labels ((turn (i x y) (if (zerop i) (values x y) (turn (1- i) y x))))
    (turn n a b)))
(multiple-value-list (swap 100001 42 9))
(defun mutual (n)
  (labels ((left (i) (if (zerop i) :left (right (1- i) i)))
           (right (i last) (if (zerop i) (values :right last) (left (1- i)))))
    (left n)))
(multiple-value-list (mutual 100001))
(mutual 100000)
(defun order-check (n)
  (let ((j 0))
    (labels ((again (i x y)
               (if (zerop i) (list x y j)
                   (again (1- i) (setq j (1+ j)) (setq j (1+ j))))))
      (again n 0 0))))
(order-check 5)
(defun escapes (k) (labels ((inner (a) (if (zerop a) k (inner (1- a))))) #'inner))
(funcall (escapes 101) 3)
(defun explicit (x) (labels ((f (n) (return-from f (1+ n)))) (f x)))
(explicit 42)
(defun non-tail (n) (labels ((tr (i) (if (zerop i) 0 (+ 1 (tr (1- i)))))) (tr n)))
(non-tail 10)
(defun special-check (x) (labels ((f (y) (declare (special y)) (if (zerop y) y (f (1- y))))) (f x)))
(special-check 10)
""")
    assert local == [
        "SWAP", "(9 42)", "MUTUAL", "(:RIGHT 1)", ":LEFT", "ORDER-CHECK", "(9 10 10)",
        "ESCAPES", "101", "EXPLICIT", "43", "NON-TAIL", "10", "SPECIAL-CHECK", "0",
    ], local

    # Unit steps share checked binary arithmetic. ZEROP in branch
    # position evaluates the operand once, including on the slow path.
    steps = run("""(defun step-down (x) (1- x))
(defun step-up (x) (1+ x))
(step-up 4611686018427387903)
(step-down -4611686018427387904)
(step-up 2.5d0)
(step-down 1/2)
(let ((x 40)) (list (1+ (incf x)) x))
;; Binding a COMMON-LISP function locally violates its package lock.
(handler-case (flet ((1- (x) (+ x 4))) (1- 38)) (package-error () :locked))
(handler-case (step-down :bad) (type-error () :expected))
(defun zero-status (x) (if (zerop x) :yes :no))
(list (zero-status 0) (zero-status -0d0) (zero-status 1/2) (zero-status 4611686018427387904))
(let ((x -1d0)) (list (if (zerop (incf x)) :yes :no) x))
(handler-case (zero-status :bad) (type-error () :expected))
(defun bounded-walk (n)
  (labels ((walk (i acc)
             (declare (type (integer 0 100000) i) (type fixnum acc))
             (if (zerop i) acc (walk (1- i) (+ acc i)))))
    (walk n 0)))
(bounded-walk 100000)
(handler-case (bounded-walk 100001) (type-error (c) (type-error-datum c)))
""")
    assert steps == [
        "STEP-DOWN", "STEP-UP", "4611686018427387904", "-4611686018427387905",
        "3.5d0", "-1/2", "(42 41)", ":LOCKED", ":EXPECTED", "ZERO-STATUS",
        "(:YES :YES :NO :NO)", "(:YES 0.0d0)", ":EXPECTED", "BOUNDED-WALK", "5000050000", "100001",
    ], steps

    intervals = run("""(defun unchecked (n)
  (declare (optimize (safety 0)) (type (integer 0 100) n)) n)
(unchecked 101)
(handler-case (let* ((n 101) (y (error "too late")))
                (declare (type (integer 0 100) n)) y)
  (type-error () :early))
(handler-case (dotimes (i 3 i) (declare (type (integer 0 2) i))) (type-error () :final))
(handler-case (let ((n 101))
                (funcall (lambda () (locally (declare (type (integer 0 100) n)) n))))
  (type-error () :captured))
(let ((n 2))
  (declare (type (integer (0) (11)) n))
  (list (handler-case (setq n 0) (type-error () n))
        (handler-case (funcall (lambda () (setq n 11))) (type-error () n))
        (let ((n :ok)) (setq n :shadow))))
(handler-case (let ((x 1d0)) (declare (fixnum x)) x) (type-error () :fixnum))
""", warnings=["STYLE-WARNING: The variable N is defined but never used.",
              "STYLE-WARNING: The variable N is assigned but never read."])
    assert intervals == ["UNCHECKED", "101", ":EARLY", ":FINAL",
                         ":CAPTURED", "(2 2 :SHADOW)", ":FIXNUM"], intervals

    # More checked writes than available homes. Check the final
    # result and the datum at the first failing store.
    writes = "(setq n (1+ n)) " * 1100
    pressure = run(f"""(defun pressure (n)
  (declare (type (integer 0 1100) n))
  {writes} n)
(pressure 0)
(handler-case (pressure 1) (type-error (c) (type-error-datum c)))
""")
    assert pressure == ["PRESSURE", "1100", "1101"], pressure

    # Restore generated reader metadata from the FASL in a fresh image.
    reader = work / "reader.lisp"
    reader.write_text("""(defclass parent-reader () ((field :initarg :field :accessor my-field) (common :initform 7 :allocation :class :reader my-common)))
(defclass child-reader (parent-reader) ((extra :initform 99)))
(defclass next-reader (child-reader) ((another :initform 77)))""")
    run('(compile-file "reader.lisp")')
    reader.unlink()
    fields = run("""(load "reader.fasl")
(defparameter *p* (make-instance 'parent-reader :field 3))
(defparameter *c* (make-instance 'child-reader :field 4))
(dotimes (i 40) (my-field *p*) (my-field *c*) (my-common *p*))
(loop for v across (aref (nth-value 1 (egcl.xc::loaded-core #'my-field)) 3) when (and (simple-vector-p v) (= (length v) 16)) return (list (svref (svref v 11) 2) (svref (svref v 12) 2)))
(list (my-field *p*) (my-field *c*) (my-common *c*))
(setf (my-field *p*) 11)
(my-field *p*)
(defparameter *third* (make-instance 'next-reader :field 5))
(dotimes (i 40) (my-field *third*) (my-common *third*))
(list (my-field *third*) (my-common *third*))
(loop for v across (aref (nth-value 1 (egcl.xc::loaded-core #'my-field)) 3) when (and (simple-vector-p v) (= (length v) 16)) return (svref (svref v 15) 28))
(loop for v across (aref (nth-value 1 (egcl.xc::loaded-core #'my-common)) 3) when (and (simple-vector-p v) (= (length v) 16)) return (svref v 15))
(slot-makunbound *p* 'field)
(handler-case (my-field *p*) (error () :unbound))
(defmethod my-field ((x parent-reader)) :changed)
(my-field *p*)
""")
    assert fields[4:8] == ["(1 3)", "(3 4 7)", "11", "11"], fields
    assert fields[10:13] == ["(5 7)", "2", "NIL"], fields
    assert fields[-3] == ":UNBOUND" and fields[-1] == ":CHANGED", fields

    bounds = work / "bounds.lisp"
    bounds.write_text("(defun octet (x) (declare (type (unsigned-byte 8) x)) x)")
    run('(compile-file "bounds.lisp")')
    bounds.unlink()
    loaded = cli("--load", "bounds.fasl", "--eval", "(octet 42)")
    assert (loaded.returncode, loaded.stdout, loaded.stderr) == (0, "42\n", ""), loaded
    assert run("""(load "bounds.fasl")
(octet 255)
(handler-case (octet 256) (type-error (c) (type-error-expected-type c)))
""") == ["T", "255", "(UNSIGNED-BYTE 8)"]

    assert run("""
(defmethod vector-kind ((x t)) :other)
(defmethod vector-kind ((x vector)) :vector)
(defmethod vector-kind ((x string)) :string)
(list (vector-kind (make-array 3 :element-type '(unsigned-byte 8)))
      (vector-kind (make-array 2 :element-type 'double-float))
      (vector-kind #*01) (vector-kind "abc") (vector-kind 5))
""")[-1] == "(:VECTOR :VECTOR :VECTOR :STRING :OTHER)"

    # A library extending REINITIALIZE-INSTANCE must not displace the
    # standard primary used by ASDF through a quoted function designator.
    reinit = run("""(defclass record-a () ((x :initarg :x :accessor record-x)))
(defclass record-b () ((x :initarg :x :accessor record-x)))
(defmethod reinitialize-instance ((r record-a) &rest args &key extra &allow-other-keys) (call-next-method) (when extra (incf (record-x r) extra)) r)
(record-x (reinitialize-instance (make-instance 'record-a :x 1) :x 40 :extra 2))
(record-x (apply 'reinitialize-instance (make-instance 'record-b :x 1) '(:x 7)))
(handler-case (reinitialize-instance (make-instance 'record-b) :extra 1) (error () :unknown))
(asdf:load-asd (truename "egcl-asdf-probe.asd"))
""")
    assert reinit[3:6] == ["42", "7", ":UNKNOWN"], reinit

    assert run("""
(let ((n 0)) (list (setf (ldb (byte 4 4) n) 19) n))
(let ((v (vector 0)) (i -1) (count 0))
  (list (setf (ldb (progn (incf count) (byte 4 4)) (aref v (incf i)))
              (progn (setf (aref v 0) 7) 3))
        (aref v 0) i count))
(let ((n 0)) (incf (ldb (byte 4 80) n) 2) (ldb (byte 4 80) n))
""") == ["(19 48)", "(3 55 0 1)", "2"]

    # Compile-file snapshots must isolate parent, siblings and nested
    # writers across replacement, deletion, free-list reuse and growth.
    snapshot = run("""
(let ((a (make-hash-table :size 512)))
  (dotimes (i 512) (setf (gethash i a) i))
  (remhash 500 a)
  (let* ((b (egcl.xc::fasl-table a))
         (c (egcl.xc::fasl-table b))
         (d (egcl.xc::fasl-table a)))
    (setf (gethash 300 a) :parent)
    (remhash 300 b)
    (setf (gethash 512 b) :new)
    (clrhash d)
    (setf (gethash 1 d) :fresh)
    (setf (gethash 500 c) :nested)
    (let ((e (egcl.xc::fasl-table c)))
      (setf (gethash 513 c) :grew)
      (list (gethash 300 a) (gethash 300 b) (gethash 300 c) (gethash 300 d)
            (gethash 500 a) (gethash 500 b) (gethash 500 e)
            (gethash 512 a) (gethash 512 b) (gethash 512 c)
            (gethash 513 c) (gethash 513 e)
            (gethash 1 c) (gethash 1 d)
            (hash-table-count a) (hash-table-count b) (hash-table-count c)
            (hash-table-count d) (hash-table-count e)))))
(let ((a (make-hash-table :size 512)))
  (dotimes (i 512) (setf (gethash i a) i))
  (let ((b (egcl.xc::fasl-table a)))
    (setf (gethash 300 b) :first)
    (let ((c (egcl.xc::fasl-table b)))
      (setf (gethash 1 b) :second (gethash 300 b) :third)
      (setf (gethash 1 c) :child)
      (remhash 300 c)
      (list (gethash 300 a) (gethash 300 b) (gethash 300 c)
            (gethash 1 a) (gethash 1 b) (gethash 1 c)))))
""")
    assert snapshot == ["(:PARENT NIL 300 NIL NIL NIL :NESTED NIL :NEW NIL "
                        ":GREW NIL 1 :FRESH 511 511 513 1 512)",
                        "(300 :THIRD NIL 1 :SECOND :CHILD)"], snapshot

    # Direct jumps preserve the surrounding packet. A closure, cleanup
    # or special binding still requires a live target and unwinding.
    exits = run("""
(let ((n 0)) (block out (tagbody again (incf n) (if (< n 8) (go again)) (return-from out n))))
(multiple-value-list (block b (return-from b (values 1 2 3 4 5))))
(multiple-value-list (block b (return-from b (values))))
(block b (list (block b (return-from b 2)) (block b 3)))
(let ((n 0)) (tagbody (unwind-protect (go done) (incf n)) (incf n) done) n)
(let ((n 0)) (list (block b (unwind-protect (return-from b 8) (incf n))) n))
(block b (funcall (lambda () (return-from b 17))) 0)
(let ((x 1)) (tagbody (funcall (lambda () (go end))) (setq x 2) end) x)
(let ((*tmp* 1)) (declare (special *tmp*)) (block b (let ((*tmp* 2)) (declare (special *tmp*)) (return-from b *tmp*))) *tmp*)
(multiple-value-list (multiple-value-prog1 (values 2 3) (block b (return-from b 1))))
(multiple-value-list (block b (multiple-value-prog1 1 (return-from b (values 4 5)))))
""")
    assert exits == ["8", "(1 2 3 4 5)", "NIL", "(2 3)", "1", "(8 1)", "17", "1",
                     "1", "(2 3)", "(4 5)"], exits

    known = run("""
(let ((x 1)) (multiple-value-bind (a b c) (values x (incf x)) (list a b c x)))
(let ((x 0)) (multiple-value-bind (a) (values (incf x) (incf x)) (list a x)))
(let ((x 0)) (multiple-value-bind () (values (incf x)) x))
(multiple-value-bind (a b) (values) (list a b))
(multiple-value-bind (a b c d e) (values 1 2 3 4 5) (list e d c b a))
(multiple-value-list (multiple-value-prog1 (values 8 9) (tagbody end)))
""")
    assert known == ["(1 2 NIL 2)", "(1 2)", "1", "(NIL NIL)", "(5 4 3 2 1)", "(8 9)"], known

    # An indirect call can return a short prefix or a tail while an
    # outer packet remains live. Padding must not read stale tail data.
    bound = run("""
(defun bind-indirect (fn)
  (multiple-value-bind (a b c d e) (funcall fn)
    (list a b c d e)))
(bind-indirect (lambda () (values 1 2 3 4 5 6)))
(bind-indirect (lambda () (values :a :b)))
(bind-indirect (lambda () (values)))
(multiple-value-list
  (multiple-value-prog1 (values 1 2 3 4 5)
    (bind-indirect (lambda () (values :a :b :c :d :e)))))
""")
    assert bound == ["BIND-INDIRECT", "(1 2 3 4 5)", "(:A :B NIL NIL NIL)",
                     "(NIL NIL NIL NIL NIL)", "(1 2 3 4 5)"], bound

    # A shared return can have both a direct edge and a saved edge.
    forwarded = run("""
(defun emit-many () (values 1 2 3 4 5))
(defun route-values (n fn)
  (when (eq n 1) (return-from route-values (emit-many)))
  (when (eq n 2) (return-from route-values (values)))
  (if (eq n 3) (values :one :two) (funcall fn)))
(multiple-value-list (route-values 1 nil))
(multiple-value-list (route-values 2 nil))
(multiple-value-list (route-values 3 nil))
(multiple-value-list (route-values 4 (lambda () (values 6 7 8 9))))
(defun emit-many () (values :changed))
(multiple-value-list (route-values 1 nil))
""")
    assert forwarded == ["EMIT-MANY", "ROUTE-VALUES", "(1 2 3 4 5)", "NIL",
                         "(:ONE :TWO)", "(6 7 8 9)", "EMIT-MANY", "(:CHANGED)"], forwarded

    assert run("""
(defun dot (a b)
  (declare (type (simple-array double-float (*)) a b)
           (optimize (speed 3) (safety 0)))
  (let ((sum 0d0))
    (declare (type double-float sum))
    (dotimes (i (length a) sum)
      (incf sum (* (aref a i) (aref b i))))))
(let ((v (make-array 513 :element-type 'double-float :initial-element 1.5d0)))
  (setf (aref v 1) -2.5d0)
  (list (typep v '(simple-array double-float (*))) (array-element-type v)
        (upgraded-array-element-type 'double-float) (dot v v)))
(let* ((type 'double-float)
       (v (make-array 3 :element-type type :initial-contents '(1d0 2d0 3d0)))
       (u (make-array 2 :element-type type :displaced-to v :displaced-index-offset 1)))
  (setf (aref u 0) 4d0)
  (list (aref v 1) (array-element-type u) (dot v v)))
""") == ["DOT", "(T DOUBLE-FLOAT DOUBLE-FLOAT 1158.25d0)", "(4.0d0 DOUBLE-FLOAT 26.0d0)"]

    # A DOTIMES without a result form returns the accumulator afterwards,
    # and AXPY scales one vector by a double argument. Both stay packed.
    # The boxed scalar loop allocates 16 bytes per element.
    assert run("""
(defun dot-after (a b)
  (declare (optimize speed) (type (simple-array double-float (*)) a b))
  (let ((s 0d0)) (declare (double-float s))
    (dotimes (i (length a)) (incf s (* (aref a i) (aref b i)))) s))
(defun axpy (alpha x y)
  (declare (optimize speed) (type (simple-array double-float (*)) x y) (double-float alpha))
  (dotimes (i (length x)) (setf (aref y i) (+ (* alpha (aref x i)) (aref y i)))) y)
(let ((x (make-array 4097 :element-type 'double-float :initial-element 1.5d0))
      (y (make-array 4097 :element-type 'double-float :initial-element 0.25d0))
      (start (egcl-prim:clock 5)))
  (list (dot-after x y) (aref (axpy 2d0 x y) 4096) (< (- (egcl-prim:clock 5) start) 4096)))
""") == ["DOT-AFTER", "AXPY", "(1536.375d0 3.25d0 T)"]

    assert run("""
(defstruct point (x 0d0 :type double-float) label (y 1d0 :type double-float))
(defstruct (color-point (:include point)) color (opacity 0.5d0 :type double-float))
(let* ((p (make-color-point :x 1.25d0 :label :old :color :blue)) (q (copy-point p)))
  (setf (point-x p) 2.5d0 (point-label p) :new)
  (list (point-x q) (point-x p) (point-label q) (point-label p)
        (point-y p) (color-point-color q) (color-point-opacity q)))
(handler-case (make-point :x 2) (type-error () :bad-init))
(let ((p (make-point :x -0d0)))
  (list (handler-case (setf (point-x p) 42) (type-error () :bad-write))
        (egcl-prim:double-high (point-x p))))
""") == ["POINT", "COLOR-POINT", "(1.25d0 2.5d0 :OLD :NEW 1.0d0 :BLUE 0.5d0)",
        ":BAD-INIT", "(:BAD-WRITE 2147483648)"]

    pairs = work / "point-fasl.lisp"
    pairs.write_text("""
(defstruct fp-pair (x 0d0 :type double-float) (y 0d0 :type double-float))
(defun pair-value (x) (fp-pair-y (copy-fp-pair (make-fp-pair :y x))))
""")
    run('(compile-file "point-fasl.lisp")')
    pairs.unlink()
    assert run("""
(load "point-fasl.fasl")
(pair-value -1.25d0)
(egcl-prim:double-low (pair-value (egcl-prim:words-double 123 #x7ff80000)))
""") == ["T", "-1.25d0", "123"]

    # Compiling a free reference must neither read the cell prematurely
    # nor turn a subsequent lexical binding into a special one.
    assert run("""
(defun read-later () later)
(handler-case (read-later) (unbound-variable (c) (cell-error-name c)))
(defun write-later (value) (setq later value))
(write-later 21)
(let ((later 7)) (list later (read-later)))
(let ((later 8)) (declare (special later)) (write-later 42) (read-later))
(read-later)
(defvar later 13)
(let ((later 10)) (read-later))
(makunbound 'later)
(handler-case (read-later) (unbound-variable () :missing))
""", warnings=["WARNING: undefined variable: LATER"] * 2) == [
        "READ-LATER", "LATER", "WRITE-LATER", "21", "(7 21)", "42", "21",
        "LATER", "10", "LATER", ":MISSING",
    ]
    # Read the live cell again after binding, collection and unwinding.
    assert run("""
(defparameter *counter* 42)
(defun read-counter () (list *counter* (boundp '*counter*) (symbol-value '*counter*)))
(let ((*counter* nil)) (read-counter))
(progv '(*counter*) '(19) (egcl-ext:gc :full t) (read-counter))
(progv '(*counter*) nil (list (boundp '*counter*) (handler-case (read-counter) (unbound-variable (c) (cell-error-name c)))))
(read-counter)
(list (symbol-value nil) (symbol-value t) (symbol-value :ready) (boundp :ready))
""") == ["*COUNTER*", "READ-COUNTER", "(NIL T NIL)", "(19 T 19)",
        "(NIL *COUNTER*)", "(42 T 42)", "(NIL T :READY T)"]
    # Share standard operator identities across bodies, but resolve
    # reader package changes and user definitions in source order.
    operators = work / "operators.lisp"
    operators.write_text("""
(defun standard-length (v) (length v))
(defun call-array-fn (op &rest args) (apply op args))
(defun indirect-array-test ()
  (let ((v (call-array-fn #'make-array 3 :fill-pointer 1 :initial-element 7)))
    (list (call-array-fn #'length v) (call-array-fn #'array-total-size v)
          (call-array-fn #'array-dimensions v) (call-array-fn #'fill-pointer v)
          (call-array-fn #'vectorp (call-array-fn #'vector 9)))))
(defpackage #:operator-test (:use #:cl) (:shadow #:length))
(in-package #:operator-test)
(defun length (v) (+ 10 (cl:length v)))
(defun custom-length (v) (length v))
""")
    run('(compile-file "operators.lisp")')
    operators.unlink()
    assert run("""
(load "operators.fasl")
(list (cl-user::standard-length #(1 2)) (operator-test::custom-length #(1 2)))
(cl-user::indirect-array-test)
""") == ["T", "(2 12)", "(1 3 (3) 1 T)"]

    # Resolve function objects again in a fresh process with no source.
    callbacks = work / "callbacks.lisp"
    callbacks.write_text("""
(defun invoke-two (fn a b) (funcall fn a b))
(defun transform-sequence (fn text) (map 'string fn text))
(defun call-primitives (s a b)
  (list (invoke-two #'- a b) (transform-sequence #'char-upcase s)))
""")
    run('(compile-file "callbacks.lisp")')
    callbacks.unlink()
    assert run("""
(load "callbacks.fasl")
(call-primitives "xYz" 9 5)
""") == ["T", '(4 "XYZ")']

    registers = work / "registers.lisp"
    registers.write_text("""
(eval-when (:compile-toplevel :load-toplevel :execute)
  (defstruct (regs (:type (vector (unsigned-byte 32)))
                   (:constructor start-regs ()) (:copier dup-regs))
    (a #x67452301) (b #xefcdab89))
  (deftype regs () '(simple-array (unsigned-byte 32) (2))))
(defstruct (octets (:type (vector (unsigned-byte 8))) (:constructor octets (a)))
  a (b 255 :read-only t))
(defun try-regs ()
  (let* ((x (start-regs)) (y (dup-regs x)) (z (copy-octets (octets 42))))
    (setf (regs-a y) 99)
    (list (regs-a x) (regs-a y) (regs-b y) (typep x 'regs)
          (array-element-type z) (octets-a z) (octets-b z) (fboundp 'regs-p))))
""")
    expected_regs = ["T", "(1732584193 99 4023233417 T (UNSIGNED-BYTE 8) 42 255 NIL)"]
    assert run('(load "registers.lisp")\n(try-regs)') == expected_regs
    run('(compile-file "registers.lisp")')
    registers.unlink()
    assert run('(load "registers.fasl")\n(try-regs)') == expected_regs

    literals = work / "bits.lisp"
    literals.write_text("""
(defun bit-literals ()
  (let ((v #(#1=#*101 #1# #*)))
    (list (eq (aref v 0) (aref v 1)) v #65*01)))
""")
    run('(compile-file "bits.lisp")')
    literals.unlink()
    assert run('(load "bits.fasl")\n(bit-literals)') == [
        "T", "(T #(#*101 #*101 #*) #*0" + "1" * 64 + ")",
    ]

    # Exercise both immediate Core operands and quoted metadata without
    # the source file or any objects from the compiling process.
    numbers = work / "complex.lisp"
    numbers.write_text("""
(defun complex-literals ()
  (list #c(1/2 -3) #C(2 0) '#(#C(3 4) #C(4611686018427387904 5))))
""")
    run('(compile-file "complex.lisp")')
    numbers.unlink()
    assert run("""
(load "complex.fasl")
(let ((z (complex-literals))) (values (first z) (second z) (svref (third z) 0) (svref (third z) 1)))
""") == ["T", "#C(1/2 -3)", "2", "#C(3 4)", "#C(4611686018427387904 5)"]

    # Each new block completes a scalar begun at the end of the last
    # one. Compare source load and FASL load in separate processes.
    block = 16384
    text = bytearray()
    expected = []
    for char in "é€🌲":
        for split in range(1, len(char.encode("utf-8"))):
            prefix = f'(defun scalar-{len(expected)} () "'.encode()
            pad = block - len(text) % block - split - len(prefix)
            text.extend(b";" + b"x" * (pad - 2) + b"\n" + prefix)
            assert (len(text) + split) % block == 0
            text.extend(char.encode("utf-8") + b'z")\n')
            expected.append(f'"{char}z"')
    source = work / "scalars.lisp"
    source.write_bytes(text)
    calls = "".join(f"(scalar-{i})\n" for i in range(len(expected)))
    assert run('(load "scalars.lisp")\n' + calls) == ["T", *expected]
    run('(compile-file "scalars.lisp")')
    source.unlink()
    assert run('(load "scalars.fasl")\n' + calls) == ["T", *expected]

    # Invalid bytes in a trailing comment still invalidate the entire
    # source before any of its top-level definitions are installed.
    bad = work / "invalid.lisp"
    start = b"(defun early-effect () 1)\n;"
    invalid = [b"\x80", b"\xc0\xaf", b"\xe0\x80\x80", b"\xed\xa0\x80",
               b"\xf0\x80\x80\x80", b"\xf4\x90\x80\x80", b"\xf5\x80\x80\x80",
               b"\xe2!", b"\xc2", b"\xe2\x82", b"\xf0\x9f\x8c"]
    for suffix in invalid:
        bad.write_bytes(start.ljust(block - 1, b"x") + suffix)
        assert run("""
(handler-case (load "invalid.lisp") (error () :invalid))
(fboundp 'early-effect)
(handler-case (compile-file "invalid.lisp") (error () :invalid))
""") == [":INVALID", "NIL", ":INVALID"], suffix
        assert not (work / "invalid.fasl").exists()

    forward = work / "forward.lisp"
    forward.write_text("(defun read-forward () *forward-value*)")
    run('(compile-file "forward.lisp")',
        warnings=["WARNING: undefined variable: *FORWARD-VALUE*"])
    forward.unlink()
    assert run("""
(load "forward.fasl")
(handler-case (read-forward) (unbound-variable (c) (cell-error-name c)))
(defvar *forward-value* 42)
(read-forward)
""") == ["T", "*FORWARD-VALUE*", "*FORWARD-VALUE*", "42"]

    # A nested DEFUN publishes only when reached. Keep its captured state
    # alive through collection and retain the old callable across redefinition.
    assert run("""
(unless (fboundp 'compile-file-pathname) (defun compile-file-pathname (pathname) (make-pathname :defaults pathname :type "o")))
(defun existing () 11)
(unless (fboundp 'existing) (defun existing () 12))
(existing)
(defmacro install-adder (name) `(defun ,name (&optional (n 1)) "documentation" (return-from ,name (incf total n))))
(defun install (total) (install-adder adder))
(install 40)
(defun invoke () (adder))
(progn (egcl-ext:gc) nil)
(invoke)
(defparameter *saved* #'adder)
(install 10)
(list (invoke) (funcall *saved*))
(fmakunbound 'adder)
(fboundp 'adder)
(install 20)
(invoke)
(let ((x 2)) (defun (setf writable) (v) (+ x v)))
(funcall #'(setf writable) 40)
""") == [
        "NIL", "EXISTING", "NIL", "11", "INSTALL-ADDER", "INSTALL", "ADDER",
        "INVOKE", "NIL", "41", "*SAVED*", "ADDER", "(11 42)", "ADDER",
        "NIL", "ADDER", "21", "(SETF WRITABLE)", "42",
    ]

    fallback = work / "fallback.lisp"
    fallback.write_text("(let ((base 40)) (unless (fboundp 'fallback) "
                        "(defun fallback (x) (+ base x))))")
    assert run("""(progn (compile-file "fallback.lisp") (fboundp 'fallback))""") == ["NIL"]
    fallback.unlink()
    assert run("""
(load "fallback.fasl")
(fallback 2)
(defun fallback (x) x)
(load "fallback.fasl")
(fallback 2)
""") == ["T", "42", "FALLBACK", "T", "2"]

    # Query the global environment even from code installed before a
    # definition. A writer has its own cell and local functions do not count.
    assert run("""
(defun fb-check (name) (fboundp name))
(mapcar #'fboundp '(car if defun when compile-file-pathname fb-test))
(defun fb-test () 1)
(defun (setf fb-test) (value) value)
(list (fb-check 'fb-test) (fb-check '(setf fb-test)))
(fmakunbound 'fb-test)
(list (fb-check 'fb-test) (fb-check '(setf fb-test)))
(fmakunbound '(setf fb-test))
(fb-check '(setf fb-test))
(defun fb-test () 2)
(fb-check 'fb-test)
(defmacro fb-m () 3)
(list (fb-check 'fb-m) (fb-check '(setf fb-m)))
(fmakunbound 'fb-m)
(fb-check 'fb-m)
(flet ((local-only () 4)) (fboundp 'local-only))
(handler-case (fboundp '(setf fb-test nil)) (type-error () :malformed))
""") == [
        "FB-CHECK", "(T T T T T NIL)", "FB-TEST", "(SETF FB-TEST)", "(T T)",
        "FB-TEST", "(NIL T)", "(SETF FB-TEST)", "NIL", "FB-TEST", "T",
        "FB-M", "(T NIL)", "FB-M", "NIL", "NIL", ":MALFORMED",
    ]

    # Evergreen leaves extrema NIL until the first value arrives.
    assert run("""
(loop for i in '(3 1 5) collect (list lo hi) into rows
      minimize i into lo maximize i into hi finally (return rows))
""") == ["((NIL NIL) (3 3) (1 3))"]

    # Each auxiliary initializer sees the previous binding of its name.
    assert run("""
((lambda (x &aux x) x) 42)
((lambda (x &aux (y (1+ x)) (x (1+ y)) (x (+ x y))) (list x y)) 1)
(defun aux-flag (&optional (x 0 p) &aux (p (if p (+ x 1) :absent))) p)
(list (aux-flag) (aux-flag 41))
""", warnings=["STYLE-WARNING: The variable X is defined but never used."]) == [
        "NIL", "(5 2)", "AUX-FLAG", "(:ABSENT 42)"]

    # Empty rest lists must not consume an outer values packet. Cover
    # both register and stack argument prefixes, and a separate key drain.
    assert run("""
(defun tails (&rest xs) xs)
(list (tails) (tails nil) (tails 1 2 3 4 5 6 7 8 9 10))
(defun more (a b c d e f g &rest xs) (declare (ignore a b c d e f)) (values g xs))
(list (multiple-value-list (more 1 2 3 4 5 6 7)) (multiple-value-list (more 1 2 3 4 5 6 7 8 9)))
(defun empty-tail (&optional (x nil xp) &rest ys) (list xp x ys))
(list (empty-tail) (empty-tail nil) (empty-tail 1 2 3))
(multiple-value-list (multiple-value-prog1 (values 1 2 3 4 5 6 7) (tails) (empty-tail nil) (more 1 2 3 4 5 6 7)))
(defun normal-keys (&rest args &key x) (list x args))
(list (normal-keys) (normal-keys :x 12))
""") == ["TAILS", "(NIL (NIL) (1 2 3 4 5 6 7 8 9 10))", "MORE", "((7 NIL) (7 (8 9)))",
        "EMPTY-TAIL", "((NIL NIL NIL) (T NIL NIL) (T 1 (2 3)))", "(1 2 3 4 5 6 7)",
        "NORMAL-KEYS", "((NIL NIL) (12 (:X 12)))"]

    # A lone primary can use direct calls for required arguments. Exercise
    # both specializers, keyword fallback, then change the method set.
    assert run("""
(defclass leaf () ())
(defclass child-leaf (leaf) ())
(defparameter *leaf* (make-instance 'child-leaf))
(defgeneric leaf-pair (a b &key delta))
(defmethod leaf-pair ((a leaf) (b (eql 2)) &key (delta 10)) (values (+ b delta) (next-method-p)))
(multiple-value-list (leaf-pair *leaf* 2))
(multiple-value-list (leaf-pair *leaf* 2 :delta 3))
(handler-case (leaf-pair *leaf* 3) (error () :miss))
(handler-case (leaf-pair *leaf* 2 :wrong 3) (error () :bad-key))
(egcl-ext:generic-receiver-profile-count 'leaf-pair)
(defmethod leaf-pair ((a child-leaf) (b (eql 2)) &key delta) (if (next-method-p) (1+ (call-next-method)) delta))
(leaf-pair *leaf* 2)
(egcl-ext:generic-receiver-profile-count 'leaf-pair)
""")[-8:] == ["(12 NIL)", "(5 NIL)", ":MISS", ":BAD-KEY", "4", "#<STANDARD-METHOD>", "13", "1"]

    # Retained and replacement entries share diagnostics by name, while
    # changing the method list resets the four recorded receiver classes.
    assert run("""
(defclass pear-link () ())
(defclass plum-link () ())
(defparameter *pear* (make-instance 'pear-link))
(defparameter *plum* (make-instance 'plum-link))
(defmethod classify-link ((x pear-link)) :old)
(defparameter *old* #'classify-link)
(setf (symbol-plist 'classify-link) nil)
(classify-link *pear*)
(egcl-ext:generic-receiver-profile 'classify-link)
(fmakunbound 'classify-link)
(defmethod classify-link ((x plum-link)) :new)
(progn (egcl-ext:gc) nil)
(list (classify-link *plum*) (egcl-ext:generic-receiver-profile 'classify-link))
(list (funcall *old* *pear*) (egcl-ext:generic-receiver-profile 'classify-link))
(list (classify-link *plum*) (egcl-ext:generic-receiver-profile 'classify-link))
""")[-7:] == ["((PEAR-LINK 1))", "CLASSIFY-LINK", "#<STANDARD-METHOD>", "NIL",
               "(:NEW ((PLUM-LINK 1)))", "(:OLD ((PEAR-LINK 1)))", "(:NEW ((PLUM-LINK 1)))"]

    # Reader and writer share a base symbol but count different receivers.
    assert run("""
(defclass ink () ())
(defparameter *ink* (make-instance 'ink))
(defmethod pigment ((x ink)) 1)
(defmethod (setf pigment) (value (x ink)) value)
(pigment *ink*)
(setf (pigment *ink*) *ink*)
(setf (pigment *ink*) *ink*)
(setf (symbol-plist 'pigment) (list :source :user))
(get 'pigment :source)
(list (egcl-ext:generic-receiver-profile 'pigment) (egcl-ext:generic-receiver-profile '(setf pigment)))
""")[-3:] == ["(:SOURCE :USER)", ":USER", "(((INK 1)) ((INK 2)))"]

    # A FASL stores the name, never a slot address from its builder.
    # Link it in another process and replace a native target by a closure.
    client = work / "call.lisp"
    client.write_text("(defun fasl-call (x) (link-fn x))")
    run('(defun link-fn (x) (+ x 1))\n(compile-file "call.lisp")')
    client.unlink()
    assert run("""
(defun link-fn (x) (+ x 2))
(load "call.fasl")
(fasl-call 40)
(let ((offset 3)) (defun link-fn (x) (+ x offset)))
(progn (egcl-ext:gc) nil)
(fasl-call 40)
(fmakunbound 'link-fn)
(handler-case (fasl-call 40) (undefined-function () :gone))
(defun link-fn (x) (+ x 4))
(fasl-call 40)
""") == ["LINK-FN", "T", "42", "LINK-FN", "NIL", "43", "LINK-FN", ":GONE", "LINK-FN", "44"]
    # Repeat with the imported function still undefined at load time.
    assert run("""
(load "call.fasl")
(fboundp 'link-fn)
(handler-case (fasl-call 40) (undefined-function () :missing))
(progn (egcl-ext:gc) nil)
(defun link-fn (x) (+ x 5))
(fasl-call 40)
(fmakunbound 'link-fn)
(handler-case (fasl-call 40) (undefined-function () :gone))
(defun link-fn (x) (+ x 6))
(fasl-call 40)
""") == ["T", "NIL", ":MISSING", "NIL", "LINK-FN", "45", "LINK-FN", ":GONE", "LINK-FN", "46"]
    (work / "call.fasl").unlink()

    # Installed callers must follow replacement and removal, including
    # setter names, missing optional arguments, NIL values and rest tails.
    assert run("""
(defun link-me (&rest args) (values (length args) args))
(defun link-client ()
  (list (multiple-value-list (link-me))
        (multiple-value-list (link-me nil))
        (multiple-value-list (link-me 1 nil))
        (multiple-value-list (link-me 1 nil 3 4 5 6 7))))
(link-client)
(defun link-me (&rest args) (values :again (length args)))
(link-client)
(fmakunbound 'link-me)
(handler-case (link-client) (undefined-function () :gone))
(defun link-me (&rest args) (values :back (length args)))
(link-client)
(defun (setf link-slot) (v x) (list v x))
(defun link-write (v x) (funcall #'(setf link-slot) v x))
(link-write nil 2)
(defun (setf link-slot) (v x) (list x v))
(link-write nil 2)
(defun link-saved (n) (uiop/launch-program::%signal-to-exit-code n))
(link-saved 7)
(defun uiop/launch-program::%signal-to-exit-code (n) (- n 10))
(link-saved 7)
""") == [
        "LINK-ME", "LINK-CLIENT", "((0 NIL) (1 (NIL)) (2 (1 NIL)) (7 (1 NIL 3 4 5 6 7)))",
        "LINK-ME", "((:AGAIN 0) (:AGAIN 1) (:AGAIN 2) (:AGAIN 7))", "LINK-ME", ":GONE",
        "LINK-ME", "((:BACK 0) (:BACK 1) (:BACK 2) (:BACK 7))",
        "(SETF LINK-SLOT)", "LINK-WRITE", "(NIL 2)", "(SETF LINK-SLOT)", "(2 NIL)",
        "LINK-SAVED", "135", "UIOP/LAUNCH-PROGRAM::%SIGNAL-TO-EXIT-CODE", "-3",
    ]

    # The EGCL named-readtables port enumerates only installed syntax.
    assert run(r"""
(let ((*readtable* (copy-readtable nil)) (seen nil) (entry nil))
  (set-syntax-from-char #\; #\A)
  (make-dispatch-macro-character #\!)
  (set-dispatch-macro-character #\! #\z (lambda (s c n) (declare (ignore s c n)) 42))
  (egcl-ext:map-readtable-macro-characters
   (lambda (c f nt alist)
     (declare (ignore f nt))
     (push (char-code c) seen)
     (when (char= c #\!) (setf entry (caar alist))))
   *readtable*)
  (list (nreverse seen) entry (read-from-string "!z")
        (symbol-name (read-from-string ";hi;"))))
""") == [r'((33 34 35 39 40 41 44 96) #\Z 42 ";HI;")']

    # Reinstalling standard syntax must keep a single backquote scope.
    assert run(r"""
(let ((*readtable* (copy-readtable nil)))
  (dolist (c '(#\( #\` #\, #\'))
    (set-macro-character c (get-macro-character c nil)))
  (eval (read-from-string "(let ((x 3)) `(a ,x))")))
""") == ["(A 3)"]

    assert run(r"""
(let ((*readtable* (copy-readtable nil)))
  (make-dispatch-macro-character #\# t)
  (set-dispatch-macro-character #\# #\' (get-dispatch-macro-character #\# #\' nil))
  (set-dispatch-macro-character #\# #\? (lambda (s c n) (declare (ignore s c)) n))
  (list (read-from-string "#'car") (read-from-string "#17?")))
""") == ["((FUNCTION CAR) 17)"]

    # Reader macros run at compile time. A later process can load the
    # resulting code without the source or the temporary readtable.
    custom = work / "answer.lisp"
    custom.write_text("(defun read-answer () #41?)\n")
    assert run(r"""
(let ((*readtable* (copy-readtable)))
  (set-dispatch-macro-character #\# #\?
    (lambda (s c n) (declare (ignore s c)) (1+ n)))
  (compile-file "answer.lisp")
  :compiled)
""") == [":COMPILED"]
    custom.unlink()
    assert run('(load "answer.fasl")\n(read-answer)') == ["T", "42"]

    # A worker gets fresh dynamic bindings but captures shared lexical
    # cells. Nested calls park two callers. Include a tail-position call.
    assert run("""
(defvar *child-value* 10)
(let ((*child-value* 17) (shared (list 1)))
  (list (egcl-prim::%call-on-worker
          (lambda ()
            (setf (car shared) (+ *child-value* 32))
            (values shared 99)))
        *child-value* (car shared)))
(egcl-prim::%call-on-worker (lambda () (values)))
(egcl-prim::%call-on-worker (lambda () (egcl-prim::%call-on-worker (lambda () 42))))
(defun worker-answer (x) (egcl-prim::%call-on-worker (lambda () (+ x 2))))
(worker-answer 40)
""") == ["*CHILD-VALUE*", "((42) 17 42)", "NIL", "42", "WORKER-ANSWER", "42"]

    # Timeout leaves the worker joinable. A NIL result is distinguishable
    # from a timeout. The final unjoined worker must not keep the CLI alive.
    assert run("""
(eq (find-package :egcl-thread) (find-package :egcl-threads))
(defparameter *parent* (egcl-thread:current-thread))
(equal (list *parent*) (egcl-thread:all-threads))
(defparameter *gate* (list nil))
(defparameter *child* (egcl-thread:make-thread (lambda () (loop until (car *gate*) do (egcl-thread:thread-yield)) (values (list (not (eq *parent* (egcl-thread:current-thread))) 42) 99)) :name "answer"))
(list (egcl-thread:thread-name *child*) (egcl-thread:thread-alive-p *child*) (length (egcl-thread:all-threads)))
(multiple-value-list (egcl-thread:join-thread *child* :timeout 0))
(multiple-value-list (egcl-thread:join-thread *child* :timeout 0.005))
(setf (car *gate*) t)
(multiple-value-list (egcl-thread:join-thread *child* :timeout 2))
(egcl-thread:thread-alive-p *child*)
(multiple-value-list (egcl-thread:join-thread (egcl-thread:make-thread (lambda () nil))))
(defun worker-function () 42)
(multiple-value-list (egcl-thread:join-thread (egcl-thread:make-thread 'worker-function)))
(handler-case (egcl-thread:join-thread (egcl-thread:current-thread)) (error () :self))
(handler-case (egcl-thread:join-thread *child* :timeout -1) (type-error () :invalid))
(defvar *local* 10)
(defun spawn (n) (egcl-thread:make-thread (lambda () (let ((*local* (+ n *local*)) (x nil)) (dotimes (i 100000) (setq x (cons i *local*)) (when (= (mod i 20000) 0) (egcl-thread:thread-yield))) x))))
(let ((*local* 90)) (list (mapcar #'egcl-thread:join-thread (mapcar #'spawn '(1 2 3 4))) *local*))
(egcl-thread:join-thread (egcl-thread:make-thread (lambda () (egcl-thread:join-thread (egcl-thread:make-thread (lambda () 42))))))
(handler-case (egcl-thread:join-thread (egcl-thread:make-thread (lambda () (error "bad")))) (error () :caught))
(progn (egcl-thread:make-thread (lambda () (loop (egcl-thread:thread-yield)))) :unjoined)
(egcl-thread:thread-yield)
""") == ["T", "*PARENT*", "T", "*GATE*", "*CHILD*", '("answer" T 2)',
        "(NIL NIL)", "(NIL NIL)", "T", "((T 42) T)", "NIL", "(NIL T)",
        "WORKER-FUNCTION", "(42 T)", ":SELF", ":INVALID", "*LOCAL*", "SPAWN",
        "(((99999 . 11) (99999 . 12) (99999 . 13) (99999 . 14)) 90)",
        "42", "T", ":CAUGHT", ":UNJOINED", "NIL"]

    # Wait for both workers to release the lock before notifying. Yield
    # inside a critical section to expose lost updates if exclusion fails.
    assert run("""
(defparameter *m* (egcl-thread:make-mutex :name "lock"))
(defparameter *c* (egcl-thread:make-condition-variable))
(list (egcl-thread:mutex-p *m*) (typep *m* 'egcl-thread:mutex) (egcl-thread:condition-variable-p *c*) (typep *c* 'egcl-thread:condition-variable))
(multiple-value-list (egcl-thread:with-mutex (*m*) (values 1 2 3 4)))
(handler-case (egcl-thread:with-mutex (*m*) (egcl-thread:with-mutex (*m* :waitp nil) :bad)) (error () :recursive))
(catch 'done (egcl-thread:with-mutex (*m*) (throw 'done 42)))
(egcl-thread:with-mutex (*m* :timeout 0) :free)
(handler-case (egcl-thread:release-mutex *m*) (error () :wrong-owner))
(egcl-thread:release-mutex *m* :if-not-owner :ignore)
(egcl-thread:with-mutex (*m*) (egcl-thread:condition-wait *c* *m* :timeout 0.001))
(defparameter *r* (egcl-thread:make-mutex :recursive t))
(egcl-thread:with-mutex (*r*) (egcl-thread:with-mutex (*r*) (egcl-thread:condition-wait *c* *r* :timeout 0)))
(egcl-thread:with-mutex (*m*) (egcl-thread:join-thread (egcl-thread:make-thread (lambda () (egcl-thread:grab-mutex *m* :timeout 0.001)))))
(defparameter *ready* 0)
(defun waiter () (egcl-thread:with-mutex (*m*) (incf *ready*) (egcl-thread:condition-wait *c* *m* :timeout 5)))
(defparameter *a* (egcl-thread:make-thread #'waiter))
(defparameter *b* (egcl-thread:make-thread #'waiter))
(loop until (egcl-thread:with-mutex (*m*) (= *ready* 2)) do (egcl-thread:thread-yield))
(egcl-thread:condition-notify *c* 0)
(egcl-thread:condition-notify *c*)
(egcl-thread:condition-broadcast *c*)
(list (egcl-thread:join-thread *a*) (egcl-thread:join-thread *b*))
(handler-case (egcl-thread:condition-wait *c* *m*) (error () :owner))
(handler-case (egcl-thread:condition-notify *c* -1) (type-error () :negative))
(handler-case (egcl-thread:grab-mutex *c*) (type-error () :wrong-type))
(handler-bind ((warning #'muffle-warning)) (egcl-thread:release-mutex *m* :if-not-owner :warn))
(let ((i 0)) (egcl-thread:with-mutex ((progn (incf i) *m*)) i))
(egcl-thread:with-mutex (*m*) (egcl-thread:join-thread (egcl-thread:make-thread (lambda () (egcl-thread:with-mutex (*m* :waitp nil) :bad)))))
(defun bump () (dotimes (i 20) (egcl-thread:with-mutex (*m*) (let ((n *ready*)) (egcl-thread:thread-yield) (setq *ready* (1+ n))))))
(let ((x (egcl-thread:make-thread #'bump)) (y (egcl-thread:make-thread #'bump))) (egcl-thread:join-thread x) (egcl-thread:join-thread y) *ready*)
""") == ["*M*", "*C*", "(T T T T)", "(1 2 3 4)", ":RECURSIVE", "42",
        ":FREE", ":WRONG-OWNER", "NIL", "NIL", "*R*", "NIL", "NIL", "T",
        "*READY*", "WAITER", "*A*", "*B*", "NIL", "0", "1", "1", "(T T)",
        ":OWNER", ":NEGATIVE", ":WRONG-TYPE", "NIL", "1", "NIL", "T", "BUMP", "42"]

    assert run("""
(defparameter *inf* (egcl-prim:words-double 0 #x7ff00000))
(defparameter *nan* (egcl-prim:bits-single #x7fc00001))
(list *inf* (egcl-prim:bits-single #xff800000) *nan* (egcl-prim:words-double 1 #x7ff00000))
(format nil "~S ~A" *inf* *nan*)
(handler-case (write-to-string *inf* :readably t)
  (print-not-readable (c) (eq (print-not-readable-object c) *inf*)))
(let ((*print-readably* t)) (princ-to-string *nan*))
""") == ["*INF*", "*NAN*",
         "(#<DOUBLE-FLOAT +Infinity> #<SINGLE-FLOAT -Infinity> #<SINGLE-FLOAT NaN> #<DOUBLE-FLOAT NaN>)",
         '"#<DOUBLE-FLOAT +Infinity> #<SINGLE-FLOAT NaN>"', "T", '"#<SINGLE-FLOAT NaN>"']

    # Exercise rejoining, carrier identity, protecting a shared cell across yields,
    # returning failures after draining the group, and explicit bindings.
    checked_fp = os.uname().machine == "x86_64" or (os.uname().sysname, os.uname().machine) in (("Linux", "aarch64"), ("Linux", "s390x"))
    if checked_fp:
        assert run("""
(defun fp-add (x y) (+ x y))
(defun fp-mul (x y) (* x y))
(defun fp-div (x y) (/ x y))
(defun fp-probe (f x y)
  (handler-case (egcl-prim:double-high (funcall f x y))
    (floating-point-overflow (c) (list :overflow (arithmetic-error-operation c)))
    (floating-point-invalid-operation (c) (list :invalid (arithmetic-error-operation c)))
    (division-by-zero (c) (list :zero (arithmetic-error-operation c)))))
(defparameter *inf* (egcl-prim:words-double 0 #x7ff00000))
(fp-probe #'fp-mul *inf* 0d0)
(fp-probe #'fp-mul *inf* 1d0)
(fp-probe #'fp-add 1d308 1d308)
(fp-probe #'fp-div 1d0 -0d0)
(fp-probe #'fp-div 0d0 0d0)
(egcl-prim:double-low (+ (egcl-prim:words-double 123 #x7ff80000) 1d0))
(egcl-ext:float-traps)
(egcl-ext:set-float-traps nil)
(fp-probe #'fp-add 1d308 1d308)
(fp-probe #'fp-div 1d0 0d0)
(egcl-ext:set-float-traps '(:invalid))
(fp-probe #'fp-mul *inf* 0d0)
(fp-probe #'fp-add 1d308 1d308)
(egcl-ext:set-float-traps '(:invalid :divide-by-zero :overflow))
(fp-probe #'fp-add 1d308 1d308)
(+ 1d0 2d0)
(let ((x (egcl-thread:make-thread (lambda () (egcl-ext:set-float-traps nil) (fp-probe #'fp-div 1d0 0d0)))))
  (list (egcl-thread:join-thread x) (fp-probe #'fp-div 1d0 0d0)))
(let* ((a (egcl-fiber:make-fiber (lambda () (egcl-ext:set-float-traps nil) (egcl-fiber:fiber-yield) (fp-probe #'fp-div 1d0 0d0))))
       (b (egcl-fiber:make-fiber (lambda () (egcl-fiber:fiber-yield) (fp-probe #'fp-div 1d0 0d0))))
       (g (egcl-fiber:start-fibers (list a b) :carrier-count 1)))
  (egcl-fiber:finish-fibers g)
  (list (egcl-fiber:fiber-join a) (egcl-fiber:fiber-join b)))
(let ((old (egcl-ext:float-traps)))
  (unwind-protect
      (progn (egcl-ext:set-float-traps nil)
             (handler-case (/ 12 0) (division-by-zero () :exact)))
    (egcl-ext:set-float-traps old)))
(handler-case (fp-div 1.0 0.0) (division-by-zero () :single))
(fp-probe #'fp-mul *inf* 0)
(fp-probe #'fp-div 1 -0d0)
(handler-case (fp-div 1 0.0) (division-by-zero () :mixed))
(list (fp-div 5 2.0) (fp-div 2.0 5) (fp-mul -3 2.5d0))
""") == ["FP-ADD", "FP-MUL", "FP-DIV", "FP-PROBE", "*INF*", "(:INVALID *)",
         "2146435072", "(:OVERFLOW +)", "(:ZERO /)", "(:INVALID /)", "123",
         "(:INVALID :DIVIDE-BY-ZERO :OVERFLOW)", "NIL", "2146435072", "2146435072",
         "(:INVALID)", "(:INVALID *)", "2146435072", "(:INVALID :DIVIDE-BY-ZERO :OVERFLOW)",
         "(:OVERFLOW +)", "3.0d0", "(2146435072 (:ZERO /))", "(2146435072 (:ZERO /))",
         ":EXACT", ":SINGLE", "(:INVALID *)", "(:ZERO /)", ":MIXED", "(2.5 0.4 -7.5d0)"]

        # SBCL 2.2.9 disagrees with newer SBCL on this subnormal.
        # Check the type and exact value independently of the host.
        assert run("""
(let ((v (expt 2d0 -1024)))
  (list (typep v 'double-float) (= (rational v) (/ 1 (ash 1 1024)))))
""") == ["(T T)"]

        # A resumed signal is observable on every iteration. The
        # NOTINLINE call is a control for both the count and the result.
        assert run("""
(defun loop-exp (x)
  (let ((total 0d0))
    (dotimes (i 4 total) (incf total (exp x)))))
(defun loop-exp-control (x)
  (declare (notinline exp))
  (let ((total 0d0))
    (dotimes (i 4 total) (incf total (exp x)))))
(defun loop-late (x)
  (let ((total 0d0))
    (dotimes (i 4 total)
      (egcl-ext:set-float-traps (unless (zerop i) '(:underflow)))
      (incf total (exp x)))))
(defun loop-power (x)
  (let ((total 0d0))
    (dotimes (i 4 total) (incf total (expt x 2000)))))
(defun loop-signals (fn x)
  (let ((saved (egcl-ext:float-traps)) (count 0))
    (unwind-protect
         (progn
           (egcl-ext:set-float-traps '(:underflow))
           (handler-bind ((floating-point-underflow
                            (lambda (c) (incf count) (continue c))))
             (list (zerop (funcall fn x)) count)))
      (egcl-ext:set-float-traps saved))))
(defun loop-check ()
  (list (loop-signals 'loop-exp -1000d0) (loop-signals 'loop-exp-control -1000d0)
        (loop-signals 'loop-late -1000d0) (loop-signals 'loop-power 0.5d0)))
(loop-check)
""") == ["LOOP-EXP", "LOOP-EXP-CONTROL", "LOOP-LATE", "LOOP-POWER",
         "LOOP-SIGNALS", "LOOP-CHECK", "((T 4) (T 4) (T 3) (T 4))"]

        # The very same multiplication can be exact or trap on the
        # second pass. An argument that is a float must fail the guard.
        assert run("""
(defun loop-multiply (x y)
  (let ((result nil))
    (dotimes (i 2 result)
      (egcl-ext:set-float-traps (unless (zerop i) '(:overflow)))
      (setq result (* x y)))))
(let ((saved (egcl-ext:float-traps)))
  (unwind-protect
       (list (loop-multiply 21 2)
             (handler-case (progn (loop-multiply 1d308 2d0) :miss)
               (floating-point-overflow () :trapped)))
    (egcl-ext:set-float-traps saved)))
""") == ["LOOP-MULTIPLY", "(42 :TRAPPED)"]

        # The underflow bit controls EXP and EXPT only. The CONTINUE
        # restart must preserve the sign of a negative rounded zero.
        assert run("""
(egcl-ext:set-float-traps (cons :underflow (egcl-ext:float-traps)))
(let ((seen nil))
  (let ((z (handler-bind ((floating-point-underflow
                            (lambda (c) (setf seen t) (continue c))))
             (expt -0.5d0 2001))))
    (list seen (zerop z) (minusp (float-sign z)))))
(plusp (exp -744d0))
(defun tiny-product (x) (* x x))
(zerop (tiny-product 1f-30))
(plusp (tiny-product 1d-160))
""") == ["(:INVALID :DIVIDE-BY-ZERO :OVERFLOW :UNDERFLOW)", "(T T T)",
         "T", "TINY-PRODUCT", "T", "T"]

        assert run("""
(defparameter *inf* (egcl-prim:words-double 0 #x7ff00000))
(defun component-words (x y)
  (let ((z (/ x y)))
    (list (egcl-prim:double-high (realpart z)) (egcl-prim:double-high (imagpart z)))))
(handler-case (/ #c(1d0 2d0) #c(0d0 0d0)) (division-by-zero () :zero))
(handler-case (/ 1 (complex *inf* *inf*)) (floating-point-invalid-operation () :invalid))
(egcl-ext:set-float-traps nil)
(component-words #c(1d0 -2d0) (complex *inf* 1d0))
(component-words (complex *inf* 1d0) #c(1d0 1d0))
(mapcar (lambda (d) (every (lambda (word) (> (logand #x7fffffff word) #x7ff00000))
                            (component-words #c(1d0 2d0) d)))
        (list #c(0d0 0d0) (complex *inf* *inf*) (complex (egcl-prim:words-double 1 #x7ff80000) 0d0)))
(handler-case (/ #c(1 2) 0) (division-by-zero () :exact))
""") == ["*INF*", "COMPONENT-WORDS", ":ZERO", ":INVALID", "NIL", "(0 2147483648)",
         "(2146435072 4293918720)", "(T T T)", ":EXACT"]

        assert run("""
(egcl-fiber:current-fiber)
(defparameter *a* (egcl-fiber:make-fiber (lambda () (egcl-fiber:fiber-yield) (values 41 :extra)) :name "first"))
(defparameter *b* (egcl-fiber:make-fiber (lambda () 42)))
(list (egcl-fiber:fiber-name *a*) (egcl-fiber:fiber-state *a*) (typep *a* 'egcl-fiber:fiber))
(multiple-value-list (egcl-fiber:fiber-join *a* :timeout 0))
(defparameter *g* (egcl-fiber:start-fibers (list *a* *b*) :carrier-count 1))
(egcl-fiber:finish-fibers *g*)
(multiple-value-list (egcl-fiber:fiber-join *a*))
(egcl-fiber:finish-fibers *g*)
(list (egcl-fiber:fiber-result *a*) (egcl-fiber:fiber-state *b*) (egcl-fiber:fiber-group-done-p *g*) (length (egcl-fiber:scheduler-group-carriers *g*)))
(defvar *color* 0)
(defun sample (n)
  (egcl-fiber:fiber-yield)
  (list n *color* (egcl-fiber:fiber-state (egcl-fiber:current-fiber))
        (eq (egcl-thread:current-thread)
            (egcl-fiber:fiber-carrier-thread (egcl-fiber:current-fiber)))))
(defun launch (n) (egcl-fiber:make-fiber 'sample :arguments (list n) :initial-bindings (list (cons '*color* (+ n 10)))))
(egcl-fiber:run-fibers (mapcar #'launch '(1 2 3 4)) :carrier-count 2)
(let* ((g (egcl-fiber:start-fibers nil :carrier-count 2))
       (f (egcl-fiber:make-fiber (lambda () (values nil 42)))))
  (egcl-fiber:submit-fiber g f)
  (list (egcl-fiber:finish-fibers g) (multiple-value-list (egcl-fiber:fiber-join f))
        (egcl-fiber:fiber-result f)))
(let* ((g (egcl-fiber:start-fibers nil :carrier-count 1))
       (f (egcl-fiber:make-fiber (lambda () (error "bad")))))
  (egcl-fiber:submit-fiber g f)
  (list (handler-case (egcl-fiber:finish-fibers g) (error () :failed))
        (handler-case (egcl-fiber:fiber-join f) (error () :failed))
        (egcl-fiber:fiber-error-p f)))
(let ((m (egcl-thread:make-mutex)) (x 0))
  (flet ((bump ()
           (dotimes (i 20)
             (egcl-thread:with-mutex (m)
               (let ((n x)) (egcl-fiber:fiber-yield) (setq x (1+ n)))))))
    (egcl-fiber:run-fibers (list (egcl-fiber:make-fiber #'bump)
                                 (egcl-fiber:make-fiber #'bump)) :carrier-count 1)
    x))
(let ((f (egcl-fiber:make-fiber (lambda () (error "failure")))))
  (handler-case (egcl-fiber:run-fibers (list f) :carrier-count 1)
    (egcl-fiber:fiber-error (c)
      (list (eq f (egcl-fiber:fiber-error-fiber c))
            (typep (egcl-fiber:fiber-error-cause c) 'error)))))
(handler-case (egcl-fiber:submit-fiber *g* *a*) (error () :closed))
(handler-case (egcl-fiber:make-fiber #'identity :stack-size 128) (type-error () :size))
(let* ((probe (list nil))
       (f (egcl-fiber:make-fiber
            (lambda () (loop until (car probe) do (egcl-fiber:fiber-yield)) 100)))
       (g (egcl-fiber:start-fibers (list f) :carrier-count 1)))
  (let ((timed (multiple-value-list (egcl-fiber:fiber-join f :timeout 0.005))))
    (setf (car probe) t)
    (list timed (egcl-fiber:finish-fibers g))))
""") == ["NIL", "*A*", "*B*", '("first" :CREATED T)', "(NIL NIL)", "*G*",
            "(41 42)", "(41 :EXTRA)", "(41 42)", "((41 :EXTRA) :DEAD T 1)",
            "*COLOR*", "SAMPLE", "LAUNCH",
            "((1 11 :RUNNING T) (2 12 :RUNNING T) (3 13 :RUNNING T) (4 14 :RUNNING T))",
            "((NIL) (NIL 42) (NIL 42))", "(:FAILED :FAILED T)", "40",
            "(T T)", ":CLOSED", ":SIZE", "((NIL NIL) (100))"]

        # Cancellation wakes a sleeping sibling, runs cleanup and
        # remains observable even if requested before the first entry.
        assert run("""
(let ((f (egcl-fiber:make-fiber (lambda () (egcl-fiber:fiber-cancellation-requested-p)))))
  (egcl-fiber:cancel-fiber f)
  (egcl-fiber:run-fibers (list f) :carrier-count 1))
(let* ((flag (list nil))
       (sleeper (egcl-fiber:make-fiber
                 (lambda ()
                   (handler-case
                       (unwind-protect (progn (egcl-fiber:fiber-sleep 20) :missed)
                         (setf (car flag) :clean))
                     (egcl-fiber:fiber-cancelled () :caught)))))
       (other (egcl-fiber:make-fiber
               (lambda ()
                 (loop until (eq :suspended (egcl-fiber:fiber-state sleeper))
                       do (egcl-fiber:fiber-yield))
                 (egcl-fiber:cancel-fiber sleeper)
                 :signalled))))
  (list (egcl-fiber:run-fibers (list sleeper other) :carrier-count 1) (car flag)))
(let* ((gate (list nil))
       (reader (egcl-fiber:make-fiber
                (lambda () (egcl-fiber:fiber-park (lambda () (car gate)) :timeout 1))))
       (writer (egcl-fiber:make-fiber
                (lambda () (egcl-fiber:fiber-sleep 0.002d0) (setf (car gate) :done)))))
  (egcl-fiber:run-fibers (list reader writer) :carrier-count 1))
(egcl-fiber:run-fibers (list (egcl-fiber:make-fiber (lambda () (egcl-fiber:fiber-park (lambda () nil) :timeout 0.002)))) :carrier-count 1)
(handler-case (egcl-fiber:fiber-sleep -1) (type-error () :invalid))
""") == ["(T)", "((:CAUGHT :SIGNALLED) :CLEAN)", "(T :DONE)", "(NIL)", ":INVALID"]

        # Compare the legacy export list, then exercise nested pinning
        # and a real saved frame without dereferencing a running stack.
        assert run("""
(every (lambda (sym) (eq :external (nth-value 1 (find-symbol (symbol-name sym) :egcl-fiber))))
       '(fiber fiber-p make-fiber current-fiber list-all-fibers
          fiber-name fiber-state fiber-alive-p fiber-carrier-thread
          fiber-result fiber-error-p fiber-yield fiber-sleep fiber-join fiber-park
          fiber-pin fiber-unpin fiber-can-yield-p with-fiber-pinned *pinned-blocking-action*
          scheduler-group scheduler-group-p scheduler-group-carriers
          start-fibers submit-fiber finish-fibers run-fibers fiber-group-done-p
          fiber-error fiber-error-fiber fiber-error-cause
          fiber-still-running print-fiber-backtrace
          cancel-fiber fiber-cancellation-requested-p check-fiber-cancellation
          fiber-cancelled))
egcl-fiber:*pinned-blocking-action*
(egcl-fiber:run-fibers
  (list (egcl-fiber:make-fiber
          (lambda ()
            (list (egcl-fiber:fiber-can-yield-p)
                  (catch 'out
                    (egcl-fiber:with-fiber-pinned ()
                      (egcl-fiber:with-fiber-pinned ()
                        (handler-case (egcl-fiber:fiber-yield)
                          (program-error () (throw 'out :pinned))))))
                  (egcl-fiber:fiber-can-yield-p)
                  (handler-case (egcl-fiber:fiber-unpin) (program-error () :unbalanced))
                  (let ((egcl-fiber:*pinned-blocking-action* :error))
                    (egcl-fiber:with-fiber-pinned ()
                      (handler-case (egcl-fiber:fiber-sleep 0.001)
                        (program-error () :blocked))))))))
  :carrier-count 1)
(let* ((a (egcl-fiber:make-fiber
           (lambda () (handler-case (egcl-fiber:fiber-sleep 20) (egcl-fiber:fiber-cancelled () 42))) :name "pause"))
       (created (member a (egcl-fiber:list-all-fibers)))
       (g (egcl-fiber:start-fibers (list a) :carrier-count 1)))
  (loop until (eq :suspended (egcl-fiber:fiber-state a)) do (egcl-thread:thread-yield))
  (let ((trace (with-output-to-string (s) (egcl-fiber:print-fiber-backtrace a :stream s :count 2))))
    (list (not (null created)) (not (null (search "FIBER-SLEEP" trace)))
          (null (search "  2:" trace)) (egcl-fiber:cancel-fiber a) (egcl-fiber:finish-fibers g) (egcl-fiber:list-all-fibers))))
(egcl-fiber:run-fibers
  (list (egcl-fiber:make-fiber
          (lambda ()
            (handler-case (egcl-fiber:print-fiber-backtrace (egcl-fiber:current-fiber))
              (egcl-fiber:fiber-still-running () :active)))))
  :carrier-count 1)
""") == ["T", ":WARN", "((T :PINNED T :UNBALANCED :BLOCKED))",
            "(T T T NIL (42) NIL)", "(:ACTIVE)"]

        # Reuse the same process after two carriers return to the host.
        assert run("""
(defun batch (n)
  (let ((items nil))
    (dotimes (i n)
      (let ((id i))
        (push (egcl-fiber:make-fiber
               (lambda ()
                 (let ((payload (list id)))
                   (dotimes (k 10) (egcl-fiber:fiber-yield))
                   (car payload)))) items)))
    (let ((results (egcl-fiber:run-fibers (nreverse items) :carrier-count 2)))
      (list (length results) (loop for x in results for i from 0 always (= x i))
            (length (egcl-fiber:list-all-fibers))
            (length (egcl-thread:all-threads))))))
(batch 128)
(batch 128)
""") == ["BATCH", "(128 T 0 1)", "(128 T 0 1)"]

    # ANSI rt.lsp forwards subscripts through APPLY. Exercise callable
    # primitives as literals, symbolic designators and saved FASL entries.
    assert run("""
(mapcar #'fboundp '(aref row-major-aref svref char schar))
(defun my-aref (a &rest args) (apply #'aref a args))
(my-aref #(11 42) 1)
(handler-case (my-aref #(11) 1) (type-error () :bounds))
(funcall #'aref #(42) 0)
(apply 'aref #(42) '(0))
(mapcar (lambda (fn) (funcall fn #(11 42) 1)) (list #'aref #'row-major-aref #'svref))
(mapcar (lambda (fn) (char-code (funcall fn "ab" 1))) (list #'char #'schar))
""") == ["(T T T T T)", "MY-AREF", "42", ":BOUNDS", "42", "42", "(42 42 42)", "(98 98)"]
    assert run("""
(defun indirect (fn a &rest axes) (apply fn a axes))
(indirect #'aref (make-array '(2 2) :initial-contents '((0 1) (2 3))) 1 0)
(indirect 'aref (make-array nil :initial-element 7))
(indirect #'aref #(10 20) 1)
""") == ["INDIRECT", "2", "7", "20"]
    access = work / "access.lisp"
    access.write_text("(defun access (a &rest args) (apply #'aref a args))")
    run('(compile-file "access.lisp")')
    access.unlink()
    assert run('(load "access.fasl")\n(access #(11 42) 1)') == ["T", "42"]

    # The resident REPL catches ERROR. Explicit debugger entry bypasses
    # handlers and lets the hook select a restart before unwinding.
    session = subprocess.run([binary], cwd=work, env=env, text=True, input="""
(let ((*debugger-hook* (lambda (c h) (declare (ignore c h)) (error "unexpected hook")))) (error "caught"))
(restart-case
    (let ((*debugger-hook* (lambda (c h) (declare (ignore c h)) (invoke-restart 'resume))))
      (invoke-debugger (make-condition 'simple-error :format-control "stop")))
  (resume () 42))
*debugger-hook*
""", capture_output=True, timeout=90)
    assert session.returncode == 0 and session.stderr.splitlines() == ["caught"], session
    assert session.stdout.splitlines() == ["42", "NIL"], session

    # ANSI rt-package.lsp exports symbols through a dynamically rebound
    # *PACKAGE*. A later client must inherit the provider's macro symbol.
    assert run("""
(defpackage :probe-provider (:use :cl))
(let ((*package* (find-package :probe-provider)))
  (export (mapcar #'intern '("CHECK-IT" "OTHER")))
  (list (nth-value 1 (find-symbol "CHECK-IT"))
        (find-symbol "OTHER" :cl-user)
        (eq (symbol-package (intern "EXPLICIT" :cl-user)) (find-package :cl-user))))
(find-symbol "CHECK-IT")
(in-package :probe-provider)
(defmacro check-it (x) `(+ ,x 1))
(defpackage :probe-client (:use :cl :probe-provider))
(in-package :probe-client)
(check-it 41)
""") == [
        "NIL", "(:EXTERNAL NIL T)", "NIL", "NIL", '"PROBE-PROVIDER"',
        "CHECK-IT", "NIL", '"PROBE-CLIENT"', "42",
    ]

    # Physical pathnames keep their original relative spelling in the
    # literal pool. Load with neither the source nor a matching file.
    paths = work / "paths.lisp"
    paths.write_text('(defun saved-path () #P"sandbox/λ.txt")\n'
                     '(defparameter *saved-dir* #P"sandbox/")\n')
    run('(compile-file "paths.lisp")')
    paths.unlink()
    assert run("""
(load "paths.fasl")
(list (pathnamep (saved-path)) (namestring (saved-path)) (namestring *saved-dir*))
""") == ["T", '(T "sandbox/λ.txt" "sandbox/")']

    # Condition readers and class lookup must share an identity even
    # when only the FASL survives into a new process.
    pending = work / "pending.lisp"
    pending.write_text("(define-condition pending (error) ((payload :reader read-payload)))")
    run('(compile-file "pending.lisp")')
    pending.unlink()
    assert run("""(load "pending.fasl")
(let ((c (make-condition 'pending)))
  (handler-case (read-payload c)
    (unbound-slot (x)
      (list (eq c (unbound-slot-instance x)) (cell-error-name x)
            (eq (class-of c) (find-class 'pending))))))
""") == ["T", "(T PAYLOAD T)"]

    output = run("""(list (*) (* -3) (* 4 -3 2 -1) (* -2 2305843009213693952)
      (* 3/5 -2/7) (apply #'* '(2 3/2 4))
      (let ((i 1)) (* (incf i) (incf i) i)))
""")
    assert output == ["(1 -3 24 -4611686018427387904 -6/35 12 18)"], output

    # A registered private helper goes directly into the loaded call pool.
    reads = work / "reads.lisp"
    reads.write_text("""(defun head-list (x) (list (car x)))
(defun tail-cell (x) (cdr x))
(defun character-list (x) (list (code-char x)))
(defun code-list (x) (list (char-code x)))
(defun read-vector (v i) (svref v i))
(defun below-two (x) (if (< x 2) x 2))
(defun divide-two (x y) (/ x y))
(defun add-two (x y) (+ x y))
(defun divide-three (x y z) (/ x y z))
(defun read-array (v i) (aref v i))
(defun read-character (v i) (char v i))
(defun set-letter (v i x) (setf (schar v i) x))
(defun set-byte (v i x) (setf (aref v i) x))""")
    run('(compile-file "reads.lisp")')
    reads.unlink()
    assert run("""(load "reads.fasl")
(handler-case (below-two :bad)
  (type-error (c) (list (type-error-datum c) (type-error-expected-type c))))
(below-two 1/2)
(handler-case (divide-two 1.0d300 1.0d-300)
  (floating-point-overflow (c)
    (list (arithmetic-error-operation c) (typep c 'arithmetic-error))))
(handler-case (egcl-prim:single-bits (add-two (egcl-prim:bits-single #x7f800000) 1))
  (floating-point-overflow () :wrong)
  (arithmetic-error () :nonfinite))
(handler-case (add-two 1 :bad)
  (type-error (c) (list (type-error-datum c) (type-error-expected-type c))))
(handler-case (divide-three 12 3 0)
  (arithmetic-error (c)
    (list (typep c 'division-by-zero) (arithmetic-error-operation c)
          (arithmetic-error-operands c))))
(handler-case (head-list 42) (type-error (c) (type-error-datum c)))
(handler-case (tail-cell :bad) (type-error (c) (type-error-expected-type c)))
(handler-case (character-list -1) (type-error (c) (type-error-datum c)))
(handler-case (code-list 42) (type-error (c) (type-error-expected-type c)))
(handler-case (read-vector :wrong 0) (type-error (c) (type-error-datum c)))
(handler-case (read-vector (vector 1 2) 2) (type-error (c) (type-error-expected-type c)))
(handler-case (read-array :bad 0) (type-error (c) (type-error-expected-type c)))
(handler-case (read-character "λ" :bad) (type-error (c) (type-error-datum c)))
(handler-case (set-letter "abc" 0 0) (type-error (c) (type-error-expected-type c)))
(let ((v (make-array 2 :element-type '(unsigned-byte 8) :initial-element 7)))
  (handler-case (set-byte v 0 256) (type-error (c) (list (type-error-datum c) (aref v 0)))))
""") == ["T", "(:BAD REAL)", "1/2", "(/ T)", ("2139095040" if checked_fp else ":NONFINITE"), "(:BAD NUMBER)", "(T / (12 3 0))", "42", "LIST", "-1", "CHARACTER", ":WRONG", "(INTEGER 0 (2))", "ARRAY", ":BAD",
         "CHARACTER", "(256 7)"]

    fixed = work / "fixed.lisp"
    fixed.write_text("""(defun store-one (key table value) (setf (gethash key table) value))
""")
    assert run('(progn (compile-file "fixed.lisp") :compiled)') == [":COMPILED"]
    fixed.unlink()
    output = run("""(load "fixed.fasl")
(in-package :egcl.xc)
(let* ((s (resident-session)) (w (session-world s))
       (key (intern "%PUT" (world-hash-package w)))
       (fn (gethash key (session-helpers s)))
       (links (aref (nth-value 1 (loaded-core #'cl-user::store-one)) 0)))
  (list (functionp fn) (length links) (eq fn (aref links 0))))
""")
    assert output[-1] == "(T 1 T)", output
    # A similarly named user package still needs a late-bound call site.
    output = run("""(defpackage #:egcl.xc.99999 (:use #:cl))
(in-package #:egcl.xc.99999)
(defun %put (x) (1+ x))
(defun caller (x) (%put x))
(defparameter *original* #'%put)
(defun %put (x) (+ x 2))
(list (caller 40) (funcall *original* 40))
""")
    assert output[-1] == "(42 41)", output

    join = work / "join.lisp"
    join.write_text("""(defun splice (a b) (nconc nil a nil b))
""")
    assert run('(progn (compile-file "join.lisp") :compiled)') == [":COMPILED"]
    join.unlink()
    output = run("""(load "join.fasl")
(let* ((a (list 1)) (b (list 2)) (v (splice a b)))
  (list (eq v a) (eq (cdr v) b) v (nconc) (nconc :only)))
""")
    assert output == ["T", "(T T (1 2) NIL :ONLY)"], output

    # Compact and full-width names must retain exact spelling in a
    # fresh process, including two distinct private symbols.
    names = work / "names.lisp"
    names.write_text("""(defun private-names () '(#:|aÿ| #:|aÿ| #:|λ🌲|))
(defun literal-text () "Aÿλ🌲Z")""")
    run('(compile-file "names.lisp")')
    names.unlink()
    assert run("""(load "names.fasl")
(let ((v (private-names)))
  (list (mapcar #'symbol-name v) (eq (first v) (second v))
        (eq (third v) (third (private-names)))))
(literal-text)
""") == ["T", '(("aÿ" "aÿ" "λ🌲") NIL T)', '"Aÿλ🌲Z"']

    # Share COPY across two actions as both data and an opcode. The
    # second frame is too small even though the first action passed.
    # A file inherits helper bindings but owns all table storage. Cover
    # sparse pages, a freed slot, structural keys, and growth after copying.
    output = run("""(in-package :egcl.xc)
(let ((parent (make-hash-table :test #'equal :size 2048)) (value (list 42)))
  (dotimes (i 300) (setf (gethash i parent) i))
  (setf (gethash (list 'setf 'probe) parent) value)
  (remhash 257 parent)
  (let ((child (fasl-table parent)))
    (setf (gethash 0 child) :changed (gethash :new child) t)
    (remhash 270 parent)
    (dotimes (i 2100) (setf (gethash (+ 500 i) child) i))
    (list (eq value (gethash (list 'setf 'probe) child))
          (gethash 0 parent) (gethash :new parent) (gethash 270 child)
          (gethash 257 child) (gethash :new child)
          (hash-table-count parent) (hash-table-count child))))
""")
    assert output[-1] == "(T 0 NIL 270 NIL T 299 2401)", output

    # The lookup strategy follows the table through growth and a moving GC.
    # A present NIL must still be distinguishable from a missing entry.
    output = run("""(dolist (sync '(nil t))
  (dolist (weak '(nil :key :value :key-and-value))
    (dolist (test '(eq eql equal equalp))
      (let ((h (make-hash-table :test test :weakness weak :synchronized sync))
            (k (copy-seq "AA")) (v (copy-seq "B8")))
        (setf (gethash k h) nil (gethash v h) k)
        (dotimes (i 32) (setf (gethash i h) i))
        (egcl-ext:gc :full t)
        (assert (equal (multiple-value-list (gethash k h 99)) '(nil t)))
        (assert (eq (gethash v h) k))
        (assert (eq (gethash (copy-seq "B8") h)
                    (if (member test '(equal equalp)) k nil)))
        (assert (remhash k h))
        (assert (equal (multiple-value-list (gethash k h 99)) '(99 nil)))))))
(let ((h (make-hash-table :test 'eql)))
  (setf (gethash (+ 1d0 2d0) h) :float (gethash 3 h) :integer)
  (list (gethash 3d0 h) (gethash 3 h)))
""")
    assert output[-2:] == ["NIL", "(:FLOAT :INTEGER)"], output

    # Exercise both the recursive CAR and iterative CDR paths in the
    # resident compiler, then share that cycle across a deep graph.
    output = run("""(in-package :egcl.xc)
(let* ((w (session-world (resident-session))) (pair (cons 7 8)) (tree pair))
  (setf (car pair) pair)
  (validate-expansion w pair)
  (setf (cdr pair) pair)
  (dotimes (i 32) (setq tree (cons tree tree)))
  (validate-expansion w tree)
  (and (eq (car pair) pair) (eq (cdr pair) pair) (eq (car tree) (cdr tree))))
""")
    assert output[-1] == "T", output

    # Check the exact EMG1 payload across the inline cutoff and copy
    # boundaries, including the prefix already written before growth.
    output = run("""(in-package :egcl.xc)
(let ((w (session-world (resident-session))))
  (loop for n in '(0 1 15 16 17 4095 4096 4097 8193)
        collect
        (let ((v (make-array n :element-type '(unsigned-byte 8))))
          (dotimes (i n) (setf (aref v i) (logand (+ i 127) 255)))
          (let* ((data (encode-metadata w v (make-hash-table :test #'equal)))
                 (graph (vector v 37 v (make-array 32 :element-type '(unsigned-byte 8)
                                                   :initial-element 241)))
                 (wire (encode-metadata w graph (make-hash-table :test #'equal)))
                 (nodes (decode-metadata nil wire 0 (length wire) (metadata-high-bytes)
                                         (make-array 1 :adjustable t :fill-pointer 0)))
                 (copy (materialize-literal w nodes t)))
            (assert (eq (aref copy 0) (aref copy 2)))
            (assert (equalp graph copy))
            (fasl-checksum data)))))
""")
    checks = []
    for n in (0, 1, 15, 16, 17, 4095, 4096, 4097, 8193):
        record = b"EMG1" + (1).to_bytes(4, "little") + bytes([12]) + n.to_bytes(4, "little")
        checks.append(str(zlib.adler32(record + bytes((i + 127) % 256 for i in range(n)))))
    assert output[-1] == "(" + " ".join(checks) + ")", output

    # Exercise the adjustable encoder output without packing it first.
    output = run("""(in-package :egcl.xc)
(let* ((w (session-world (resident-session)))
       (names (make-array 16 :adjustable t :fill-pointer 0))
       (ids (make-hash-table :test #'equal)) (high (metadata-high-bytes)))
  (flet ((action (homes)
           (let* ((core (make-core-function :homes homes :operations '((1 :copy 0 1))))
                  (body (vector #(:copy :other-data) (fasl-core-fields core)))
                  (form (list :function :private-name (vector body)))
                  (data (encode-metadata w (fasl-program form) ids)))
             (decode-metadata nil data 0 (length data) high names))))
    (let ((a (action 2)) (b (action 1)))
      (check-fasl-core a 1 high)
      (list (handler-case (progn (check-fasl-core b 1 high) nil) (error () t))
            (coerce (aref (aref (aref (materialize-literal w a t) 2) 0) 0) 'list)))))
""")
    assert output[-1] == "(T (:COPY :OTHER-DATA))", output

    # A method descriptor takes four fields even when qualifiers are NIL.
    # LIST must not escape its group, consume the wrong number of fields,
    # or cross the body boundary. Check the wire program independently.
    output = run("""(in-package :egcl.xc)
(let* ((w (session-world (resident-session)))
       (root (fasl-program (list :method '(inspect nil (panel) (x)) #(1 2))))
       (code (aref root 1)))
  (flet ((valid ()
           (let* ((data (encode-metadata w root (make-hash-table :test #'equal)))
                  (names (make-array 16 :adjustable t :fill-pointer 0))
                  (nodes (decode-metadata nil data 0 (length data) (metadata-high-bytes) names)))
             (handler-case (check-fasl-program nodes 2) (error () nil)))))
    (list (coerce code 'list) (valid)
          (progn (setf (aref code 4) 19) (valid))
          (progn (setf (aref code 4) 20 (aref code 5) 0) (valid)))))
""")
    assert output[-1] == "((0 1 2 3 20 32 32 71) :METHOD NIL NIL)", output

    # Fill four complete entry pages from ordered keys. Keep self-references
    # through GC, then reuse a deleted slot and force ordinary table growth.
    output = run("""(in-package :egcl.xc)
(let ((w (session-world (resident-session)))
      (nodes (make-array 1025)) (edges (make-array 2048 :initial-element 0)))
  (dotimes (i 1024)
    (setf (aref nodes (1+ i)) (- i 512) (aref edges (+ i i)) (1+ i)))
  (loop for test in '(eq eql equal equalp) for id from 0 collect
    (progn
      (setf (aref nodes 0) (list :table id edges))
      (let ((table (materialize-literal w nodes)))
        (progn (egcl-ext:gc) nil)
        (and (eq test (hash-table-test table))
             (loop for k from -512 below 512 always (eq table (gethash k table)))
             (remhash -1 table)
             (progn (setf (gethash 512 table) 7 (gethash 513 table) 8) t)
             (= 1025 (hash-table-count table)) (= 7 (gethash 512 table))
             (= 8 (gethash 513 table)) (not (gethash -1 table))
             (eq table (gethash -512 table)))))))
(let ((w (session-world (resident-session))))
  (loop for key in '(0 -1 :bad) collect
    (handler-case
        (progn (materialize-literal w (vector '(:table 1 #(1 0 2 0)) 0 key) t) nil)
      (error () t))))
""")
    assert output[-2:] == ["(T T T T)", "(T T T)"], output

    # Simulate a detached entry without mutating a protected package.
    output = run("""(in-package :egcl.xc)
(let* ((w (session-world (resident-session)))
       (name "EGCL-REINTERN-ON-LOAD")
       (node (list :keyword name nil)))
  (flet ((resolve () (materialize-literal w (vector node) t)))
    (let* ((old (resolve)) (same (resolve)))
      (setf (gethash name (world-keywords w)) (make-symbol name))
      (let ((new (resolve)))
        (list (eq old same) (eq old new)
              (eq new (find-symbol name "KEYWORD"))
              (eq new (gethash name (world-keywords w))))))))
""")
    assert output[-1] == "(T T T T)", output

    # Start a fresh process without source. Keep two generations alive
    # across nursery collections and optimize the original by identity.
    source = work / "retained.lisp"
    source.write_text("(defun retained (n) (if n (+ n (abs -2)) '#:private))")
    run('(compile-file "retained.lisp")')
    source.unlink()
    assert run("""
(load "retained.fasl")
(defparameter *first* #'retained)
(load "retained.fasl")
(progn (egcl-ext:gc) nil)
(let ((old (egcl.xc::loaded-core *first*)))
  (setf (car (egcl.xc::core-function-operations old)) nil))
(multiple-value-bind (core pools) (egcl.xc::loaded-core *first*)
  (let* ((machine (egcl.xc::build-selected-ssa core 1 1))
         (bytes (coerce (egcl.xc::emit-selected-stack machine) 'simple-vector))
         (optimized (egcl-prim:install-code bytes pools)))
    (list (eq *first* #'retained)
          (eq (funcall *first* nil) (retained nil))
          (eq (funcall *first* nil) (funcall optimized nil))
          (funcall optimized 40))))
""") == ["T", "*FIRST*", "T", "NIL", "NIL", "(NIL NIL T 42)"]

    # An interactive DEFUN has no FASL. Keep its private literal and
    # links through redefinition, then run assigned T2 for the old body.
    assert run("""
(defun interactive-old (n) (if n (+ n (abs -2)) '#:private))
(defparameter *interactive-old* #'interactive-old)
(defun interactive-old (n) (if n (- n 2) '#:private))
(progn (egcl-ext:gc) nil)
(let ((old (egcl.xc::loaded-core *interactive-old*)))
  (setf (car (egcl.xc::core-function-operations old)) nil))
(multiple-value-bind (core pools) (egcl.xc::loaded-core *interactive-old*)
  (let* ((machine (egcl.xc::build-assigned-machine core 1 1))
         (bytes (coerce (#+arm64 egcl.xc::emit-assigned-aarch64
                         #-arm64 egcl.xc::emit-assigned-x64 machine) 'simple-vector))
         (optimized (egcl-prim:install-code bytes pools)))
    (list (egcl.xc::core-function-name core)
          (eq (funcall *interactive-old* nil) (interactive-old nil))
          (eq (funcall *interactive-old* nil) (funcall optimized nil))
          (funcall optimized 40) (interactive-old 40))))
""") == ["INTERACTIVE-OLD", "*INTERACTIVE-OLD*", "INTERACTIVE-OLD",
        "NIL", "NIL", "(INTERACTIVE-OLD NIL T 42 38)"]

    for name, message in [("ASDF/UPGRADE::ASDF-VERSION", "no retained Core"),
                          ("NO-SUCH-FUNCTION", "unknown linked definition")]:
        p = subprocess.run([binary], cwd=work, env=dict(env, EGCL_FORCE_T2=name),
                           text=True, input="42\n", capture_output=True, timeout=90)
        assert p.returncode != 0 and not p.stdout and message in p.stderr, p

    output = run('''(asdf:asdf-version)
(values (+ 2
  3) 42) (namestring *default-pathname-defaults*)
:quit
(error "unreachable")
''')
    assert output == ['"3.3.7"', '5', '42', f'"{directory}/"'], output
    output = run('''(defun bump (x) (+ x 1))
(progn (bump 1) (bump 41))
(list * ** (typep (random 5) 'fixnum))
''')
    assert output == ["BUMP", "42", "(42 BUMP T)"], output
    output = run(r"""(let ((h (make-hash-table :test #'equalp)))
  (setf (gethash '("Sun") h) 42)
  (gethash (list (vector #\s #\U #\N)) h))
""")
    assert output == ["42", "T"], output
    # Independent string keys must still match after the table grows.
    output = run("""(let ((h (make-hash-table :test #'equal :size 1))
      (s "Héλ🌲-a-long-name-that-wraps-the-hash"))
  (setf (gethash "" h) 2 (gethash s h) 40)
  (dotimes (i 64) (setf (gethash i h) i))
  (list (+ (gethash (make-string 0) h) (gethash (copy-seq s) h))
        (gethash (string-upcase s) h)))
""")
    assert output == ["(42 NIL)"], output
    # The largest supported size hint used to overflow a single entry
    # vector's 32-bit word count. A miss must tolerate an absent page.
    output = run("""(let ((h (make-hash-table :size 2147483648)))
  (setf (gethash 0 h) 42 (gethash 2147483647 h) 99)
  (list (hash-table-size h) (gethash 0 h) (gethash 2147483647 h)
        (gethash 1000000 h :absent) (hash-table-count h)))
""")
    assert output == ["(2147483648 42 99 :ABSENT 2)"], output
    # Bounded EQUAL hashing cannot see the final element, so entry 256
    # links back across a page boundary to entry 255.
    output = run("""(let ((h (make-hash-table :test 'equal :size 512)))
  (dotimes (i 257) (setf (gethash (list 1 2 3 4 5 6 7 i) h) i))
  (list (remhash '(1 2 3 4 5 6 7 255) h)
        (gethash '(1 2 3 4 5 6 7 255) h :gone)
        (gethash '(1 2 3 4 5 6 7 256) h)
        (gethash '(1 2 3 4 5 6 7 254) h)))
""")
    assert output == ["(T :GONE 256 254)"], output
    # An empty bucket and a miss at the end of a collision chain both
    # return the default. A NIL value in slot zero is still present.
    output = run("""(let ((h (make-hash-table :test 'equal))
      (a '(1 2 3 4 5 6 7 a)) (b '(1 2 3 4 5 6 7 b)) (c '(1 2 3 4 5 6 7 c)))
  (let ((empty (multiple-value-list (gethash a h :empty))))
    (setf (gethash a h) nil (gethash b h) 20)
    (list empty (multiple-value-list (gethash c h :missing))
          (multiple-value-list (gethash a h :wrong))
          (remhash b h) (remhash b h)
          (multiple-value-list (gethash a h :wrong)) (hash-table-count h))))
""")
    assert output == ["((:EMPTY NIL) (:MISSING NIL) (NIL T) T NIL (NIL T) 1)"], output
    # Exercise hole reuse, growth and enumeration.
    output = run("""(let ((h (make-hash-table :size 1024)) (total 0))
  (dotimes (i 1024) (setf (gethash i h) i))
  (dolist (i '(0 255 256 511 512 1023)) (assert (remhash i h)))
  (dolist (i '(512 0 255 511 1023 256)) (setf (gethash i h) i))
  (setf (gethash 1024 h) 1024)
  (maphash (lambda (k v) (assert (= k v)) (incf total v)) h)
  (list (hash-table-size h) total (hash-table-count (clrhash h))
        (gethash 256 h :gone) (progn (setf (gethash nil h) 5) (gethash nil h))))
""")
    assert output == ["(2048 524800 0 :GONE 5)"], output
    output = run("""(defgeneric demo (x))
(list (type-of *) (eq * (fdefinition 'demo)) (typep * 'generic-function) (typep * 'standard-object))
(defmethod demo :before ((x integer)) x)
(list (type-of *) (typep * 'method) (method-qualifiers *) (eq * (find-method #'demo '(:before) (list (find-class 'integer)))))
(defmethod demo ((x integer)) (+ x 1))
(list (method-qualifiers *) (eq * (find-method #'demo nil (list (find-class 'integer)))) (demo 41))
(find-method #'demo nil (list (find-class 'string)) nil)
(defmethod classify ((m method)) :method)
(defmethod classify ((m generic-function)) :generic)
(list (classify *) (classify #'classify))
(defun captured () 1)
(defparameter *old* #'captured)
(defun captured () 2)
(list (funcall *old*) (captured))
""")
    assert output == [
        "#<STANDARD-GENERIC-FUNCTION>", "(STANDARD-GENERIC-FUNCTION T T T)",
        "#<STANDARD-METHOD>", "(STANDARD-METHOD T (:BEFORE) T)",
        "#<STANDARD-METHOD>", "(NIL T 42)", "NIL",
        "#<STANDARD-METHOD>", "#<STANDARD-METHOD>", "(:METHOD :GENERIC)",
        "CAPTURED", "*OLD*", "CAPTURED", "(1 2)",
    ], output
    output = run("""(list array-dimension-limit array-total-size-limit)
(list cl:char-code-limit (constantp 'char-code-limit) (char-code (code-char (1- char-code-limit))))
(list (endp nil) (endp '(1 . 2))
      (handler-case (endp 17) (type-error (c) (type-error-datum c))))
""")
    assert output == ["(4294967294 4294967294)", "(1114112 T 1114111)", "(T NIL 17)"], output

    output = run("""(define-condition my-reader-error (simple-error reader-error) ())
(handler-case (error 'my-reader-error :stream *standard-input* :format-control "bad")
  (reader-error (c) (list (typep c 'parse-error) (typep c 'stream-error) (eq (stream-error-stream c) *standard-input*))))
(handler-case (error 'program-error) (program-error () 42))
""")
    assert output[-2:] == ["(T T T)", "42"], output

    # Read through the public reader, the REPL and a source-free FASL.
    output = run("""(egcl-prim:single-bits (read-from-string "-0.0E0"))
(egcl-prim:single-bits 1.000000059604644775390625s0)
(egcl-prim:single-bits 1.000000059604644775390626f0)
(egcl-prim:single-bits 1.000000178813934326171875f0)
(egcl-prim:double-low 5d-324)
(egcl-prim:double-high 1.7976931348623157L308)
(let ((*read-default-float-format* 'double-float))
  (egcl-prim:double-low (read-from-string "0.1")))
""")
    assert output == ["2147483648", "1065353216", "1065353217", "1065353218",
                      "1", "2146435071", "2576980378"], output
    output = run("""-0.0d0
5d-324
1.7976931348623157d308
(format nil "~A ~S" 1.5s0 1.d0)
(let ((*read-default-float-format* 'double-float))
  (format nil "~S ~S" 0.1f0 0.1d0))
(egcl-prim:single-bits (read-from-string (format nil "~S" -0.0f0)))
(egcl-prim:double-low (read-from-string (format nil "~A" 0.1d0)))
""")
    assert output == ["-0.0d0", "5.0d-324", "1.7976931348623157d308",
                      '"1.5 1.0d0"', '"0.1f0 0.1"', "2147483648", "2576980378"], output
    output = run("""(defmacro splice-values (forms) ``(1 ,,@forms . 5))
(splice-values ())
(splice-values ((+ 1 1) 3 4))
""")
    assert output[-2:] == ["(1 . 5)", "(1 2 3 4 . 5)"], output
    output = run("""(loop while t do (return 42))
(+ 2 (loop while t do (return 40)))
(multiple-value-list (loop while t do (return (values 1 2))))
(block nil (loop while t do (return 1)) 42)
(loop for i below 5 do (when (= i 2) (return i)) finally (return 8))
(dotimes (i 5) (when (= i 2) (return i)))
(loop while nil do (return 1))
""")
    assert output == ["42", "42", "(1 2)", "42", "2", "2", "NIL"], output
    # A rank-one array's capacity can exceed its active sequence length.
    output = run("""(let ((a (make-array 4 :fill-pointer 1 :initial-element 0)))
  (list (array-dimensions a) (length a) (setf (row-major-aref a 3) 17)
        (row-major-aref a 3) (length a)))
(let ((a (make-array 2 :element-type '(unsigned-byte 8))) (i -1))
  (setf (row-major-aref a (incf i)) (+ i 255))
  (list (aref a 0) i))
(let ((s (make-string 2 :initial-element #\\a)))
  (setf (row-major-aref s 1) #\\λ)
  (list s (funcall #'row-major-aref s 0)))
""")
    assert output == ["((4) 1 17 17 1)", "(255 0)", '("aλ" #\\a)'], output
    output = run("""(let* ((a (make-array 3 :adjustable t :fill-pointer t :initial-element 1))
       (v (make-array '(2) :displaced-to a :displaced-index-offset 1))
       (w (make-array 1 :displaced-to v)))
  (vector-push-extend 2 a)
  (setf (aref w 0) 9)
  (multiple-value-bind (base offset) (array-displacement v)
    (list (eq a base) offset (aref a 1) (array-total-size v)
          (eq v (array-displacement w)) (multiple-value-list (array-displacement a)))))
(let* ((s (make-array 4 :element-type 'character :initial-element #\\a :fill-pointer 1))
       (v (make-array 3 :element-type 'character :displaced-to s :displaced-index-offset 1
                        :fill-pointer 2)))
  (setf (char v 0) #\\λ)
  (list v (char s 1) (length s) (array-total-size v)))
""")
    assert output == ["(T 1 9 2 T (NIL 0))", '("λa" #\\λ 1 3)'], output
    output = run("""(let ((xs (list 1 2)) (i -1))
  (list (setf (elt xs (incf i)) (+ 10 i)) i xs))
(let ((a (vector 1 2)) (b (list 3 4)))
  (rotatef (elt a 1) (elt b 0))
  (list (elt a 1) b))
(let ((a (make-array 4 :fill-pointer 1 :initial-element 0)))
  (list (handler-case (setf (elt a 1) 7) (type-error () :bounds))
        (aref a 1)))
(handler-case (elt (list 1) 1) (type-error () :bounds))
(defun sequence-kind (x)
  (declare (sequence x))
  (typep x 'sequence))
(list (sequence-kind nil) (sequence-kind "x") (typep 3 'sequence))
""")
    assert output == ["(10 0 (10 2))", "(3 (2 4))", "(:BOUNDS 0)", ":BOUNDS",
                      "SEQUENCE-KIND", "(T T NIL)"], output
    output = run("""(deftype scalar-char () 'character)
(deftype byte-alias () '(unsigned-byte 8))
(let* ((n 0) (a (make-array 3 :element-type 'byte-alias))
       (b (make-array 2 :element-type 'byte-alias :displaced-to a))
       (c (make-array 3 :element-type 'byte-alias :fill-pointer 1))
       (d (make-array 3 :element-type 'byte-alias :adjustable t)))
  (list (typep (progn (incf n) a) '(simple-array byte-alias (3))) n
        (typep b '(simple-array byte-alias (*))) (typep b '(array byte-alias 1))
        (typep c '(vector byte-alias 3)) (typep c '(simple-array * (*)))
        (typep d 'simple-array) (typep a '(simple-array t (*)))
        (typep "abc" '(simple-array scalar-char (*))) (typep "abc" '(vector scalar-char 2))
        (typep 3 '(simple-array * (*)))))
""")
    assert output == ["SCALAR-CHAR", "BYTE-ALIAS", "(T 1 NIL T T NIL NIL NIL T NIL NIL)"], output
    output = run("""(defun code-in-range (x) (typep x '(mod 1114112)))
(mapcar #'code-in-range '(-1 0 1114111 1114112 nil))
(locally (let ((x 0)) (declare (type (mod 1) x)) (typep x '(mod 1))))
""")
    assert output == ["CODE-IN-RANGE", "(NIL T T NIL NIL)", "T"], output
    derived = work / "derived.lisp"
    derived.write_text("""(deftype axis-index (&optional (limit 8))
  `(integer 0 (,limit)))
(deftype small-index () '(axis-index 4))
""")
    assert run('(progn (compile-file "derived.lisp") :compiled)\n') == [":COMPILED"]
    derived.unlink()
    output = run("""(load "derived.fasl")
(defun index-value (x y z)
  (declare (type small-index x) (type (integer 1) y) (type (or fixnum null) z))
  (list x y z))
(index-value 3 1 nil)
(list (typep 3 'small-index) (typep 4 'small-index)
      (typep 7 'axis-index) (typep 8 '(or null axis-index)))
""")
    assert output == ["T", "INDEX-VALUE", "(3 1 NIL)", "(T NIL T NIL)"], output
    output = run("""(defun byte-kinds (n)
  (list (typep n 'unsigned-byte) (typep n '(unsigned-byte))
        (typep n '(unsigned-byte *)) (typep n 'signed-byte)
        (typep n '(signed-byte)) (typep n '(signed-byte *))
        (typep n '(unsigned-byte 8)) (typep n '(signed-byte 8))))
(defun byte-sum (a b)
  (declare (type unsigned-byte a) (type signed-byte b))
  (+ a b))
(byte-sum 300 -1)
(byte-kinds -1)
(byte-kinds 0)
(byte-kinds 256)
(byte-kinds nil)
(defun dynamic-kind (n kind) (typep n kind))
(list (dynamic-kind 7 'unsigned-byte) (dynamic-kind -1 '(unsigned-byte *))
      (dynamic-kind -1 '(signed-byte)) (dynamic-kind nil 'signed-byte))
""")
    assert output == ["BYTE-KINDS", "BYTE-SUM", "299", "(NIL NIL NIL T T T NIL T)",
                      "(T T T T T T T T)", "(T T T T T T NIL NIL)",
                      "(NIL NIL NIL NIL NIL NIL NIL NIL)", "DYNAMIC-KIND", "(T NIL T NIL)"], output
    conditions = work / "conditions.lisp"
    conditions.write_text("""(defun recover ()
  (restart-case
      (handler-bind ((error (lambda (c) (declare (ignore c)) (invoke-restart 'retry))))
        (error "retry"))
    (retry () :recovered)))
(defun caught () (handler-case (error "bad") (error () :caught)))
""")
    assert run('(progn (compile-file "conditions.lisp") :compiled)') == [":COMPILED"]
    conditions.unlink()
    output = run('(load "conditions.fasl")\n(caught)\n(recover)\n')
    assert output == ["T", ":CAUGHT", ":RECOVERED"], output
    parent = work / "parent.lisp"
    parent.write_text("""(define-condition parent-error (error)
  ((reason :initarg :reason :reader error-reason :initform (+ 30 12)))
  (:report (lambda (c s) (format s "Reason ~D" (error-reason c)))))
""")
    assert run('(progn (compile-file "parent.lisp") :compiled)') == [":COMPILED"]
    parent.unlink()
    child = work / "child.lisp"
    child.write_text("(define-condition child-error (parent-error) ())\n")
    output = run("""(load "parent.fasl")
(handler-case (error 'parent-error) (parent-error (c) (error-reason c)))
(progn (compile-file "child.lisp") :compiled)
""")
    assert output == ["T", "42", ":COMPILED"], output
    child.unlink()
    output = run("""(load "parent.fasl")
(load "child.fasl")
(handler-case (error 'child-error) (parent-error (c) (error-reason c)))
(error-reason (make-condition 'child-error :reason 17))
""")
    assert output == ["T", "T", "42", "17"], output
    # Combine a loaded condition with one defined in this session. Both
    # parents contribute slots, and repeated construction reuses the class.
    output = run("""(load "parent.fasl")
(define-condition extra-error (error) ((detail :initarg :detail :reader error-detail)))
(let* ((spec '(and parent-error extra-error)) (c (make-condition spec :detail 9 :reason 5)))
  (list (typep c spec) (error-reason c) (error-detail c) (princ-to-string c)
        (eq (class-of c) (class-of (make-condition spec)))))
(typep (make-condition '(or extra-error type-error)) '(or extra-error type-error))
""")
    assert output == ["T", "EXTRA-ERROR", '(T 5 9 "Reason 5" T)', "T"], output
    output = run("""(macrolet ((local (&whole (name x y) a b)
                         (list 'quote (list name x y a b))))
  (local 1 2))""")
    assert output == ["(LOCAL 1 2 1 2)"], output
    # Defaults are computed at construction, including after a FASL
    # round trip. The subclass wins and explicit NIL suppresses a thunk.
    defaults = work / "defaults.lisp"
    defaults.write_text("""(defparameter *count-default* 0)
(defclass base-default ()
  ((x :initarg :x :reader read-x) (y :initarg :y :reader read-y))
  (:default-initargs :x (incf *count-default*) :y 'base))
(defclass child-default (base-default) () (:default-initargs :y 'child))
(defparameter *seen-default* nil)
(defmethod initialize-instance :after ((object child-default) &key y)
  (setq *seen-default* y))
""")
    assert run('(progn (compile-file "defaults.lisp") :compiled)') == [":COMPILED"]
    defaults.unlink()
    result = run("""(load "defaults.fasl")
*count-default*
(let ((v (make-instance 'child-default))) (list (read-x v) (read-y v) *seen-default*))
(list (read-x (make-instance 'child-default :x nil)) *count-default*)
(read-x (make-instance 'base-default))
(defclass base-default ()
  ((x :initarg :x :reader read-x) (y :initarg :y :reader read-y))
  (:default-initargs :x 88 :y 'base))
(read-x (make-instance 'child-default))
""")
    assert result == ["T", "0", "(1 CHILD CHILD)", "(NIL 1)", "2", "#<STANDARD-CLASS>", "88"], result
    for options in [":x 1 :x 2", ":x", "42 1"]:
        invalid = cli("--eval", f"(defclass invalid () () (:default-initargs {options}))")
        assert invalid.returncode == 1 and "PROGRAM-ERROR" in invalid.stderr, invalid

    # Bordeaux Threads supplies macros only when the platform lacks them.
    conditional = work / "conditional.lisp"
    conditional.write_text("""(defmacro fallback (name value)
  `(eval-when (:compile-toplevel :load-toplevel :execute)
     (unless (fboundp ',name)
       (defmacro ,name (x) (list '+ x ,value)))))
(fallback a-default 2)
(fallback a-default 9)
(defun use-default () (a-default 40))
""")
    assert run("""(progn (compile-file "conditional.lisp") (fboundp 'a-default))
(load "conditional.fasl")
(use-default)
(a-default 1)
(let ((v 42)) (defmacro capture () v))
(capture)
""") == ["NIL", "T", "42", "3", "CAPTURE", "42"]
    assert run("""(defmacro a-default (x) (declare (ignore x)) 17)
(load "conditional.fasl")
(a-default 1)
""") == ["A-DEFAULT", "T", "17"]

    words = run("""(defun word-p (x) (typep x '(unsigned-byte 64)))
(defun signed-word-p (x) (typep x '(signed-byte 64)))
(mapcar #'word-p '(0 -1 nil 18446744073709551615 18446744073709551616))
(mapcar #'signed-word-p '(-9223372036854775809 -9223372036854775808 9223372036854775807 9223372036854775808))
(deftype counter-word () '(unsigned-byte 64))
(defun counter-id (x) (declare (type counter-word x)) x)
(counter-id 18446744073709551615)
""")
    assert words == ["WORD-P", "SIGNED-WORD-P", "(T NIL NIL T NIL)", "(NIL T T NIL)",
                     "COUNTER-WORD", "COUNTER-ID", "18446744073709551615"], words

    # global-vars uses a symbol macro to access a symbol's value cell.
    (work / "global.lisp").write_text("""(define-symbol-macro glob (symbol-value 'glob))
(unless (boundp 'glob)
  (setf (symbol-value 'glob) 41)
  (define-symbol-macro glob (symbol-value 'glob)))
(defun global-read () glob)
""")
    globals_result = run("""(progn (compile-file "global.lisp") (macroexpand-1 'glob))
(load "global.fasl")
(global-read)
(incf glob)
(global-read)
(let ((glob 88)) glob)
(macroexpand-1 'glob)
""")
    assert globals_result == ["GLOB", "NIL", "T", "41", "42", "42", "88",
                              "(SYMBOL-VALUE (QUOTE GLOB))", "T"], globals_result

    assert run("""(let ((sum 0))
  (dotimes (i 4 (values sum i))
    (declare (type (integer 0 4) i))
    (incf sum i)))""") == ["6", "4"]

    assert run("""(defun free-decl (key)
  (let ((x 1)) (declare (type fixnum key)) (+ x key)))
(free-decl 41)""") == ["FREE-DECL", "42"]

    strings = run(r"""(coerce "0123456789abcdef" 'simple-base-string)
(defun as-string (s type) (coerce s type))
(as-string '(#\a #\b) '(simple-base-string 2))
(typep (coerce '(#\z) 'base-string) 'simple-base-string)
""")
    assert strings == ['"0123456789abcdef"', "AS-STRING", '"ab"', "T"], strings

    octets = run("""(deftype octs (&optional length) `(simple-array (unsigned-byte 8) (,(or length '*))))
(let ((v (coerce (map 'vector #'char-code "abc") 'octs)))
  (list (typep v '(octs 3)) (coerce v 'list) (eq v (coerce v '(octs 3)))))
""")
    assert octets == ["OCTS", "(T (97 98 99) T)"], octets
    assert run("""(let ((v (coerce '(97 98 99) '(simple-array (unsigned-byte 8) (*)))))
  (eq v (eval v)))
""") == ["T"]

    # Generated function names and RETURN-FROM must use the same package.
    (work / "pkg-test.lisp").write_text("""(defpackage :expansion-home (:use :cl))
(in-package :expansion-home)
(defmacro build-exit (&body body)
  `(defun ,(intern "EARLY-EXIT") () ,@body))
(build-exit (return-from early-exit 42))
""")
    package_result = run("""(let ((before *package*)) (compile-file "pkg-test.lisp") (eq *package* before))
(load "pkg-test.fasl")
(expansion-home::early-exit)
""")
    assert package_result == ["T", "T", "42"], package_result

    accessors = run("""(loop for x on '(1 2 3 4 5 6) by #'cdddr collect (car x))
(let ((f #'third)) (funcall f '(1 2 3)))
(let ((f #'rest)) (funcall f '(1 2 3)))
""")
    assert accessors == ["(1 4)", "3", "(2 3)"], accessors

    # The expander comes from another FASL. Its EVAL must see the
    # compiling file's constants before they enter the live image.
    (work / "eval-def.lisp").write_text("""(defmacro read-rounds (sym) (eval sym))
""")
    (work / "eval-use.lisp").write_text("""(eval-when (:compile-toplevel :load-toplevel :execute)
  (defconstant +round-count+ 12))
(defun test-rounds () (read-rounds +round-count+))
""")
    rounds = run("""(progn (compile-file "eval-def.lisp") (load "eval-def.fasl"))
(progn (compile-file "eval-use.lisp") (boundp '+round-count+))
(load "eval-use.fasl")
(test-rounds)
""")
    assert rounds == ["T", "NIL", "T", "12"], rounds

    methods = work / "methods.lisp"
    methods.write_text("""(defclass panel () ((x :initarg :x :accessor panel-x)))
(defgeneric inspect-panel (p))
(defmethod inspect-panel ((p panel)) (panel-x p))
(defmethod inspect-panel :around ((p panel)) (1+ (call-next-method)))
(defparameter *panel* (make-instance 'panel :x 40))
(defparameter *at-load* (inspect-panel *panel*))
""")
    assert run('(progn (compile-file "methods.lisp") :compiled)') == [":COMPILED"]
    methods.unlink()
    output = run("""(load "methods.fasl")
*at-load*
(setf (panel-x *panel*) 41)
(inspect-panel *panel*)
(defparameter *saved-inspect* #'inspect-panel)
(progn (defmethod inspect-panel ((p panel)) 99) (funcall *saved-inspect* *panel*))
""")
    assert output == ["T", "41", "41", "42", "*SAVED-INSPECT*", "100"], output
    output = run("""(load "methods.fasl")
(defparameter *old-panel* *panel*)
(defparameter *panel-class* (find-class 'panel))
(setf (panel-x *old-panel*) 23)
(load "methods.fasl")
(eq *panel-class* (class-of *old-panel*))
(eq *panel-class* (find-class 'panel))
(inspect-panel *old-panel*)
""")
    assert output == ["T", "*OLD-PANEL*", "*PANEL-CLASS*", "23", "T", "T", "T", "24"], output
    init = work / "initialize.lisp"
    shutil.copyfile(here.parent / "selfhost/initialize.lisp", init)
    assert run('(progn (compile-file "initialize.lisp") :compiled)') == [":COMPILED"]
    init.unlink()
    output = run("""(defparameter *init* #'initialize-instance)
(load "initialize.fasl")
(main)
(typep *init* 'generic-function)
(let ((m (make-instance 'meter))) (funcall *init* m :delta 4) (reading m))
""")
    assert output == ["*INIT*", "T",
                      "(:INVALID 13 22 (:AROUND NIL :DEFAULT :AFTER :DONE :AROUND NIL :AFTER :DONE))",
                      "T", "14"], output
    constants = work / "constants.lisp"
    constants.write_text("""(defconstant +unit+ 7)
(defconstant +answer+ (* 6 +unit+))
(defconstant +empty+ nil)
(defconstant +known+ (constantp '+unit+))
(defun use-answer () (list +answer+ +empty+ +known+))
""")
    output = run("""(progn (compile-file "constants.lisp") :compiled)
(list (constantp '+answer+) (boundp '+answer+))
""")
    assert output == [":COMPILED", "(NIL NIL)"], output
    constants.unlink()
    output = run("""(load "constants.fasl")
(use-answer)
(list (constantp '+answer+) (symbol-value '+answer+) +answer+
      (boundp '+empty+) (constantp '+empty+))
(load "constants.fasl")
(defconstant +direct+ 23)
(list (boundp '+direct+) (symbol-value '+direct+))
""")
    assert output == ["T", "(42 NIL T)", "(T 42 42 T T)", "T", "+DIRECT+", "(T 23)"], output
    points = work / "points.lisp"
    points.write_text("""(eval-when (:compile-toplevel :load-toplevel :execute)
  (defclass point () ((x :initarg :x))))
(defconstant +origin+ (if (boundp '+origin+) (symbol-value '+origin+)
                          (make-instance 'point :x 9)))
(defconstant +coordinate+ (slot-value +origin+ 'x))
(defun origin () +origin+)
""")
    assert run("""(progn (compile-file "points.lisp") (boundp '+origin+))
""") == ["NIL"]
    points.unlink()
    output = run("""(load "points.fasl")
(list (constantp '+origin+) (eq (origin) +origin+) (slot-value (origin) 'x) +coordinate+)
(defparameter *saved-origin* (origin))
(load "points.fasl")
(eq *saved-origin* (origin))
""")
    assert output == ["T", "(T T 9 9)", "*SAVED-ORIGIN*", "T", "T"], output
    # Loading the same vector literal twice preserves the first object.
    # A distinct payload in a separately compiled FASL must still fail.
    for stem, last in (("original", 2), ("changed", 3)):
        (work / f"{stem}.lisp").write_text(f"(defconstant +table+ #(1 {last}))")
        assert run(f'(progn (compile-file "{stem}.lisp") :ok)') == [":OK"]
    result = subprocess.run([binary], cwd=work, env=env, text=True, capture_output=True,
                            timeout=30, input="""(load "original.fasl")
(defparameter *saved* (symbol-value '+table+))
(load "original.fasl")
(eq *saved* (symbol-value '+table+))
(load "changed.fasl")
(eq *saved* (symbol-value '+table+))
""")
    assert result.returncode == 0 and "Incompatible redefinition" in result.stderr, result
    assert result.stdout.splitlines() == ["T", "*SAVED*", "T", "T", "T"], result
    output = run("""(let ((v (make-array 4 :element-type '(unsigned-byte 8)
                            :initial-contents '(0 127 128 255))))
  (with-open-file (s "packed" :direction :output :element-type '(unsigned-byte 8))
    (eq v (write-sequence v s))))
(with-open-file (s "packed" :element-type '(unsigned-byte 8))
  (let ((v (make-array 6 :element-type '(unsigned-byte 8) :initial-element 9)))
    (list (read-byte s) (read-sequence v s :start 1 :end 3)
          (file-position s) (read-sequence v s :start 3)
          (read-sequence v s :start 2) (coerce v 'list))))
""")
    assert output == ["T", "(0 3 3 4 2 (9 127 128 255 9 9))"], output
    assert (work / "packed").read_bytes() == bytes([0, 127, 128, 255])
    # Check both sides of the Adler reduction boundary, the largest
    # byte sum, and carry across successive blocks with a partial tail.
    block = 65536
    payloads = [b"\xff" * n for n in (0, 1, block - 1, block, block + 1, 2 * block)]
    payloads.append(bytes(range(256)) * 513 + b"tail")
    forms = []
    for i, data in enumerate(payloads):
        (work / f"block-{i}").write_bytes(data)
        forms.append(f"""(with-open-file (s "block-{i}" :element-type '(unsigned-byte 8))
  (let ((v (make-array {len(data)} :element-type '(unsigned-byte 8))))
    (assert (= (read-sequence v s) {len(data)}))
    (egcl.xc::fasl-checksum v)))""")
    # An adjustable input's fill pointer excludes unused capacity.
    forms.append("""(egcl.xc::fasl-checksum
  (make-array 70000 :adjustable t :fill-pointer 65537 :initial-element 255))""")
    output = run("\n".join(forms) + "\n")
    assert output == [str(zlib.adler32(data)) for data in [*payloads, b"\xff" * 65537]], output
    # Section lengths, standalone counts and octets share one packed buffer.
    # Exclude spare capacity from both the section table and its contents.
    output = run("""(let ((parts (make-array 8 :adjustable t :fill-pointer 0)))
  (assert (zerop (length (egcl.xc::pack-fasl-sections parts))))
  (vector-push-extend (make-array 9 :adjustable t :fill-pointer 2 :initial-element 255) parts)
  (vector-push-extend 16909060 parts)
  (vector-push-extend #() parts)
  (coerce (egcl.xc::pack-fasl-sections parts) 'list))
""")
    assert output == ["(2 0 0 0 255 255 4 3 2 1 0 0 0 0)"], output
    # The T1 object path copies simple octets across bounded chunks.
    output = run("""(let* ((v (make-array 8193 :element-type '(unsigned-byte 8)
                                      :initial-element 17))
       (parts (vector 1 v 2)))
  (setf (aref v 4095) 128 (aref v 4096) 129 (aref v 8192) 255)
  (let ((out (egcl.xc::pack-fasl-sections parts)))
    (setf (aref v 0) 42)
    (list (length out) (aref out 0) (aref out 4) (aref out 5)
          (aref out 8) (aref out 4103) (aref out 4104)
          (aref out 8200) (aref out 8201))))
""")
    assert output == ["(8205 1 1 32 17 128 129 255 2)"], output
    # Adjustable metadata has spare capacity. A displaced section has
    # its own start, even when it shares the same backing buffer.
    output = run("""(let* ((v (make-array 9000 :element-type '(unsigned-byte 8)
                                      :adjustable t :fill-pointer 8193 :initial-element 11))
       (view (make-array 3 :element-type '(unsigned-byte 8)
                           :displaced-to v :displaced-index-offset 4095)))
  (setf (aref v 4095) 128 (aref v 4096) 129 (aref v 8192) 255 (aref v 8193) 99)
  (let ((out (egcl.xc::pack-fasl-sections (vector v view))))
    (setf (aref v 4095) 0)
    (list (length out) (aref out 0) (aref out 1)
          (aref out 4099) (aref out 4100) (aref out 8196)
          (aref out 8197) (aref out 8201) (aref out 8202) (aref out 8203))))
""")
    assert output == ["(8204 1 32 128 129 255 3 128 129 11)"], output
    # Exercise the wire codec independently of opcode arities. Check the
    # immediate cutoff, shared private labels and dictionary overflow.
    output = run("""(in-package :egcl.xc)
(let* ((label (make-symbol "L")) (op (list 32767 :label label 32768 label -1))
       (fields (fasl-core-fields (make-core-function :operations (list op))))
       (words (aref fields 4)))
  (list (length (cdr words))
        (equal (coerce (fasl-core-words (car words) (cdr words)) 'list)
               (cons (length op) op))))
(let* ((op (loop for i from 32768 below 65537 collect i))
       (fields (fasl-core-fields (make-core-function :operations (list op)))))
  (list (simple-vector-p (aref fields 4)) (length (aref fields 4))))
""")
    assert output[-2:] == ["(4 T)", "(T 32770)"], output
    # Bounded copies include overlap, exact ends and failure without mutation.
    output = run("""(let ((v (make-array 4097 :element-type '(unsigned-byte 8) :initial-element 1)))
  (setf (aref v 0) 42)
  (list (eq v (egcl-prim:copy-octets v 1 v 0 4096))
        (aref v 1) (aref v 2)
        (eq v (egcl-prim:copy-octets v 4097 v 4097 0))
        (egcl-prim:copy-octets v 0 v 0 4097)
        (egcl-prim:copy-octets v 0 v 2 4096)
        (egcl-prim:copy-octets v 2 v 0 4096)
        (egcl-prim:copy-octets v -1 v 0 1)
        (egcl-prim:copy-octets v 0 #(1) 0 1)
        (aref v 0)))
""")
    assert output == ["(T 42 1 T NIL NIL NIL NIL NIL 42)"], output
    # Check byte order, unaligned access across a block boundary, and
    # that the logical end excludes the backing allocation's padding.
    output = run("""(let ((v (make-array 17 :element-type '(unsigned-byte 8) :initial-element 0))
      (a (make-array 2 :element-type '(unsigned-byte 8) :adjustable t)))
  (setf (aref v 15) 52 (aref v 16) 18)
  (list (egcl-prim:u16le v 0) (egcl-prim:u16le v 14) (egcl-prim:u16le v 15)
        (egcl-prim:u16le v 16) (egcl-prim:u16le v -1) (egcl-prim:u16le v nil)
        (egcl-prim:u16le a 0) (egcl-prim:u16le #(1 2) 0)))
""")
    assert output == ["(0 13312 4660 NIL NIL NIL NIL NIL)"], output
    # Chaining a partial block must respect the exact range and seed.
    output = run("""(let ((v (make-array 65537 :element-type '(unsigned-byte 8) :initial-element 255)))
  (list (egcl-prim:adler32-block v 1 65537 305419896)
        (egcl-prim:adler32-block v 65537 65537 4294967295)))
""")
    seed = 305419896
    assert output == [f"({zlib.adler32(bytes([255]) * block, seed)} 4294967295)"], output
    # Distinct bytes expose misplaced weights even when the byte sum
    # matches. Chain complete and partial rows from an unaligned start.
    output = run("""(let ((v (make-array 65558 :element-type '(unsigned-byte 8))))
  (dotimes (i (length v)) (setf (aref v i) (mod (+ (* 37 i) (floor i 17)) 256)))
  (egcl-prim:adler32-block v 65539 65558
    (egcl-prim:adler32-block v 3 65539 305419896)))
""")
    varied = bytes((37 * i + i // 17) % 256 for i in range(3, 65558))
    assert output == [str(zlib.adler32(varied, seed))], output
    rejected = ["v -1 1 1", "v 8 7 1", "v 65537 65538 1", "v 0 65537 1",
                "v 0 1 -1", "v 0 1 4294967296", "v nil 1 1", "#(0) 0 1 1"]
    forms = [f"(egcl-prim:adler32-block {args})" for args in rejected]
    output = run(f"""(let ((v (make-array 65537 :element-type '(unsigned-byte 8))))
  (values {' '.join(forms)}))
""")
    assert output == ["NIL"] * len(rejected), output
    octets = work / "octets.lisp"
    octets.write_text("""(deftype octet-alias () '(unsigned-byte 8))
(defconstant +bytes+ (make-array 4 :element-type 'octet-alias :initial-contents '(0 127 128 255)))
(defun lookup-byte (i) (aref +bytes+ i))
""")
    assert run('(progn (compile-file "octets.lisp") :compiled)') == [":COMPILED"]
    octets.unlink()
    output = run("""(load "octets.fasl")
(list (typep +bytes+ '(vector (unsigned-byte 8))) (coerce +bytes+ 'list) (lookup-byte 2))
""")
    assert output == ["T", "(T (0 127 128 255) 128)"], output
    tables = work / "tables.lisp"
    tables.write_text("""(defconstant +reverse-map+
  (let ((table (make-hash-table :test 'equalp)))
    (setf (gethash 955 table) 42 (gethash -1 table) table)
    table))
(defun lookup-code (i) (gethash i +reverse-map+))
""")
    assert run('(progn (compile-file "tables.lisp") :compiled)') == [":COMPILED"]
    tables.unlink()
    output = run("""(load "tables.fasl")
(list (hash-table-test +reverse-map+) (eq +reverse-map+ (gethash -1 +reverse-map+)) (lookup-code 955))
""")
    assert output == ["T", "(EQUALP T 42)"], output
    # Packed table entries include both u16 boundaries and share the
    # table itself. One wider value requires the general graph encoding.
    packed = work / "packed.lisp"
    packed.write_text("""(defconstant +packed+
  (let ((a (make-hash-table :test 'equalp)) (b (make-hash-table :test 'eql)))
    (setf (gethash 65535 a) 0 (gethash 0 a) 65535 (gethash 1 b) 65536)
    (vector a a b)))
""")
    assert run('(progn (compile-file "packed.lisp") :compiled)') == [":COMPILED"]
    packed.unlink()
    assert bytes.fromhex("14 03 04000000 0000 ffff ffff 0000") in (work / "packed.fasl").read_bytes()
    output = run("""(load "packed.fasl")
(let ((a (aref +packed+ 0)))
  (list (eq a (aref +packed+ 1)) (hash-table-test a) (hash-table-count a)
        (gethash 0 a) (gethash 65535 a) (gethash 1 (aref +packed+ 2))))
""")
    assert output == ["T", "(T EQUALP 2 65535 0 65536)"], output
    codes = work / "codes.lisp"
    codes.write_text("""(deftype unicode-char () 'character)
(deftype unicode-string () '(vector unicode-char *))
(defparameter *decoded* (map 'unicode-string #'code-char '(65 955)))
(defun new-string (n) (make-string n :element-type 'unicode-char :initial-element #\\a))
(defun encode-chars (xs) (mapcar #'char-code xs))
(defun decode-chars (xs) (mapcar #'code-char xs))
""")
    assert run('(progn (compile-file "codes.lisp") :compiled)') == [":COMPILED"]
    codes.unlink()
    output = run("""(load "codes.fasl")
*decoded*
(new-string 3)
(encode-chars (decode-chars '(65 955)))
""")
    assert output == ["T", '"Aλ"', '"aaa"', "(65 955)"], output
    long_list = work / "long-list.lisp"
    long_list.write_text("(defparameter *large-data* '(" + "7 " * 24000 + "))\n")
    assert run('(progn (compile-file "long-list.lisp") :compiled)') == [":COMPILED"]
    long_list.unlink()
    assert run('(load "long-list.fasl")\n(length *large-data*)') == ["T", "24000"]
    writer = work / "writer.lisp"
    writer.write_text("""(defun item-head (xs) (car xs))
(defun (setf item-head) (v xs) (setf (car xs) v))
""")
    assert run('(progn (compile-file "writer.lisp") :compiled)\n') == [":COMPILED"]
    writer.unlink()
    consumer = work / "use-writer.lisp"
    consumer.write_text("""(defun write-head (xs v)
  (setf (item-head xs) 0)
  (setf (item-head xs) v))
(defun sibling-links ()
  (list (lambda (n) (signum (signum n)))
        (lambda (n) (1+ (1+ n)))))
""")
    assert run("""(load "writer.fasl")
(progn (compile-file "use-writer.lisp") :compiled)
""") == ["T", ":COMPILED"]
    consumer.unlink()
    output = run("""(load "writer.fasl")
(load "use-writer.fasl")
(defun link-count (fn) (length (aref (nth-value 1 (egcl.xc::loaded-core fn)) 0)))
(list (link-count #'write-head) (mapcar #'link-count (sibling-links)))
(mapcar (lambda (fn) (funcall fn -4)) (sibling-links))
(let ((xs (list 1))) (list (write-head xs 7) (item-head xs)))
(defun (setf item-head) (v xs) (setf (car xs) (1+ v)))
(let ((xs (list 1))) (list (write-head xs 7) (item-head xs)))
""")
    assert output[:6] == ["T", "T", "LINK-COUNT", "(1 (1 1))", "(-1 -2)", "(7 7)"], output
    assert output[-1] == "(8 8)", output
    output = run("""(list -4/6 +8/2 0/7 #xA/B #2r-11/101)
(let ((*read-base* 16)) (read-from-string "a/10"))
(list (symbolp '|1/2|) (symbolp '1/FOO))
""")
    assert output == ["(-2/3 4 0 10/11 -3/5)", "5/8", "4", "(T T)"], output
    literals = work / "literals.lisp"
    literals.write_text("""(defun literal-words ()
  (list most-negative-fixnum most-positive-fixnum 1/2 (car '(-4/6))
        (egcl-prim:single-bits -0.0f0)
        (egcl-prim:double-low 0.1d0)
        (egcl-prim:single-bits (car '(1.5f0)))
        (egcl-prim:double-high (aref #(-0.0d0) 0))))
""")
    assert run('(progn (compile-file "literals.lisp") :compiled)\n') == [":COMPILED"]
    literals.unlink()
    assert run('(load "literals.fasl") (literal-words)\n') == [
        "T", "(-4611686018427387904 4611686018427387903 1/2 -2/3 2147483648 2576980378 1069547520 2147483648)"
    ]

    # Load native modifier binders without source or a live compiler session.
    provider = work / "modifier.lisp"
    provider.write_text("""(declaim (special *modifier-value*))
(defun same-member (x xs) (member x xs :test #'eq))
(define-setf-expander alias-place (place &environment env) (get-setf-expansion place env))
(define-modify-macro adjust (&optional (amount 1 supplied) &rest more) +)
""")
    assert run('(progn (compile-file "modifier.lisp") :compiled)\n') == [":COMPILED"]
    provider.unlink()
    output = run("""(load "modifier.fasl")
(same-member :yes (list :no :yes))
(defun current-value () *modifier-value*)
(let ((*modifier-value* 39))
  (adjust *modifier-value*)
  (adjust (alias-place *modifier-value*) 1 1)
  (current-value))
""")
    assert output == ["T", "(:YES)", "CURRENT-VALUE", "42"], output

    # A linked generic must retain callable identity, existing methods and
    # its original next-method chain across resident specialization.
    output = run("""(defparameter *saved* #'asdf:operation-done-p)
(defparameter *op* (asdf:make-operation 'asdf:test-op))
(defparameter *evaluations* 0)
(defmethod asdf:operation-done-p ((op asdf:test-op) (sys (eql (progn (incf *evaluations*) (asdf:find-system :asdf)))))
  (list :extended (call-next-method)))
(list (eq *saved* #'asdf:operation-done-p)
      (funcall *saved* *op* (asdf:find-system :asdf))
      (asdf:operation-done-p *op* (asdf:find-system :uiop))
      *evaluations*)
(let ((types (list (find-class 'asdf:test-op) (find-class 'asdf:system))))
  (let ((m (find-method *saved* nil types)))
    (list (type-of m) (eq m (find-method *saved* nil types)))))
""")
    assert output == ["*SAVED*", "*OP*", "*EVALUATIONS*", "#<STANDARD-METHOD>",
                      "(T (:EXTENDED NIL) NIL 1)", "(STANDARD-METHOD T)"], output

    for phase in ["cold", "warm"]:
        if phase == "warm":
            env["CL_SOURCE_REGISTRY"] = "(:source-registry :ignore-inherited-configuration)"
        output = run('''(asdf:load-asd (truename "egcl-asdf-probe.asd"))
(asdf:load-system "egcl-asdf-probe")
(asdf:perform (asdf:make-operation 'asdf:test-op) (asdf:find-system :egcl-asdf-probe))
(uiop:symbol-call :egcl-asdf-probe :answer)
''', quiet=False)
        count = 2 if phase == "cold" else 0
        for prefix in ("; compiling file ", "; wrote ", "; compilation finished in "):
            assert sum(line.startswith(prefix) for line in output) == count, (phase, output)
        assert output[-2:] == [":INLINE-TEST", "42"], output
        assert (work / "compiled.log").read_text() == "package\nconsumer\n", phase

    # Age just one output. A fresh session must consult the current
    # timestamp and rebuild only that component, without a clock sleep.
    [consumer] = (work / ".cache").rglob("consumer.fasl")
    os.utime(consumer, (1_600_000_000, 1_600_000_000))
    output = run("""(asdf:load-asd (truename "egcl-asdf-probe.asd"))
(asdf:load-system "egcl-asdf-probe")
(uiop:symbol-call :egcl-asdf-probe :answer)
""")
    assert output[-1] == "42", output
    assert (work / "compiled.log").read_text() == "package\nconsumer\nconsumer\n"
    assert consumer.stat().st_mtime > 1_600_000_000

    # Let ASDF traverse the default tree in a fresh image. Include a
    # symlink cycle and a literal wildcard character in a directory name.
    system = work / "common-lisp" / "probe[1]" / "src"
    system.mkdir(parents=True)
    for name in ["egcl-asdf-probe.asd", "package.lisp", "consumer.lisp"]:
        (work / name).rename(system / name)
    (system / "back").symlink_to(system.parent)
    (work / "compiled.log").unlink()
    del env["CL_SOURCE_REGISTRY"]
    output = run("""(length (directory "common-lisp/**/*.asd"))
(asdf:load-system "egcl-asdf-probe")
(asdf:perform (asdf:make-operation 'asdf:test-op) (asdf:find-system :egcl-asdf-probe))
(uiop:symbol-call :egcl-asdf-probe :answer)
""")
    assert output[0] == "1" and output[-1] == "42", output
    assert (work / "compiled.log").read_text() == "package\nconsumer\n"

    # Move the same tree outside the default search path and redirect
    # ASDF with a user configuration file in a fresh process.
    (work / "common-lisp").rename(work / "custom")
    config = work / ".config" / "common-lisp"
    config.mkdir(parents=True)
    (config / "source-registry.conf").write_text(
        '(:source-registry (:tree (:home "custom/")) :ignore-inherited-configuration)\n')
    output = run("""(with-input-from-string (s "42 x")
  (list (read-preserving-whitespace s) (char-code (read-char s))))
(asdf:load-system "egcl-asdf-probe")
(asdf:perform (asdf:make-operation 'asdf:test-op) (asdf:find-system :egcl-asdf-probe))
(uiop:symbol-call :egcl-asdf-probe :answer)
""")
    assert output[0] == "(42 32)" and output[-1] == "42", output

    master, slave = pty.openpty()
    try:
        os.write(master, b"(in-package :cl)\n:quit\n")
        p = subprocess.run([binary], cwd=work, env=env, stdin=slave, text=True,
                           capture_output=True, timeout=30)
        assert p.returncode == 0 and p.stderr == "CL-USER> CL> ", p
    finally:
        os.close(slave)
        os.close(master)
print("Saved ASDF REPL passed terminal, pipe, cold/warm loads and source discovery.")
