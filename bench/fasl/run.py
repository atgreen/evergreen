# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Fresh-process FASL measurements with warm pages by default. Output CSV, never time compilation."""
import argparse
import csv
import os
from pathlib import Path
import random
import shutil
import stat
import subprocess
import sys
import tempfile
import time

PPCRE = "packages specials util errors charset charmap chartest lexer parser regex-class regex-class-util convert optimize closures repetition-closures scanner api".split()
ROOT = Path(__file__).resolve().parents[2]

def cold_files(paths):
    """Evict only this sample's disposable FASLs and verify the entire set."""
    for path in paths:
        with os.fdopen(os.open(path, os.O_RDONLY | os.O_NOFOLLOW), "rb") as f:
            info = os.fstat(f.fileno())
            if not stat.S_ISREG(info.st_mode) or not info.st_size or info.st_nlink != 1:
                raise ValueError(f"expected a private nonempty FASL: {path}")
            os.fsync(f.fileno())
            os.posix_fadvise(f.fileno(), 0, 0, os.POSIX_FADV_DONTNEED)
    # Advice alone proves nothing, especially on tmpfs. Require a result
    # for every artifact, including all 17 files in the library workload.
    counts = subprocess.check_output(
        ["fincore", "--noheadings", "--raw", "--output", "PAGES", "--", *paths],
        text=True).split()
    if counts != ["0"] * len(paths):
        raise RuntimeError(f"cold-file verification failed: resident pages {counts}. Use a disk-backed TMPDIR")


def run(command, directory, script, cold_paths=()):
    filename = directory / "driver.lisp"
    filename.write_text(script)
    # Bundled EGCL runs ordinary top-level forms via --load. Its --script
    # mode compiles a standalone MAIN without the resident COMPILE-FILE.
    start = time.perf_counter_ns()
    lines = []
    startup = None
    stdin = subprocess.PIPE if cold_paths else subprocess.DEVNULL
    with subprocess.Popen([*command, filename.name], cwd=directory, stdin=stdin,
                          stdout=subprocess.PIPE, text=True) as proc:
        for line in proc.stdout:
            if line.strip() == "READY":
                if startup is not None:
                    raise ValueError("duplicate READY")
                startup = time.perf_counter_ns() - start
                if cold_paths:
                    # The child waits here, outside both timers. On error,
                    # Popen closes stdin and the blocking read fails at EOF.
                    cold_files(cold_paths)
                    proc.stdin.write("GO\n")
                    proc.stdin.close()
            else:
                lines.append(line)
        if proc.wait():
            raise subprocess.CalledProcessError(proc.returncode, proc.args, "".join(lines))
    if cold_paths and startup is None:
        raise RuntimeError("missing READY before cold LOAD")
    return lines, startup

