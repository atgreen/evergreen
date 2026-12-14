# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Fresh-process warm-page FASL measurements. Output CSV, never time compilation."""
import argparse
import csv
from pathlib import Path
import random
import shutil
import subprocess
import sys
import tempfile

PPCRE = "packages specials util errors charset charmap chartest lexer parser regex-class regex-class-util convert optimize closures repetition-closures scanner api".split()
ROOT = Path(__file__).resolve().parents[2]

def run(command, directory, script):
    filename = directory / "driver.lisp"
    filename.write_text(script)
    proc = subprocess.run([command, "--script", filename.name], cwd=directory,
                          stdout=subprocess.PIPE, text=True, check=True)
    return proc.stdout

def prepare(command, directory, size, library):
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
  (let* ((start (now-ns)) (ok (progn {loads})) (loaded (now-ns))
         (value {expression}) (finish (now-ns)))
    (declare (ignore ok))
    (assert (= value {expected}))
    (format t "~&RESULT ~D ~D ~D~%" (- loaded start) (- finish loaded) value)))
(measure)
'''
    return paths, script

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--eg2", help="candidate executable supporting --script")
    parser.add_argument("--samples", type=int, default=21)
    parser.add_argument("--ppcre", type=Path, default=ROOT.parent / "evergreen/ocicl/cl-ppcre-20250606-a2ea581")
    args = parser.parse_args()
    engines = {"sbcl": "sbcl"}
    if args.eg2:
        engines["eg2"] = str(Path(args.eg2).resolve(strict=True))
    out = csv.writer(sys.stdout, lineterminator="\n")
    out.writerow(["workload","sample","engine","bytes","load_ns","first_ns","total_ns","result"])
    rng = random.Random(2026)
    with tempfile.TemporaryDirectory() as tmp:
        for label, size in [('tiny',1), ('medium',128), ('large',4096), ('cl-ppcre',0)]:
            fixtures = {key: prepare(exe, Path(tmp)/label/key, size, args.ppcre)
                        for key, exe in engines.items()}
            for sample in range(args.samples):
                order = list(engines)
                rng.shuffle(order)
                for key in order:
                    paths, script = fixtures[key]
                    total_bytes = sum(len(path.read_bytes()) for path in paths)
                    lines = run(engines[key], paths[0].parent, script).splitlines()
                    [row] = [line for line in lines if line.startswith("RESULT ")]
                    load, first, answer = map(int, row.split()[1:])
                    assert load > 0 and first >= 0
                    out.writerow([label,sample,key,total_bytes,load,first,load+first,answer])

if __name__ == "__main__":
    main()
