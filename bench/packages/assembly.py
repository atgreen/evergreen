# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Compare SUM-CURRENT on x86-64 Linux. Run from the repository root."""

import argparse
import os
import statistics
from pathlib import Path
import subprocess
import tempfile
import time


def warm_up(process):
    def evaluate(form):
        print(form, file=process.stdin, flush=True)
        return process.stdout.readline().strip()

    forms = Path("bench/packages/resident.lisp").read_text()
    definitions = forms[forms.index("(defparameter"):forms.index("(defun check-current")]
    for form in definitions.strip().split("\n", 1):
        evaluate(form)
    for _ in range(30):
        if evaluate("(sum-current 2000000)") != "6000000":
            raise RuntimeError("Unexpected sum")
        if evaluate("(egcl-ext:function-tier 'sum-current)") == "2":
            for label, expression, expected in (
                ("global", "(sum-current 2000000)", "6000000"),
                ("local", "(let ((*resident-count* 7)) (sum-current 2000000))", "14000000"),
            ):
                samples = []
                for _ in range(8):
                    start = time.perf_counter_ns()
                    result = evaluate(expression)
                    samples.append((time.perf_counter_ns() - start) / 2_000_000)
                    if result != expected:
                        raise RuntimeError(f"Unexpected {label} sum {result}")
                print(f"T2 {label} median {statistics.median(samples):.2f} ns/iteration")
            return
        time.sleep(0.15)
    raise RuntimeError("SUM-CURRENT did not reach T2")


def disassemble(directory, data, symbol):
    # A jitdump CODE_LOAD record ends with code_size, code_index,
    # the NUL-terminated name and the machine code.
    marker = f"T2:{symbol}\0".encode()
    offset = data.rfind(marker)
    if offset < 56 or int.from_bytes(data[offset-56:offset-52], "little") != 0:
        raise RuntimeError(f"No T2 code load for {symbol}")
    size = int.from_bytes(data[offset-16:offset-8], "little")
    start = offset + len(marker)
    if not size or start + size > len(data):
        raise RuntimeError(f"Incomplete code for {symbol}")
    binary = directory / "code.bin"
    binary.write_bytes(data[start:start+size])
    print(f"\nEGCL T2 {symbol} ({size} bytes)", flush=True)
    subprocess.run(["objdump", "-D", "-Mintel", "-m", "i386:x86-64",
                    "-b", "binary", binary], check=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--egcl", type=Path, default=Path("target/release/egcl"))
    args = parser.parse_args()
    subprocess.run(["sbcl", "--noinform", "--no-sysinit", "--no-userinit",
                    "--non-interactive", "--load", "bench/packages/resident.lisp",
                    "--eval", "(disassemble 'sum-current)"], check=True)
    with tempfile.TemporaryDirectory() as tmp:
        directory = Path(tmp)
        dump = directory / "sum.dump"
        env = dict(os.environ, EGCL_PERF_JITDUMP=str(dump))
        env.pop("EGCL_AUTO_T2", None)
        with subprocess.Popen([args.egcl.resolve()], cwd=directory,
                              env=env, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                              text=True) as process:
            warm_up(process)
            process.communicate(timeout=30)
            if process.returncode:
                raise RuntimeError(f"EGCL exited with {process.returncode}")
        data = dump.read_bytes()
        for symbol in ("COMMON-LISP-USER::SUM-CURRENT", "EGCL-PACKAGES::%RESIDENT-VALUE"):
            disassemble(directory, data, symbol)


if __name__ == "__main__":
    main()
