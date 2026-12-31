# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Run the pinned Chibi R7RS-small checks with the Evergreen test adapter."""
import argparse
from fractions import Fraction
import os
import re
from pathlib import Path
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[2]
PIN = "56295fae015e25f790f6a71b8ae64643ec663df0"
FILE = "tests/r7rs-tests.scm"
# Never infer success from the number of checks that happened to run.
SECTIONS = {
    "4.1 Primitive expression types": 27,
    "4.2 Derived expression types": 74,
    "4.3 Macros": 26,
    "5 Program structure": 15,
    "6.1 Equivalence Predicates": 25,
    "6.2 Numbers": 298,
    "6.3 Booleans": 18,
    "6.4 Lists": 65,
    "6.5 Symbols": 17,
    "6.6 Characters": 79,
    "6.7 Strings": 130,
    "6.8 Vectors": 43,
    "6.9 Bytevectors": 39,
    "6.10 Control Features": 34,
    "6.11 Exceptions": 30,
    "6.12 Environments and evaluation": 4,
    "6.13 Input and output": 63,
    "Read syntax": 94,
    "Numeric syntax": 231,
    "6.14 System interface": 13,
}
ADAPTER = """(import (scheme base) (scheme char) (scheme lazy) (scheme inexact) (scheme complex)
        (scheme time) (scheme file) (scheme read) (scheme write) (scheme eval)
        (scheme process-context) (scheme case-lambda) (scheme r5rs))
(define (test-begin name) (write name) (newline))
(define (test expected actual)
  (write expected) (newline)
  (write actual) (newline))
(define (test-assert name value) (test #t (if value #t #f)))
(define-syntax test-values
  (syntax-rules ()
    ((_ expected actual)
     (test (call-with-values (lambda () expected) list)
           (call-with-values (lambda () actual) list)))))
(define-syntax test-error
  (syntax-rules ()
    ((_ expr) (expect-error (lambda () expr)))))
(define (expect-error thunk)
  (test #t (call/cc (lambda (exit)
    (with-exception-handler (lambda (e) (exit (error-object? e)))
      (lambda () (thunk) #f))))))
(define (test-end) (write 'end) (newline))
"""


def section(source, name):
    start = source.index(f'(test-begin "{name}")')
    if name == "6.13 Input and output":
        # Read syntax and Numeric syntax are nested suites. End the outer
        # group before either one so their checks are never counted twice.
        end = source.index('\n(test-begin "Read syntax")', start)
        return source[start:end] + "\n(test-end)\n"
    end = source.index("\n(test-end)", start) + len("\n(test-end)")
    return source[start:end] + "\n"


INEXACT = re.compile(r"[+-]?(?:(?:[0-9]+\.[0-9]*|\.[0-9]+)(?:e[+-]?[0-9]+)?|[0-9]+e[+-]?[0-9]+)", re.I)
EXACT = re.compile(r"[+-]?[0-9]+(?:/[0-9]+)?")


def matches(want, got):
    if want == got:
        return True
    # Compare the two components separately. Exponent signs are part
    # of a component and cannot separate the real and imaginary parts.
    if want.endswith("i") and got.endswith("i"):
        a = re.split(r"(?<=[0-9])(?=[+-])", want[:-1])
        b = re.split(r"(?<=[0-9])(?=[+-])", got[:-1])
        return len(a) == len(b) == 2 and all(matches(x, y) for x, y in zip(a, b))
    # Mirror Chibi's test-equal? and approx-equal? for scalar reals.
    if not INEXACT.fullmatch(want) or not (INEXACT.fullmatch(got) or EXACT.fullmatch(got)):
        return False
    try:
        a, b = Fraction(want), Fraction(got)
    except (ValueError, ZeroDivisionError):
        return False
    scale = max(abs(a), abs(b)) if a and b else 1
    return abs(a - b) * 100000 < scale


