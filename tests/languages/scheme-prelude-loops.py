# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""A loop in a program with no import still runs its arithmetic in line.

The prelude's procedures can be redefined. A program file is read whole
before it runs, and a procedure it never defines or assigns is treated
as fixed. One it does redefine is called through its variable. Input
that arrives a form at a time tests, at each use, that the name still
holds its procedure.
"""
from pathlib import Path
import subprocess
import tempfile

binary = Path("target/release/egscm").resolve()
program = """(define (count n) (let loop ((i 0) (x 0)) (if (< i n) (loop (+ i 1) (+ x 3)) x)))
(define (total n) (let loop ((i 0) (x 0.0)) (if (< i n) (loop (+ i 1) (+ x 1.5)) x)))
(define (fib n) (if (< n 2) n (+ (fib (- n 1)) (fib (- n 2)))))
(define (show . xs) (for-each (lambda (x) (display x) (display " ")) xs) (newline))
(show (count 1000) (total 4) (fib 20))
(define real+ +)
(set! + (lambda (a b) (real+ a (real+ b 100))))
(show (count 3) (fib 3))
(set! + real+)
(show (count 1000) (fib 20))
(define < >)
(show (count 5) (fib 3))
(set! < (lambda (a b) #f))
(show (count 5))
"""
expected = "3000 6.0 6765 \n103 202 \n3000 6765 \n0 3 \n0 \n"
# A hundred million steps took more than thirty seconds as calls.
long = "(define (count n) (let loop ((i 0) (x 0)) (if (< i n) (loop (+ i 1) (+ x 3)) x)))\n(display (count 100000000))"
# SPIN is compiled while NOT is the library's. Once NOT is assigned, the
# two call each other a million times, which only a tail call survives.
later = """(define (walk p n) (if (null? p) n (walk (cdr p) (+ n (car p)))))
(display (walk '(1 2 3) 0)) (display " ")
(define (spin n) (if (= n 0) 'done (not (- n 1))))
(set! not (lambda (n) (spin n)))
(display (spin 1000000)) (display " ")
(define (car x) 7)
(display (walk '(1 2 3) 0)) (display " ")
(define v (vector 1 2 3))
(define (pick i) (vector-ref v i))
(set! vector-ref (lambda (v i) 9))
(display (pick 0)) (display " ")
"""
with tempfile.TemporaryDirectory() as d:
    source = Path(d) / "prelude.scm"
    source.write_text(program)
    for tier in ("t1", "t2", "auto"):
        for file in [source, "-"]:
            p = subprocess.run([binary, "--tier", tier, file], input=program, text=True,
                               capture_output=True, timeout=60)
            assert (p.returncode, p.stdout, p.stderr) == (0, expected, ""), p
        print(tier, "prelude loops, redefinition, assignment and restoration passed")
    # A program file is read whole before it runs, which is what shows
    # that it leaves + and < alone. A program on standard input is not,
    # and tests each name where it uses it.
    steps = Path(d) / "long.scm"
    steps.write_text(long)
    for arguments, text in (([steps], None), ([], long)):
        p = subprocess.run([binary, *arguments], input=text, text=True,
                           capture_output=True, timeout=20)
        assert (p.returncode, p.stdout) == (0, "300000000"), p
    print("a hundred million prelude loop steps finished in line, from a file and a pipe")
    for tier in ("t1", "t2", "auto"):
        p = subprocess.run([binary, "--tier", tier], input=later, text=True,
                           capture_output=True, timeout=60)
        assert (p.returncode, p.stdout, p.stderr) == (0, "6 done 21 9 ", ""), p
    print("code compiled before a redefinition calls the new procedure, as a tail call")
    dest = Path(d) / "saved"
    p = subprocess.run([binary, "--build", dest, source], capture_output=True, timeout=60)
    assert (p.returncode, p.stdout, p.stderr) == (0, b"", b""), p
    assert subprocess.check_output([dest], timeout=30).decode() == expected
    print("a saved program keeps the same answers")
