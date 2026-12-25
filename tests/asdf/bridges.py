# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Exercise embedded CPython and JNI through EGCL-FFI in one CLI.

Run make -C lib/egcl-jvm and make -C lib/egcl-python first. The program runs
with cold and cached ASDF loads, then once more without the Python shim.
"""
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[2]
binary = root / "target/release/egcl"
program = """(progn (setf *compile-verbose* nil) (values))
(egcl-ext:events-reset)
(egcl-ext:events-start)
(asdf:load-system :egcl-python)
(py:call "math.sqrt" 9)
(py:exec "p = type('Point', (), {})()")
(let ((p (py:resolve "__main__.p"))) (setf (py:getattr p "x") 10) (list (py:getattr p "x") (py:typep p "builtins.object") (py:release p)))
(py:call-method "héλ" "upper")
(handler-case (py:call "math.sqrt" -1) (py:exception (e) (py:exception-kind e)))
(py:call "builtins.pow" 2 100)
(py:call "builtins.int" (expt 10 30))
(py:str (py:call "builtins.dict" :a-b 1 :c 2))
(py:call "builtins.bytes" (py:call "builtins.range" 3))
(py:call "builtins.len" (coerce #(1 2 3 4) '(vector (unsigned-byte 8))))
(length (py:call "builtins.str" (make-string 10000 :initial-element #\\x)))
(py:call "operator.add" 1.5d0 2)
(py:exec "def g(): return 1")
(py:call "__main__.g")
(py:exec "def g(): return 2")
(py:call "__main__.g")
(asdf:load-system :egcl-jvm)
(defparameter *vm* (java:start-jvm :options '("-Xcheck:jni" "-Xmx128m")))
(java:static "java.lang.Math" "max" 21 42)
(java:static "java.lang.Math" "sqrt" 9.0d0)
(egcl-jvm:call-static "java.lang.Integer" "parseInt" "(Ljava/lang/String;)I" "42")
(java:with-scope () (let ((s (java:new "java.lang.StringBuilder"))) (java:call s "append" "λ😀") (java:call s "toString")))
(java:with-scope () (let ((a (java:new-array :int 3))) (setf (java:array-ref a 1) 42) (list (java:array-ref a 1) (java:array-length a))))
(handler-case (egcl-jvm:call-static "java.lang.Integer" "parseInt" "(Ljava/lang/String;)I" "XX") (java:java-error () :caught))
(java:static "java.lang.Float" "valueOf" (java:as :float 1.5))
(length (java:call "x" "repeat" 10000))
(java:with-scope () (java:call (java:static-field "java.lang.System" "out") "println" "hello from java"))
(java:define-call sb-length ("java.lang.CharSequence" "length"))
(java:with-scope () (let ((sb (java:new "java.lang.StringBuilder"))) (java:call sb "append" "abc") (list (java:call sb "length") (sb-length sb) (handler-case (sb-length (java:new "java.util.ArrayList")) (java:jvm-error () :refused)))))
(java:stop-jvm *vm*)
(egcl-ext:events-stop)
(egcl-ext:events-count)
(egcl-ext:events-json nil)
(egcl-ext:events-reset)
(egcl-ext:events-count)
"""
expected = ['NIL', 'T', 'T', '3.0d0', 'NIL', '(10 T NIL)', '"HÉΛ"', '"ValueError"',
            '1267650600228229401496703205376', '1000000000000000000000000000000',
            '"{\'a_b\': 1, \'c\': 2}"', '#(0 1 2)', '4', '10000', '3.5d0',
            'NIL', '1', 'NIL', '2',
            'T', '*VM*', '42', '3.0d0', '42', '"λ😀"', '(42 3)', ':CAUGHT',
            '1.5', '10000', 'hello from java', 'NIL', 'SB-LENGTH', '(3 3 :REFUSED)', 'T', 'NIL']
shim = root / "lib/egcl-python/build/libegcl_python.so"
assert (root / "lib/egcl-jvm/build/libegcl_jvm.so").exists(), "run make -C lib/egcl-jvm"
assert shim.exists(), "run make -C lib/egcl-python"
with tempfile.TemporaryDirectory() as home:
    env = dict(HOME=home, PATH="/nonexistent", JAVA_HOME=os.environ["JAVA_HOME"],
               EGCL_PYTHON=sys.executable,
               CL_SOURCE_REGISTRY=f'(:source-registry (:tree "{root}/lib/") :ignore-inherited-configuration)')
    for phase, extra in (("cold", {}), ("warm", {}), ("shimless", {"EGCL_PYTHON_SHIM": "/nonexistent"})):
        p = subprocess.run([binary], input=program, cwd=home, env=env | extra, text=True,
                           capture_output=True, timeout=90)
        lines = p.stdout.splitlines()
        assert p.returncode == 0 and not p.stderr, (p.returncode, p.stderr[:400])
        assert lines[:-4] == expected, lines[:len(expected)]
        count, raw, reset, empty = lines[-4:]
        report = json.loads(json.loads(raw))
        events = report["events"]
        assert int(count) == len(events) and not report["dropped"]
        assert (reset, empty) == ("NIL", "0")
        assert {"install", "foreign"} <= {e["kind"] for e in events}
        assert any(e["duration_ns"] > 0 for e in events if e["kind"] == "foreign")
        times = [e["ns"] for e in events]
        assert times == sorted(times)
        print(f"{phase} ASDF load, JNI, CPython and {count} ordered events passed")
