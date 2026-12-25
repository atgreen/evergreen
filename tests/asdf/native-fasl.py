# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Check source-free T1 loading and explicit, effect-free inline imports."""
from pathlib import Path
import platform
from struct import pack, unpack_from
import subprocess
import sys
import tempfile
import zlib

root = Path(__file__).resolve().parents[2]
binary = root / "target/release/egcl"
sys.path.insert(0, str(root / "bench/fasl"))
from layout import records


def run(forms):
    result = subprocess.run([binary, "--no-userinit"], cwd=work,
                            env=dict(PATH="/nonexistent", HOME=str(work)), text=True,
                            input="(setq *compile-verbose* nil)\n" + forms + "\n",
                            capture_output=True, timeout=120)
    assert (result.returncode, result.stderr) == (0, ""), result
    return result.stdout.splitlines()[1:]


def group(data):
    """Find the inline definition's metadata and complete native object."""
    pos = 52
    while pos < len(data):
        start = pos
        pos += 4 + unpack_from("<I", data, pos)[0]
        count, = unpack_from("<I", data, pos)
        pos += 4
        if not count:
            continue
        obj = pos
        for _ in range(count):
            pos += 4 + unpack_from("<I", data, pos)[0]
        assert unpack_from("<I", data, pos)[0] == zlib.adler32(data[start:pos])
        nodes = list(records(data[start + 4:obj - 4]))
        program = nodes[nodes[0][1][1]][0]
        if program[-1] == 85:
            assert count == 1
            return obj, pos
        pos += 4
    raise AssertionError("missing inline export")


