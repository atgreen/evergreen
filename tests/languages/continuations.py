# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Use a saved continuation as a first-class procedure across REPL forms."""
import os
from pathlib import Path
import subprocess

# EGSCM selects another build, such as target/release/egscm-direct.
root = Path(__file__).resolve().parents[2]
binary = root / os.environ.get("EGSCM", "target/release/egscm")
# The native-call build runs the loop too quickly for the background
# compiler to finish, so EGSCM_WARM lengthens it.
warm = os.environ.get("EGSCM_WARM", "1000000")
program = """
(call/cc (lambda (escape) (+ 1 (escape 42))))
(define saved #f)
(define count 0)
(define (capture n)
  (+ (begin (set! count (+ count 1)) n)
     (call-with-current-continuation (lambda (k) (set! saved k) 2))))
(capture 40)
(collect-garbage)
(+ 5000 (saved 3))
(collect-garbage)
(apply saved '(4))
count
(define branch #f)
(if (call/cc (lambda (k) (set! branch k) #f)) 'yes 'no)
(branch #t)
(branch #f)
(define (through f) (f))
(+ 1 (through (lambda () (call/cc (lambda (k) (set! saved k) 41)))))
(saved 42)
"""
expected = ["42", "42", "43", "44", "1", "no", "yes", "no", "42", "43"]
for tier in ("t1", "t2", "auto"):
    p = subprocess.run([binary, "--tier", tier], input=program, text=True,
                       capture_output=True, timeout=60)
    assert (p.returncode, p.stderr, p.stdout.splitlines()) == (0, "", expected), p
    print(f"{tier}: escape, repeated re-entry, captured temporaries and branches passed")

wind = """
(define k #f)
(define log '())
(define (record x) (set! log (cons x log)))
(define (inner)
  (dynamic-wind (lambda () (record 'enter))
    (lambda () (call/cc (lambda (resume) (set! k resume) 10)))
    (lambda () (record 'leave))))
(dynamic-wind (lambda () (record 'outer-in))
  (lambda () (+ 1 (inner)))
  (lambda () (record 'outer-out)))
log
(set! log '())
(collect-garbage)
(k 41)
log
(set! log '())
(call/cc (lambda (out)
  (dynamic-wind (lambda () (record 'before))
    (lambda () (out 7))
    (lambda () (record 'after)))))
log
(call-with-values (lambda () (values)) list)
(call-with-values (lambda () (values 20 22)) +)
(call-with-values (lambda () (call/cc (lambda (resume) (set! k resume) (values 1 2)))) list)
(k 3 4 5)
(call-with-values
  (lambda () (dynamic-wind (lambda () #f) (lambda () (values 3 4)) (lambda () #f)))
  list)
"""
trace = "(outer-out leave enter outer-in)"
expected = ["11", trace, "42", trace, "7", "(after before)", "()", "42",
            "(1 2)", "(3 4 5)", "(3 4)"]
for tier in ("t1", "t2", "auto"):
    p = subprocess.run([binary, "--tier", tier], input=wind, text=True,
                       capture_output=True, timeout=60)
    assert (p.returncode, p.stderr, p.stdout.splitlines()) == (0, "", expected), p
    print(f"{tier}: dynamic-wind entry, escape and re-entry, multiple values passed")

# Both sibling paths are inside the same outer wind. A jump from B
# back to A must leave B and re-enter A without restarting the parent.
siblings = """
(define k #f)
(define log '())
(define (record x) (set! log (cons x log)))
(dynamic-wind (lambda () (record 'in))
 (lambda ()
   (if (dynamic-wind (lambda () (record 'a))
         (lambda () (call/cc (lambda (resume) (set! k resume) #t)))
         (lambda () (record 'end-a)))
       (dynamic-wind (lambda () (record 'b))
         (lambda () (k #f))
         (lambda () (record 'end-b)))
       42))
 (lambda () (record 'out)))
log
"""
for tier in ("t1", "t2", "auto"):
    p = subprocess.run([binary, "--tier", tier], input=siblings, text=True,
                       capture_output=True, timeout=60)
    assert (p.returncode, p.stderr, p.stdout.splitlines()) == (
        0, "", ["42", "(out end-a a end-b b end-a a in)"]), p
    print(f"{tier}: sibling jump preserves the common outer wind")

exceptions = """
(define saved #f)
(with-exception-handler (lambda (x) (+ 2 x))
  (lambda () (raise-continuable (call/cc (lambda (k) (set! saved k) 40)))))
(collect-garbage)
(with-exception-handler (lambda (x) 99) (lambda () (saved 41)))
(saved 42)
(define log '())
(define (record x) (set! log (cons x log)))
(call/cc (lambda (escape)
  (with-exception-handler (lambda (x) (record x) (escape 42))
    (lambda ()
      (dynamic-wind (lambda () (record 'before))
        (lambda () (raise 'error))
        (lambda () (record 'after)))))))
log
(with-exception-handler (lambda (x) (+ x 1))
  (lambda () (with-exception-handler (lambda (x) (raise-continuable (+ x 1)))
               (lambda () (raise-continuable 40)))))
"""
for tier in ("t1", "t2", "auto"):
    p = subprocess.run([binary, "--tier", tier], input=exceptions, text=True,
                       capture_output=True, timeout=60)
    assert (p.returncode, p.stderr, p.stdout.splitlines()) == (
        0, "", ["42", "43", "44", "42", "(after error before)", "42"]), p
    print(f"{tier}: saved handlers, exception escape and handler nesting passed")

