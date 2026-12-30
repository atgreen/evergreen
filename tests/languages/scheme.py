# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Check the standalone Scheme executable away from the checkout."""
from pathlib import Path
import shutil
import subprocess
import tempfile

root = Path(__file__).resolve().parents[2]


def run(*args, source="", status=0):
    result = subprocess.run([work / "egs", *args], cwd=work,
                            env={"HOME": str(work), "PATH": "/nonexistent"},
                            input=source, capture_output=True, text=True, timeout=60)
    assert result.returncode == status, result
    return result


with tempfile.TemporaryDirectory() as directory:
    work = Path(directory)
    shutil.copy(root / "target/release/egs", work)
    shutil.copy(root / "examples/scheme/adder.scm", work)
    result = run("adder.scm")
    assert (result.stdout, result.stderr) == ("42\n", ""), result
    result = run(source="""
(if #f 0 1)
(if '() 2 0)
(if 0 3 0)
(define (adder x) (lambda (y) (+ x y)))
(define a (adder 40))
(define b (adder 10))
(collect-garbage)
(a 2)
(b 2)
(define (counter x)
  (cons (lambda () (set! x (+ x 1))) (lambda () x)))
(define pair (counter 9))
((car pair))
(collect-garbage)
((cdr pair))
((lambda (+) (+ 6 7)) *)
(define (outer x) (lambda (y) (lambda (z) (+ x y z))))
(((outer 10) 20) 12)
""")
    assert (result.stdout, result.stderr) == ("1\n2\n3\n42\n12\n10\n42\n42\n", ""), result
    result = run(source=")\nmissing\n((lambda (x) x))\n(+ 40 2)\n")
    assert result.stdout == "42\n", result
    for line in (1, 2, 3):
        assert f"<stdin>:{line}:" in result.stderr, result
    (work / "bad.scm").write_text("\n  undefined\n")
    result = run("bad.scm", status=1)
    assert "bad.scm:2:3" in result.stderr, result
print("Standalone Scheme file, REPL, truth, closures, GC and diagnostics passed.")

for tier in ("t1", "t2", "auto"):
    result = subprocess.run([root / "target/release/egs", "--tier", tier],
        input="""
(define x 9)
((lambda () (define x (+ 24 4)) x))
x
(let ((x 1) (y x)) (+ x y))
(define (factory n)
  (define (ping x) (if (= x 0) n (pong (- x 1))))
  (define (pong x) (ping (- x 1)))
  ping)
(define ping (factory 42))
(collect-garbage)
(ping 4)
(define (tail x . xs) xs)
(tail 0 1 2)
((lambda args args))
#(a (b) #t)
""", capture_output=True, text=True, timeout=60)
    assert (result.returncode, result.stdout.splitlines(), result.stderr) == (
        0, ["28", "9", "10", "42", "(1 2)", "()", "#(a (b) #t)"], ""), result
    print(f"{tier}: internal definitions, parallel let, rest lists and vector data passed")
