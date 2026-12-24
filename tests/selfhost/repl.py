#!/usr/bin/env python3
# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Check the same native session protocol on a pipe and a terminal."""
import os
from pathlib import Path
import pty
import select
import subprocess
import sys
import tempfile
import termios
import time

root = Path(__file__).resolve().parents[2]
cmd = [root / "target/release/egcl", "--repl", Path(sys.argv[1]).resolve()]
if len(sys.argv) > 2:
    cmd.append(Path(sys.argv[2]).resolve())
env = {"PATH": "/nonexistent"}
forms = """(+ 1
  2) (* 4 5)
(defparameter *v* 39)
(defun bump (x) (+ x 1))
(defun caller () (bump *v*))
(caller)
(defun bump (x) (+ x 3))
(caller)
(values 1 2 3 4)
(list * ** ***)
(values)
(defmacro addv (x) (list '+ x '*v*))
(addv 3)
(defparameter *f* (let ((x 0)) (lambda () (incf x))))
(funcall *f*)
(dotimes (i 100000) (cons i nil))
(funcall *f*)
(error "oops")
(caller)
)
(+ 2 3)
(defun bump (x) (missing x))
(caller)
(car 3)
(format t "hello ~A~%" 42)
(defstruct point x)
(point-x (make-point :x 17))
(defpackage #:example (:use #:cl) (:nicknames #:ex))
(in-package #:ex)
(package-name *package*)
(in-package :cl-user)
(caller)
(defparameter *old-bump* (fdefinition 'bump))
(defun bump (x) (+ x 4))
(list (funcall *old-bump* 39) (funcall (symbol-function 'bump) 39))
"""
expected = """3
20
*V*
BUMP
CALLER
40
BUMP
42
1
2
3
4
(1 42 BUMP)
ADDV
42
*F*
1
NIL
2
42
5
42
hello 42
NIL
POINT
17
"EXAMPLE"
"EXAMPLE"
"EXAMPLE"
"COMMON-LISP-USER"
42
*OLD-BUMP*
BUMP
(42 43)
"""
run = subprocess.run(cmd, env=env, input=forms, capture_output=True, text=True, timeout=90)
assert run.returncode == 0 and run.stdout == expected, (run.stdout, run.stderr)
errors = run.stderr.splitlines()
assert len(errors) == 4 and all(
    text in line for text, line in zip(
        ["oops", "Unmatched close", "Undefined function COMMON-LISP-USER::MISSING", "TYPE-ERROR"], errors
    )
), errors

rejected = subprocess.run(cmd, env=env, input="""(+ 1 2) (let* ((x missing-reader-pkg:bad)
       (y 42))
  (write-line "leftover")) (+ 40 2)
(+ 20 3)
""", capture_output=True, text=True, check=True, timeout=90)
assert rejected.stdout.splitlines() == ["3", "42", "23"], rejected
assert len(rejected.stderr.splitlines()) == 1 and "MISSING-READER-PKG" in rejected.stderr, rejected

truncated = subprocess.run(cmd, env=env, input="#(missing-reader-pkg:bad\n(print :leftover)\n",
                           capture_output=True, text=True, check=True, timeout=90)
assert not truncated.stdout and truncated.stderr == rejected.stderr, truncated

# The terminal reader and Lisp READ-LINE consume the same buffered input.
probe = """(read-line)
λtest
(progn (write-string "diagnostic" *error-output*) (write-string "ok") 42)
(+ 2 3)
"""
result = subprocess.run(cmd, env=env, input=probe, capture_output=True,
                        text=True, check=True, timeout=90)
assert result.stdout == '"λtest"\nNIL\nok42\n5\n', result
assert result.stderr == "diagnostic", result

# A restored compiler and its user heap start in the launching process's
# directory. Rebinding and setting the special must survive later forms.
with tempfile.TemporaryDirectory() as tmp:
    start = f'"{Path(tmp).resolve()}/"'
    probe = """(defmacro launch-directory () (namestring *default-pathname-defaults*))
(launch-directory)
(namestring *default-pathname-defaults*)
(let ((*default-pathname-defaults* (pathname "local/"))) (namestring *default-pathname-defaults*))
(namestring *default-pathname-defaults*)
(namestring (setf *default-pathname-defaults* (pathname "chosen/")))
(namestring *default-pathname-defaults*)
"""
    result = subprocess.run(cmd, env=env, cwd=tmp, input=probe, capture_output=True,
                            text=True, check=True, timeout=90)
    assert result.stdout.splitlines() == [
        "LAUNCH-DIRECTORY", start, start, '"local/"', start, '"chosen/"', '"chosen/"'
    ], (result.stdout, result.stderr)

