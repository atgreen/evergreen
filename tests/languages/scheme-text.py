# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Read and write delimiter characters, non-ASCII text and controls."""
from pathlib import Path
import subprocess

binary = Path(__file__).resolve().parents[2] / "target/release/egscm"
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

strings = r"""
(define text "Hi\x0;\"\n\\\a\b\t\r\x03BB;")
(define out (open-output-string))
(write text out)
(collect-garbage)
(string=? text (read (open-input-string (get-output-string out))))
(string-ci=? "Straße" "STRASSE")
(string-ci<? "a" "c" "b")
(string-length "A\x1f700;B")
"one\
   two"
(define s (string-copy "abcd"))
(string-copy! s 0 s 1 4)
s
(guard (ex (else (error-object? ex))) (string-copy! s 3 "xyz"))
(guard (ex (else (read-error? ex))) (read (open-input-string "\"\\x110000;\"")))
(guard (ex (else (error-object? ex))) (string-ref "abc" 3))
s
"""
for tier in ("t1", "t2", "auto"):
    p = subprocess.run([binary, "--tier", tier], input=strings, text=True,
                       capture_output=True, timeout=30)
    assert (p.returncode, p.stderr, p.stdout.splitlines()) == (0, "", [
        "#t", "#t", "#f", "3", '"onetwo"', '"bcdd"', "#t", "#t", "#t", '"bcdd"']), p
    print(f"{tier}: string escapes, folding, overlap and invalid bounds passed")

directives = r"""
(define a (open-input-string "#!fold-case Straße |Hello| ABC #!no-fold-case ABC"))
(define b (open-input-string "ABC"))
(read a)
(read a)
(read b)
(read a)
(read a)
(define names '(|a b| |+3| |+i| |#f| |.| |a\\b| |a\|b| || ... + -))
(define out (open-output-string))
(write names out)
(equal? names (read (open-input-string (get-output-string out))))
names
"""
for tier in ("t1", "t2", "auto"):
    p = subprocess.run([binary, "--tier", tier], input=directives, text=True,
                       capture_output=True, timeout=30)
    assert (p.returncode, p.stderr, p.stdout.splitlines()) == (0, "", [
        "strasse", "Hello", "ABC", "abc", "ABC", "#t",
        r"(|a b| |+3| |+i| |#f| |.| |a\\b| |a\|b| || ... + -)"]), p
    print(f"{tier}: isolated reader directives and ambiguous symbol round trips passed")

# Single characters use simple mappings. Strings can expand a character or
# use the adjacent cased characters to choose the Greek final sigma.
casing = r"""
(char->integer (char-upcase (integer->char #x1f80)))
(char->integer (char-foldcase (integer->char #x1fd3)))
(char->integer (char-downcase (integer->char #x130)))
(char->integer (char-foldcase (integer->char #x130)))
(string-upcase "ß")
(string-foldcase "İ")
(string-downcase "ΟΣ ΟΣΑ Σ ΑΣ'Α Α'Σ")
(char->integer (char-upcase (integer->char #x1c8a)))
(digit-value (integer->char #x10d47))
"""
for tier in ("t1", "t2", "auto"):
    p = subprocess.run([binary, "--tier", tier], input=casing, text=True,
                       capture_output=True, timeout=30)
    assert (p.returncode, p.stderr, p.stdout.splitlines()) == (0, "", [
        "8072", "912", "105", "304", '"SS"', '"i\u0307"', '"ος οσα σ ασ\'α α\'ς"', "7305", "7"]), p
    print(f"{tier}: Unicode simple and full mappings, final sigma and Garay digits passed")