promotion = """
(import (evergreen diagnostics))
(define saved #f)
(define (count-down n)
  (if (= n 0) 40 (count-down (- n 1))))
(procedure-tier count-down)
(+ (call/cc (lambda (k) (set! saved k) 2)) (count-down 1))
(count-down WARM)
(procedure-tier count-down)
(collect-garbage)
(saved 3)
(saved 4)
"""
# The native-call build would compile COUNT-DOWN with T2 at once. Start it
# in T1 so the saved continuation crosses a promotion.
p = subprocess.run([binary, "--tier", "auto"], input=promotion.replace("WARM", warm), text=True,
                   capture_output=True, timeout=60,
                   env={**os.environ, "EGSCM_EAGER_T2_MS": "0"})
assert (p.returncode, p.stderr, p.stdout.splitlines()) == (
    0, "", ["1", "42", "40", "2", "43", "44"]), p
print("auto: resumed after count-down promoted from T1 to T2 and full GC")

failures = """
(define log '())
(define (record x) (set! log (cons x log)))
(define (probe thunk)
  (call/cc (lambda (exit)
    (with-exception-handler (lambda (e) (exit (error-object? e)))
      (lambda () (dynamic-wind (lambda () (record 'before))
                    thunk (lambda () (record 'after))))))))
(probe (lambda () (apply + 3)))
log
(probe (lambda () (apply +)))
(probe (lambda () (apply + '(1 . 2))))
(call/cc (lambda (exit)
 (with-exception-handler
  (lambda (e) (exit (list (error-object-message e) (error-object-irritants e))))
  (lambda () (error "broken" 1 2)))))
(set! log '())
(dynamic-wind (lambda () (record 'before)) (lambda () (car 3))
              (lambda () (record 'after)))
log
(+ 40 2)
"""
for tier in ("t1", "t2", "auto"):
    p = subprocess.run([binary, "--tier", tier], input=failures, text=True,
                       capture_output=True, timeout=60)
    assert p.returncode == 0 and p.stdout.splitlines() == [
        "#t", "(after before)", "#t", "#t", '("broken" (1 2))', "(after before)", "42"], p
    assert p.stderr.count("<stdin>:") == 1 and "car needs a pair" in p.stderr, p
    print(f"{tier}: primitive errors, handler exits, unwinding and REPL recovery passed")

iteration = """
(define saved #f)
(define (visit n)
  (if (= n 2) (call/cc (lambda (k) (set! saved k) 20)) n))
(map visit '(1 2 3))
(collect-garbage)
(saved 42)
(saved 43)
(call/cc (lambda (exit)
  (for-each (lambda (x) (if (negative? x) (exit x))) '(4 -3 -5))))
(define cycle (list 1 2))
(set-cdr! (cdr cycle) cycle)
(map * cycle '(10 20 30 40 50))
(vector-map + #(1 2 3) #(4 5))
(string-map (lambda (x) x) "abc")
"""
for tier in ("t1", "t2", "auto"):
    p = subprocess.run([binary, "--tier", tier], input=iteration, text=True,
                       capture_output=True, timeout=60)
    assert (p.returncode, p.stderr, p.stdout.splitlines()) == (
        0, "", ["(1 20 3)", "(1 42 3)", "(1 43 3)", "-3", "(10 40 30 80 50)",
                "#(5 7)", '"abc"']), p
    print(f"{tier}: resumed map, escaped for-each, cyclic and uneven inputs passed")

guard = """
(define log '())
(define (record x) (set! log (cons x log)))
(guard (e (else (record e) 42))
  (dynamic-wind (lambda () (record 'before))
                (lambda () (raise 'caught))
                (lambda () (record 'after))))
log
(with-exception-handler (lambda (e) (+ e 2))
  (lambda () (guard (e ((negative? e) 'negative))
               (raise-continuable 40))))
(define out (open-output-string))
(display "abc" out)
(get-output-string out)
(display "d" out)
(get-output-string out)
"""
for tier in ("t1", "t2", "auto"):
    p = subprocess.run([binary, "--tier", tier], input=guard, text=True,
                       capture_output=True, timeout=60)
    assert (p.returncode, p.stderr, p.stdout.splitlines()) == (
        0, "", ["42", "(caught after before)", "42", '"abc"', '"abcd"']), p
    print(f"{tier}: guard cleanup order, continuable re-raise and retained output passed")

search = """
(define k #f)
(define (compare key x)
  (if (= x 2)
      (call/cc (lambda (resume) (set! k resume) #f))
      (= key x)))
(member 3 '(1 2 3 4) compare)
(collect-garbage)
(k #t)
(k #f)
(assoc 3 '((1 a) (2 b) (3 c)) compare)
(k #t)
(k #f)
"""
for tier in ("t1", "t2", "auto"):
    p = subprocess.run([binary, "--tier", tier], input=search, text=True,
                       capture_output=True, timeout=60)
    assert (p.returncode, p.stderr, p.stdout.splitlines()) == (
        0, "", ["(3 4)", "(2 3 4)", "(3 4)", "(3 c)", "(2 b)", "(3 c)"]), p
    print(f"{tier}: member and assoc resume a saved predicate passed")
