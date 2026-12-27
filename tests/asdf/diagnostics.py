# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Check T1 entry accounting, CLOS receiver identity and Linux perf metadata."""
import argparse
import os
from pathlib import Path
import struct
import subprocess
import tempfile

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--release", action="store_true", help="require T2 for the entire saved unit")
args = parser.parse_args()
binary = Path(__file__).resolve().parents[2] / "target/release/egcl"
with tempfile.TemporaryDirectory() as tmp:
    cwd = Path(tmp)
    (cwd / "cached.lisp").write_text("(defun cached (x) (+ 2 x))\n")
    # A method can retain the next method across both return and
    # replacement. The capture here only becomes visible after expansion.
    (cwd / "method-case.lisp").write_text("""(defgeneric describe-item (x))
(defmethod describe-item ((x t)) (list :base x))
(defmethod describe-item ((x number)) (values :number x))
(defmacro capture-next () '(lambda (x) (call-next-method x)))
(defmethod describe-item ((x integer)) (capture-next))
(defmethod describe-item ((x string)) (next-method-p))
(defmethod describe-item ((x symbol)) (list :symbol x))
""")
    probe = """(defun sq (x) (* x x))
(sq 3)
(sq 4)
(egcl-ext:explain-optimization 'sq)
(list (egcl-ext:function-tier #'sq) (egcl-ext:function-invoke-count 'sq))
(defparameter *old* #'sq)
(defun sq (x) (+ x x))
(sq 3)
(list (egcl-ext:function-invoke-count *old*) (egcl-ext:function-invoke-count 'sq))
(load (compile-file "cached.lisp" :verbose nil))
(cached 40)
(egcl-ext:function-invoke-count 'cached)
(defgeneric observe-primitive (x))
(defmethod observe-primitive ((x t)) t)
(dolist (x '(nil (a) 1 "hello" nil)) (observe-primitive x))
(egcl-ext:generic-receiver-profile 'observe-primitive)
(load (compile-file "method-case.lisp" :verbose nil))
(defparameter *resume* (describe-item 7))
(list (multiple-value-list (funcall *resume* 9)) (describe-item "x") (describe-item :x))
(defmethod describe-item ((x integer)) (list :new x))
(list (multiple-value-list (funcall *resume* 11)) (describe-item 7))
(defmethod describe-item ((x integer)) (call-next-method))
(multiple-value-list (describe-item 19))
(defgeneric choose-primitive (x))
(defmethod choose-primitive ((x t)) :other)
(defmethod choose-primitive ((x integer)) (values :int x))
(defmethod choose-primitive ((x (eql 7))) :seven)
(dotimes (i 64) (choose-primitive i))
(list (multiple-value-list (choose-primitive 9)) (choose-primitive 7) (egcl-ext:generic-receiver-profile 'choose-primitive))
(defmethod choose-primitive ((x integer)) (if (next-method-p) (list :new (call-next-method)) :bad))
(list (choose-primitive 8) (choose-primitive 9) (choose-primitive 7) (egcl-ext:generic-receiver-profile 'choose-primitive))
(defgeneric observe-identity (x))
(defmethod observe-identity ((x t)) :ok)
(observe-identity 0)
(defparameter *integer-class* (find-class 'integer))
(progn (setf (find-class 'integer) (find-class 'symbol)) (observe-identity 1))
(progn (setf (find-class 'integer) nil) (observe-identity 2))
(progn (setf (find-class 'integer) *integer-class*) (observe-identity 3))
(list (egcl-ext:generic-receiver-profile 'observe-identity) (egcl-ext:generic-receiver-profile-count 'observe-identity))
(defgeneric observe-optional (x &optional y))
(defmethod observe-optional ((x t) &optional y) y)
(defmethod observe-optional ((x integer) &optional y) (+ x y))
(dotimes (i 64) (observe-optional i 2))
(progn (setf (find-class 'integer) (find-class 'symbol)) (observe-optional 1 2))
(progn (setf (find-class 'integer) nil) (observe-optional 2 2))
(progn (setf (find-class 'integer) *integer-class*) (observe-optional 3 2))
(list (egcl-ext:generic-receiver-profile 'observe-optional) (egcl-ext:generic-receiver-profile-count 'observe-optional))
(defgeneric route-pair (a b))
(defmethod route-pair ((a t) (b t)) (values :default a))
(defmethod route-pair ((a string) (b vector)) :strings)
(defmethod route-pair ((a simple-vector) (b character)) :simple)
(defparameter *plain* (vector 4))
(defparameter *special* (make-string-output-stream))
(dotimes (i 64) (route-pair *plain* *special*))
(list (multiple-value-list (route-pair *plain* *special*)) (route-pair *plain* #\\a) (route-pair "x" "y") (route-pair "x" *special*))
(egcl-ext:generic-receiver-profile 'route-pair)
(defmethod route-pair ((a t) (b string-stream)) (list :stream (call-next-method)))
(list (route-pair *plain* *special*) (route-pair *plain* #\\a))
(defmethod route-pair ((a simple-vector) (b (eql *special*))) :exact)
(dotimes (i 64) (route-pair *plain* (make-string-output-stream)))
(list (route-pair *plain* *special*) (route-pair *plain* (make-string-output-stream)))
(defgeneric send-byte (v n))
(defmethod send-byte ((v t) (n t)) :number)
(defmethod send-byte ((v vector) (n string)) :string)
(dotimes (i 64) (send-byte "abc" i))
(list (send-byte "abc" 0) (send-byte "abc" "xyz") (send-byte 'x "xyz"))
(defparameter *visits* 0)
(defmethod send-byte :before ((v t) (n t)) (incf *visits*))
(dotimes (i 64) (send-byte "abc" i))
*visits*
(defgeneric route-any (a b))
(defmethod route-any ((a t) (b t)) (values :any b))
(defmethod route-any ((a string) (b t)) :text)
(dotimes (i 64) (route-any 7 i))
(list (multiple-value-list (route-any 8 :x)) (route-any 9 #'list) (route-any "a" 0))
(egcl-ext:generic-receiver-profile 'route-any)
(defmethod route-any ((a integer) (b (eql :x))) :exact)
(list (route-any 8 :x) (route-any 8 :y))
(defgeneric route-buffer (x &optional y))
(defmethod route-buffer ((x t) &optional y) :other)
(defmethod route-buffer ((x vector) &optional y) :vector)
(defmethod route-buffer ((x simple-vector) &optional y) :simple)
(defmethod route-buffer ((x stream) &optional y) :stream)
(defmethod route-buffer ((x string-stream) &optional y) :string-stream)
(defparameter *plain* (vector 1 2))
(defparameter *text-out* (make-string-output-stream))
(defparameter *text-in* (make-string-input-stream "input"))
(dotimes (i 64) (route-buffer *plain* i) (route-buffer *text-out* i))
(list (route-buffer *plain* nil) (route-buffer (make-array 2 :fill-pointer 1) nil)
      (route-buffer *text-in* nil) (route-buffer (make-broadcast-stream) nil))
(egcl-ext:generic-receiver-profile 'route-buffer)
(defmethod route-buffer ((x (eql *plain*)) &optional y) :exact)
(defmethod route-buffer ((x string-stream) &optional y) (list :new (call-next-method)))
(list (route-buffer (vector 3) nil) (route-buffer *plain* nil) (route-buffer *text-out* nil))
(defclass plum () ())
(defclass pear () ())
(defgeneric fruit (x))
(defmethod fruit ((x plum)) 4)
(defmethod fruit ((x pear)) 7)
(list (fruit (make-instance 'pear)) (fruit (make-instance 'plum)) (fruit (make-instance 'plum)))
(egcl-ext:generic-receiver-profile 'fruit)
(egcl-ext:generic-receiver-profile-count 'fruit)
(egcl-ext:generic-receiver-profile-distinct-count 'fruit)
(defparameter *pear* (make-instance 'pear))
(defparameter *fruit* #'fruit)
(dotimes (i 31) (fruit *pear*))
(egcl-ext:generic-method-profile 'fruit)
(fmakunbound 'fruit)
(egcl-ext:generic-method-profile 'fruit)
(defgeneric fruit (x))
(defmethod fruit ((x pear)) 8)
(dotimes (i 32) (fruit *pear*))
(egcl-ext:generic-method-profile 'fruit)
(dotimes (i 32) (funcall *fruit* *pear*))
(egcl-ext:generic-method-profile 'fruit)
(dotimes (i 32) (fruit *pear*))
(egcl-ext:generic-method-profile 'fruit)
(defgeneric mixed-counts (x &optional y))
(defmethod mixed-counts ((x t) &optional y) y)
(defmethod mixed-counts ((x character) &optional y) (+ 1 y))
(dotimes (i 64) (dolist (x '(#\\a "a" :name (a) 3 nil)) (mixed-counts x i)))
(list (egcl-ext:generic-receiver-profile 'mixed-counts) (egcl-ext:generic-receiver-profile-count 'mixed-counts))
(defparameter *saved-character* (find-class 'character))
(progn (setf (find-class 'character) (find-class 'symbol)) (mixed-counts #\\a 9))
(progn (setf (find-class 'character) *saved-character*) (mixed-counts #\\a 9))
(list (egcl-ext:generic-receiver-profile 'mixed-counts) (egcl-ext:generic-receiver-profile-count 'mixed-counts))
"""
    p = subprocess.Popen([binary], cwd=cwd, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                         stderr=subprocess.PIPE, text=True,
                         env=dict(HOME=tmp, TMPDIR=tmp, PATH="/nonexistent", EGCL_PERF_MAP="profile.map",
                                  EGCL_PERF_JITDUMP="1"))
    stdout, stderr = p.communicate(probe, timeout=60)
    assert not p.returncode and not stderr, (p.returncode, stderr)
    lines = stdout.splitlines()
    # Count all six receivers but expose only the first four keys.
    # A warm hit must follow a live class replacement to a different key.
    mixed = lines[-9:]
    lines = lines[:-9]
    assert mixed[4] == "(((CHARACTER 64) (STRING 64) (SYMBOL 64) (CONS 64)) 384)", mixed
    assert mixed[6:] == ["10", "10", "(((CHARACTER 65) (STRING 64) (SYMBOL 65) (CONS 64)) 386)"], mixed
    assert lines[:3] == ["SQ", "9", "16"], lines
    assert lines[4:11] == ["(1 2)", "*OLD*", "SQ", "6", "(2 1)", "T", "42"], lines
    assert lines[11] == "1", lines
    assert lines[15] == "((NULL 2) (CONS 1) (INTEGER 1) (STRING 1))", lines
    assert lines[18] == "((:NUMBER 9) T (:SYMBOL :X))", lines
    assert lines[20] == "((:NUMBER 11) (:NEW 7))", lines
    assert lines[22] == "(:NUMBER 19)", lines
    assert lines[28] == "((:INT 9) :SEVEN ((INTEGER 66)))", lines
    assert lines[30] == "((:NEW :OTHER) (:NEW :OTHER) :SEVEN ((INTEGER 3)))", lines
    # The alias contributes a symbol hit. Removal only increments the
    # total. Restoring the original class must reuse the first bin.
    assert lines[38] == "(((INTEGER 2) (SYMBOL 1)) 4)", lines
    assert lines[43:47] == ["3", "4", "5", "(((INTEGER 65) (SYMBOL 1)) 67)"], lines
    # Warm a single primary. Vary both keys, then add a next method,
    # an EQL specializer and an auxiliary method on the second generic.
    assert lines[54:56] == ["((:DEFAULT #(4)) :SIMPLE :STRINGS :DEFAULT)",
                            "((VECTOR 66) (STRING 2))"], lines
    assert lines[57] == "((:STREAM :DEFAULT) :SIMPLE)", lines
    assert lines[60] == "(:EXACT (:STREAM :DEFAULT))", lines
    assert lines[65] == "(:NUMBER :STRING :NUMBER)", lines
    assert lines[69] == "64", lines
    # The second argument can change freely until a new method specializes it.
    assert lines[74:76] == ["((:ANY :X) :ANY :TEXT)", "((INTEGER 66) (STRING 1))"], lines
    assert lines[77] == "(:EXACT :ANY)", lines
    # CLASS-OF reports VECTOR for simple vectors even though a method
    # can specialize on SIMPLE-VECTOR. Recheck EQL and next methods on replacement.
    assert lines[-28:-26] == ["(:SIMPLE :VECTOR :STRING-STREAM :STREAM)",
                              "((VECTOR 66) (STRING-STREAM 65) (BROADCAST-STREAM 1))"], lines
    assert lines[-24] == "(:SIMPLE :EXACT (:NEW :STREAM))", lines
    assert lines[-18:-14] == ["(7 4 4)", "((PEAR 1) (PLUM 2))", "3", "2"], lines
    # A saved generic can still dispatch, but cannot supply a target
    # for a different definition under the same name.
    assert lines[-11] == "((PEAR 1 0 0 32))" and lines[-9] == "NIL", lines
    assert lines[-5:] == ["((PEAR 2 0 0 32))", "NIL", "NIL", "NIL", "((PEAR 4 0 0 32))"], lines
    dump = (cwd / f"jit-{p.pid}.dump").read_bytes()
    magic, version, header, arch, _, pid, stamp, flags = struct.unpack_from("<6I2Q", dump)
    assert (magic, version, header, pid, flags) == (0x4A695444, 1, 40, p.pid, 0)
    start = header
    sizes = []
    # The original linked unit is published before any dynamic helpers.
    with binary.open("rb") as f:
        # The jitdump machine must match e_machine in the running Linux ELF.
        elf = f.read(20)
        assert elf[:6] == b"\x7fELF\x02\x01"
        machine, = struct.unpack_from("<H", elf, 18)
        assert arch == machine, (arch, machine)
        f.seek(-16, 2)
        offset, footer = struct.unpack("<Q8s", f.read(16))
        assert footer == b"EGCLREP1"
        f.seek(offset)
        tag, _, _, _, _, linked = struct.unpack("<8s4QI", f.read(44))
        assert tag == b"EGUNIT02" and linked > 0
    methods = set()
    method_locals = set()
    frozen = 0
    for i, line in enumerate((cwd / "profile.map").read_text().splitlines(), 1):
        addr, size, name = line.split()
        if name.startswith("T1:COMMON-LISP-USER::DESCRIBE-ITEM/METHOD-PRIMARY/"):
            if "/LOCAL-" in name:
                method_locals.add(name)
            else:
                methods.add(name.rsplit("/", 1)[1])
        if i <= linked:
            if args.release:
                assert name.startswith("T2:"), (i, name)
            frozen += 1
        op, length, ns, owner, tid, vma, address, n, index = struct.unpack_from("<IIQII4Q", dump, start)
        assert op == 0 and owner == pid and tid > 0 and ns >= stamp and index == i
        assert vma == address == int(addr, 16) and n == int(size, 16)
        label = name.encode() + b"\0"
        assert length == 56 + len(label) + n and dump.startswith(label, start + 56)
        if name == "T1:COMMON-LISP-USER::SQ":
            sizes.append(n)
        start += length
        stamp = ns
    assert start == len(dump) and len(sizes) == 2
    assert lines[3] == f"(:TIER 1 :INVOCATIONS 2 :CODE-BYTES {sizes[0]} :REASON :RESIDENT-BASELINE :ARITY (1 . 1))"
    assert {"T", "NUMBER", "INTEGER", "STRING", "SYMBOL"} <= methods, methods
    assert "T1:COMMON-LISP-USER::DESCRIBE-ITEM/METHOD-PRIMARY/INTEGER/LOCAL-0" in method_locals, method_locals
    assert frozen == linked, (frozen, linked)
    print(f"Matched {i} perf code records, redefinition, FASL counters and CLOS profiles")
