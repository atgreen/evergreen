# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""GDB stops in Scheme and Clojure functions by name and by source line.

The language builder publishes the same source record the resident
compiler publishes for Common Lisp. Needs GDB and permission to trace a
child; skipped where either is missing.
"""
from pathlib import Path
import platform
import shutil
import subprocess
import tempfile

root = Path(__file__).resolve().parents[2]
if platform.system() != "Linux" or platform.machine() not in ("x86_64", "AMD64") or not shutil.which("gdb"):
    print("language debugger: skipped, needs GDB on Linux x86-64")
    raise SystemExit(0)
cases = {
    "egclj": ("probe.clj", 3, "evergreen::user/probe", "x", """(defn probe [x]
  (let [y (+ x 1)]
    (* y 2)))
(defn caller [z]
  (+ 3 (probe z)))
(println (caller 20))
"""),
    # Line 4 is in the procedure LET binds Y with.
    "egscm": ("probe.scm", 4, "evergreen::probe", "y", """(import (scheme base) (scheme write))
(define (probe x)
  (let ((y (+ x 1)))
    (* y 2)))
(define (caller z)
  (+ 3 (probe z)))
(display (caller 20))
(newline)
"""),
}
with tempfile.TemporaryDirectory() as d:
    for binary, (name, line, symbol, argument, program) in cases.items():
        source = Path(d) / name
        source.write_text(program)
        script = Path(d) / "check.gdb"
        script.write_text(f"""set confirm off
set breakpoint pending on
set print thread-events off
file {root / 'target/release' / binary}
break '{symbol}'
run {source}
delete
break {name}:{line}
continue
bt 1
info args
continue
""")
        p = subprocess.run(["gdb", "-nx", "-q", "-batch", "-iex", "set debuginfod enabled off",
                            "-x", script], env={"EGCL_GDB_JIT": "1", "PATH": "/usr/bin:/bin", "HOME": d},
                           capture_output=True, text=True, timeout=120)
        out = p.stdout + p.stderr
        if "ptrace: Operation not permitted" in out or "Could not trace" in out:
            print("language debugger: skipped, cannot trace a child")
            raise SystemExit(0)
        assert "hit Breakpoint 1," in out, out[-3000:]
        assert f"hit Breakpoint 2," in out and f"at {source}:{line}" in out, out[-3000:]
        assert "(* y 2)" in out and "\n45\n" in out and "exited normally" in out, out[-3000:]
        # Values are tagged words, so check only that the argument is named.
        assert f"\n{argument} = " in out, out[-3000:]
        # Without the debugger nothing is recorded and the answer is the same.
        plain = subprocess.run([root / "target/release" / binary, source], capture_output=True,
                               text=True, timeout=60)
        assert (plain.returncode, plain.stdout.strip(), plain.stderr) == (0, "45", ""), plain
        print(f"{binary}: GDB stopped at {symbol} and at {name}:{line}, and named {argument}")
