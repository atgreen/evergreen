# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Search the script directory, installed libraries and package environments."""
from pathlib import Path
import subprocess
from tempfile import TemporaryDirectory

binary = Path("target/release/egscm").resolve()
with TemporaryDirectory() as tmp:
    root = Path(tmp)
    app = root / "app"
    app.mkdir()
    for n, path in enumerate(("one", "two", "third dir", "prefix/share/snow/chibi",
                              "project/.akku/lib", ".")):
        lib = root / path / "example"
        lib.mkdir(parents=True)
        (lib / "v.sld").write_text("""
            (define-library (example v)
              (import (scheme base)) (export v) (include "value.scm"))""")
        (lib / "value.scm").write_text(f"(define v {n})")
    (app / "main.scm").write_text("""
        (import (scheme base) (scheme write) (scheme process-context))
        (cond-expand ((library (example v)) #t) (else (error "absent")))
        (import (example v))
        (write (list v (cdr (command-line))))""")

    def check(expected, *options, **env):
        p = subprocess.run([binary, *options, "app/main.scm", "-I", "arg"], cwd=root,
                           env=env, text=True, capture_output=True, timeout=30)
        if expected is None:
            assert p.returncode == 1 and "absent" in p.stderr, p
        else:
            assert (p.returncode, p.stdout, p.stderr) == (0, f'({expected} ("-I" "arg"))', ""), p

    check(None, EGSCM_LIBRARY_PATH=":missing::")
    check(2, EGSCM_LIBRARY_PATH="missing:third dir/:one", CHIBI_MODULE_PATH="two")
    check(0, "-I", "one", "-I", "two", EGSCM_LIBRARY_PATH="third dir")
    check(3, "--snow", "prefix")
    check(4, "--akku", "project")
    check(4, CHIBI_MODULE_PATH="project/.akku/lib:")
    (app / "example").symlink_to(root / "two/example")
    check(1, "-I", "one")
    p = subprocess.run([binary, "-I"], capture_output=True, timeout=30)
    assert p.returncode == 2 and b"Usage" in p.stderr, p
    print("egscm library precedence, package layouts, include paths and argv passed")
