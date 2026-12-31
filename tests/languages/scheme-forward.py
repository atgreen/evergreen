# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""A script can define mutually recursive procedures without a wrapper."""
from pathlib import Path
import subprocess
import tempfile

binary = Path("target/release/egscm").resolve()
program = """#!/usr/bin/env egscm
(import (rename (scheme base) (define def)) (scheme write))
(cond-expand
  (r7rs (begin (def (first n) (if (= n 0) answer (second (- n 1))))))
  (else (error "unexpected feature set")))
(def second (lambda (n) (if (= n 0) 0 (first (- n 1)))))
(def answer (begin (display "once ") 42))
(write (first 20))
"""
with tempfile.TemporaryDirectory() as d:
    source = Path(d) / "forward.scm"
    source.write_text(program)
    for tier in ("t1", "t2", "auto"):
        for file in [source, "-"]:
            p = subprocess.run([binary, "--tier", tier, file], input=program, text=True,
                               capture_output=True, timeout=30)
            assert (p.returncode, p.stdout, p.stderr) == (0, "once 42", ""), p
        print(tier, "forward bindings and initialization order passed")
    dest = Path(d) / "saved"
    p = subprocess.run([binary, "--build", dest, source], capture_output=True, timeout=60)
    assert (p.returncode, p.stdout, p.stderr) == (0, b"", b""), p
    source.unlink()
    assert subprocess.check_output([dest], timeout=30) == b"once 42"
    p = subprocess.run([binary, "-"], input="(define (f) (typo))\n(define (g) 2)\n(f)",
                       text=True, capture_output=True, timeout=30)
    assert p.returncode == 1 and "<stdin>:1:14: unbound variable typo" in p.stderr, p

    for bad in [" #!/bin/sh", "\n#!/bin/sh", "#!unknown"]:
        p = subprocess.run([binary, "-"], input=bad, capture_output=True, text=True, timeout=30)
        assert p.returncode == 1 and "unknown reader directive" in p.stderr, p
