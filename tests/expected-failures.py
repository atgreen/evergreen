# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Run a test command, tolerating only the failures LIST names.

    python3 tests/expected-failures.py LIST [--id ID] -- COMMAND...

LIST holds one test name per line; # starts a comment. With --id, COMMAND
is the test named ID: it may fail only if LIST names ID. Without it,
COMMAND prints PASS NAME and FAIL NAME lines, as tests/library/run.sh and
tests/threads/run.sh do, and only the listed names may fail. A listed test
that passes is an error too, so the list shrinks as the gaps close.
"""
import subprocess
import sys


def main():
    args = sys.argv[1:]
    if len(args) < 3 or "--" not in args:
        sys.exit(__doc__)
    split = args.index("--")
    options, command = args[:split], args[split + 1:]
    listed = set()
    with open(options[0], encoding="utf-8") as names:
        for line in names:
            name = line.split("#", 1)[0].strip()
            if name:
                listed.add(name)
    single = options[2] if len(options) == 3 and options[1] == "--id" else None

    proc = subprocess.run(command, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    sys.stdout.write(proc.stdout)
    if single:
        failed, passed = ({single}, set()) if proc.returncode else (set(), {single})
    else:
        def named(word):
            return {line.split()[1] for line in proc.stdout.splitlines()
                    if line.startswith(word + " ") and len(line.split()) > 1}
        failed, passed = named("FAIL"), named("PASS")
        if proc.returncode and not failed:
            print(f"error: {command[0]} failed with status {proc.returncode} and no FAIL line")
            return 1
    unexpected = sorted(failed - listed)
    fixed = sorted(passed & listed)
    for name in sorted(failed & listed):
        print(f"expected failure: {name}")
    for name in unexpected:
        print(f"error: unexpected failure: {name}")
    for name in fixed:
        print(f"error: {name} now passes; remove it from {options[0]}")
    return 1 if unexpected or fixed else 0


if __name__ == "__main__":
    sys.exit(main())
