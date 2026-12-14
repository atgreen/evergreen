#!/usr/bin/env python3
# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Exercise explicit and adjacent trusted cores in fresh, host-free processes."""
from pathlib import Path
from statistics import median
import subprocess
import sys
import tempfile
import time

root = Path(__file__).resolve().parents[2]
binary = root / "target/release/egcl"
image = Path(sys.argv[1]).resolve()
core = Path(str(image) + ".core")
env = {"PATH": "/nonexistent"}


def run(*args, text="(+ 2 3)\n", ok=True):
    result = subprocess.run([binary, *args], env=env, cwd=directory, text=True,
                            input=text, capture_output=True, timeout=90)
    if ok:
        assert result.returncode == 0 and not result.stderr, result
        return result.stdout
    assert result.returncode == 1 and not result.stdout, result
    return result.stderr


with tempfile.TemporaryDirectory() as directory:
    scratch = Path(directory)
    cold = scratch / "cold"
    cold.symlink_to(image)
    saved = scratch / "cold.core"
    assert "No such file" in run("--repl", cold, saved, ok=False)
    assert run("--repl", cold, text="") == ""
    assert not saved.exists()
    saved.symlink_to(scratch / "absent")
    assert run("--repl", cold) == "5\n"
    assert saved.is_symlink() and not saved.exists()
    saved.unlink()
    assert run("--repl", cold, text="(+ 3 4)\n*\n") == "7\n7\n"
    assert saved.stat().st_mode & 0o777 == 0o600
    assert run("--repl", cold, saved, text="(list * ** ***)\n") == "(NIL NIL NIL)\n"
    saved.unlink()
    # Rebuild from an existing cold image with no host compiler on PATH.
    assert run("--dump-core", cold, saved, text="") == ""
    before = saved.read_bytes()
    assert run("--repl", cold, saved, text="""
(handler-case (car 42) (type-error (c) (list (type-error-datum c) (type-error-expected-type c))))
""") == "(42 LIST)\n"
    assert run("--repl", cold, saved, text="""*debugger-hook*
(let ((*debugger-hook* (lambda (c h) (continue c)))) (cerror "Resume" "Try again") 42)
*debugger-hook*
""") == "NIL\n42\nNIL\n"
    assert run("--repl", cold, saved, text="""(list * ** ***)
(defparameter *cache* (make-hash-table :test 'eq))
(setf (gethash 'quote *cache*) 42)
(dotimes (i 100000) (cons i nil))
(gethash 'quote *cache*)
""") == "(NIL NIL NIL)\n*CACHE*\n42\nNIL\n42\nT\n"
    assert run("--repl", cold, text="(list * ** ***)\n") == "(NIL NIL NIL)\n"
    assert saved.read_bytes() == before
    for data in [before[:40], before[:-16], before + b"extra",
                 before[:-1] + bytes([before[-1] ^ 1])]:
        saved.write_bytes(data)
        assert "core" in run("--repl", cold, saved, ok=False)
    # Mismatched executable/image identity is fatal for an explicit core.
    bad = bytearray(before)
    bad[16] ^= 1
    saved.write_bytes(bad)
    assert "incompatible core" in run("--repl", cold, saved, ok=False)
    assert saved.read_bytes() == bad
    # Implicit startup refreshes before processing any user input.
    old = saved.stat().st_ino
    assert run("--repl", cold, text="(+ 3 4)\n") == "7\n"
    assert saved.stat().st_ino != old
    assert run("--repl", cold, saved, text="(list * ** ***)\n") == "(NIL NIL NIL)\n"
    assert run("--repl", cold) == "5\n"
    timings = []
    for _ in range(5):
        start = time.perf_counter()
        assert run("--repl", image, core) == "5\n"
        timings.append((time.perf_counter() - start) * 1000)
    print(f"Core restore passed. Median process through exit {median(timings):.1f} ms")