def prepare(command, directory, size, library, cold=False):
    directory.mkdir(parents=True)
    if size:
        sources = ["fixture"]
        with (directory / "fixture.lisp").open("w") as out:
            print('(defpackage :fixture (:use :cl)) (in-package :fixture)', file=out)
            for i in range(size):
                print(f'(defun f{i} (x) (+ x {i}))', file=out)
        expression = f'(funcall (find-symbol "F{size-1}" "FIXTURE") 7)'
        expected = size + 6
    else:
        sources = PPCRE
        for name in sources:
            shutil.copyfile(library / (name + ".lisp"), directory / (name + ".lisp"))
        expression = '(funcall (find-symbol "SCAN" "CL-PPCRE") "[0-9]+" "abc123")'
        expected = 3
    run(command, directory, ''.join(
        f'(multiple-value-bind (path warnings failed) (compile-file "{name}.lisp" :output-file "{name}.fasl") (declare (ignore warnings)) (assert (and path (not failed))) (load path))\n'
        for name in sources))
    for name in sources:
        (directory / (name + ".lisp")).unlink()
    paths = [directory / (name + ".fasl") for name in sources]
    loads = ' '.join(f'(assert (load "{path.name}" :verbose nil :print nil))' for path in paths)
    package = "FIXTURE" if size else "CL-PPCRE"
    wait = '\n  (assert (equal "GO" (read-line)))' if cold else ""
    script = f'''
#+sbcl
(defun now-ns ()
  (multiple-value-bind (seconds nanos) (sb-unix:clock-gettime sb-unix:clock-monotonic)
    (+ (* seconds 1000000000) nanos)))
#-sbcl
(defun now-ns ()
  (assert (>= internal-time-units-per-second 1000000))
  (floor (* (get-internal-real-time) 1000000000) internal-time-units-per-second))
(defun measure ()
  (now-ns)
  (write-line "READY")
  (finish-output){wait}
  (let* ((start (now-ns)) (ok (progn {loads})) (loaded (now-ns))
         (value {expression}) (finish (now-ns)))
    (declare (ignore ok))
    (assert (= value {expected}))
    (let ((begin (now-ns)) (count 0))
      (do-symbols (s (find-package "{package}"))
        (when (and (eq (symbol-package s) (find-package "{package}")) (fboundp s))
          (incf count)))
      (let ((end (now-ns)))
        (assert (>= count {size or 1}))
        (format t "~&RESULT ~D ~D ~D ~D~%" (- loaded start) (- finish loaded)
                value (- end begin))))))
(measure)
'''
    return paths, script

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    candidate = parser.add_mutually_exclusive_group()
    candidate.add_argument("--egcl", type=Path, help="bundled resident EGCL executable")
    candidate.add_argument("--eg2", help="candidate executable supporting --script")
    parser.add_argument("--cold", action="store_true",
                        help="verify nonresident FASLs on Linux with fincore before each LOAD")
    parser.add_argument("--samples", type=int, default=21)
    parser.add_argument("--ppcre", type=Path, default=ROOT.parent / "evergreen/ocicl/cl-ppcre-20250606-a2ea581")
    args = parser.parse_args()
    if args.cold and (not sys.platform.startswith("linux") or not shutil.which("fincore")):
        parser.error("--cold requires Linux and util-linux fincore")
    engines = {"sbcl": ["sbcl", "--script"]}
    if args.eg2:
        engines["eg2"] = [str(Path(args.eg2).resolve(strict=True)), "--script"]
    if args.egcl:
        engines["eg2"] = [str(args.egcl.resolve(strict=True)), "--no-init", "--load"]
    out = csv.writer(sys.stdout, lineterminator="\n")
    extra = ["cache", "resident_pages"] if args.cold else []
    out.writerow(["workload", "sample", "engine", "bytes", "load_ns", "first_ns",
                  "total_ns", "result", "startup_ns", "traversal_ns", *extra])
    rng = random.Random(2026)
    with tempfile.TemporaryDirectory() as tmp:
        for label, size in [('tiny',1), ('medium',128), ('large',4096), ('cl-ppcre',0)]:
            fixtures = {key: prepare(exe, Path(tmp)/label/key, size, args.ppcre, cold=args.cold)
                        for key, exe in engines.items()}
            for sample in range(args.samples):
                order = list(engines)
                rng.shuffle(order)
                for key in order:
                    paths, script = fixtures[key]
                    total_bytes = sum(path.stat().st_size if args.cold else len(path.read_bytes())
                                      for path in paths)
                    lines, startup = run(engines[key], paths[0].parent, script,
                                         paths if args.cold else ())
                    [row] = [line for line in lines if line.startswith("RESULT ")]
                    load, first, answer, traversal = map(int, row.split()[1:])
                    assert load > 0 and first >= 0 and startup and traversal >= 0
                    evidence = ["cold", 0] if args.cold else []
                    out.writerow([label, sample, key, total_bytes, load, first,
                                  load + first, answer, startup, traversal, *evidence])

if __name__ == "__main__":
    try:
        main()
    except (OSError, RuntimeError, subprocess.CalledProcessError) as error:
        sys.exit(f"FASL measurement failed: {error}")
