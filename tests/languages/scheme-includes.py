# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Check lexical scope, file ancestry and declarations in Scheme includes."""
from pathlib import Path
import shutil
import subprocess
from tempfile import TemporaryDirectory

root = Path(__file__).resolve().parents[2]
with TemporaryDirectory() as tmp:
    work = Path(tmp)
    binary = shutil.copy(root / "target/release/egscm", work)
    app = work / "app"
    pieces = app / "demo" / "pieces"
    pieces.mkdir(parents=True)
    (app / "demo" / "math.sld").write_text("""
        (define-library (demo math)
          (include-library-declarations "pieces/api.scm" "deps.scm")
          (include-ci "pieces/base.scm")
          (cond-expand (r7rs (include "pieces/logic.scm"))
                       (else (include "absent.scm"))))""")
    (pieces / "api.scm").write_text('(include-library-declarations "exports.scm")')
    (pieces / "exports.scm").write_text('(export answer)')
    (pieces.parent / "deps.scm").write_text('(import (scheme base))')
    (pieces / "base.scm").write_text('(DEFINE K 40)')
    (pieces / "logic.scm").write_text('(define (answer x) (include "add.scm"))')
    (pieces / "add.scm").write_text('(+ k x)')
    (app / "one.scm").write_text('(define x 20)')
    (app / "two.scm").write_text('(define (f) (+ x 22))')
    (app / "local.scm").write_text('(define y (+ x 1)) (+ y 1)')
    (app / "case.scm").write_text('(DEFINE MiXeD "AbC") #!no-fold-case (define Mixed 7)')
    (app / "next.scm").write_text('(DEFINE more 1)')
    (app / "loop.scm").write_text('(include "demo/../again.scm")')
    (app / "again.scm").write_text('(include "./loop.scm")')
    (app / "bad.scm").write_text('; first line\n(unknown 2)')
    (app / "repeat.scm").write_text('(display "A")')
    for tier in ("t1", "t2", "auto"):
        def run(source, output="", error=None):
            (app / "main.scm").write_text(source)
            p = subprocess.run([binary, "--tier", tier, "app/main.scm"], cwd=work,
                               env={"HOME": tmp, "PATH": ""}, text=True,
                               capture_output=True, timeout=30)
            if error:
                assert p.returncode == 1 and error in p.stderr, p
            else:
                assert (p.returncode, p.stdout, p.stderr) == (0, output, ""), p

        run('(import (scheme base) (scheme write) (demo math)) (write (answer 2))', "42")
        run("""
            (import (scheme base) (scheme write))
            (include "one.scm" "two.scm")
            (write (f))
            (write (let ((x 40)) (include "local.scm")))
            (write (let ((x 2) (k 40)) (if #t (include "demo/pieces/add.scm") 0)))
            (include "repeat.scm" "repeat.scm")
        """, "424242AA")
        run("""
            (import (rename (scheme base) (include-ci folded)) (scheme write))
            (folded "case.scm" "next.scm")
            (write (list mixed Mixed more))
            (write (let ((folded +)) (folded 40 2)))
        """, '("AbC" 7 1)42')
        run('(include "loop.scm")', error="circular include")
        run('(include "bad.scm")', error="bad.scm:2:2")
        run('(include "missing.scm")', error="missing.scm")
        run('(include)', error="expected an include file")
        run('(include (+ 1 2))', error="expected an include file")
        run('(import (scheme write)) (include "one.scm")', error="unimported syntax")
        print(f"{tier}: nested includes, case folding, scopes, cycles and locations passed")
