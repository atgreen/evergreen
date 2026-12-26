# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""EGCL-TERMINAL on a pseudo-terminal: raw mode and its restoration on
unwind, exit and fatal signals, the window size and SIGWINCH, key decoding,
read timeouts, INTERRUPT-THREAD and display widths."""
import fcntl
import os
from pathlib import Path
import pty
import resource
import select
import signal
import struct
import subprocess
import termios
import time

here = Path(__file__).resolve().parent
binary = here.parents[1] / "target/release/egcl"


def set_size(fd, rows, cols):
    fcntl.ioctl(fd, termios.TIOCSWINSZ, struct.pack("HHHH", rows, cols, 0, 0))


def raw(fd):
    """True when the terminal on FD has echo and line editing off."""
    lflag = termios.tcgetattr(fd)[3]
    return not lflag & (termios.ECHO | termios.ICANON | termios.ISIG)


class Session:
    def __init__(self, fd):
        self.fd, self.seen = fd, ""

    def expect(self, token, timeout=60):
        """Read until TOKEN starts a line, and return that line."""
        end = time.time() + timeout
        while True:
            for line in self.seen.splitlines():
                if line.startswith(token) and (line.endswith("\r") or "\n" in self.seen):
                    rest = self.seen[self.seen.index(line) + len(line):]
                    if rest.startswith(("\r", "\n")):
                        self.seen = rest.lstrip("\r\n")
                        return line.strip()
            assert time.time() < end, (token, self.seen)
            ready, _, _ = select.select([self.fd], [], [], 0.2)
            if ready:
                try:
                    chunk = os.read(self.fd, 4096)
                except OSError:
                    chunk = b""
                assert chunk, (token, self.seen)
                self.seen += chunk.decode(errors="replace")


pid, fd = pty.fork()
if pid == 0:
    os.execv(binary, [str(binary), "--load", str(here / "terminal.lisp")])
try:
    set_size(fd, 24, 80)
    s = Session(fd)
    line = s.expect(":BEFORE")
    assert line == ":BEFORE T NIL (24 80) 0", line
    assert s.expect(":WIDTHS") == ":WIDTHS 1 2 0 2 0 4", s.seen
    assert s.expect(":RAW") == ":RAW 1" and raw(fd)
    assert s.expect(":NESTED") == ":NESTED 2" and raw(fd)
    # Leaving the inner WITH-RAW-MODE keeps raw mode on.
    time.sleep(0.1)
    assert raw(fd)
    for keys in [b"a", b"\x1b[A", b"\x1b[3~", b"\x1bOP", b"\x1b[1;5C", "é".encode(),
                 b"\x1b[15~", b"\x01", b"\x1bx", b"\x7f", b"\r"]:
        os.write(fd, keys)
    # A lone ESC is the Escape key once the escape timeout passes.
    time.sleep(0.3)
    os.write(fd, b"\x1b")
    line = s.expect(":KEYS")
    assert line == (':KEYS ((#\\a NIL) (:UP NIL) (:DELETE NIL) (:F1 NIL) (:RIGHT (:CONTROL))'
                    ' (#\\é NIL) (:F5 NIL) (#\\Soh NIL) (#\\x (:ALT))'
                    ' (#\\Rubout NIL) (#\\Return NIL) (:ESCAPE NIL))'), line
    assert s.expect(":TIMEOUT") == ":TIMEOUT (NIL NIL)", s.seen
    s.expect(":RESIZE-WAIT")
    set_size(fd, 30, 100)
    assert s.expect(":RESIZE") == ":RESIZE :RESIZE (30 100)", s.seen
    assert s.expect(":INTERRUPT") == ":INTERRUPT :INTERRUPTED", s.seen
    s.expect(":KEY-WAIT")
    os.write(fd, b"\x1b[H")
    assert s.expect(":KEY") == ":KEY :HOME", s.seen
    assert s.expect(":AFTER") == ":AFTER 0", s.seen
    assert not raw(fd)
    assert s.expect(":UNWOUND") == ":UNWOUND 0", s.seen
    s.expect(":DONE")
    assert not raw(fd)
    _, status = os.waitpid(pid, 0)
    assert os.waitstatus_to_exitcode(status) == 0, status
finally:
    try:
        os.kill(pid, signal.SIGKILL)
        os.waitpid(pid, 0)
    except (ChildProcessError, ProcessLookupError):
        pass
    os.close(fd)


def left_raw(form, kill=None):
    """Run FORM on a terminal, then check the settings it leaves behind.
    The test keeps the terminal open, so its settings outlive the child."""
    master, slave = pty.openpty()
    try:
        proc = subprocess.Popen([binary, "--eval", form], stdin=slave, stdout=slave,
                                stderr=slave, start_new_session=True)
        s = Session(master)
        s.expect(":RAW")
        assert raw(slave)
        if kill:
            proc.send_signal(kill)
        code = proc.wait(timeout=60)
        return code, raw(slave)
    finally:
        os.close(master)
        os.close(slave)


enter = "(egcl-terminal:enable-raw-mode) (print :raw) (terpri) (finish-output)"
# Exiting with raw mode on restores the terminal.
assert left_raw(f"(progn {enter})") == (0, False)
# So does a fatal signal, which still kills the process.
assert left_raw(f"(progn {enter} (sleep 60))", signal.SIGTERM) == (-signal.SIGTERM, False)
assert left_raw(f"(progn {enter} (sleep 60))", signal.SIGHUP) == (-signal.SIGHUP, False)
resource.setrlimit(resource.RLIMIT_CORE, (0, 0))
os.environ.pop("EGCL_SIGQUIT", None)
signal.signal(signal.SIGQUIT, signal.SIG_DFL)
assert left_raw(f"(progn {enter} (sleep 60))", signal.SIGQUIT) == (-signal.SIGQUIT, False)
os.environ["EGCL_SIGQUIT"] = "1"
assert left_raw(f"(progn {enter} (sleep 0.5))", signal.SIGQUIT) == (0, False)
print("terminal checks passed")
