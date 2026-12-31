# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Check scope and tail position in the syntax bundled into egscm."""
from pathlib import Path
import subprocess

binary = Path(__file__).resolve().parents[2] / "target/release/egscm"
program = """
(list 1800/497 #e9.728 #e1e10 (integer? 3.0) (integer? 3/2) (number? 'x))
(list (number->string 12 2) (number->string 255 16) (string->number "#x#i1/10")
      (string->number "1/0") (string->number "1 2") (string->number "1e2"))
(let ((loop 41)) (let loop ((x loop)) (+ x 1)))
(let ((value 0) (memv 0) (let 10))
  (case (begin (set! value (+ 1 value)) 41)
    ((40) 0)
    ((41) => (lambda (x) (+ x value)))))
(let ((a 42))
  (let-values (((a b) (values 1 2)) ((c . rest) (values a 5 6)))
    (list a b c rest)))
(let*-values (((a b) (values 1 2)) ((c . rest) (values a 5 6)))
  (list a b c rest))
(let ((x 0)) (when #t (set! x 41)) (unless #f (set! x (+ x 1))) x)
(do ((i 0 (+ i 1)) (sum 0 (+ sum i)) (k 3)) ((= i 10) (- sum k)))
(define dispatch (case-lambda (() 0) ((x . rest) (list x rest)) (args 'miss)))
(collect-garbage)
(list (dispatch) (dispatch 1) (dispatch 1 2))
(define countdown (case-lambda (() 42) ((n) (if (= n 0) (countdown) (countdown (- n 1))))))
(countdown 10000)
((case-lambda ((x) x)))
(let loop ((x)) x)
(do ((i 2 3 4)) (#t i))
(let ((x 42) (cons #f) (append #f) (list #f)) `(1,@'(2 3) . ,x))
(let ((x 42)) `#(1 ,x ,@'(2 3)))
(let ((x 42)) `(a `(b ,,x ,x)))
(let ((x 0)) (list `(,@(begin (set! x (+ 1 x)) '(1))) x))
`,@'(1 2)
`(a . ,@'(1 2))
(let ((a 1) (b '(2 3))) `((unquote a a) (unquote-splicing b b)))
(let ((q '((append x y) (sqrt 9)))) ``(foo ,,@q))
(quasiquote (unquote 1 2))
(+ 40 2)
"""
for tier in ("t1", "t2", "auto"):
    p = subprocess.run([binary, "--tier", tier], input=program, text=True,
                       capture_output=True, timeout=30)
    assert (p.returncode, p.stdout.splitlines()) == (
        0, ["(1800/497 1216/125 10000000000 #t #f #f)", '("1100" "ff" 0.0625 #f #f 100.0)',
            "42", "42", "(1 2 42 (5 6))", "(1 2 1 (5 6))", "42", "42",
            "(0 (1 ()) (1 (2)))", "42", "(1 2 3 . 42)", "#(1 42 2 3)",
            "(a (quasiquote (b (unquote 42) (unquote x))))", "((1) 1)",
            "(1 1 2 3 2 3)", "(quasiquote (foo (unquote (append x y) (sqrt 9))))", "42"]), p
    assert p.stderr.count("<stdin>:") == 6, p
    assert p.stderr.count("splice requires") == 2 and "expected one template operand" in p.stderr, p
    for text in ("no case-lambda clause", "expected a name", "no matching syntax-rules"):
        assert text in p.stderr, p
    print(f"{tier}: named let, do, case, multiple-value scope and case-lambda passed")
