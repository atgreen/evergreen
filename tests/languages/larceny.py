#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Run Larceny's independent R7RS programs without editing their tests."""
import argparse
from pathlib import Path
import re
import shutil
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[2]
PIN = "055102188f98887c10d2a0580d25f797c50e346b"
REMOTE = "https://github.com/larcenists/larceny.git"
COUNTS = {
    "base": 1078, "case-lambda": 5, "char": 139, "complex": 69, "cxr": 28, "eval": 5,
    "file": 75, "inexact": 592, "lazy": 33, "load": 4, "read": 44, "repl": 10,
    "time": 2, "write": 63, "process-context": 2,
    "box": 10, "list": 172, "comparator": 158, "vector": 103, "sort": 2562, "hash-table": 82, "set": 253,
}
# See the corrected R7RS sections 6.2.6, 6.8 and 6.9. Require each entire
# diagnostic, including the dependent vector check. Never accept a count alone.
DISPUTED = {
    # SRFI 125 requires an immutable HASH-TABLE result where supported.
    # The second table is built by HASH-TABLE, the last by HASH-TABLE-COPY.
    "hash-table": [
        ("(map hash-table-mutable? test-tables)",
         "(#t #f #t #t #t #t #t #t #t #t #t #t #t #t #t #f)",
         "(#t #t #t #t #t #t #t #t #t #t #t #t #t #t #t #f)"),
    ],
    "base": [
        ("(begin (vector-copy! a 2 a 0) (quote unspec))", "&error", "unspec"),
        ("a", "#(1 2 3 4 5)", "#(1 2 1 2 3)"),
        ("(bytevector-u8-ref (make-bytevector 10 -1) 9)", "&error", "255"),
        ("(bytevector-u8-ref (make-bytevector 10 -128) 9)", "&error", "128"),
    ],
    "inexact": [("(/ 1.0 0)", "&error", "+inf.0"), ("(/ 0.0 0)", "&error", "+nan.0")],
}


def prepare(suite, work):
    if not suite.exists():
        subprocess.run(["git", "init", "-q", suite], check=True)
        subprocess.run(["git", "-C", suite, "fetch", "--depth=1", REMOTE, PIN], check=True)
    # Extract only pinned files. Ignore local edits and untracked files.
    archive = work / "sources.tar"
    subprocess.run(["git", "-C", suite, "archive", "-o", archive,
                    PIN + ":test/R7RS/Lib", "tests"], check=True)
    shutil.unpack_archive(archive, work, filter="data")
    # The upstream base library uses root-relative include names. Evergreen
    # resolves them relative to the including file, so mirror the fixtures.
    src = work / "tests/scheme"
    mirror = src / "tests/scheme"
    mirror.mkdir(parents=True)
    for file in src.glob("base-test*.scm"):
        shutil.copyfile(file, mirror / file.name)


def expected(name):
    count = COUNTS[name]
    failures = DISPUTED.get(name, [])
    output = f"Running tests for (scheme {name})\n"
    if not failures:
        return output + f"{count} tests passed\n"
    output += f"{len(failures)} tests failed:\n\n"
    for expression, got, want in failures:
        output += f"Expression:\n {expression}\nResult:\n {got}\nExpected:\n {want}\n\n"
    return output + f"{len(failures)} of {count} tests failed.\n"


def run(work, binary, tier):
    bad = []
    for name, total in COUNTS.items():
        try:
            proc = subprocess.run([binary, "--tier", tier, "-I", work,
                                   f"tests/scheme/run/{name}.sps"], cwd=work,
                                  text=True, capture_output=True, timeout=240)
        except subprocess.TimeoutExpired:
            print(tier, name, "timeout", flush=True)
            bad.append(name)
            continue
        output = proc.stdout
        if name == "time":
            output = re.sub(r"(?m)^\d+(?:\.\d+)? megaloops/s\n", "", output, count=1)
        if proc.returncode or proc.stderr or output != expected(name):
            print(tier, name, "unexpected result", proc.returncode, proc.stderr, output, flush=True)
            bad.append(name)
        else:
            disputed = len(DISPUTED.get(name, []))
            print(tier, name, f"{total - disputed}/{total} passed, {disputed} disputed", flush=True)
    if bad:
        raise SystemExit(f"Unexpected Larceny results in {bad}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--suite", type=Path, default=ROOT / "build/larceny")
    parser.add_argument("--egscm", type=Path, default=ROOT / "target/release/egscm")
    parser.add_argument("--tier", choices=["auto", "t1", "t2"], default="auto")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory() as tmp:
        prepare(args.suite, Path(tmp))
        run(Path(tmp), args.egscm.resolve(), args.tier)
