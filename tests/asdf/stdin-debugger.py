# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Standard input readiness, BREAK at the REPL and inherited RUN-PROGRAM
streams, over a pipe and a terminal."""
import os
from pathlib import Path
import pty
import select
import subprocess
import time

binary = Path(__file__).resolve().parents[1].parent / "target/release/egcl"
flags = ["--no-sysinit", "--no-userinit"]


def piped(text, delay_after=None, rest=""):
    """Run the REPL on a pipe. With DELAY_AFTER, send REST only later."""
    proc = subprocess.Popen([binary, *flags], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                            stderr=subprocess.PIPE, text=True)
    proc.stdin.write(text)
    proc.stdin.flush()
    if delay_after:
        time.sleep(delay_after)
        proc.stdin.write(rest)
    out, err = proc.communicate(timeout=60)
    return proc.returncode, out, err


# LISTEN and READ-CHAR-NO-HANG see data waiting in the pipe, partial
# lines and end of file, as SBCL does.
code, out, err = piped('(print (list (listen) (read-char-no-hang) (read-char-no-hang) (read-line)'
                       ' (listen) (read-char-no-hang nil nil :eof) (listen)))\nab\nc')
assert code == 0 and '(T #\\a #\\b "" T #\\c NIL)' in out, (out, err)

# Nothing ready yet is not end of file.
code, out, err = piped('(print (list (listen) (read-char-no-hang nil nil :eof)))\n', 1.0,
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
        for token, line in steps:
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
# LISTEN does not wait for another thread blocked reading standard input.
proc = subprocess.Popen([binary, *flags], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                        stderr=subprocess.PIPE, text=True)
proc.stdin.write("(let ((th (egcl-thread:make-thread (lambda () (read-line)))))"
                 " (sleep 0.5) (print (list :listen (listen) (read-char-no-hang)))"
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
assert not blocked, ("LISTEN waited for the reading thread", seen + out, err)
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
