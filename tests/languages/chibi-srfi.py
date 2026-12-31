# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Run unmodified SRFI libraries from the pinned Chibi checkout."""
import argparse
import os
from pathlib import Path
import subprocess
import tempfile

from r7rs import PIN, ROOT

COUNTS = {113: 255}
# Match the Chibi test interface used by these sources. In particular,
# the set tests install their own comparator for each group of updates.
# Chibi compares fresh set records structurally. Evergreen records have
# identity, so compare their contents with the public SRFI 113 predicates.
SET_EQUAL = """
    (define (same? a b)
      (cond ((set? a) (and (set? b) (set=? a b)))
            ((bag? a) (and (bag? b) (bag=? a b)))
            (else (equal? a b))))
"""
ADAPTER = """(define-library (chibi test)
  (import (scheme base) (scheme write) {imports})
  (export test-begin test-end test-group test test-assert test-not test-error
          current-test-comparator checks)
  (begin
    {equality}
    (define current-test-comparator (make-parameter same?))
    (define checks 0)
    (define (check ok expression)
      (set! checks (+ checks 1))
      (unless ok (write expression) (newline) (error "failed Chibi assertion")))
    (define (test-begin name) #t)
    (define (test-end) #t)
    (define-syntax test-group
      (syntax-rules () ((_ name body ...) (let () body ...))))
    (define-syntax test
      (syntax-rules ()
        ((_ want expr) (check ((current-test-comparator) want expr) 'expr))
        ((_ name want expr) (test want expr))))
    (define-syntax test-assert
      (syntax-rules () ((_ expr) (check expr 'expr))))
    (define-syntax test-not
      (syntax-rules () ((_ expr) (check (not expr) 'expr))))
    (define-syntax test-error
      (syntax-rules ()
        ((_ expr) (check (guard (ex (else #t)) expr #f) 'expr))))))
"""


def run(suite, binary, number, tiers):
    with tempfile.TemporaryDirectory() as tmp:
        work = Path(tmp)
        (work / "chibi").mkdir()
        (work / "chibi/test.sld").write_text(ADAPTER.format(
            imports="(srfi 113)" if number == 113 else "",
            equality=SET_EQUAL if number == 113 else "(define same? equal?)"))
        path = f"srfi/{number}/test.sld"
        (work / path).parent.mkdir(parents=True)
        (work / path).write_bytes(subprocess.check_output(
            ["git", "-C", suite, "show", f"{PIN}:lib/{path}"]))
        source = f"""(import (scheme base) (scheme write)
                         (chibi test) (srfi {number} test))
(run-tests)
(write checks)
(newline)
"""
        for tier in tiers:
            p = subprocess.run([binary, "--tier", tier, "-I", work, "-"], cwd=work,
                               input=source, capture_output=True, text=True, timeout=240)
            if p.returncode or p.stderr or p.stdout != f"{COUNTS[number]}\n":
                raise SystemExit(f"{tier} SRFI {number} exit {p.returncode}\n{p.stdout}{p.stderr}")
            print(f"{tier} Chibi SRFI {number} passed {COUNTS[number]} checks", flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--suite", type=Path, default=os.environ.get("CHIBI_SCHEME", ROOT / "build/chibi-scheme"))
    parser.add_argument("--egscm", type=Path, default=ROOT / "target/release/egscm")
    parser.add_argument("--tier", action="append", choices=("t1", "t2", "auto"))
    parser.add_argument("--srfi", type=int, action="append", choices=COUNTS)
    args = parser.parse_args()
    for number in args.srfi or COUNTS:
        run(args.suite, args.egscm.resolve(), number, args.tier or ["t1", "t2", "auto"])
