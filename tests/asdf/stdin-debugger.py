# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Standard input readiness, BREAK at the REPL and inherited RUN-PROGRAM
streams, over a pipe and a terminal."""
import os
from pathlib import Path
import platform
import pty
import select
import subprocess
import tempfile
import time

binary = Path(__file__).resolve().parents[1].parent / "target/release/egcl"
# These checks read the debugger's text; tests/asdf/color.py checks colour.
os.environ["NO_COLOR"] = "1"
flags = ["--no-sysinit", "--no-userinit"]


def piped(text, rest=""):
    """When REST is supplied, wait for the first output before sending it."""
    proc = subprocess.Popen([binary, *flags], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                            stderr=subprocess.PIPE, text=True)
    proc.stdin.write(text)
    proc.stdin.flush()
    if rest:
        if not select.select([proc.stdout], [], [], 30)[0]:
            proc.kill()
            proc.wait()
            raise AssertionError("No output from the first form")
        proc.stdin.write(rest)
    out, err = proc.communicate(timeout=60)
    return proc.returncode, out, err


# LISTEN and READ-CHAR-NO-HANG see data waiting in the pipe, partial
# lines and end of file, as SBCL does.
code, out, err = piped('(print (list (listen) (read-char-no-hang) (read-char-no-hang) (read-line)'
                       ' (listen) (read-char-no-hang nil nil :eof) (listen)))\nab\nc')
assert code == 0 and '(T #\\a #\\b "" T #\\c NIL)' in out, (out, err)

# Nothing ready yet is not end of file.
code, out, err = piped('(progn (print (list (listen) (read-char-no-hang nil nil :eof))) (finish-output))\n',
                       '(print (read-line))\nlater\n')
assert code == 0 and "(NIL NIL)" in out and '"later"' in out, (out, err)

# At end of file READ-CHAR-NO-HANG reports it instead of NIL.
code, out, err = piped('(print (list (listen) (read-char-no-hang nil nil :eof)))')
assert code == 0 and "(NIL :EOF)" in out, (out, err)

# BREAK and INVOKE-DEBUGGER return to the prompt instead of exiting.
code, out, err = piped('(break "pause ~A" 7)\n(print :alive)\n'
                       '(invoke-debugger (make-condition (quote simple-condition)))\n(print :alive2)\n')
assert code == 0 and ":ALIVE" in out and ":ALIVE2" in out, (out, err)
assert "pause 7" in err, err

# Stack exhaustion at the prompt is reported, and the session goes on.
code, out, err = piped("(defun f (n) (1+ (f (1+ n))))\n(f 0)\n(print :survived)\n")
assert code == 0 and ":SURVIVED" in out and "STORAGE-CONDITION" in err, (out, err)

# A child can share the REPL's standard output.
code, out, err = piped('(egcl-ext:run-program (list "echo" "shared") :output :interactive)\n')
assert code == 0 and "shared" in out, (out, err)


def terminal(steps):
    """Drive the REPL on a terminal. Each step waits for a token, then types."""
    pid, fd = pty.fork()
    if pid == 0:
        os.execv(binary, [str(binary), *flags])
    seen = ""
    try:
        def read_until(token):
            nonlocal seen
            data = b""
            end = time.time() + 30
            while token.encode() not in data and time.time() < end:
                ready, _, _ = select.select([fd], [], [], 0.2)
                if ready:
                    try:
                        chunk = os.read(fd, 4096)
                    except OSError:
                        break
                    if not chunk:
                        break
                    data += chunk
            seen += data.decode(errors="replace")
            assert token.encode() in data, (token, seen)
            return data

        for token, line in steps:
            read_until(token)
            if callable(line):
                line(lambda text: os.write(fd, text.encode()), read_until)
            else:
                os.write(fd, line.encode())
    finally:
        os.kill(pid, 9)
        os.waitpid(pid, 0)
        os.close(fd)
    return seen


# On a terminal BREAK offers its restarts; CONTINUE returns from it.
seen = terminal([("> ", '(list (break "pause") :resumed)\n'),
                 ("top level: ", "0\n"),
                 ("> ", "(break)\n"),
                 ("top level: ", "\n"),
                 ("> ", "(interactive-stream-p *standard-input*)\n"),
                 ("> ", ":quit\n")])
assert "[CONTINUE] Return from BREAK." in seen and "(NIL :RESUMED)" in seen, seen
assert seen.rstrip().endswith("T\r\nCL-USER>"), seen

# A debugger command is never interpreted as Lisp or a numeric prefix.
# Keep the stopped stack intact across navigation and rejected commands.
prompt = "top level: "
seen = terminal([
    ("CL-USER> ", '(defun half (x) (declare (optimize (debug 2))) (break "pause") (/ x 2))\n'),
    ("CL-USER> ", '(half 84)\n'),
    (prompt, "help\n"), (prompt, "bt\n"), (prompt, "frame 0\n"),
    (prompt, "up\n"), (prompt, "down\n"), (prompt, "0junk\n"),
    (prompt, "frame 2000\n"), (prompt, "restarts\n"), (prompt, "0\n"),
    ("CL-USER> ", '(restart-case (error "oops") (retry () :recovered))\n'),
    (prompt, "0\n"), ("CL-USER> ", ":quit\n")])
assert seen.count("(HALF 84)") >= 3 and "Frame 1 |" in seen, seen
assert "No such frame" in seen and "Unknown command" in seen, seen
assert "\r\n42\r\n" in seen and "[RETRY]" in seen and ":RECOVERED" in seen, seen

# The caller's hidden values survive a collection, even under another
# binding by the debugger. No DEBUG declaration is necessary.
seen = terminal([
    ("CL-USER> ", "(defvar *stage* :global)\n"),
    ("CL-USER> ", """(defun inner ()
      (let* ((*stage* nil) (*stage* :inside) (*print-base* 16) (*read-base* 8))
        (setq *stage* :changed)
        (progv '(*empty*) nil (egcl-ext:gc :full t) (break "here") *stage*)))\n""".replace("\n ", " ")),
    ("CL-USER> ", "(defun outer () (let ((*stage* :outer) (*print-base* 8)) (list (inner) *stage*)))\n"),
    ("CL-USER> ", "(outer)\n"),
    (prompt, "specials\n"), (prompt, "up\n"), (prompt, "specials\n"), (prompt, "0\n"),
    ("CL-USER> ", "*stage*\n"), ("CL-USER> ", ":quit\n")])
assert "(INNER ...)" in seen and "[T1]" in seen, seen
assert "*EMPTY* = <unbound>" in seen and "*PRINT-BASE* = 16" in seen, seen
assert "*STAGE* = :CHANGED\r\n  *STAGE* = NIL" in seen, seen
assert "(OUTER ...)" in seen and "*PRINT-BASE* = 8\r\n  *STAGE* = :OUTER" in seen, seen
assert "(:CHANGED :OUTER)" in seen and "\r\n:GLOBAL\r\n" in seen, seen

# Entry arguments stay fixed. Locals follow SETQ, nested scope and
# recursive activations, including after a collection.
seen = terminal([
    ("CL-USER> ", """(defun descend (n) (declare (optimize (debug 3)))
      (let ((x (+ n 30)))
        (if (plusp n) (+ x (descend (1- n)))
          (let ((x 90)) (incf n 4) (incf x) (egcl-ext:gc :full t)
            (break "inspect") (+ x n)))))\n""".replace("\n ", " ")),
    ("CL-USER> ", "(descend 1)\n"), (prompt, "locals\n"),
    (prompt, "up\n"), (prompt, "locals\n"), (prompt, "0\n"),
    ("CL-USER> ", ":quit\n")])
assert "(DESCEND 0)" in seen and "N = 4" in seen and "X = 91" in seen, seen
assert "(DESCEND 1)" in seen and "N = 1" in seen and "X = 31" in seen, seen
assert "X = 30" not in seen and "\r\n126\r\n" in seen, seen

# FASL code uses the same activation keys. A SPECIAL binding masks
# the outer lexical variable until the dynamic scope has unwound.
with tempfile.TemporaryDirectory() as home:
    src = Path(home) / "locals.lisp"
    src.write_text("""(defun inspect-values (a &optional (b 10))
      (declare (optimize (debug 3)))
      (multiple-value-bind (m n) (values a b)
        (let ((a 99)) (declare (special a)) (break "inner"))
        (incf m n) (break "outer") (values m a)))""")
    seen = terminal([
        ("CL-USER> ", f'(load (compile-file "{src}"))\n'),
        ("CL-USER> ", "(multiple-value-list (inspect-values 5))\n"),
        (prompt, "locals\n"), (prompt, "0\n"),
        (prompt, "locals\n"), (prompt, "0\n"), ("CL-USER> ", ":quit\n")])
    assert "M = 5" in seen and "N = 10" in seen and "M = 15" in seen, seen
    assert seen.count("A = 5") == 1 and "A = 99" not in seen, seen
    assert "\r\n(15 5)\r\n" in seen, seen

# File breakpoints and STEP stop before execution. The activation at
# frame zero must be the user's, even under the compiler's call adapters.
with tempfile.TemporaryDirectory() as home:
    src = Path(home) / "step.lisp"
    src.write_text("""(in-package :cl-user)
(defun inner-probe (y)
  (declare (optimize (debug 3)))
  (incf y 5)
  (+ y 1))
(defun outer-probe (x)
  (declare (optimize (debug 3)))
  (let ((n x))
    (incf n)
    (setf n (inner-probe n))
    (values n x)))
""")
    for file in [f'"{src}"', f'(compile-file "{src}")']:
        seen = terminal([
            ("CL-USER> ", f'(load {file})\n'),
            ("CL-USER> ", "(step (outer-probe 35))\n"),
            (prompt, "next\n"), (prompt, "locals\n"), (prompt, "next\n"),
            (prompt, "step\n"), (prompt, "locals\n"), (prompt, "up\n"),
            (prompt, "source\n"), (prompt, "out\n"), (prompt, "continue\n"),
            ("CL-USER> ", f'(egcl-ext:set-breakpoint "{src}" 10)\n'),
            ("CL-USER> ", "(outer-probe 35)\n"),
            (prompt, "breakpoints\n"), (prompt, "next\n"), (prompt, "0\n"),
            ("CL-USER> ", f'(egcl-ext:clear-breakpoint "{src}" 10)\n'),
            ("CL-USER> ", "(egcl-ext:set-breakpoint 'inner-probe)\n"),
            ("CL-USER> ", "(outer-probe 35)\n"), (prompt, "continue\n"),
            ("CL-USER> ", "(egcl-ext:clear-breakpoints)\n"),
            ("CL-USER> ", "(outer-probe 35)\n"), ("CL-USER> ", ":quit\n")])
        assert seen.count("Stopped in OUTER-PROBE") == 6, seen
        assert seen.count("Stopped in INNER-PROBE") == 2, seen
        assert "0  (INNER-PROBE 36)" in seen and "N = 35" in seen and "Y = 36" in seen, seen
        assert seen.count("step.lisp:10:5 ") == 3 and seen.count("step.lisp:11:5 ") == 2, seen
        assert seen.count("\r\n42\r\n35\r\n") == 4, seen

    code, out, err = piped(f'(load "{src}")\n(egcl-ext:set-breakpoint \'inner-probe)\n'
                           '(step (outer-probe 35))\n')
    assert code == 0 and "42\n35\n" in out and "Stopped in" not in err, (out, err)

# At the poll in INNER the native stack contains only OUTER. Preserve
# both logical calls and their original source across a peer snapshot.
if (platform.system() == "Linux" and platform.machine() == "x86_64"
        and os.getenv("EGCL_AUTO_T2") != "0"):
    with tempfile.TemporaryDirectory() as home:
        src = Path(home) / "inline.lisp"
        src.write_text("""(defun inner (n)
  (dotimes (i n i)))
(defun middle (n) (+ 0 (inner n)))
(defun outer (n i)
  (dotimes (j i n)
    (setq n (middle n))))
""")

        def warm(send, read_until):
            # Give each warm-up call its own REPL boundary so the worker
            # can install the optimized entry before the peer starts.
            deadline = time.monotonic() + 20
            while True:
                send("(outer 0 20000)\n")
                read_until("CL-USER> ")
                send("(egcl-ext:function-tier 'outer)\n")
                if b"\r\n2\r\n" in read_until("CL-USER> "):
                    break
                assert time.monotonic() < deadline, "OUTER did not reach T2"
                time.sleep(0.03)
            send("(defvar *captured* nil)\n")

        seen = terminal([
            ("CL-USER> ", f'(load "{src}")\n'),
            ("CL-USER> ", warm),
            ("CL-USER> ", """(let ((th (egcl-thread:make-thread
                    (lambda () (outer 100000000000 1)) :name "spinner")))
              (unwind-protect
                (progn (sleep 0.05)
                  (let ((text (with-output-to-string (out)
                          (egcl-thread:print-thread-backtrace th :stream out :timeout 2))))
                    (setq *captured* (first (egcl-ports::debugger-snapshot text *standard-output*))))
                  (break "peer"))
                (egcl-thread:terminate-thread th)
                (egcl-thread:join-thread th :default nil)))\n""".replace("\n ", " ")),
            (prompt, "thread 1\n"), (prompt, "source\n"), (prompt, "up\n"),
            (prompt, "source\n"), (prompt, "up\n"), (prompt, "source\n"),
            (prompt, "frame 0\n"), (prompt, "retry\n"), (prompt, "continue\n"),
            ("CL-USER> ", "(defun inner (n) (+ n 42))\n"),
            ("CL-USER> ", "(egcl-ports::debugger-source *captured* *standard-output*)\n"),
            ("CL-USER> ", ":quit\n")])
        assert "0  (INNER ...)  [inlined] [T2]" in seen, seen
        assert "1  (MIDDLE ...)  [inlined] [T2]" in seen and "2  (OUTER ...)" in seen, seen
        assert "inline.lisp:2:3  (DOTIMES (I N I))" in seen, seen
        assert "inline.lisp:3:24  (INNER N)" in seen and "inline.lisp:6:13  (MIDDLE N)" in seen, seen
        assert "Retry unavailable" in seen and "Source unavailable for this version" in seen, seen

# Retry the caller of an identically named recursive frame. Mutations
# to parameter cells must not change the entry arguments. Run cleanups
# for both abandoned activations before either new invocation begins.
with tempfile.TemporaryDirectory() as home:
    src = Path(home) / "retry.lisp"
    src.write_text("""(defvar *runs* nil)
(defvar *clean* nil)
(defun retry-probe (n)
  (declare (optimize (debug 3)))
  (push (list n (length *clean*)) *runs*)
  (unwind-protect
      (if (plusp n) (retry-probe (decf n))
          (when (< (length *runs*) 4) (error "try again")))
    (push n *clean*))
  (values n (length *clean*)))""")
    seen = terminal([
        ("CL-USER> ", f'(load (compile-file "{src}"))\n'),
        ("CL-USER> ", "(multiple-value-list (retry-probe 1))\n"),
        (prompt, "up\n"), (prompt, "locals\n"), (prompt, "retry\n"),
        ("CL-USER> ", "(reverse *runs*)\n"), ("CL-USER> ", ":quit\n")])
    assert "0  (RETRY-PROBE 0)" in seen and "1  (RETRY-PROBE 1)" in seen, seen
    assert "N = 0" in seen and "\r\n(0 4)\r\n" in seen, seen
    assert "((1 0) (0 0) (1 2) (0 2))" in seen, seen

# Snapshot a live peer and a parked fiber. The numbered restart always
# belongs to the stopping thread, including after a remote selection.
seen = terminal([
    ("CL-USER> ", "(defun snooze () (sleep 60))\n"),
    ("CL-USER> ", """(let ((worker (egcl-thread:make-thread #'snooze :name "observer")))
      (unwind-protect (progn (sleep 0.1) (break "inspect") :resumed)
        (egcl-thread:terminate-thread worker)
        (egcl-thread:join-thread worker :default nil)))\n""".replace("\n ", " ")),
    (prompt, "threads\n"), (prompt, "thread 1\n"), (prompt, "frame 1\n"),
    (prompt, "locals\n"), (prompt, "specials\n"), (prompt, "retry\n"),
    (prompt, "thread 0\n"), (prompt, "0\n"), ("CL-USER> ", ":quit\n")])
assert "Dynamic bindings unavailable" in seen, seen
assert "Locals unavailable" in seen and "Retry unavailable" in seen, seen
assert "Thread observer" in seen and "(SNOOZE ...)" in seen and ":RESUMED" in seen, seen

seen = terminal([
    ("CL-USER> ", """(defun parked () (handler-case (egcl-fiber:fiber-sleep 60)
      (egcl-fiber:fiber-cancelled () 42)))\n""".replace("\n ", " ")),
    ("CL-USER> ", """(let* ((f (egcl-fiber:make-fiber #'parked :name "sleeper"))
      (group (egcl-fiber:start-fibers (list f) :carrier-count 1)))
      (loop until (eq :suspended (egcl-fiber:fiber-state f)) do (egcl-thread:thread-yield))
      (break "inspect") (egcl-fiber:cancel-fiber f) (egcl-fiber:finish-fibers group))\n""".replace("\n ", " ")),
    (prompt, "fibers\n"), (prompt, "fiber 0\n"), (prompt, "bt\n"), (prompt, "specials\n"),
    (prompt, "0\n"), ("CL-USER> ", ":quit\n")])
assert "Dynamic bindings unavailable" in seen, seen
assert "Fiber sleeper (SUSPENDED)" in seen and seen.count("(PARKED ...)") >= 2, seen
assert "\r\n(42)\r\n" in seen, seen

# Explicit breaks retain the worker's stack and restart. Two stops
# in one evaluation must take turns reading from the terminal.
worker_prompt = "to abort worker: "
seen = terminal([
    ("CL-USER> ", '(defun stop-here () (let ((*print-base* 12)) (break "worker") :continued))\n'),
    ("CL-USER> ", """(let ((a (egcl-thread:make-thread #'stop-here :name "first"))
                            (b (egcl-thread:make-thread #'stop-here :name "second")))
                       (list (egcl-thread:join-thread a) (egcl-thread:join-thread b)))\n""".replace("\n ", " ")),
    (worker_prompt, "threads\n"), (worker_prompt, "specials\n"), (worker_prompt, "0\n"),
    (worker_prompt, "bt\n"), (worker_prompt, "specials\n"), (worker_prompt, "0\n"),
    ("CL-USER> ", """(egcl-fiber:run-fibers (list (egcl-fiber:make-fiber #'stop-here :name "runner"))
                      :carrier-count 1)\n""".replace("\n ", " ")),
    (worker_prompt, "fibers\n"), (worker_prompt, "specials\n"), (worker_prompt, "0\n"),
    ("CL-USER> ", "(egcl-thread:join-thread (egcl-thread:make-thread #'stop-here) :default :aborted)\n"),
    (worker_prompt, "abort\n"),
    ("CL-USER> ", """(egcl-thread:join-thread (egcl-thread:make-thread (lambda () (error "oops")))
                      :default :failed)\n""".replace("\n ", " ")),
    ("CL-USER> ", ":quit\n")])
assert seen.count("*PRINT-BASE* = 12") == 3, seen
assert "Thread first" in seen and "Thread second" in seen and "fiber runner" in seen, seen
assert seen.count("(STOP-HERE ...)") >= 4 and "(:CONTINUED :CONTINUED)" in seen, seen
assert "\r\n(:CONTINUED)\r\n" in seen and "\r\n:ABORTED\r\n" in seen, seen
assert "\r\n:FAILED\r\n" in seen, seen

# Only one of the two fibers requests stepping. The other must
# neither stop nor consume the request, even in the same function.
seen = terminal([
    ("CL-USER> ", """(defun worker-probe (x) (declare (optimize (debug 3)))
                        (incf x) (+ x 10))\n""".replace("\n ", " ")),
    ("CL-USER> ", """(egcl-fiber:run-fibers
      (list (egcl-fiber:make-fiber (lambda () (step (worker-probe 4))) :name "stepping")
            (egcl-fiber:make-fiber (lambda () (worker-probe 70)) :name "peer"))
      :carrier-count 2)\n""".replace("\n ", " ")),
    (worker_prompt, "next\n"), (worker_prompt, "locals\n"),
    (worker_prompt, "continue\n"), ("CL-USER> ", ":quit\n")])
assert seen.count("fiber stepping") == 2 and "X = 5" in seen, seen
assert "fiber peer" not in seen and "\r\n(15 81)\r\n" in seen, seen

# LISTEN does not wait for another thread blocked reading standard input.
proc = subprocess.Popen([binary, *flags], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                        stderr=subprocess.PIPE, text=True)
proc.stdin.write("(let ((th (egcl-thread:make-thread (lambda () (read-line)))))"
                 " (sleep 0.5)"
                 " (handler-case (egcl-thread:print-thread-backtrace th :timeout 0.1)"
                 "   (error (c) (format t \"~A~%\" c)))"
                 " (print (list :listen (listen) (read-char-no-hang)))"
                 " (finish-output) (print (egcl-thread:join-thread th)))\n")
proc.stdin.flush()
seen = ""
end = time.time() + 10
while ":LISTEN" not in seen and time.time() < end:
    if select.select([proc.stdout], [], [], 0.2)[0]:
        seen += os.read(proc.stdout.fileno(), 4096).decode()
blocked = ":LISTEN" not in seen
proc.stdin.write("from-thread\n")
out, err = proc.communicate(timeout=60)
assert not blocked, ("Debugger or LISTEN waited for the reading thread", seen + out, err)
assert "did not reach a safepoint" in seen + out or "Thread " in seen + out, (seen + out, err)
assert "(:LISTEN NIL NIL)" in seen + out and '"from-thread"' in out, (seen + out, err)


def type_eof_after(form, timeout=5):
    """Type FORM and an end of file on a terminal; return what appears."""
    pid, fd = pty.fork()
    if pid == 0:
        os.execv(binary, [str(binary), *flags])
    data = b""
    try:
        end = time.time() + 30
        while b"> " not in data and time.time() < end:
            if select.select([fd], [], [], 0.2)[0]:
                data += os.read(fd, 4096)
        os.write(fd, form.encode() + b"\n")
        time.sleep(0.2)
        os.write(fd, b"\x04")
        end = time.time() + timeout
        while b":DONE" not in data and time.time() < end:
            if select.select([fd], [], [], 0.2)[0]:
                try:
                    data += os.read(fd, 4096)
                except OSError:
                    break
    finally:
        os.kill(pid, 9)
        os.waitpid(pid, 0)
        os.close(fd)
    return data.decode(errors="replace")


# An end of file typed on a terminal and seen by LISTEN is not lost:
# the next read reports it instead of waiting for more input.
seen = type_eof_after("(progn (sleep 1) (print (list (listen) (read-line *standard-input* nil :eof) :done)))")
assert "(NIL :EOF :DONE)" in seen, seen
print("stdin, debugger and stack exhaustion checks passed")
