# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Exercise bundled SRFIs in a standalone executable, including failing tests."""
from pathlib import Path
import shutil
import subprocess
from tempfile import TemporaryDirectory

program = """
(import (scheme base) (scheme write) (scheme process-context)
        (scheme list) (scheme box) (scheme sort) (scheme vector)
        (prefix (srfi 132) s:) (prefix (srfi 133) v:) (srfi 27)
        (srfi 0) (srfi 1) (srfi 2) (srfi 6) (srfi 8) (srfi 9) (srfi 11)
        (srfi 16) (srfi 23) (srfi 26) (srfi 34) (srfi 39) (srfi 64)
        (srfi 98) (srfi 111) (srfi 112))
(cond-expand
 ((and srfi-1 srfi-64 srfi-27 srfi-132 srfi-133 (library (srfi 1)) (library (srfi 64))
       (library (scheme list)) (library (scheme box))
       (library (scheme sort)) (library (scheme vector))
       (library (srfi 27)) (library (srfi 132)) (library (srfi 133))
       (not (library (srfi 99999)))) (write 'ready))
 (else (error "feature detection failed")))
(newline)
(test-begin "portable" 28)
(test-equal "Evergreen Scheme" (implementation-name))
(test-assert (memq 'srfi-64 (features)))
(test-equal "yes" (get-environment-variable "PROBE"))
(test-equal '(1 3 5 7 9) (filter odd? (iota 10)))
(test-equal '(10 8 6) (iota 3 10 -2))
(test-equal 42 (fold + 0 '(10 12 20)))
(test-equal '(2 4) (receive (evens odds) (partition even? '(1 2 3 4)) evens))
(test-assert (circular-list? (circular-list 'a 'b)))
(test-equal '(1 2) (delete-duplicates '(1 1 2)))
(test-assert (lset= = '(1 2 3) (lset-union = '(2 1) '(3 2))))
(test-equal 42 (and-let* ((n 21) ((positive? n))) (* 2 n)))
(test-equal '(6 7) (map (cut + 5 <>) '(1 2)))
(test-equal '(1 2 3) ((cute list 1 <...>) 2 3))
(test-equal 42 (let ((b (box 0))) (set-box! b 42) (unbox b)))
(test-equal '(3 5 3)
  (let ((p (make-parameter 1 (lambda (x) (+ 1 x)))))
    (p 2) (list (p) (parameterize ((p 0)) (p 4) (p)) (p))))
(test-approximate 1.0 1.001 0.01)
(test-error "predicate" error-object? (error "intentional"))
(test-equal 42 (test-read-eval-string "(+ 20 22)"))
(test-eq list-sort s:list-sort)
(test-eq vector-fold v:vector-fold)
(test-eq vector-ref v:vector-ref)
(test-equal '#(1 2 3) (vector-sort < '#(3 1 2)))
(test-equal '(a b c)
  (map car (list-stable-sort (lambda (x y) (< (cdr x) (cdr y)))
                             '((c . 2) (a . 1) (b . 1)))))
(test-equal 32 (vector-fold (lambda (n a b) (+ n (* a b))) 0 '#(1 2 3) '#(4 5 6)))
(test-assert (random-source? default-random-source))
(test-assert (< 0 (random-real) 1))
(test-error (random-integer 0))
(test-assert
  (let* ((a (make-random-source)) (b (make-random-source))
         (next (random-source-make-integers a))
         (other (random-source-make-integers b))
         (limit (expt 2 100)))
    (random-source-pseudo-randomize! a 1 2)
    (random-source-pseudo-randomize! b 1 2)
    (let* ((saved (random-source-state-ref a)) (n (next limit)))
      (random-source-state-set! a saved)
      (and (exact-integer? n) (<= 0 n) (< n limit)
           (= n (next limit) (other limit))))))
(test-end "portable")
(define r (test-runner-null))
(test-with-runner r
  (test-begin "counters")
  (test-group "inner"
    (test-skip "skip")
    (test-assert (string-append "sk" "ip") (error "skipped"))
    (test-expect-fail 1)
    (test-assert #f)
    (test-expect-fail 1)
    (test-assert #t)
    (test-equal #f (error "unexpected exception"))
    (test-error number? (error "wrong type"))
    (test-eqv 1 1))
  (test-end "counters"))
(write (map (lambda (get) (get r))
            (list test-runner-pass-count test-runner-fail-count
                  test-runner-skip-count test-runner-xfail-count test-runner-xpass-count)))
"""
with TemporaryDirectory() as tmp:
    binary = shutil.copy("target/release/egscm", tmp)
    for tier in ("t1", "t2", "auto"):
        p = subprocess.run([binary, "--tier", tier, "-"], cwd=tmp,
                           env={"HOME": tmp, "PATH": "", "PROBE": "yes"},
                           input=program, text=True, capture_output=True, timeout=90)
        assert (p.returncode, p.stderr, p.stdout.splitlines()) == (
            0, "", ["ready", "%%%% Starting test portable",
                    "# of expected passes      28", "(1 2 1 1 1)"]), p
        print(f"{tier}: 19 bundled SRFIs, 28 assertions and all five runner outcomes passed")
