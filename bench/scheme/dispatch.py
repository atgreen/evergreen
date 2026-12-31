#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Count Scheme dispatch operations in a separate, untimed compiler build."""
import argparse
import json
import os
from pathlib import Path
import re
import subprocess
import tempfile

from run import ROOT, SPEC, SUITE, checkout, payload, program
from scripts import DRIVER


def once(text, marker, replacement):
    if text.count(marker) != 1:
        raise ValueError(f"expected one occurrence of {marker!r}")
    return text.replace(marker, replacement)


def diagnostic_build(work, revision):
    def read(name):
        return subprocess.check_output(
            ["git", "-C", ROOT, "show", f"{revision}:languages/scheme/{name}.lisp"], text=True)

    # No counters, counter tests, or profiler hooks in shipped code.
    compiler = once(read("compiler"), "(defvar *globals*)", """(defvar *globals*)
(defparameter *transfers* 0)
(defparameter *resumes* 0)""")
    compiler = once(compiler, "((transfer-p value)", "((transfer-p value) (incf *transfers*)")
    compiler = once(compiler, "(*continuation* (setf value",
                    "(*continuation* (incf *resumes*) (setf value")
    app = once(read("application"), '(list (identifier "memory-counts")', """
        (list (identifier "dispatch-counts")
              (lambda ()
                (prog1 (list *transfers* *resumes*)
                  (setf *transfers* 0 *resumes* 0))))
        (list (identifier "memory-counts")""")
    build = read("build")
    for name, content in [("compiler", compiler), ("loops", read("loops")), ("application", app)]:
        dest = work / (name + ".lisp")
        dest.write_text(content)
        build = once(build, f'"languages/scheme/{name}.lisp"', json.dumps(str(dest)))
    script = work / "build.lisp"
    script.write_text(build)
    binary = work / "egscm"
    subprocess.run([ROOT / "target/release/egcl", "--no-init", "--load", script], cwd=ROOT,
                   env=dict(os.environ, EGSCM_OUTPUT=str(binary), EGCL_SAVE_LANGUAGE="1"),
                   check=True, timeout=120)
    return binary


def measure(work, binary, case):
    driver = once(DRIVER, "(let loop", "(dispatch-counts)\n  (let loop")
    # Snapshot after the last result, before checking it.
    driver = once(driver, "(if (correct? value)", """(begin
            (write (dispatch-counts)) (newline)
            (if (correct? value)""") + ")"
    imports, rest = program("t1", case, driver).split("\n", 1)
    script = work / (case + ".scm")
    script.write_text(imports[:-1] + " (evergreen diagnostics))\n" + rest)
    p = subprocess.run([binary, "--tier", "t1", script], cwd=SUITE, input=payload(case),
                       capture_output=True, text=True, timeout=120)
    match = re.fullmatch(r"\((\d+) (\d+)\)\nverified\n", p.stdout)
    if p.returncode or p.stderr or not match:
        raise ValueError((case, p.stderr[-500:], p.stdout[-500:]))
    transfers, resumes = map(int, match.groups())
    return dict(case=case, transfers=transfers, resumes=resumes)


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--cases", nargs="+", choices=list(SPEC["cases"]), default=list(SPEC["cases"]))
    ap.add_argument("--revisions", nargs="+", default=["HEAD"])
    ap.add_argument("--out", type=Path, required=True)
    args = ap.parse_args()
    checkout()
    with args.out.open("x") as out:
        for ref in args.revisions:
            rev = subprocess.check_output(["git", "-C", ROOT, "rev-parse", "--verify",
                                           "--end-of-options", ref + "^{commit}"], text=True).strip()
            with tempfile.TemporaryDirectory() as tmp:
                work = Path(tmp)
                binary = diagnostic_build(work, rev)
                for case in args.cases:
                    counts = measure(work, binary, case)
                    print(json.dumps(dict(revision=rev, suite=SPEC["commit"], **counts)),
                          file=out, flush=True)
                    print(ref, counts, flush=True)


if __name__ == "__main__":
    main()
