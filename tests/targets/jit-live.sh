#!/usr/bin/env bash
# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

# Requires make build, GDB with Python, and permission to trace a child.
set -euo pipefail
cd "$(dirname "$0")/../.."
out=$(mktemp -d)
trap 'rm -rf -- "$out"' EXIT
cat >"$out/jit-live.lisp" <<'LISP'
(in-package :cl-user)
(defun jit-probe (x)
  (declare (optimize (debug 1)))
  (let ((y (+ x 1)) (w (+ x 2)))
    (+ y w)))
(defun jit-caller (z)
  (+ 3 (jit-probe z)))
(write-line "READY")
(finish-output)
(read-line)
(assert (= 46 (jit-caller 20)))
LISP
export EGCL_GDB_JIT=1
export EGCL_JIT_SOURCE="$out/jit-live.lisp"
cat >"$out/check.gdb" <<'GDB'
set confirm off
set print thread-events off
set breakpoint pending on
python
import os, subprocess
late = os.getenv("LATE") == "1"
if late:
    child = subprocess.Popen(["target/release/egcl", "--no-init", "--load", os.environ["EGCL_JIT_SOURCE"],
                              "--eval", "(uiop:quit)"], stdin=subprocess.PIPE, stdout=subprocess.PIPE)
    assert child.stdout.readline().strip() == b"READY"
    gdb.execute("attach %d" % child.pid)
else:
    gdb.execute("file target/release/egcl")
gdb.execute("break 'COMMON-LISP-USER::JIT-PROBE'")
if late:
    child.stdin.write(b"\n")
    child.stdin.flush()
    gdb.execute("continue")
else:
    gdb.execute("run --no-init --load %s --eval '(uiop:quit)' < %s/newline" % (os.environ["EGCL_JIT_SOURCE"], os.path.dirname(os.environ["EGCL_JIT_SOURCE"])))
end
break jit-live.lisp:5
continue
info args
info locals
bt
continue
GDB
# Supply a single line to the traced child in the early-registration run.
printf '\n' >"$out/newline"
for late in 0 1; do
    LATE=$late timeout 60 gdb -nx -q -batch -iex 'set debuginfod enabled off' -x "$out/check.gdb" >"$out/log" 2>&1 || {
        cat "$out/log"; exit 1
    }
    grep -q 'Breakpoint 1,' "$out/log"
    grep -q 'Breakpoint 2,.*jit-live.lisp:5' "$out/log"
    grep -q '^X = 40' "$out/log"
    grep -q '^W = 44' "$out/log"
    grep -q '^Y = 42' "$out/log"
    grep -q '^#1 .*jit-live.lisp:7' "$out/log"
    grep -q 'egcl_runtime::code::Window::enter_callable' "$out/log"
    grep -q 'exited normally' "$out/log"
    echo "GDB live JIT passed (late attach $late)"
done
