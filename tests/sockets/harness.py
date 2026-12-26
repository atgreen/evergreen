# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Run EGCL on a Lisp test file, isolated from the user's files, natively,
under qemu (set EGCL and QEMU_LD_PREFIX) or on Windows (set EGCL to
egcl.exe)."""
import os
import signal
from pathlib import Path
import subprocess
import sys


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
    diagnostics = os.environ.get("EGCL_CI_DIAGNOSTICS") if os.name != "nt" else None
    if diagnostics:
        # Ask for a thread and fiber dump on stderr before giving up.
        env["EGCL_SIGQUIT"] = "1"
    proc = subprocess.Popen([egcl, "--noinform", "--no-userinit"], stdin=subprocess.PIPE,
                            stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                            text=True, encoding="utf-8", cwd=work, env=env)
    try:
        stdout, stderr = proc.communicate('(load "test.lisp")\n', timeout=timeout)
    except subprocess.TimeoutExpired:
        if diagnostics:
            proc.send_signal(signal.SIGQUIT)
            try:
                proc.communicate(timeout=5)
            except subprocess.TimeoutExpired:
                pass
        proc.kill()
        stdout, stderr = proc.communicate()
        # Show how far it got: the checks print and flush as they finish.
        print(stdout)
        if diagnostics:
            os.makedirs(diagnostics, exist_ok=True)
            name = f"{Path(sys.argv[0]).stem}-{proc.pid}.log"
            (Path(diagnostics) / name).write_text(stderr, encoding="utf-8")
            print(f"::group::EGCL thread dump ({name})\n{stderr}\n::endgroup::")
        raise subprocess.TimeoutExpired(proc.args, timeout, stdout, stderr) from None
    return subprocess.CompletedProcess(proc.args, proc.returncode, stdout, stderr)
