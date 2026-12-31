# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Load C extension modules into egpy through its CPython 3.14 C-API adapter.

Each program runs under CPython 3.14 and under egpy in T1, T2 and automatic
mode, with the same compiled extension binaries, and must print the same
text. CPython 3.14 and its headers must be installed: set PYTHON314 to the
interpreter if it is not on PATH as python3.14.
"""
import os
from pathlib import Path
import shutil
import subprocess
import sys
import sysconfig
import tempfile

root = Path(__file__).resolve().parents[2]
egpy = root / "target/release/egpy"
adapter = root / "target/release/libegpycapi.so"
python = os.environ.get("PYTHON314") or shutil.which("python3.14")
assert python, "CPython 3.14 is required: install it or set PYTHON314"
version = subprocess.run([python, "-c", "import sys; print(sys.version_info[:2])"],
                         capture_output=True, text=True, check=True).stdout.strip()
assert version == "(3, 14)", f"{python} is Python {version}, not 3.14"
include = subprocess.run([python, "-c", "import sysconfig; print(sysconfig.get_paths()['include'])"],
                         capture_output=True, text=True, check=True).stdout.strip()
stdlib = subprocess.run([python, "-c", "import sysconfig; print(sysconfig.get_paths()['stdlib'])"],
                        capture_output=True, text=True, check=True).stdout.strip()
dynload = subprocess.run([python, "-c", "import sysconfig; print(sysconfig.get_config_var('DESTSHARED'))"],
                         capture_output=True, text=True, check=True).stdout.strip()
suffix = ".cpython-314-x86_64-linux-gnu.so"
tiers = ("t1", "t2", "auto")


def run_cpython(script, cwd, path=()):
    env = dict(os.environ, PYTHONPATH=os.pathsep.join(map(str, path)), PYTHONDONTWRITEBYTECODE="1")
    p = subprocess.run([python, script], cwd=cwd, env=env, capture_output=True, text=True, timeout=3600)
    assert p.returncode == 0, p
    return p.stdout


def run_egpy(script, cwd, tier, path=()):
    env = {"HOME": str(cwd), "PATH": "/nonexistent", "EGPY_CAPI": str(adapter),
           "PYTHONPATH": os.pathsep.join(map(str, path))}
    return subprocess.run([egpy, "--tier", tier, script], cwd=cwd, env=env,
                          capture_output=True, text=True, timeout=3600)


def same_as_cpython(label, script, cwd, path=()):
    want = run_cpython(script, cwd, path)
    for tier in tiers:
        p = run_egpy(script, cwd, tier, path)
        if (p.returncode, p.stdout) != (0, want):
            got, expected = p.stdout.splitlines(), want.splitlines()
            for i in range(max(len(got), len(expected))):
                g = got[i] if i < len(got) else "<missing>"
                w = expected[i] if i < len(expected) else "<missing>"
                if g != w:
                    print(f"  line {i + 1}: expected {w!r}\n  line {i + 1}:      got {g!r}")
                    break
            raise AssertionError(f"{label} {tier}: exit {p.returncode}\n{p.stderr[-2000:]}")
    print(f"{label}: same output as CPython 3.14 in {', '.join(tiers)} ({len(want.splitlines())} lines)")


with tempfile.TemporaryDirectory() as directory:
    work = Path(directory)
    # 2a. An extension built here: functions, a type, exceptions, callbacks.
    source = root / "tests/languages/capi/demo.c"
    subprocess.run([os.environ.get("CC", "cc"), "-O2", "-fPIC", "-shared", "-Wall", f"-I{include}",
                    str(source), "-o", str(work / f"demo{suffix}")], check=True)
    shutil.copy(root / "tests/languages/capi/demo.py", work)
    same_as_cpython("test extension", "demo.py", work)

    # 2b. CPython's own _struct, from its lib-dynload directory.
    assert (Path(dynload) / f"_struct{suffix}").exists(), dynload
    shutil.copy(root / "tests/languages/capi/struct_module.py", work)
    same_as_cpython("CPython's _struct", "struct_module.py", work, [dynload])

    # 2c. CPython's own _socket and select: a loopback TCP echo.
    shutil.copy(root / "tests/languages/capi/socket_echo.py", work)
    same_as_cpython("CPython's _socket and select", "socket_echo.py", work, [dynload])

    # 2d. NumPy, an unmodified wheel from the installed CPython's site-packages.
    site = subprocess.run([python, "-c", "import numpy, os; print(os.path.dirname(os.path.dirname(numpy.__file__)))"],
                          capture_output=True, text=True, check=True).stdout.strip()
    shutil.copy(root / "tests/languages/capi/numpy_smoke.py", work)
    same_as_cpython("NumPy", "numpy_smoke.py", work, [stdlib, dynload, site])

    # CPython's own library, written in Python, on egpy's builtin modules.
    for program in sorted((root / "tests/languages/stdlib").glob("*.py")):
        shutil.copy(program, work)
        same_as_cpython(f"CPython's library, {program.stem}", program.name, work, [stdlib, dynload])

    # Memory: C objects are freed when their wrappers are collected.
    (work / "memory.py").write_text('''
import demo, evergreen, time
base = evergreen.capi_live_objects()
peak = 0
start = time.perf_counter()
for i in range(100000):
    c = demo.Counter(i)
    c.bump()
    if i % 1000 == 999:
        peak = max(peak, evergreen.capi_live_objects() - base)
elapsed = time.perf_counter() - start
del c
evergreen.collect_garbage()
left = evergreen.capi_live_objects() - base
start = time.perf_counter()
for i in range(100000):
    demo.add(i, 1)
call = (time.perf_counter() - start) / 100000
print(peak, left, f"{elapsed / 100000 * 1e6:.1f}", f"{call * 1e6:.2f}")
''')
    for tier in tiers:
        p = run_egpy("memory.py", work, tier)
        assert p.returncode == 0, p
        peak, left, per_object, per_call = p.stdout.split()
        assert int(peak) < 20000 and int(left) <= 2, p.stdout
        print(f"{tier}: 100,000 extension objects made and dropped: at most {peak} alive at once, "
              f"{left} after a collection; {per_object} us per object, {per_call} us per call")

    # The same for NumPy arrays, whose data is C memory, and what a few
    # NumPy operations cost. One run: importing NumPy takes a while.
    (work / "numpy_memory.py").write_text('''
import evergreen, time
import numpy as np

def resident():
    with open("/proc/self/status") as f:
        for line in f:
            if line.startswith("VmRSS:"):
                return int(line.split()[1]) / 1024

def timed(count, f):
    start = time.perf_counter()
    for i in range(count):
        f()
    return (time.perf_counter() - start) / count

for i in range(2000):
    np.arange(100)
evergreen.collect_garbage()
base, before, peak = evergreen.capi_live_objects(), resident(), 0
for i in range(100000):
    a = np.arange(100)
    if i % 1000 == 999:
        peak = max(peak, evergreen.capi_live_objects() - base)
del a
evergreen.collect_garbage()
left, after = evergreen.capi_live_objects() - base, resident()
a, b = np.arange(5), np.arange(5)
big = np.arange(1000000) * 0.5
big.sum()
print(peak, left, f"{after - before:.0f}",
      f"{timed(20000, lambda: a + b) * 1e6:.1f}", f"{timed(20000, lambda: a[2]) * 1e6:.1f}",
      f"{timed(2000, lambda: a.sum()) * 1e6:.0f}", f"{timed(50, lambda: big.sum()) * 1e3:.2f}")
''')
    p = run_egpy("numpy_memory.py", work, "auto", [stdlib, dynload, site])
    assert p.returncode == 0, p
    peak, left, grown, add, item, small, total = p.stdout.split()
    assert int(peak) < 20000 and int(left) <= 2 and float(grown) < 200, p.stdout
    print(f"auto: 100,000 NumPy arrays of 100 integers made and dropped: at most {peak} alive at once, "
          f"{left} after a collection, resident memory grew by {grown} MB; "
          f"a + b on 5 integers {add} us, a[2] {item} us, a.sum() on 5 integers {small} us, "
          f"sum of 1,000,000 floats {total} ms")