master, slave = pty.openpty()
attrs = termios.tcgetattr(slave)
attrs[3] &= ~termios.ECHO
termios.tcsetattr(slave, termios.TCSANOW, attrs)
proc = subprocess.Popen(cmd + ["--noinform"], env=env, stdin=slave, stdout=slave, stderr=slave)
os.close(slave)


def expect(expected):
    data = b""
    until = time.monotonic() + 60
    while not data.endswith(expected):
        ready, _, _ = select.select([master], [], [], max(0, until - time.monotonic()))
        assert ready, (expected, data)
        data += os.read(master, 4096)
    assert data == expected, (expected, data)


try:
    expect(b"CL-USER> ")
    os.write(master, b"(+ 40\n")
    expect(b"  ... ")
    os.write(master, b"2)\n")
    expect(b"42\r\nCL-USER> ")
    os.write(master, b"(defpackage :example (:use :cl) (:nicknames :ex))\n")
    expect(b'"EXAMPLE"\r\nCL-USER> ')
    os.write(master, b"(in-package :example)\n")
    expect(b'"EXAMPLE"\r\nEX> ')
    os.write(master, b'(setf *package* (find-package "CL-USER"))\n')
    expect(b'"COMMON-LISP-USER"\r\nCL-USER> ')
    os.write(master, b"(list (peek-char nil *query-io*) (read-line t))\nabc\n")
    expect(b'(#\\a "abc")\r\nCL-USER> ')
    os.write(master, b":quit\n")
    assert proc.wait(timeout=10) == 0
finally:
    os.close(master)
    if proc.poll() is None:
        proc.kill()
        proc.wait()

# A terminal session starts with the banner unless --noinform is given.
master, slave = pty.openpty()
proc = subprocess.Popen(cmd, env=env, stdin=slave, stdout=slave, stderr=slave)
os.close(slave)
try:
    data = b""
    until = time.monotonic() + 60
    while not data.endswith(b"CL-USER> "):
        ready, _, _ = select.select([master], [], [], max(0, until - time.monotonic()))
        assert ready, data
        data += os.read(master, 4096)
    assert data.startswith(b"Evergreen Common Lisp ") and b"No warranty." in data, data
    os.write(master, b":quit\n")
    assert proc.wait(timeout=10) == 0
finally:
    os.close(master)
    if proc.poll() is None:
        proc.kill()
        proc.wait()

# Init files load in the bundled REPL, which has LOAD.
cmd = [root / "target/release/egcl"]

# Init files load as SBCL loads ~/.sbclrc: sysinit, then userinit, with
# LOAD rebinding *PACKAGE*. A broken or missing file is reported and the
# REPL still runs.
with tempfile.TemporaryDirectory() as home:
    rc = Path(home, ".egclrc")
    other = Path(home, "other.lisp")
    rc.write_text("(defparameter *from-rc* 41)\n(in-package :keyword)\n")
    other.write_text("(defparameter *other* 7)\n")

    def piped(extra, text):
        return subprocess.run(cmd + extra, env=dict(env, HOME=home), cwd=home, input=text,
                              capture_output=True, text=True, timeout=90)

    r = piped([], "(+ *from-rc* 1)\n(package-name *package*)\n")
    assert r.stdout.splitlines() == ["42", '"COMMON-LISP-USER"'], r
    r = piped(["--no-userinit"], "(boundp '*from-rc*)\n")
    assert r.stdout.splitlines() == ["NIL"], r
    r = piped(["--userinit", str(other)], "(list (boundp '*from-rc*) *other*)\n")
    assert r.stdout.splitlines() == ["(NIL 7)"], r
    r = piped(["--sysinit", str(other)], "(list *from-rc* *other*)\n")
    assert r.stdout.splitlines() == ["(41 7)"], r
    rc.write_text('(error "broken rc")\n')
    r = piped([], "(+ 1 2)\n")
    assert r.stdout.splitlines() == ["3"] and "broken rc" in r.stderr, r
    assert "error loading init file" in r.stderr, r
    r = piped(["--userinit", str(Path(home, "missing.lisp"))], "(+ 1 2)\n")
    assert r.stdout.splitlines() == ["3"] and "missing.lisp" in r.stderr, r
print("Native REPL passed pipe, terminal, banner and init file checks.")
