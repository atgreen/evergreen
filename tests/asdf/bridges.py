# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Exercise native CPython and JNI in one CLI, with cold and cached ASDF loads."""
import json
import os
from pathlib import Path
import subprocess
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
(asdf:load-system :egcl-jvm)
(defparameter *vm* (java:start-jvm :options '("-Xcheck:jni" "-Xmx128m")))
(java:static "java.lang.Math" "max" 21 42)
(java:static "java.lang.Math" "sqrt" 9.0d0)
(egcl-jvm:call-static "java.lang.Integer" "parseInt" "(Ljava/lang/String;)I" "42")
(java:with-scope () (let ((s (java:new "java.lang.StringBuilder"))) (java:call s "append" "λ😀") (java:call s "toString")))
(java:with-scope () (let ((a (java:new-array :int 3))) (setf (java:array-ref a 1) 42) (list (java:array-ref a 1) (java:array-length a))))
(handler-case (egcl-jvm:call-static "java.lang.Integer" "parseInt" "(Ljava/lang/String;)I" "XX") (java:java-error () :caught))
(java:stop-jvm *vm*)
(egcl-ext:events-stop)
(egcl-ext:events-count)
(egcl-ext:events-json nil)
(egcl-ext:events-reset)
(egcl-ext:events-count)
"""
expected = ['NIL', 'T', 'T', '3.0d0', 'NIL', '(10 T NIL)', '"HÉΛ"', '"ValueError"',
            'T', '*VM*', '42', '3.0d0', '42', '"λ😀"', '(42 3)', ':CAUGHT', 'T', 'NIL']
with tempfile.TemporaryDirectory() as home:
    env = dict(HOME=home, PATH="/nonexistent", JAVA_HOME=os.environ["JAVA_HOME"],
               EGCL_JVM_BRIDGE=str(root / "lib/egcl-jvm/build/libegcl_jvm.so"),
               EGCL_PYTHON_BRIDGE=str(root / "lib/egcl-python/build/libegcl_python.so"),
               CL_SOURCE_REGISTRY=f'(:source-registry (:tree "{root}/lib/") :ignore-inherited-configuration)')
    for phase in ("cold", "warm"):
        p = subprocess.run([binary], input=program, cwd=home, env=env, text=True,
                           capture_output=True, timeout=90)
        lines = p.stdout.splitlines()
        assert p.returncode == 0 and not p.stderr, (p.returncode, p.stderr[:400])
        assert lines[:-4] == expected, lines[:len(expected)]
        count, raw, reset, empty = lines[-4:]
        report = json.loads(json.loads(raw))
        events = report["events"]
        assert int(count) == len(events) and not report["dropped"]
        assert (reset, empty) == ("NIL", "0")
        assert {"install", "python", "jvm"} <= {e["kind"] for e in events}
        times = [e["ns"] for e in events]
        assert times == sorted(times)
        assert any(e["duration_ns"] > 0 for e in events if e["kind"] == "python")
        print(f"{phase} ASDF load, JNI, CPython and {count} ordered events passed")
