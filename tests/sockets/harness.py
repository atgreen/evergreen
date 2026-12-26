# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Run EGCL on a Lisp test file, isolated from the user's files, natively,
under qemu (set EGCL and QEMU_LD_PREFIX) or on Windows (set EGCL to
egcl.exe)."""
import os
from pathlib import Path
import subprocess


def run(egcl, work: Path, source: str, timeout=300):
    """Load SOURCE as test.lisp in WORK with a minimal environment."""
    (work / "test.lisp").write_text(source, encoding="utf-8")
    env = dict(PATH="/nonexistent", HOME=str(work))
    if "QEMU_LD_PREFIX" in os.environ:
        env["QEMU_LD_PREFIX"] = os.environ["QEMU_LD_PREFIX"]
    if os.name == "nt":
        # Winsock does not start without it (WSAEPROVIDERFAILEDINIT).
        env["SYSTEMROOT"] = os.environ["SYSTEMROOT"]
        # The Windows homes, isolated as HOME is: ASDF's cache needs one.
        for name in ("USERPROFILE", "LOCALAPPDATA", "APPDATA"):
            env[name] = str(work)
    try:
        return subprocess.run([egcl, "--noinform", "--no-userinit"], input='(load "test.lisp")\n',
                              text=True, encoding="utf-8", cwd=work, env=env,
                              capture_output=True, timeout=timeout)
    except subprocess.TimeoutExpired as e:
        # Show how far it got: the checks print and flush as they finish.
        print((e.stdout or b"").decode("utf-8", "replace") if isinstance(e.stdout, bytes) else (e.stdout or ""))
        raise
