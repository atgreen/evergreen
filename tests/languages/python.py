# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Copy only egpy and an example into an empty working directory.

CPython on the test host is the independent oracle for portable programs.
"""
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[2]
# Portable Python: the same text runs under CPython. A moving collection
# happens after the outer functions return and before the closures run.
portable = """
def make_adder(n):
    def add(x):
        return n + (x or 2)
    return add

add40 = make_adder(40)
add1 = make_adder(1)

def counter():
    count = 0
    def bump():
        nonlocal count
        count += 1
        return count
    def peek():
        return count
    return bump, peek

bump, peek = counter()
collect()
print(add40(0), add40(3), add1(0))
bump(); bump()
print(bump(), peek())
print([0 or 'x', [] or None, 'a' and 'b', 0 and 1, None])
"""
want = "42 43 3\n3 3\n['x', None, 'b', 0, None]\n"
proc = subprocess.run([sys.executable, "-c", "import gc\ncollect = gc.collect\n" + portable],
                      text=True, capture_output=True, timeout=60)
assert (proc.returncode, proc.stdout, proc.stderr) == (0, want, ""), proc
print("CPython agreed on the portable cases")

with tempfile.TemporaryDirectory() as directory:
    work = Path(directory)
    shutil.copy(root / "target/release/egpy", work)
    shutil.copy(root / "examples/python/adder.py", work)
    (work / "native.py").write_text(
        "import evergreen\ncollect = evergreen.collect_garbage\n" + portable)
    (work / "bad.py").write_text("x = 1\n\n  missing\n")
    (work / "unbound.py").write_text("print(1)\nprint(missing)\n")
    (work / "deep.py").write_text("def f(x):\n    y = 1\n    return x + 'a'\nf(1)\n")
    # Modules and packages next to the program.
    (work / "pkg").mkdir()
    (work / "util.py").write_text("def helper(x):\n    return x * 2\n")
    (work / "pkg" / "__init__.py").write_text("VALUE = 7\n")
    (work / "pkg" / "mod.py").write_text("def f():\n    return 'pkg.mod.f'\n")
    (work / "imports.py").write_text(
        "import util\nfrom util import helper as h\nimport pkg.mod\nfrom pkg import mod\n"
        "print(util.helper(21), h(1), pkg.VALUE, pkg.mod.f(), mod.f())\n"
        "try:\n    {}['k']\nexcept KeyError as e:\n    raise ValueError('bad') from e\n")
    (work / "argv.py").write_text("import sys\nprint(sys.argv[1:])\nsys.exit(3)\n")
    # A library directory on PYTHONPATH, with a package run by -m.
    (work / "lib" / "tool").mkdir(parents=True)
    (work / "lib" / "tool" / "__init__.py").write_text("NAME = 'tool'\n")
    (work / "lib" / "tool" / "__main__.py").write_text(
        "import sys, tool, single\nprint(__name__, tool.NAME, single.VALUE, sys.argv[1:])\n")
    (work / "lib" / "single.py").write_text("VALUE = 5\nif __name__ == '__main__':\n    print('single main')\n")
    for tier in ("t1", "t2", "auto"):
        def run(*args, source=""):
            return subprocess.run([work / "egpy", "--tier", tier, *args], cwd=work,
                                  env={"HOME": directory, "PATH": "/nonexistent",
                                       "PYTHONPATH": f"/nonexistent:{work / 'lib'}"},
                                  text=True, input=source, capture_output=True, timeout=60)

        for filename, output in [("adder.py", "42 43\n"), ("native.py", want)]:
            p = run(filename)
            assert (p.returncode, p.stdout, p.stderr) == (0, output, ""), p
        # An indentation error is reported before anything runs.
        p = run("bad.py")
        assert p.returncode == 1 and p.stdout == "" and "bad.py:3:3: SyntaxError" in p.stderr, p
        p = run("unbound.py")
        assert p.returncode == 1 and p.stdout == "1\n", p
        assert "unbound.py:2:1: NameError: name 'missing' is not defined" in p.stderr, p
        # The innermost statement that failed, not the call site.
        p = run("deep.py")
        assert p.returncode == 1, p
        assert ("deep.py:3:5: TypeError: unsupported operand type(s) for +: 'int' and 'str'"
                in p.stderr), p
        p = run("imports.py")
        assert (p.returncode, p.stdout) == (1, "42 2 7 pkg.mod.f pkg.mod.f\n"), p
        assert "imports.py:7:5: KeyError: 'k'" in p.stderr, p
        assert "direct cause" in p.stderr and "imports.py:9:5: ValueError: bad" in p.stderr, p
        p = run("argv.py", "a", "b")
        assert (p.returncode, p.stdout) == (3, "['a', 'b']\n"), p
        p = run("-c", "print(6 * 7)")
        assert (p.returncode, p.stdout) == (0, "42\n"), p
        p = run("-m", "tool", "x", "y")
        assert (p.returncode, p.stdout, p.stderr) == (0, "__main__ tool 5 ['x', 'y']\n", ""), p
        p = run("-m", "single")
        assert (p.returncode, p.stdout, p.stderr) == (0, "single main\n", ""), p
        p = run("-m", "absent")
        assert p.returncode == 1 and "ModuleNotFoundError: No module named 'absent'" in p.stderr, p
        # The REPL echoes values, survives errors and keeps definitions.
        p = run("-i", source="def twice(x):\n    return x + x\ntwice(21)\nmissing\n2 + 3\n")
        assert p.returncode == 0 and p.stdout.splitlines() == ["42", "5"], p
        assert "<stdin>:4:1: NameError" in p.stderr, p
        print(f"{tier}: standalone Python file, closures, truth, GC, REPL and errors passed")
