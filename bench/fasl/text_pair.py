# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Compare source-free loading and first use of a large string literal."""
import argparse
from contextlib import ExitStack
import csv
from pathlib import Path
import random
import subprocess
import sys
import tempfile

from alexandria import request


def run(binary, home, form, expected):
    with subprocess.Popen([binary], cwd=home, env=dict(PATH="/nonexistent", HOME=str(home)),
                          stdin=-1, stdout=-1, stderr=-1, bufsize=0) as process:
        try:
            request(process, ":ready", ":READY")
            return request(process, form, expected)
        finally:
            process.stdin.close()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("binary", nargs=2, type=Path)
    binaries = [p.resolve() for p in parser.parse_args().binary]
    with ExitStack() as stack:
        homes = [Path(stack.enter_context(tempfile.TemporaryDirectory())) for _ in binaries]
        bodies = []
        for binary, home in zip(binaries, homes):
            source = home / "text.lisp"
            text = ("a" * 60 + "ÿλ🌲Z") * 1024
            source.write_text(f'(defun text () "{text}")', encoding="utf-8")
            run(binary, home, '(progn (compile-file "text.lisp") :done)', ":DONE")
            source.unlink()
            bodies.append((home / "text.fasl").read_bytes()[52:])
        if not bodies[0] or bodies[0] != bodies[1]:
            raise ValueError("String benchmark payloads differ or are empty")

        writer = csv.writer(sys.stdout, lineterminator="\n")
        writer.writerow("sample build phase load_ms check_ms".split())
        rng = random.Random(2026)
        for sample in range(21):
            for i in rng.sample([0, 1], 2):
                elapsed = run(binaries[i], homes[i],
                              '(progn (load "text.fasl") (let ((s (funcall (find-symbol "TEXT")))) '
                              '(list (length s) (subseq s 65532))))', '(65536 "ÿλ🌲Z")')
                # Verification is part of the timed request.
                writer.writerow([sample, ["before", "after"][i], "load", elapsed, 0])


if __name__ == "__main__":
    main()
