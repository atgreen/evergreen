# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Run the same conditional through both native x86-64 compilers."""

from pathlib import Path
import platform
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[2]
# The heap objects in the Core fixture model identities only. The program
# returns fixnum 1 or 0, which core_ops prints as a raw tagged word.
CASES = [
    ("cl", "nil", False),
    ("cl", "zero", True),
    ("scheme", "nil", True),  # the empty list
    ("scheme", "false", False),
    ("scheme", "zero", True),
    ("clojure", "nil", False),
    ("clojure", "false", False),
    ("clojure", "empty", True),
    ("clojure", "zero", True),
]


def run():
    if (platform.system(), platform.machine()) != ("Linux", "x86_64"):
        raise SystemExit("The assigned T2 truth fixture requires Linux x86-64")
    with tempfile.TemporaryDirectory() as directory:
        out = Path(directory)
        sbcl = ["sbcl", "--noinform", "--no-sysinit", "--no-userinit", "--script"]
        subprocess.run([*sbcl, "abi/generate.lisp", out], cwd=ROOT, check=True)
        args = [word for lang, value, _ in CASES for word in (lang, value)]
        subprocess.run([*sbcl, "tests/languages/truth.lisp", out / "abi.lisp",
                        out / "cases", *args], cwd=ROOT, check=True)
        result = subprocess.run(["cargo", "run", "--locked", "--offline", "--example",
                                 "core_ops", "--", out / "cases"], cwd=ROOT, check=True,
                                stdout=subprocess.PIPE, text=True)
    rows = result.stdout.splitlines()
    if len(rows) != len(CASES) * 2:
        raise AssertionError(f"Wrong number of results: {rows}")
    for i, (lang, value, truth) in enumerate(CASES):
        for tier in (1, 2):
            index = i * 2 + tier
            expected = f"{index}: 1 {2 * truth:#x}"
            if rows[index - 1] != expected:
                raise AssertionError(f"{lang} {value} T{tier}: {rows[index - 1]} != {expected}")
    print(f"{len(CASES)} conditional cases passed in both T1 and assigned T2.")


if __name__ == "__main__":
    run()
