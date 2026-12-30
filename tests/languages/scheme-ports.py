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
(define bytes (open-input-bytevector #u8(0 255 128)))
(define buf (make-bytevector 5 42))
(parameterize ((current-input-port bytes))
  (list (peek-u8) (peek-u8) (read-u8) (peek-u8) (read-bytevector! buf bytes 1 4)
        buf (read-bytevector 0) (eof-object? (peek-u8)) (eof-object? (read-u8))))
(define dest (open-output-bytevector))
(parameterize ((current-output-port dest))
  (write-u8 0)
  (write-bytevector (make-bytevector 1000 255))
  (flush-output-port))
(define old (get-output-bytevector dest))
(bytevector-u8-set! old 0 1)
(close-output-port dest)
(define fresh (get-output-bytevector dest))
(list (bytevector? fresh) (bytevector-length fresh)
      (bytevector-u8-ref fresh 0) (bytevector-u8-ref fresh 1000))
(guard (e (else 'wrong-type)) (read-char bytes))
(guard (e (else 'wrong-type)) (write-u8 0 (open-output-string)))
(guard (e (else 'bad-range)) (read-bytevector! buf bytes -1 1))
(guard (e (else 'bad-byte)) (write-u8 256 (open-output-bytevector)))
'''
expected = [
    r'(42 #\space #\space "a" "b" "c" "λ" "" #t)',
    '20', '22', '#f', 'closed', 'escaped', '#t', 'done', '#t',
    '"(x a)23!"', '"(x a)23!?"', 'closed', 'wrong-direction',
    '(0 0 0 255 2 #u8(42 255 128 42 42) #u8() #t #t)',
    '(#t 1001 0 255)', 'wrong-type', 'wrong-type', 'bad-range', 'bad-byte',
]
for tier in ("t1", "t2", "auto"):
    p = subprocess.run([binary, "--tier", tier], input=program, text=True,
                       capture_output=True, timeout=30)
    assert (p.returncode, p.stdout.splitlines(), p.stderr) == (0, expected, ""), (
        p.returncode, p.stdout, p.stderr)
    print(f"{tier}: text and binary ports, line endings, call/cc, current ports and closing passed")
