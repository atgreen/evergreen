# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Run the unmodified ANSI tests in fresh processes or one combined image."""

import argparse
from concurrent.futures import ThreadPoolExecutor
import io
import os
from pathlib import Path
import re
import subprocess
import tarfile
import tempfile

REVISION = "941290a6151b1c0e5ede819739fe5f46d4b3d6b6"


def run(command, source, logs, chapter, mode):
    combined = chapter == "combined"
    loader = "gclload2.lsp" if combined else f"{chapter}/load.lsp"
    test_form = {
        "eval": "(rt:do-tests)",
        "compile": "(rt:do-tests :compile t)",
        "expanded": "(let ((rt::*expanded-eval* t)) (rt:do-tests))",
    }[mode]
    forms = [
        '(load "gclload1.lsp")',
        '(in-package :cl-test)',
        f'(load "{loader}")',
        '(format t "~&ANSI-COUNT ~D~%" (length (rt:pending-tests)))',
        test_form,
        '(format t "~&ANSI-RESULT ~D ~D~%" (length rt:*passed-tests*) '
        '(length rt:*failed-tests*))',
    ]
    command = command.copy()
    for form in forms:
        command.extend(["--eval", form])
    path = logs / f"{chapter}.log"
    with tempfile.TemporaryDirectory() as work, path.open("wb") as log:
        # The suite writes compiled files and test data under its own tree.
        with tarfile.open(fileobj=io.BytesIO(source)) as archive:
            archive.extractall(work, filter="data")
        if chapter == "streams":
            # The combined run gets this directory from the preceding
            # ENSURE-DIRECTORIES-EXIST.8 test in the files chapter.
            Path(work, "sandbox", "scratch").mkdir(parents=True, exist_ok=True)
        try:
            result = subprocess.run(command, cwd=work, stdout=log,
                                    stderr=subprocess.STDOUT, timeout=900 if combined else 240)
        except subprocess.TimeoutExpired:
            print(f"{chapter:24} INCOMPLETE (timeout)", flush=True)
            return None
    output = path.read_bytes()
    counts = re.findall(rb"^ANSI-COUNT (\d+)$", output, re.M)
    results = re.findall(rb"^ANSI-RESULT (\d+) (\d+)$", output, re.M)
    if result.returncode or len(counts) != 1 or len(results) != 1:
        print(f"{chapter:24} INCOMPLETE (exit {result.returncode})", flush=True)
        return None
    registered = int(counts[0])
    passed, failed = map(int, results[0])
    if not registered or passed + failed != registered:
        print(f"{chapter:24} INCOMPLETE ({passed + failed}/{registered} ran)", flush=True)
        return None
    print(f"{chapter:24} {passed:5}/{registered:<5} passed, {failed} failed", flush=True)
    return passed, failed


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--suite", type=Path, default=os.environ.get("ANSI_TEST", "~/git/ansi-test"))
    parser.add_argument("--egcl", type=Path, default="target/release/egcl")
    parser.add_argument("-j", type=int, default=4)
    parser.add_argument("--combined", action="store_true",
                        help="load all chapters in order and run them in one process")
    modes = parser.add_mutually_exclusive_group()
    parser.set_defaults(mode="eval")
    modes.add_argument("--compile", dest="mode", action="store_const", const="compile",
                       help="ask RT to compile the test bodies before running them")
    modes.add_argument("--expanded", dest="mode", action="store_const", const="expanded",
                       help="ask RT to evaluate arguments separately to exercise runtime paths")
    parser.add_argument("--loop-final-index", choices=("exhausted", "last"),
                        help="select EGCL's arithmetic LOOP policy before loading the suite")
    parser.add_argument("--trap-underflow", action="store_true",
                        help="enable the EXP and EXPT underflow trap before loading the suite")
    parser.add_argument("chapters", nargs="*")
    args = parser.parse_args()
    suite = args.suite.expanduser()
    if not suite.is_dir():
        parser.error(f"set ANSI_TEST to the ansi-test Git checkout (missing {suite})")
    command = [args.egcl.resolve(strict=True), "--no-init"]
    if args.loop_final_index:
        command.extend(["--eval", f"(setf egcl-ext:*loop-final-index* :{args.loop_final_index})"])
    if args.trap_underflow:
        command.extend(["--eval", "(egcl-ext:set-float-traps "
                        "(adjoin :underflow (egcl-ext:float-traps)))"])
    if subprocess.run(["git", "-C", suite, "cat-file", "-e", REVISION + "^{commit}"],
                      stderr=subprocess.DEVNULL).returncode:
        parser.error(f"missing ansi-test {REVISION} in {suite}. Fetch the latest master there.")
    source = subprocess.check_output(["git", "-C", suite, "archive", "--format=tar", REVISION])
    with tarfile.open(fileobj=io.BytesIO(source)) as archive:
        loader = archive.extractfile("gclload2.lsp").read().decode()
    chapters = re.findall(r'^\(load "([a-z-]+)/load.lsp"\)', loader, re.M)
    if len(set(chapters)) != 24:
        parser.error("expected 24 chapters in gclload2.lsp")
    if args.combined and args.chapters:
        parser.error("--combined runs all chapters")
    if args.chapters:
        unknown = set(args.chapters) - set(chapters)
        if unknown:
            parser.error("unknown chapters: " + ", ".join(sorted(unknown)))
        chapters = [c for c in chapters if c in args.chapters]
    Path("build").mkdir(exist_ok=True)
    logs = Path(tempfile.mkdtemp(prefix="ansi-", dir="build"))
    print(f"ansi-test {REVISION}   logs in {logs}", flush=True)
    print(f"RT mode {args.mode}, LOOP final index {args.loop_final_index or 'default'}, "
          f"underflow trap {'enabled' if args.trap_underflow else 'default'}", flush=True)
    if args.combined:
        result = run(command, source, logs, "combined", args.mode)
        return int(result is None or result[1] != 0)
    with ThreadPoolExecutor(max_workers=args.j) as pool:
        results = list(pool.map(lambda c: run(command, source, logs, c, args.mode), chapters))
    complete = [r for r in results if r is not None]
    passed = sum(p for p, _ in complete)
    failed = sum(f for _, f in complete)
    print(f"{len(complete)}/{len(chapters)} chapters complete. "
          f"Completed chapters only: {passed} passed, {failed} failed.")
    return int(len(complete) != len(chapters) or failed != 0)


if __name__ == "__main__":
    raise SystemExit(main())
