# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Load Scheme libraries by name from an isolated program directory."""
from pathlib import Path
import shutil
import subprocess
from tempfile import TemporaryDirectory

root = Path(__file__).resolve().parents[2]
example = root / "examples/scheme"
with TemporaryDirectory() as tmp:
    work = Path(tmp)
    binary = shutil.copy(root / "target/release/egscm", work)
    app = work / "app"
    shutil.copytree(example / "demo", app / "demo")
    (app / "a.sld").write_text("(define-library (a) (import (b)))")
    (app / "b.sld").write_text("(define-library (b) (import (a)))")
    (app / "wrong.sld").write_text("(define-library (other))")
    script = app / "main.scm"

    for tier in ("t1", "t2", "auto"):
        def run(source, output="", error=None):
            script.write_text(source)
            p = subprocess.run([binary, "--tier", tier, "app/main.scm"], cwd=work,
                               env={"HOME": tmp, "PATH": ""}, text=True,
                               capture_output=True, timeout=30)
            assert p.stdout == output, p
            if error:
                assert p.returncode == 1 and error in p.stderr and "main.scm:" in p.stderr, p
            else:
                assert (p.returncode, p.stderr) == (0, ""), p

        run((example / "library.scm").read_text(), "(42 42 1)\n")
        run("""
            (define-library (counter 1)
              (import (demo sum))
              (export (rename state count)))
            (import (scheme base) (scheme write) (counter 1)
                    (only (demo sum) double!) (evergreen diagnostics))
            (double! 3)
            (collect-garbage)
            (double! 4)
            (write (count))
        """, "2")
        run("(import (demo sum)) (helper 1)", error="unbound variable helper")
        run("(import (a))", error="circular library import")
        run("(import (wrong))", error="expected one matching library")
        run("(import (missing))", error="unsupported library")
        run("(define-library (empty) (export unknown))", error="missing definition")
        run("(define-library (dup) (import (scheme base)) (export + +))",
            error="duplicate exported name")
        run("(import (scheme base)) (set! + -)", error="cannot modify imported binding")
        run("(import (scheme base)) (define + -)", error="cannot modify imported binding")
        run("(import (scheme base)) (define-syntax if (syntax-rules () ((_ x) x)))",
            error="cannot modify imported binding")
        run("(import (scheme base)) (import (rename (only (scheme base) -) (- +)))",
            error="conflicting imports")
        run("(define-library (bad) (import (scheme base)) (begin (set! + -)))",
            error="cannot modify imported binding")
        run("(import (scheme base) (scheme write)) (import (only (scheme base) +))"
            "(write (let ((+ -)) (set! + *) (+ 6 7)))", "42")
        print(f"{tier}: library search, private helpers, re-exports, GC and errors passed")
