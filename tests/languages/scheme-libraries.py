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
    (app / "noisy.sld").write_text("""
        (define-library (noisy) (import (scheme base) (scheme write))
          (begin (display "loaded")))""")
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

        run("""
            (import (scheme base) (scheme write))
            (write (list (cond-expand
                           ((and r7rs (library (scheme base)) (not (library (no such lib)))) 42)
                           (else 0))
                         (cond-expand ((or) 0) ((and) 2))
                         (cond-expand (no-such-feature 3) (else 4))))
        """, "(42 2 4)")
        run("""
            (define-library (empty))
            (define-library (chosen)
              (cond-expand
                (absent (import (missing)))
                ((and (library (empty)) (library (demo sum)) (library (noisy)))
                 (import (scheme base) (scheme write) (demo sum))
                 (cond-expand (evergreen (export answer)))
                 (begin (define answer (add 40 2)) (display "chosen")))
                (else (unsupported))))
            (import (scheme base) (scheme write) (chosen) (noisy))
            (write answer)
        """, "chosenloaded42")
        run("""
            (import (rename (scheme base) (cond-expand choose)) (scheme write))
            (define-syntax pick (syntax-rules () ((_ x) (choose (r7rs x) (else 0)))))
            (write (let ((r7rs #f) (begin +) (choose -))
                     (list (pick 42) (choose 5 2))))
            (choose (evergreen (define result 5)) (else (unbound)))
            (write result)
        """, "(42 3)5")
        run("(cond-expand (else 0) (r7rs 1))", error="else must be last")
        run("(cond-expand ((not a b) 0))", error="invalid feature requirement")
        run("(cond-expand ((library) 0))", error="invalid feature requirement")
        run("(import (scheme write)) (cond-expand (else 42))", error="unimported syntax")
        print(f"{tier}: static feature and library selection without initialization passed")