with tempfile.TemporaryDirectory() as tmp:
    work = Path(tmp)
    # Private names with the same spelling are distinct. Repeated edges
    # and a back edge must survive preflight, full GC and a second load.
    private = work / "private.lisp"
    private.write_text("""
(defpackage :graph-home (:use :cl))
(in-package :graph-home)
(defun graph ()
  '#(#1=#:|café| #1# #:|café| #:|λ| #2=(#1# . #2#) shared))
(defun shared-name () 'shared)
""")
    run('(compile-file "private.lisp")')
    private.unlink()
    assert run("""
(load "private.fasl")
(defparameter *old* (graph-home::graph))
(load "private.fasl")
(let* ((v (graph-home::graph)) (s (aref v 0)) (tail (aref v 4)))
  (egcl-ext:gc :full t)
  (and (null (symbol-package s)) (string= (symbol-name s) "café")
       (typep (symbol-name s) 'simple-base-string)
       (eq s (aref v 1)) (not (eq s (aref v 2)))
       (not (eq s (aref *old* 0))) (string= (symbol-name (aref v 3)) "λ")
       (eq tail (cdr tail)) (eq s (car tail))
       (eq (aref v 5) (graph-home::shared-name))))
""") == ["T", "*OLD*", "T", "T"]

    source = work / "provider.lisp"
    for name, op in (("plus", "+"), ("minus", "-")):
        source.write_text(f"""
(defpackage :provider-effect (:use :cl))
(defparameter *events* (list :first))
(defmacro expand-once (x y)
  (with-open-file (f "expand" :direction :output :if-exists :append :if-does-not-exist :create)
    (write-line "expanded" f))
  (list '{op} x y))
(declaim (inline merge-two (setf combine)))
(defun merge-two (x y) (expand-once x y))
(defun (setf combine) (x y) (- x y))
(defun total (n) (let ((a 0)) (dotimes (i n a) (incf a i))))
(push :last *events*)
""")
        assert run(f'(progn (compile-file "provider.lisp" :output-file "{name}.fasl") :ok)') == [":OK"]
        source.unlink()

    # The private key survives GC. The callable in the helper table can
    # change after session creation, including between two FASL loads.
    assert run("""
(load "plus.fasl")
(let* ((s (egcl.xc::resident-session))
       (helpers (egcl.xc::session-helpers s))
       (key (egcl.xc::private-helper-symbol (egcl.xc::session-world s) "%PUBLISH-FUNCTION"))
       (original (gethash key helpers))
       (prior #'merge-two)
       (seen nil))
  (unwind-protect
       (progn
         (setf (gethash key helpers)
               (lambda (name body)
                 (push name seen)
                 (funcall original name body)))
         (egcl-ext:gc :full t)
         (load "minus.fasl")
         (list (count 'merge-two seen) (count '(setf combine) seen :test #'equal)
               (merge-two 40 2) (funcall prior 40 2)))
    (setf (gethash key helpers) original)))
(load "plus.fasl")
(merge-two 40 2)
""") == ["T", "(1 1 38 42)", "T", "42"]

    # Transplant a complete, independently valid native section and repair
    # the file checksum. A structural EGC1 check alone cannot catch this.
    plus = (work / "plus.fasl").read_bytes()
    minus = (work / "minus.fasl").read_bytes()
    left, right = group(plus)
    a, b = group(minus)
    assert plus[left:right] != minus[a:b]
    payload = plus[52:left] + minus[a:b] + plus[right:]
    (work / "mismatch.fasl").write_bytes(
        plus[:44] + pack("<II", len(payload), zlib.adler32(payload)) + payload)
    assert run("""
(handler-case (load "mismatch.fasl") (error (c) (princ-to-string c)))
(list (find-package :provider-effect) (boundp '*events*) (fboundp 'merge-two))
""") == ['"Mismatched FASL Core and native objects"', "(NIL NIL NIL)"]

    consumer = work / "consumer.lisp"
    consumer.write_text("""
(defun fast (a b) (merge-two a b))
(defun slow (a b) (declare (notinline merge-two)) (merge-two a b))
(defun primary (a b) (1+ (merge-two a b)))
(defun side-effects (f) (merge-two (funcall f) (funcall f)))
(defun writer (a b) (funcall #'(setf combine) a b))
(defun token () 'merge-two)
""")
    assert run("""
(progn (compile-file "consumer.lisp" :inline-files '("plus.fasl")) :compiled)
(list (find-package :provider-effect) (boundp '*events*) (fboundp 'merge-two)
      (macro-function 'expand-once))
""") == [":COMPILED", "(NIL NIL NIL NIL)"]
    assert run("""
(progn (compile-file "consumer.lisp" :output-file "plain.fasl") :compiled)
(load "plus.fasl")
(load "plain.fasl")
(list (fast 30 12) (egcl-ext:function-invoke-count #'merge-two))
""") == [":COMPILED", "T", "T", "(42 1)"]
    consumer.unlink()

    # Disable the baseline emitter during LOAD and first use. Build the
    # caller beforehand so the REPL itself is outside that interval.
    direct = """
(let ((emit (fdefinition 'egcl.xc::emit-seed)))
  (unwind-protect
       (progn
         (setf (fdefinition 'egcl.xc::emit-seed)
               (lambda (&rest args) (declare (ignore args)) (error "unexpected emission")))
         (load "plus.fasl")
         (load "consumer.fasl")
         (egcl-ext:gc :full t)
         (funcall 'fast 30 12))
    (setf (fdefinition 'egcl.xc::emit-seed) emit)))
*events*
(list (eq (token) 'merge-two) (egcl-ext:function-tier 'fast))
"""
    output = run(direct + """
(list (primary 30 11) (writer 51 9) (egcl-ext:function-invoke-count #'merge-two)
      (egcl-ext:function-invoke-count #'(setf combine)))
(list (slow 30 12) (egcl-ext:function-invoke-count #'merge-two))
(defparameter *old* #'merge-two)
(progn (setf (fdefinition 'merge-two) (lambda (a b) (values (- a b) :changed)))
       (egcl-ext:gc :full t) (values))
(list (multiple-value-list (fast 30 12)) (primary 30 12) (funcall *old* 30 12))
(list (egcl.xc::fasl-inline-leaf (egcl.xc::loaded-core *old*)) (total 10))
""")
    assert output == ["42", "(:LAST :FIRST)", "(T 1)", "(42 42 0 0)", "(42 1)", "*OLD*",
                      "((18 :CHANGED) 19 42)", "(:ADD 45)"], output
    # Do not evaluate arguments again on a guard miss, even if argument
    # evaluation itself changes the binding.
    assert run("""
(load "plus.fasl")
(load "consumer.fasl")
(let ((n 0))
  (list (side-effects (lambda () (when (= n 1) (setf (fdefinition 'merge-two) #'-)) (incf n))) n))
""") == ["T", "T", "(-1 2)"]
    # Loading without the provider is also legal. Let the mutable name
    # resolve later, with no stale optimistic dependency.
    assert run("""
(load "consumer.fasl")
(load "minus.fasl")
(fast 30 12)
""") == ["T", "T", "18"]
    assert run("""
(load "minus.fasl")
(load "consumer.fasl")
(list (fast 30 12) (slow 30 12) (egcl-ext:function-invoke-count #'merge-two))
""") == ["T", "T", "(18 18 2)"]
    if platform.system() == "Linux" and platform.machine() == "x86_64":
        # Consume private Core copies as fixtures. The SSA verifier checks
        # recovery maps. Build an OSR object without publishing a new tier.
        rows = run(direct + """
(in-package :egcl.xc)
(let* ((core (loaded-core #'cl-user::total))
       (machine (build-osr-machine core 1 1 :x64 (register-bank :x64)))
       (edges (osr-edges machine)))
  (list (length edges) (plusp (length (emit-osr-target machine edges)))
        (egcl-ext:function-tier 'cl-user::total)))
(disassemble 'cl-user::fast)
""")
        assert "(1 T 1)" in rows, rows[:6]
        assert any(row.startswith("; COMMON-LISP-USER::FAST T1 ") for row in rows), rows[:7]
    # A runtime failure keeps prior effects. The rejected load must not
    # implicitly re-enter the failing thunk or publish later definitions.
    fail = work / "fail.lisp"
    fail.write_text("""
(defvar *runs* 0)
(incf *runs*)
(error "load stopped")
(defun after-failure () 0)
""")
    assert run('(progn (compile-file "fail.lisp") :ok)') == [":OK"]
    fail.unlink()
    assert run("""
(handler-case (load "fail.fasl") (error (c) (princ-to-string c)))
(list *runs* (fboundp 'after-failure))
""") == ['"load stopped"', "(1 NIL)"]
    assert (work / "expand").read_text() == "expanded\n" * 2

print("Source-free T1, preflight, inline dependencies and retained Core passed.")
