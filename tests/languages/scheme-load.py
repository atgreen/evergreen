# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Load source sequentially and replay the remainder through saved continuations."""
from pathlib import Path
import subprocess
from tempfile import TemporaryDirectory

binary = Path(__file__).resolve().parents[2] / "target/release/egscm"
imports = """
(import (scheme base) (scheme write) (scheme load) (scheme eval)
        (scheme file) (scheme repl) (evergreen diagnostics))
"""
with TemporaryDirectory() as tmp:
    app = Path(tmp) / "app"
    app.mkdir()
    (app / "defs.scm").write_text("""
        (define-syntax twice (syntax-rules () ((_ x) (+ x x))))
        (define n (twice 20))
        (include "add.scm")
        (write (list (eq? in (current-input-port)) (eq? out (current-output-port))))
        (values 1 2)
    """)
    (app / "add.scm").write_text("(define (add x) (+ x n))")
    (app / "bad.scm").write_text('(write "before")\n(')
    (app / "missing.scm").write_text("; comment\n(unknown)")
    (app / "env.scm").write_text("(put (plus 1 2))")
    for tier in ("t1", "t2", "auto"):
        def run(source, output="", error=None):
            p = subprocess.run([binary, "--tier", tier, "-"], cwd=tmp,
                               env={"HOME": tmp, "PATH": ""}, input=imports + source,
                               text=True, capture_output=True, timeout=30)
            if error:
                assert p.returncode == 1 and error in p.stderr, p
            else:
                assert (p.returncode, p.stdout, p.stderr) == (0, output, ""), p

        run("""
            (define in (current-input-port))
            (define out (current-output-port))
            (load "app/defs.scm")
            (write (add 2))
            (load "app/env.scm" (environment '(rename (only (scheme base) +) (+ plus))
                                             '(rename (only (scheme write) write) (write put))))
            (write (guard (e (else 'hidden)) (load "app/env.scm" (interaction-environment))))
            (write (guard (e (else (file-error? e))) (load "absent.scm")))
            (write (guard (e (else (read-error? e))) (load "app/bad.scm")))
        """, '(#t #t)423hidden#t"before"#t')
        run('(load "app/missing.scm")', error="app/missing.scm:2:2")
        (app / "resume.scm").write_text("""
            (display "once")
            (write (call/cc (lambda (k) (set! saved k) 1)))
            (display "again")
        """)
        run("""
            (define saved #f)
            (begin (load "app/resume.scm") (display "!"))
            (delete-file "app/resume.scm")
            (collect-garbage)
            (saved 2)
            (collect-garbage)
            (saved 3)
        """, "once1again!2again!3again!")
        print(f"{tier}: load order, scope, ports, errors and multi-shot replay passed")
