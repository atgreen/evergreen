# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Test wide calls, argument order and multi-shot reentry into later operands."""
import subprocess

binary = "target/release/egscm"
source = """(import (scheme base) (scheme write) (evergreen diagnostics))
(define visits 0)
(define resume #f)
(define (once n) (set! visits (+ visits 1)) n)
"""
expected = ""
for width in (63, 64, 65, 255, 256, 257, 1024):
    values = " ".join(map(str, range(width)))
    source += f"(write (vector->list (vector {values})))\n"
    expected += f"({values})"
parts = list(map(str, range(300)))
parts[10] = "(once 10)"
parts[150] = "(call/cc (lambda (k) (set! resume k) 150))"
parts[290] = "(once 290)"
source += f"""
(define (check . xs)
  (write (list (length xs) (list-ref xs 10) (list-ref xs 150)
               (list-ref xs 290) visits)))
(check {' '.join(parts)})
(collect-garbage)
(resume 151)
(collect-garbage)
(resume 152)
"""
expected += "(300 10 150 290 2)(300 10 151 290 3)(300 10 152 290 4)"
for tier in ("t1", "t2", "auto"):
    p = subprocess.run([binary, "--tier", tier, "-"], input=source, text=True,
                       capture_output=True, timeout=90)
    assert (p.returncode, p.stdout, p.stderr) == (0, expected, ""), p
    print(tier, "calls up to 1024 arguments and repeated operand continuations passed")
