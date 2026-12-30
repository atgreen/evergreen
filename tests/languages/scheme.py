# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Check the standalone Scheme executable away from the checkout."""
from pathlib import Path
import shutil
import subprocess
import tempfile

root = Path(__file__).resolve().parents[2]


def run(*args, source="", status=0):
    result = subprocess.run([work / "egscm", *args], cwd=work,
                            env={"HOME": str(work), "PATH": "/nonexistent"},
                            input=source, capture_output=True, text=True, timeout=60)
    assert result.returncode == status, result
    return result


with tempfile.TemporaryDirectory() as directory:
    work = Path(directory)
    shutil.copy(root / "target/release/egscm", work)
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
    result = subprocess.run([root / "target/release/egscm", "--tier", tier],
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

definitions = """
(define count 0)
(define-values (a b . c)
  (begin (set! count (+ 1 count)) (values 40 2 3 4)))
(list (+ a b) c count)
(define (new-type)
  (define-record-type box (pack v) box? (v get set-value!))
  (list pack box? get set-value!))
(define t1 (new-type))
(define t2 (new-type))
(define item ((car t1) 40))
(collect-garbage)
(list ((cadr t1) item) ((cadr t2) item))
((list-ref t1 3) item 42)
((list-ref t1 2) item)
(guard (ex (else 'wrong-type)) ((list-ref t2 2) item))
(define-record-type <point> (point y x) point? (x x-coord) (y y-coord))
(list (x-coord (point 5 7)) (y-coord (point 5 7)))
(define-record-type invalid (broken unknown) invalid? (v access))
(define-record-type repeated (bad x) repeated? (x value1) (x value2))
(define-values (one two) (values 1))
(+ 40 2)
"""
for tier in ("t1", "t2", "auto"):
    result = subprocess.run([root / "target/release/egscm", "--tier", tier],
                            input=definitions, capture_output=True, text=True, timeout=60)
    assert (result.returncode, result.stdout.splitlines()) == (
        0, ["(42 (3 4) 1)", "(#t #f)", "42", "wrong-type", "(7 5)", "42"]), result
    assert result.stderr.count("<stdin>:") == 3, result
    assert "unknown constructor field" in result.stderr and "duplicate field" in result.stderr, result
    print(f"{tier}: generative records, value groups and definition errors passed")
