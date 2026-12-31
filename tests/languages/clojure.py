# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Copy only egclj and the example into an empty working directory."""
import os
from pathlib import Path
import shutil
import subprocess
import tempfile

root = Path(__file__).resolve().parents[2]
portable = """
(ns evergreen.example)
(def adder (fn [x] (fn [y] (+ x y))))
(def add40 (adder 40))
(def a [40])
(def b (assoc a 0 (add40 2)))
(println [(if nil 0 1) (if false 0 2) (if [] 3 0) (if 0 4 0)])
(println [a b (add40 3) (let [x 6 y (* x 7)] y)])
"""
want = "[1 2 3 4]\n[[40] [42] 43 42]\n"
if os.environ.get("CLOJURE_REFERENCE"):
    proc = subprocess.run(["java", "-cp", os.environ["CLOJURE_REFERENCE"],
                           "clojure.main", "-"], input=portable, text=True,
                          capture_output=True, timeout=60)
    assert (proc.returncode, proc.stdout, proc.stderr) == (0, want, ""), proc
    print("Reference Clojure agreed on portable cases")

with tempfile.TemporaryDirectory() as directory:
    work = Path(directory)
    shutil.copy(root / "target/release/egclj", work)
    shutil.copy(root / "examples/clojure/vector.clj", work)
    (work / "native.clj").write_text(portable.replace("(println", "(collect-garbage)\n(println"))
    (work / "bad.clj").write_text("\n  missing\n")
    for tier in ("t1", "t2", "auto"):
        def run(*args, source=""):
            return subprocess.run([work / "egclj", "--tier", tier, *args], cwd=work,
                                  env={"HOME": directory, "PATH": "/nonexistent"},
                                  text=True, input=source, capture_output=True, timeout=60)

        for filename, output in [("vector.clj", "[40 42 :ok]\n"), ("native.clj", want)]:
            p = run(filename)
            assert (p.returncode, p.stdout, p.stderr) == (0, output, ""), p
        p = run("bad.clj")
        assert p.returncode == 1 and "bad.clj:2:3" in p.stderr, p
        p = run(source="(defn twice [x] (+ x x))\n(twice 21)\nmissing\n(+ 2 3)\n")
        assert p.returncode == 0 and p.stdout.splitlines()[-2:] == ["42", "5"], p
        assert "<stdin>:3:1" in p.stderr, p
        print(f"{tier}: standalone Clojure file, closures, truth, GC, REPL and errors passed")
