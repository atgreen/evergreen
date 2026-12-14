# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Time Alexandria in fresh ASDF-ready processes. See tests/asdf/README.md for ports."""
import argparse
import csv
import os
from pathlib import Path
import select
import subprocess
import sys
import tempfile
import time

ROOT = Path(__file__).resolve().parents[2]
SOURCE = ROOT / "build/babel-ports/ocicl/alexandria-ec09d23"
FILES = ["alexandria-1/" + name for name in """
package definitions binding strings conditions symbols macros functions lists types
io hash-tables control-flow arrays sequences numbers features""".split()]
FILES += ["alexandria-2/" + name for name in "package arrays control-flow sequences lists".split()]
SBCL = ["sbcl", "--noinform", "--no-sysinit", "--no-userinit", "--disable-debugger"]
DRIVER = ("(loop for x = (read *standard-input* nil :eof) until (eq x :eof) "
          "do (print (eval x)) (terpri) (finish-output))")


def request(p, form, expected):
    start = time.perf_counter_ns()
    p.stdin.write((form + "\n").encode())
    p.stdin.flush()
    while streams := select.select([p.stdout, p.stderr] if p.stderr else [p.stdout], [], [], 180)[0]:
        if p.stderr in streams:
            error = p.stderr.readline().decode()
            if not error or (error.strip() and not error.startswith(";")):
                raise RuntimeError((form, error))
            continue
        line = p.stdout.readline()
        if not line:
            raise RuntimeError("premature exit during " + form)
        value = line.strip().decode()
        if value == expected:
            return (time.perf_counter_ns() - start) / 1e6
        if value and not value.startswith(";"):
            raise RuntimeError((form, value, expected))
    raise TimeoutError(form)


def trial(impl, home, phase, binary=None):
    env = dict(PATH=os.environ["PATH"], HOME=str(home), LANG="C.UTF-8",
               CL_SOURCE_REGISTRY=f'(:source-registry (:tree "{SOURCE}/") :ignore-inherited-configuration)')
    if impl.startswith("sbcl"):
        asdf = ["--load", ROOT / "lisp/asdf.lisp"] if impl == "sbcl-local" else ["--eval", "(require :asdf)"]
        cmd = [*SBCL, *asdf, "--eval", DRIVER, "--quit"]
    else:
        cmd = [binary or ROOT / "target/release/egcl"]
    start = time.perf_counter_ns()
    with subprocess.Popen(cmd, cwd=home, env=env, stdin=-1, stdout=-1, stderr=-1, bufsize=0) as p:
        try:
            request(p, ":ready", ":READY")
            ready = (time.perf_counter_ns() - start) / 1e6
            compile_ms = load_ms = 0
            if phase in ("cold", "warm"):
                elapsed = request(p, "(asdf:load-system :alexandria)", "T")
            elif phase == "batch":
                loads = " ".join(f'(load "{i}.fasl" :verbose nil :print nil)' for i in range(len(FILES)))
                elapsed = load_ms = request(p, f"(and {loads})", "T")
            else:
                for i, name in enumerate(FILES):
                    if phase == "compile":
                        form = (f'(if (compile-file "{SOURCE}/{name}.lisp" :output-file '
                                f'"{home}/{i}.fasl" :verbose nil :print nil) :ok)')
                        compile_ms += request(p, form, ':OK')
                    path = SOURCE / (name + ".lisp") if phase == "source" else f"{i}.fasl"
                    load_ms += request(p, f'(load "{path}" :verbose nil :print nil)', 'T')
                elapsed = compile_ms + load_ms
            check = request(p, "(list (alexandria:factorial 6) (alexandria:binomial-coefficient 6 2))",
                            "(720 15)")
        except BaseException:
            p.kill()
            raise
        finally:
            p.stdin.close()
    if p.returncode:
        raise RuntimeError(p.returncode)
    files = list(home.rglob("*.fasl"))
    if len(files) != (0 if phase == "source" else len(FILES)):
        raise RuntimeError(files)
    return [round(x, 3) for x in (ready, elapsed, compile_ms, load_ms, check)] + [sum(
        f.stat().st_size for f in files)]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--samples", type=int, default=3)
    phases = {"asdf": ("cold", "warm"), "direct": ("compile", "load", "batch"), "source": ("source",)}
    parser.add_argument("--mode", choices=phases, default="asdf")
    parser.add_argument("--impl", choices=["sbcl", "egcl", "sbcl-local"])
    args = parser.parse_args()
    writer = csv.writer(sys.stdout, lineterminator="\n")
    writer.writerow("sample impl phase ready_ms total_ms compile_ms load_ms check_ms bytes".split())
    for sample in range(args.samples):
        implementations = [args.impl] if args.impl else ["sbcl", "egcl"]
        if sample % 2:
            implementations.reverse()
        for impl in implementations:
            with tempfile.TemporaryDirectory() as tmp:
                home = Path(tmp)
                for phase in phases[args.mode]:
                    before = {f: f.stat().st_mtime_ns for f in home.rglob("*.fasl")}
                    row = trial(impl, home, phase)
                    if any(f.stat().st_mtime_ns != m for f, m in before.items()):
                        raise RuntimeError("recompiled cached FASLs")
                    writer.writerow([sample, impl, phase, *row])
                    sys.stdout.flush()


if __name__ == "__main__":
    main()
