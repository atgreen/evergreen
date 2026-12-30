# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Read and write delimiter characters, non-ASCII text and controls."""
from pathlib import Path
import subprocess

binary = Path(__file__).resolve().parents[2] / "target/release/egs"
characters = r"""
(import (scheme base) (scheme char) (scheme read) (scheme write))
(define (roundtrip ch)
  (let ((out (open-output-string)))
    (write ch out)
    (read (open-input-string (get-output-string out)))))
(map (lambda (c) (char->integer (roundtrip c)))
  (list #\( #\) #\; #\space #\newline #\x1F700 #\null #\\ #\| #\x))
(list (char-alphabetic? #\国) (char-numeric? #\٠) (digit-value #\٠)
      (char<? #\a #\c #\b) (char-ci=? #\ς #\Σ))
#\space
#\xD800
#\x110000
(integer->char -1)
(+ 40 2)
"""
for tier in ("t1", "t2", "auto"):
    p = subprocess.run([binary, "--tier", tier], input=characters, text=True,
                       capture_output=True, timeout=30)
    assert p.returncode == 0 and p.stdout.splitlines() == [
        "(40 41 59 32 10 128768 0 92 124 120)", "(#t #t 0 #f #t)", r"#\space", "42"], p
    assert p.stderr.count("<stdin>:") == 3 and p.stderr.count("invalid character") == 2, p
    assert "invalid Unicode scalar" in p.stderr, p
    print(f"{tier}: Unicode properties, character round trips and scalar errors passed")