def reference_matches(ref, got):
    if matches(ref, got):
        return True
    # The two writers choose different bases for bytes. Keep string
    # expectations literal, even when the text looks like a bytevector.
    if ref.startswith("#u8(") and ref.endswith(")"):
        decimal = re.sub(r"#x([0-9a-fA-F]{1,2})\b", lambda m: str(int(m[1], 16)), ref)
        return decimal == got
    if ref.endswith("i") and got.endswith("i"):
        # Chibi can omit a coefficient of one and keep an exact
        # component in an otherwise inexact complex number.
        a = re.split(r"(?<=[0-9])(?=[+-])", ref[:-1])
        b = re.split(r"(?<=[0-9])(?=[+-])", got[:-1])
        if len(a) == len(b) == 2:
            if a[1] in ("+", "-"):
                a[1] += "1"
            mixed = any(INEXACT.fullmatch(x) for x in a)
            return all(matches(x, y) or (mixed and EXACT.fullmatch(x) and INEXACT.fullmatch(y)
                                         and Fraction(x) == Fraction(y)) for x, y in zip(a, b))
    return False


def run_group(command, label, path, name, count, env=None):
    p = subprocess.run([*command, path], cwd=path.parent, text=True, env=env,
                       capture_output=True, timeout=90)
    rows = p.stdout.splitlines()
    if (p.returncode or p.stderr or len(rows) != count * 2 + 2
            or rows[0] != f'"{name}"' or rows[-1] != "end"):
        print(f"{label} {name}: INCOMPLETE ({max(0, len(rows)-1)//2} pairs, "
              f"exit {p.returncode})\n{p.stderr}")
        return None
    return list(zip(rows[1:-1:2], rows[2:-1:2]))


def check(binary, tier, path, name, count, reference):
    rows = run_group([binary, "--tier", tier], tier, path, name, count)
    if rows is None:
        return False
    failures = 0
    for i, (want, got) in enumerate(rows, 1):
        if not matches(want, got):
            failures += 1
            print(f"{tier} {name} #{i}: expected {want}, got {got}")
        elif reference is not None and not reference_matches(reference[i-1][1], got):
            failures += 1
            print(f"{tier} {name} #{i}: Chibi returned {reference[i-1][1]}, got {got}")
    print(f"{tier} {name}: {count - failures}/{count} passed")
    return failures == 0


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--suite", type=Path,
                        default=os.environ.get("CHIBI_SCHEME", ROOT / "build/chibi-scheme"))
    parser.add_argument("--egscm", type=Path, default=ROOT / "target/release/egscm")
    parser.add_argument("--reference", action="store_true",
                        help="also compare each result to Chibi built in the pinned checkout")
    parser.add_argument("--tier", choices=("auto", "t1", "t2"), action="append")
    args = parser.parse_args()
    blob = subprocess.run(["git", "-C", args.suite, "show", f"{PIN}:{FILE}"],
                          capture_output=True, text=True)
    if blob.returncode:
        parser.error(f"Missing Chibi {PIN} in {args.suite}. See tests/languages/README.md")
    groups = re.findall(r'^\(test-begin "([^"]+)"', blob.stdout, re.MULTILINE)
    if groups != ["R7RS", *SECTIONS]:
        parser.error("Suite headings differ from the groups covered by this adapter")
    if args.reference:
        suite = args.suite.resolve()
        head = subprocess.check_output(["git", "-C", suite, "rev-parse", "HEAD"], text=True)
        if head.strip() != PIN or not (suite / "chibi-scheme").is_file():
            parser.error(f"Build Chibi at {PIN} in {suite} before using --reference")
        env = dict(os.environ, LD_LIBRARY_PATH=str(suite), CHIBI_MODULE_PATH=str(suite / "lib"))
    print(f"Chibi {PIN}, {sum(SECTIONS.values())} checks per tier with the Evergreen adapter")
    ok = True
    with tempfile.TemporaryDirectory() as work:
        for name, count in SECTIONS.items():
            path = Path(work) / (name.split()[0] + ".scm")
            path.write_text(ADAPTER + section(blob.stdout, name))
            reference = None
            if args.reference:
                reference = run_group([suite / "chibi-scheme"], "Chibi", path, name, count, env)
                if reference is None:
                    return 1
            for tier in args.tier or ["t1", "t2", "auto"]:
                ok &= check(args.egscm.resolve(), tier, path, name, count, reference)
    if ok:
        print(f"Passed all {sum(SECTIONS.values())} checks in each requested tier")
        if args.reference:
            print("All results also agreed with the Chibi reference")
    return int(not ok)


if __name__ == "__main__":
    raise SystemExit(main())
