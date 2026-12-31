# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Feed egscm from a real terminal, checking output and prompts separately."""
import os
from pathlib import Path
import pty
import subprocess

binary = Path("target/release/egscm").resolve()


def terminal(source, *options):
    master, slave = pty.openpty()
    try:
        os.write(master, source)
        return subprocess.run([binary, "--no-color", *options], stdin=slave, text=True,
                              capture_output=True, timeout=15, check=True)
    finally:
        os.close(slave)
        os.close(master)


p = terminal(b"(define n 40)\n(+ n\n 2)\n:quit\n\x04")
assert p.stdout.startswith("Evergreen Scheme "), p
assert "(x86-64, Linux)" in p.stdout and "No warranty." in p.stdout, p
assert p.stdout.endswith("Type :quit or press Ctrl-D to exit.\n\n42\n"), p
# The second line of the sum is already waiting, so nothing asks for it.
assert p.stderr == "EGSCM> EGSCM> EGSCM> ", p
p = terminal(b"42 43\n\x04", "--noinform")
assert (p.stdout, p.stderr) == ("42\n43\n", "EGSCM> EGSCM> "), p
p = terminal(b"(exit)\n\x04", "--noinform")
assert (p.stdout, p.stderr) == ("", "EGSCM> "), p
print("Scheme banner, primary and continuation prompts, :quit, (exit) and EOF passed.")
