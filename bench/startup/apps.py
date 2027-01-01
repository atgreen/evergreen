# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Compare two Linux executables in alternating pairs with a warm file cache."""

import argparse
import csv
import hashlib
import math
import os
from pathlib import Path
import re
import signal
from statistics import median
import subprocess
import sys
import tempfile
import time


def deadline(signum, frame):
    raise TimeoutError("no completion within 60 seconds")


def launch(program, args, home, verify=None):
    # Keep diagnostics out of the first-byte timing and avoid a second pipe
    # that could fill while we're reading stdout.
    with tempfile.TemporaryFile() as errors:
        env = dict(os.environ, HOME=home, XDG_CACHE_HOME=home + "/cache")
        if verify is not None:
            env.pop("EGCL_VERIFY_IMAGE", None)
            if verify:
                env["EGCL_VERIFY_IMAGE"] = "1"
        start = time.monotonic_ns()
        with subprocess.Popen([program, *args], env=env, stdin=subprocess.DEVNULL,
                              stdout=subprocess.PIPE, stderr=errors, bufsize=0) as child:
            signal.alarm(60)
            try:
                first = child.stdout.read(1)
                first_ns = time.monotonic_ns() - start
                output = first + child.stdout.read()
                _, status, usage = os.wait4(child.pid, 0)
                elapsed_ns = time.monotonic_ns() - start
                child.returncode = os.waitstatus_to_exitcode(status)
            except BaseException:
                child.kill()
                raise
            finally:
                signal.alarm(0)
        errors.seek(0)
        diagnostic = errors.read()
        if child.returncode or diagnostic or not output:
            raise RuntimeError((program, child.returncode, output, diagnostic))
        return output, (first_ns, elapsed_ns, elapsed_ns - first_ns, round(usage.ru_utime * 1e9),
                        round(usage.ru_stime * 1e9), usage.ru_maxrss,
                        usage.ru_minflt, usage.ru_majflt)


def interval(ratios):
    """Distribution-free 95% interval for the median using binomial tails."""
    n = len(ratios)
    tail = 0
    ordered = sorted(ratios)
    for i in range(n):
        tail += math.comb(n, i)
        if 40 * tail > 2 ** n:
            if i == 0:
                return "too few pairs"
            return f"{ordered[i-1]:.3f} .. {ordered[-i]:.3f}"


def main():
    signal.signal(signal.SIGALRM, deadline)
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--pairs", type=int, default=21)
    parser.add_argument("--verify-before", action="store_true",
                        help="force full EGCL image checks only for the first build")
    parser.add_argument("--ocicl", action="store_true",
                        help="compare OCICL version reports across different runtimes")
    parser.add_argument("before", type=Path)
    parser.add_argument("after", type=Path)
    parser.add_argument("args", nargs=argparse.REMAINDER)
    options = parser.parse_args()
    if options.pairs < 1:
        parser.error("expected at least one pair")
    if options.ocicl and options.args != ["version"]:
        parser.error("--ocicl requires the version command")
    programs = [options.before.resolve(), options.after.resolve()]
    for path in programs:
        with path.open("rb") as src:
            digest = hashlib.file_digest(src, "sha256").hexdigest()
        print(path, path.stat().st_size, digest, file=sys.stderr)
    fields = ("first_ns", "exit_ns", "tail_ns", "user_ns", "system_ns", "rss_kib", "minor", "major")
    writer = csv.writer(sys.stdout, lineterminator="\n")
    writer.writerow(("pair", "build", *fields))
    rows = [[], []]
    expected = [None, None]
    with tempfile.TemporaryDirectory() as home:
        for pair in range(options.pairs + 1):
            for i in ((0, 1) if pair % 2 else (1, 0)):
                output, row = launch(programs[i], options.args, home,
                                     i == 0 if options.verify_before else None)
                if pair == 0:
                    expected[i] = output
                    if options.ocicl:
                        if not re.fullmatch(rb"ocicl version: +\d+\.\d+\.\d+[^\n]*\n"
                                            rb"Lisp runtime: +\S[^\n]*\nASDF version: +\S+\n"
                                            rb"TLS support: +\S[^\n]*\n", output):
                            raise ValueError(output)
                        print(programs[i], output.decode().strip(), file=sys.stderr)
                    elif i == 0 and output != expected[1]:
                        raise ValueError(f"different outputs: {expected!r}")
                else:
                    if output != expected[i]:
                        raise ValueError(f"unexpected output: {output!r}")
                    writer.writerow((pair, ("before", "after")[i], *row))
                    rows[i].append(row)
    for field, a, b in zip(fields, zip(*rows[0]), zip(*rows[1])):
        if field.endswith("_ns"):
            print(f"{field[:-3]} ms: {median(a)/1e6:.3f} -> {median(b)/1e6:.3f}", file=sys.stderr)
        else:
            print(f"{field}: {median(a)} -> {median(b)}", file=sys.stderr)
        if field in ("first_ns", "exit_ns", "tail_ns"):
            ratios = [new / old for old, new in zip(a, b)]
            print(f"  paired after/before {median(ratios):.3f}, 95% CI {interval(ratios)}",
                  file=sys.stderr)


if __name__ == "__main__":
    main()
