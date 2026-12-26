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

    # The same validated layout can contain cycles and repeated edges.
    # Check that matched actions use the plan and keep separate objects.
    cycles = work / "cycles.lisp"
    cycles.write_text("".join(
        f"(defun graph{i} () '#(#1=(#2=#:local . #1#) #1# #2# :shared))\n"
        for i in range(8)))
    run('(compile-file "cycles.lisp")')
    cycles.unlink()
    assert run("""
(with-open-file (f "cycles.fasl" :element-type '(unsigned-byte 8))
  (read-byte f)
  (let ((actions (egcl.xc::read-native-file (egcl.xc::resident-session) f)))
    (and (fourth (nth 6 actions))
         (eq (fourth (nth 6 actions)) (fourth (nth 7 actions))))))
(load "cycles.fasl")
(defparameter *old-graph* (graph7))
(load "cycles.fasl")
(egcl-ext:gc :full t)
(let* ((a (graph6)) (b (graph7)) (p (aref a 0)))
  (and (eq p (cdr p)) (eq p (aref a 1)) (eq (car p) (aref a 2))
       (eq (aref a 3) (aref b 3)) (null (symbol-package (car p)))
       (not (eq a b)) (not (eq p (aref b 0)))
       (not (eq (car p) (aref b 2))) (not (eq b *old-graph*))))
""") == ["T", "T", "*OLD-GRAPH*", "T", "NIL", "T"]

    # A run of same-size definitions changes Latin-1 names, gensyms and
    # small immediates. Finish with a reference through the file dictionary.
    # Cross the 256-object preflight buffer, then check every function after GC.
    series = work / "series.lisp"
    series.write_text("(defpackage :series (:use :cl)) (in-package :series)\n" +
                      "".join(f"(defun f{i} (x) (+ x {i}))\n" for i in range(120, 420)) +
                      "(defun ref () 'f137)\n")
    run('(compile-file "series.lisp")')
    series.unlink()
    assert run("""
(with-open-file (f "series.fasl" :element-type '(unsigned-byte 8))
  (read-byte f)
  (let ((actions (egcl.xc::read-native-file (egcl.xc::resident-session) f)))
    (and (not (find-package "SERIES"))
         (loop for tail on actions thereis
           (and (fourth (car tail)) (eq (fourth (car tail)) (fourth (cadr tail))))))))
(load "series.fasl")
(egcl-ext:gc :full t)
(let ((labels nil))
  (and (eq (series::ref) 'series::f137)
       (loop for i from 120 below 420 always
         (let* ((sym (find-symbol (format nil "F~D" i) "SERIES"))
                (fn (symbol-function sym))
                (ops (egcl.xc::core-function-operations (egcl.xc::loaded-core fn)))
                (label (third (find :label ops :key #'second))))
           (and (= (funcall fn 7) (+ 7 i))
                (= (fourth (find :constant ops :key #'second)) i)
                label (null (symbol-package label))
                (not (member label labels)) (push label labels) t)))))
""") == ["T", "T", "NIL", "T"]

    # Publishing a just-loaded body usually finds it at the end of the
    # helper arena. An alias can refer to any earlier body, even after
    # reload, and ordinary and SETF names have independent cells.
    assert run("""
(load "series.fasl")
(defparameter *old-first* #'series::f120)
(load "series.fasl")
(let ((new #'series::f120))
  (setf (symbol-function 'alias) *old-first*
        (fdefinition '(setf alias)) #'series::f139
        (fdefinition 'image-alias) #'car)
  (egcl-ext:gc :full t)
  (and (not (eq new *old-first*))
       (eq *old-first* (symbol-function 'alias))
       (eq #'series::f139 (fdefinition '(setf alias)))
       (= 122 (funcall (symbol-function 'alias) 2))
       (= 142 (funcall (fdefinition '(setf alias)) 3))
       (= 42 (funcall (fdefinition 'image-alias) '(42)))
       (handler-case (setf (fdefinition 'alias) 123) (type-error () t))
       (eq *old-first* (fdefinition 'alias))))
""") == ["T", "*OLD-FIRST*", "T", "T"]

    # Repair both checksums so the graph or object verifier must reject
    # damage to a later definition before the package action runs.
    data = (work / "series.fasl").read_bytes()
    pos = 52
    while pos < len(data):
        start = pos
        pos += 4 + unpack_from("<I", data, pos)[0]
        meta = data[start + 4:pos]
        count, = unpack_from("<I", data, pos)
        pos += 4
        obj = pos + 4
        for _ in range(count):
            pos += 4 + unpack_from("<I", data, pos)[0]
        if meta.endswith(b"F137"):
            break
        if count:
            pos += 4
    else:
        raise AssertionError("missing repeated definition")
    nodes = list(records(meta))
    [packed] = [r for r, _ in nodes if r[0] == 12 and len(r) > 8]
    words = start + 4 + meta.index(packed) + 5
    assert unpack_from("<H", data, words + 8)[0] == 137
    # The immediate itself may vary. Without a new group checksum,
    # the original native code must never run with different Core.
    bad = bytearray(data)
    bad[words + 8] ^= 1
    bad[48:52] = pack("<I", zlib.adler32(bad[52:]))
    (work / "unbound.fasl").write_bytes(bad)
    assert run("""
(handler-case (load "unbound.fasl") (error (c) (princ-to-string c)))
(find-package "SERIES")
""") == ['"Mismatched FASL Core and native objects"', "NIL"]

    for offset, replacement in ((words + 8, b"\xff\xff"),  # invalid dictionary index
                                (words + 6, b"\xff\x7f"),  # destination past last home
                                (start + 4 + 8 + 5, b"\xff\xff"),  # dangling edge
                                (obj, b"BAD!")):
        bad = bytearray(data)
        bad[offset:offset + len(replacement)] = replacement
        bad[pos:pos + 4] = pack("<I", zlib.adler32(bad[start:pos]))
        bad[48:52] = pack("<I", zlib.adler32(bad[52:]))
        (work / "damaged.fasl").write_bytes(bad)
        assert run("""
(handler-case (load "damaged.fasl") (error () :rejected))
(find-package "SERIES")
""") == [":REJECTED", "NIL"]

    # Keywords share a file spelling. An ordinary interned symbol may be
    # detached by an intervening action and has to resolve again.
    keys = work / "keys.lisp"
    keys.write_text("""
(defun original-key () 'egcl-file-key)
(defun alias-key () 'egcl-file-key)
(defun key-before () :egcl-file-key)
(eval-when (:load-toplevel)
  (unintern (original-key) *package*))
(defun key-after () :egcl-file-key)
(defun replacement-key () 'egcl-file-key)
(defun also-replaced () 'egcl-file-key)
""")
    run('(compile-file "keys.lisp")')
    keys.unlink()
    # Reading all action graphs must not intern an operand or fill its
    # symbol slot. Only the first action that needs it can do that.
    assert run("""
(with-open-file (f "keys.fasl" :element-type '(unsigned-byte 8))
  (read-byte f)
  (egcl.xc::read-native-file (egcl.xc::resident-session) f)
  (null (find-symbol "EGCL-FILE-KEY" :keyword)))
""") == ["T"]
    assert run("""
(load "keys.fasl")
(let ((old (original-key)) (new (replacement-key)))
  (egcl-ext:gc :full t)
  (and (eq old (alias-key)) (null (symbol-package old)) (not (eq old new))
       (eq new (also-replaced)) (eq new (find-symbol "EGCL-FILE-KEY"))
       (eq (key-before) (key-after)) (eq (key-after) :egcl-file-key)))
(defparameter *prior* #'replacement-key)
(load "keys.fasl")
(and (eq (funcall *prior*) (original-key)) (not (eq (funcall *prior*) (replacement-key))))
""") == ["T", "T", "*PRIOR*", "T", "T"]

    # A shared dictionary spelling can name an inherited symbol, a
    # replacement in its home or a new shadow between load actions.
    assert run("""
(in-package :egcl.xc)
(let* ((w (session-world (resident-session)))
       (pkg (make-package "FILE-SCOPE" :use '("COMMON-LISP")))
       (inherited (list :symbol "FILE-SCOPE" "NIL"))
       (present (list :symbol "FILE-SCOPE" "ITEM"))
       (literal (list :symbol "COMMON-LISP" "NIL")))
  (flet ((resolve (node) (materialize-literal w (vector node) t)))
    (assert (null (resolve inherited)))
    (assert (null (resolve literal)))
    (let ((item (resolve present)))
      (assert (eq item (third present)))
      (assert (null (third literal)))
      (egcl-ext:gc :full t)
      (assert (eq item (resolve present)))
      (assert (null (resolve literal)))
      (shadow "NIL" pkg)
      (assert (not (null (resolve inherited))))
      (assert (eq (resolve inherited) (find-symbol "NIL" pkg)))
      (let ((other (make-symbol "ITEM")))
        (shadowing-import other pkg)
        (and (null (symbol-package item))
             (eq other (resolve present)))))))
""")[-1] == "T"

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
(defun packed-loop (x) (loop for i below x sum i))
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
(progn (handler-bind ((style-warning #'muffle-warning)) ; MERGE-TWO is not defined yet
         (compile-file "consumer.lisp" :output-file "plain.fasl"))
       :compiled)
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
        # The worker gets a simple vector in a separate heap. Exercise both
        # entry and OSR compilation from the exact bytes sent by LOAD.
        rows = run("""
(load "plus.fasl")
(in-package :egcl.xc)
(let* ((body (cdr (gethash #'cl-user::packed-loop *loaded-core*)))
       (input (live-helper-pools (aref body 0) (aref body 1)))
       (bytes (coerce (aref input 4) 'simple-vector)))
  (egcl-ext:gc :full t)
  (list (aref bytes 0) (plusp (length (compile-helper-t2 bytes nil nil)))
        (plusp (length (compile-helper-osr bytes 1)))))
(let* ((world (session-world (resident-session)))
       (refs (vector :label (make-symbol "café") (make-symbol "café")))
       (words (cons (make-array 2 :element-type '(unsigned-byte 8) :initial-element 0) refs))
       (fields (vector 1 nil nil 4 words nil nil nil nil))
       (pools (vector #() #() #() #())))
  (flet ((transfer ()
           (coerce (aref (live-helper-pools pools fields) 4) 'simple-vector)))
    (let* ((small (transfer))
           (a (cdr (aref (car (decode-helper-input world small)) 4))))
      (setf (aref refs 2) (aref refs 1))
      (let* ((graph (transfer))
             (b (cdr (aref (car (decode-helper-input world graph)) 4))))
        (setf (aref refs 2) (make-symbol "λ"))
        (and (zerop (aref small 0)) (eq :label (aref a 0))
             (not (eq (aref a 1) (aref a 2)))
             (string= (symbol-name (aref a 1)) "café")
             (plusp (aref graph 0)) (eq (aref b 1) (aref b 2))
             (plusp (aref (transfer) 0)))))))
(let* ((world (session-world (resident-session)))
       (words (cons (make-array 2 :element-type '(unsigned-byte 8) :initial-element 0)
                    (vector :return)))
       (fields (vector 1 nil nil 4 words nil nil nil nil))
       (pools (vector #() #() #() #()))
       (reader (fasl-link nil :read nil)))
  (flet ((decode (input i)
           (decode-helper-input world (coerce (aref input i) 'simple-vector))))
    (let ((local (decode (live-helper-pools pools fields t) 5))
          (generic (decode (live-helper-pools pools fields nil 0 1) 4)))
      (setf (aref pools 0) (vector reader))
      (let ((named (decode (live-helper-pools pools fields) 4)))
        (and (eq :local (second local)) (eq :generic (second generic))
             (equal '((0 :read)) (cddr named)))))))
(let* ((world (session-world (resident-session)))
       (cache (cons nil nil))
       (refs (vector :label (make-symbol "L1") :return))
       (blob (make-array 2 :element-type '(unsigned-byte 8) :initial-element 0))
       (fields (vector 1 nil nil 4 (cons blob refs) nil nil nil nil)))
  (flet ((send () (flat-helper-input world fields cache)))
    (let* ((first (send)) (prefix (cdr cache)))
      (assert prefix)
      (setf (aref refs 1) (make-symbol "L2") (aref blob 0) 7)
      (egcl-ext:gc :full t)
      (let ((next (send)))
        (assert (eq prefix (cdr cache)))
        (assert (not (eq first next)))
        (assert (eql 0 (aref first (1- (length first)))))
        (assert (equalp next (flat-helper-input world fields))))
      (setf (aref fields 3) 5)
      (assert (eql 5 (aref (send) 2)))
      (setf (aref refs 2) :egcl-worker-test-key)
      (assert (equalp (send) (flat-helper-input world fields)))
      (setf (aref refs 1) (make-symbol "λ2"))
      (assert (not (send)))
      (setf (aref refs 1) (make-symbol "L3"))
      (assert (send))
      ;; A different registry cannot validate the original keyword homes.
      (assert (not (reuse-helper-dictionary (%world) refs blob cache)))
      (setf (aref refs 2) (make-symbol "EGCL-WORKER-TEST-KEY"))
      (and (not (reuse-helper-dictionary world refs blob cache))
           (equalp (send) (flat-helper-input world fields))))))
""")
        assert rows[-4:] == ["(0 T T)", "T", "T", "T"], rows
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
