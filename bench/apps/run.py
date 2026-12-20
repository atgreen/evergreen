# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Compare EGCL with SBCL on small applications, in fresh processes on Linux.

Each sample starts a Lisp REPL with its standard input on a pipe. The
runner sends forms and waits for marker lines, so the time it reports is
measured from outside the Lisp and needs nothing from it but READ, LOAD,
WRITE-LINE and FINISH-OUTPUT.
"""

import argparse
import csv
import os
from pathlib import Path
import platform
import select
import shutil
import signal
import statistics
import subprocess
import sys
import tempfile
import time

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
WORK = ROOT / "build" / "bench-apps"
WORKLOADS = HERE / "workloads"

# Compile workloads start each sample with an empty
# compiled-file cache; every other workload reuses a warm one for its setup.
SUITE = ("idle", "fib", "tak", "sort", "hash", "babel", "compile-alexandria",
         "compile-ironclad", "ppcre", "json", "brightness", "mix", "floats", "compile-ppcre",
         "log", "compression", "filter", "restarts", "package-search")
COLD = {"compile-alexandria", "compile-ironclad", "compile-ppcre"}
WARM = set(SUITE) - COLD - {"idle"}
# The eight hot Babel converters can take nine REPL turns to reach T2.
WARMUPS = 12
LISPS = ("egcl", "sbcl")


def benchmark_command(lisp, executable):
    args = [str(executable), "--noinform", "--no-sysinit", "--no-userinit"]
    if lisp == "sbcl":
        args.append("--disable-debugger")
    return args


# Marker lines start on a fresh line: SBCL prints a prompt before each value.
READY = b'(progn (terpri) (write-line "BENCH-READY") (finish-output) (values))\n'
GO = (b'(handler-case (progn (bench-app::run) (terpri) (write-line "BENCH-DONE"))'
      b' (error (c) (terpri) (write-line "BENCH-FAIL") (ignore-errors (princ c) (terpri))))\n'
      b'(finish-output)\n')


class Failed(Exception):
    """The workload signalled an error, gave a wrong answer or the Lisp exited."""


class Timeout(Exception):
    def __init__(self, phase):
        super().__init__(f"timed out during {phase}")


def receive(child, log, markers, deadline, phase):
    """Read output until a line starts with one of MARKERS. Return (time, marker)."""
    pending = b""
    while True:
        remaining = deadline - time.monotonic()
        if remaining <= 0 or not select.select([child.stdout], [], [], remaining)[0]:
            raise Timeout(phase)
        chunk = os.read(child.stdout.fileno(), 65536)
        received = time.monotonic()
        if not chunk:
            raise Failed(f"Lisp exited during {phase}")
        log.write(chunk)
        *lines, pending = (pending + chunk).split(b"\n")
        for line in lines:
            for marker in markers:
                if line.startswith(marker):
                    return received, marker


def prelude(lisp, name, deps):
    """Forms that load the workload. Its setup and compilation are untimed."""
    forms = []
    if lisp == "sbcl":
        forms.append('(require :asdf)')
    forms.append('(asdf:initialize-source-registry (quote (:source-registry (:tree "%s/")'
                 ' :ignore-inherited-configuration)))' % deps)
    forms.append('(defpackage :bench-app (:use :cl))')
    setup = WORKLOADS / name / "setup.lisp"
    if setup.exists():
        forms.append(f'(load "{setup}")')
    forms.append(f'(load "{WORKLOADS / name / "run.lisp"}")')
    return "".join(f + "\n" for f in forms).encode()


def cpu_ticks(pid):
    # The parenthesized command can contain spaces and closing parentheses.
    fields = Path(f"/proc/{pid}/stat").read_text().rsplit(")", 1)[1].split()
    return int(fields[11]) + int(fields[12])  # utime and stime across all threads


def warmups(name):
    # Chipz and Salza2 promote many local functions across REPL turns.
    return 100 if name == "compression" else WARMUPS if name in WARM else 0


def hot_code(name, path):
    if name == "babel":
        return babel_converters(path)
    if not path.is_file():
        raise Failed("missing EGCL code map for compression")
    prefixes = ("T2:CHIPZ::", "T2:SALZA2::", "T2:SETF-CHIPZ::", "T2:SETF-SALZA2::")
    entries = frozenset(line for line in path.read_text(errors="replace").splitlines()
                        if any(" " + prefix in line for prefix in prefixes))
    names = {line.split()[-1] for line in entries}
    if not {"T2:CHIPZ::%INFLATE-STATE-MACHINE", "T2:SALZA2::COMPRESS"} <= names:
        raise Failed("compression and decompression must both reach T2")
    return entries


def babel_converters(path):
    """Use published identities, since generated local numbers vary by process."""
    if not path.is_file():
        raise Failed("missing EGCL code map for Babel")
    entries = frozenset(line for line in path.read_text(errors="replace").splitlines()
                        if " T2:BABEL::*STRING-VECTOR-MAPPINGS*/LOCAL-" in line)
    if len(entries) != 8 or len({line.split()[-1] for line in entries}) != 8:
        raise Failed(f"expected eight distinct warmed Babel T2 converters, found {len(entries)} entries")
    return entries


def sample(lisp, command, name, deps, cache, log, timeout):
    """Return measured elapsed and process CPU seconds, excluding throughput warmup."""
    if lisp == "egcl" and name in ("babel", "compression"):
        with tempfile.TemporaryDirectory(dir=WORK) as tmp:
            return measure(lisp, command, name, deps, cache, log, timeout, Path(tmp) / "jit.map")
    return measure(lisp, command, name, deps, cache, log, timeout, None)


def measure(lisp, command, name, deps, cache, log, timeout, code_map):
    env = dict(os.environ, XDG_CACHE_HOME=str(cache))
    if code_map:
        env["EGCL_PERF_MAP"] = str(code_map)
    start = time.monotonic()
    child = subprocess.Popen(command, cwd=WORK, env=env, start_new_session=True,
                             stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                             stderr=subprocess.STDOUT)

    cpu = None

    def execute():
        nonlocal cpu
        ticks = cpu_ticks(child.pid)
        start = time.monotonic()
        child.stdin.write(GO)
        child.stdin.flush()
        end, marker = receive(child, log, [b"BENCH-DONE", b"BENCH-FAIL"],
                              start + timeout, "execution")
        if marker == b"BENCH-FAIL":
            raise Failed("the workload signalled an error")
        cpu = (cpu_ticks(child.pid) - ticks) / os.sysconf("SC_CLK_TCK")
        return end - start

    try:
        if name == "idle":
            child.stdin.write(READY)
            child.stdin.flush()
            end, _ = receive(child, log, [b"BENCH-READY"], start + timeout, "startup")
            elapsed = end - start
        else:
            child.stdin.write(prelude(lisp, name, deps) + READY)
            child.stdin.flush()
            receive(child, log, [b"BENCH-READY"], start + timeout, "setup")
            if name in WARM:
                for _ in range(warmups(name)):
                    execute()
                # Give background compilation time to finish between calls.
                time.sleep(0.25)
                # Return to the REPL once before starting the next timer.
                # EGCL can publish pending code at this boundary.
                child.stdin.write(READY)
                child.stdin.flush()
                receive(child, log, [b"BENCH-READY"], time.monotonic() + timeout, "warmup")
            published = hot_code(name, code_map) if code_map else None
            elapsed = execute()
            if code_map and hot_code(name, code_map) != published:
                raise Failed(f"{name} T2 code changed during measurement")
        child.stdin.close()
        tail, _ = child.communicate(timeout=30)
        log.write(tail)
        return elapsed, cpu
    finally:
        if child.poll() is None:
            with_suppressed(os.killpg, child.pid, signal.SIGKILL)
            child.wait()


def with_suppressed(function, *args):
    try:
        function(*args)
    except ProcessLookupError:
        pass


def version(command):
    return subprocess.check_output([command[0], "--version"], text=True).strip().splitlines()[0]


def git(*args, cwd=ROOT):
    return subprocess.check_output(["git", *args], cwd=cwd, text=True).strip()


def build_head():
    """Build the bundled egcl from committed sources at HEAD, never local edits."""
    revision = git("rev-parse", "--verify", "HEAD")
    tree = WORK / "egcl-src"
    shutil.rmtree(tree, ignore_errors=True)
    tree.mkdir(parents=True)
    print(f"Building EGCL {revision[:9]} from committed sources", flush=True)
    archive = subprocess.check_output(["git", "archive", revision], cwd=ROOT)
    subprocess.run(["tar", "-xf", "-"], cwd=tree, input=archive, check=True)
    subprocess.run(["compiler/bootstrap/build-cold.sh", "--bundle"], cwd=tree, check=True)
    return tree / "target" / "release" / "egcl", revision


def install_deps():
    deps = WORK / "deps"
    deps.mkdir(parents=True, exist_ok=True)
    pins = (HERE / "ocicl.csv").read_text()
    if (deps / "ocicl.csv").exists() and (deps / "ocicl.csv").read_text() == pins:
        return deps / "ocicl"
    print("Fetching pinned libraries with ocicl", flush=True)
    shutil.rmtree(deps / "ocicl", ignore_errors=True)
    (deps / "ocicl.csv").write_text(pins)
    subprocess.run(["ocicl", "install"], cwd=deps, check=True)
    return deps / "ocicl"


def platform_name():
    return f"{platform.system()} {platform.machine().replace('x86_64', 'x86-64')}"


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("workloads", nargs="*", default=SUITE, metavar="WORKLOAD",
                        help=f"default: {' '.join(SUITE)}")
    parser.add_argument("--lisp", action="append", choices=LISPS,
                        help="repeat to choose several (default: both)")
    parser.add_argument("--runs", type=int, default=3)
    parser.add_argument("--timeout", type=float, default=300,
                        help="seconds for each startup, setup or execution phase")
    which = parser.add_mutually_exclusive_group()
    which.add_argument("--egcl", type=Path, default=ROOT / "target/release/egcl",
                       help="an existing egcl, such as /usr/bin/egcl")
    which.add_argument("--build-head", action="store_true",
                       help="build egcl from HEAD's committed sources and report HEAD")
    parser.add_argument("--egcl-commit", default="local",
                        help="the commit the --egcl binary was built from, to record")
    parser.add_argument("--sbcl", default="sbcl")
    parser.add_argument("--output", type=Path, default=WORK / "results.tsv")
    args = parser.parse_args()
    unknown = set(args.workloads) - set(SUITE)
    if unknown:
        parser.error(f"unknown workloads: {' '.join(sorted(unknown))}")

    WORK.mkdir(parents=True, exist_ok=True)
    deps = install_deps()
    if args.build_head:
        egcl, commit = build_head()
    else:
        egcl, commit = args.egcl.resolve(), args.egcl_commit
    commands = {
        "egcl": benchmark_command("egcl", egcl),
        "sbcl": benchmark_command("sbcl", args.sbcl),
    }
    lisps = args.lisp or LISPS
    rows, failures = [], 0
    for lisp in lisps:
        command = commands[lisp]
        lisp_version = version(command)
        log_path = WORK / f"{lisp}.log"
        with log_path.open("wb") as log:
            for name in [w for w in SUITE if w in args.workloads]:
                print(f"{lisp} {name}", flush=True)
                status, samples = "ok", []
                for i in range(args.runs):
                    cache = WORK / "cache" / lisp
                    if name in COLD:
                        cache = WORK / "cache" / f"{lisp}-{name}-{i}"
                        shutil.rmtree(cache, ignore_errors=True)
                    cache.mkdir(parents=True, exist_ok=True)
                    log.write(f"\n==== {lisp} {name} run {i + 1}\n".encode())
                    try:
                        samples.append(sample(lisp, command, name, deps, cache, log, args.timeout))
                    except Failed as error:
                        status = "failed"
                        log.write(f"\n==== failed: {error}\n".encode())
                    except Timeout as error:
                        status = "timeout"
                        log.write(f"\n==== {error}\n".encode())
                    log.flush()
                    if status != "ok":
                        print(f"  {status}; see {log_path}", flush=True)
                        failures += 1
                        break
                    seconds, _ = samples[-1]
                    print(f"  {seconds:.4f} s", flush=True)
                rows.append({"implementation": lisp, "benchmark": name, "status": status,
                             "version": lisp_version, "runs": len(samples) if status == "ok" else 0,
                             "seconds": statistics.median(s[0] for s in samples) if status == "ok" else "",
                             "timeout_seconds": args.timeout,
                             "egcl_commit": commit if lisp == "egcl" else "",
                             "warmups": warmups(name),
                             "platform": platform_name()})
    args.output.parent.mkdir(parents=True, exist_ok=True)
    with args.output.open("w", newline="") as out:
        writer = csv.DictWriter(out, fieldnames=list(rows[0]), delimiter="\t", lineterminator="\n")
        writer.writeheader()
        writer.writerows(rows)
    print(f"Wrote {args.output}")
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
