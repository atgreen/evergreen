# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Check shared port positions and dynamic current ports across nonlocal exits."""
from pathlib import Path
import subprocess

binary = Path(__file__).resolve().parents[2] / "target/release/egscm"
program = r'''
(define p (open-input-string "42 a\r\nb\rc\nλ"))
(parameterize ((current-input-port p))
  (list (read) (peek-char) (read-char) (read-line) (read-line) (read-line)
        (read-string 3) (read-string 0) (eof-object? (read-char))))
(call-with-port p (lambda (in) (values 20 22)))
(input-port-open? p)
(close-input-port p)
(guard (e (else 'closed)) (read-char p))
(define out (open-output-string))
(define default (current-output-port))
(define resume #f)
(call/cc (lambda (leave)
  (parameterize ((current-output-port out))
    (display '("x" #\a))
    (call/cc (lambda (k) (set! resume k) (leave 'escaped)))
    (write-string "1234" (current-output-port) 1 3)
    (write-char #\!)
    (flush-output-port)
    'done)))
(eq? default (current-output-port))
(collect-garbage)
(resume 0)
(eq? default (current-output-port))
(define s (get-output-string out))
(string-set! s 0 #\?)
(get-output-string out)
(display "?" out)
(close-port out)
(get-output-string out)
(guard (e (else 'closed)) (display "bad" out))
(guard (e (else 'wrong-direction)) (read-char (open-output-string)))
'''
expected = [
    r'(42 #\space #\space "a" "b" "c" "λ" "" #t)',
    '20', '22', '#f', 'closed', 'escaped', '#t', 'done', '#t',
    '"(x a)23!"', '"(x a)23!?"', 'closed', 'wrong-direction',
]
for tier in ("t1", "t2", "auto"):
    p = subprocess.run([binary, "--tier", tier], input=program, text=True,
                       capture_output=True, timeout=30)
    assert (p.returncode, p.stdout.splitlines(), p.stderr) == (0, expected, ""), (
        p.returncode, p.stdout, p.stderr)
    print(f"{tier}: text ports, line endings, call/cc, current ports and closing passed")
