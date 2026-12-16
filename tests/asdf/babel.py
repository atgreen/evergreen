# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Check cold, cached and forced Babel loads on Linux x86-64 using the pinned EGCL ports."""
from pathlib import Path
import subprocess
import tempfile
import time

here = Path(__file__).resolve().parent
root = here.parents[1]
registry = root / "build/babel-ports/ocicl"
for line in (here / "ports/ocicl.csv").read_text().splitlines():
    if not (registry / line.split(", ")[-1]).is_file():
        raise SystemExit("Install the pinned ports as described in tests/asdf/README.md")

source = (here / "babel.lisp").read_text()
probe = """(progn (setf *compile-verbose* nil) (values))
(list (package-name *package*) (find-package :babel)
      (every (lambda (f) (member f *features*))
             '(:egcl :linux :unix :x86-64 :64-bit :little-endian)))
"""
expected = ['("COMMON-LISP-USER" NIL T)', 'T', '*BYTES*', '"Héλ🌲"', 'NIL', 'NIL']

with tempfile.TemporaryDirectory() as home:
    env = dict(PATH="/nonexistent", HOME=home, LANG="C.UTF-8",
               XDG_CONFIG_DIRS=home, XDG_DATA_DIRS=home)
    hidden = subprocess.run([root / "target/release/egcl"], cwd=home,
                            input="(asdf:load-system :babel)\n", text=True, capture_output=True,
                            env=dict(env, CL_SOURCE_REGISTRY="(:source-registry :ignore-inherited-configuration)"),
                            timeout=30)
    assert hidden.returncode == 0 and not hidden.stdout, hidden
    assert "ASDF could not find component :BABEL" in hidden.stderr, hidden
    for phase in ("cold", "warm"):
        start = time.monotonic()
        result = subprocess.run([root / "target/release/egcl"], cwd=home, env=env,
                                input=probe + source, text=True, capture_output=True, timeout=300)
        if result.returncode or result.stderr or result.stdout.splitlines() != expected:
            raise RuntimeError(phase, result)
        files = {p: p.stat().st_mtime_ns for p in Path(home).rglob("*.fasl")}
        if phase == "cold":
            required = {"tf-egcl.fasl", "strings.fasl", "gbk-map.fasl", "sharp-backslash.fasl"}
            if not required.issubset(p.name for p in files):
                raise RuntimeError("Missing dependency or Babel FASLs", files)
            cached = files
        elif files != cached:
            raise RuntimeError("Warm load changed the FASL cache")
        print(f"Babel {phase} passed in {time.monotonic() - start:.2f}s with {len(files)} FASLs", flush=True)

    # Replay the package definitions from source in an already populated world.
    rebuild = """(progn (setf *compile-verbose* nil) (values))
(asdf:load-system :babel)
(defparameter *original-package* (find-package :babel-encodings))
(defparameter *original-symbol* 'babel:string-to-octets)
(asdf:load-system :babel :force t)
(eq *original-package* (find-package :babel-encodings))
(eq *original-symbol* 'babel:string-to-octets)
"""
    result = subprocess.run([root / "target/release/egcl"], cwd=home, env=env,
                            input=rebuild + source, text=True, capture_output=True, timeout=300)
    prefix = ["T", "*ORIGINAL-PACKAGE*", "*ORIGINAL-SYMBOL*", "T", "T", "T"]
    if result.returncode or result.stderr or result.stdout.splitlines() != prefix + expected[1:]:
        raise RuntimeError("forced rebuild", result)
    if not any(p.name == "gbk-map.fasl" and p.stat().st_mtime_ns != stamp
               for p, stamp in cached.items()):
        raise RuntimeError("Forced load did not rebuild Babel")
    print("Babel forced rebuild preserved package and symbol identity", flush=True)
