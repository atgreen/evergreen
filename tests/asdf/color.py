# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""The REPL colours its prompt, warnings and debugger on a terminal, and
NO_COLOR, --no-color, TERM=dumb and FORCE_COLOR behave as no-color.org and
the usual conventions say. Printed values stay plain."""
import os
from pathlib import Path
import pty
import select
import signal
import time

binary = Path(__file__).resolve().parents[2] / "target/release/egcl"
ESC = "\x1b["


def session(env, flags=()):
    pid, fd = pty.fork()
    if pid == 0:
        os.execve(binary, [str(binary), "--noinform", "--no-userinit", *flags], env)
    out = b""

    def drain(until, start=0, seconds=30):
        nonlocal out
        end = time.time() + seconds
        while until not in out[start:] and time.time() < end:
            if select.select([fd], [], [], 0.1)[0]:
                try:
                    out += os.read(fd, 65536)
                except OSError:
                    return

    def send(line, until):
        # Wait for the reply, so input and output never interleave.
        start = len(out)
        os.write(fd, line)
        drain(until, start)

    drain(b"> ")
    send(b'(warn "careful")\n', b"NIL\r\n")
    drain(b"> ", len(out) - 1)
    send(b'(list "plain" 42)\n', b'("plain" 42)\r\n')
    send(b"(car 1)\n", b"for top level: ")
    send(b"\n:quit\n", b":quit")
    os.kill(pid, signal.SIGKILL)
    os.waitpid(pid, 0)
    os.close(fd)
    return out.decode("utf-8", "replace")


base = {"PATH": "/usr/bin:/bin", "HOME": os.environ.get("HOME", "/tmp"), "TERM": "xterm-256color"}

colored = session(base)
assert f"{ESC}1;32mCL-USER> {ESC}0m" in colored, colored
assert f"{ESC}33mWARNING:{ESC}0m careful" in colored, colored
assert f"{ESC}1;31mDebugger invoked on TYPE-ERROR:{ESC}0m" in colored, colored
value = next(line for line in colored.splitlines() if line.endswith('("plain" 42)') and "(list" not in line)
assert value.split(f"{ESC}0m")[-1] == '("plain" 42)', colored

for name, env, flags in [("NO_COLOR", {**base, "NO_COLOR": "1"}, ()),
                         ("--no-color", base, ("--no-color",)),
                         ("TERM=dumb", {**base, "TERM": "dumb"}, ())]:
    text = session(env, flags)
    assert ESC not in text and "WARNING: careful" in text, (name, text)

forced = session({**base, "TERM": "dumb", "FORCE_COLOR": "1"})
assert f"{ESC}33mWARNING:" in forced, forced
# An empty NO_COLOR does not disable colour.
assert f"{ESC}1;32m" in session({**base, "NO_COLOR": ""})
print("REPL colour honoured the terminal, NO_COLOR, --no-color, TERM=dumb and FORCE_COLOR")
