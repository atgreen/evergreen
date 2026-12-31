# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Check parallel rebinding, captures, diagnostics and bounded native stack."""
import os
from pathlib import Path
import resource
import subprocess

binary = Path(__file__).resolve().parents[2] / "target/release/egclj"
source = """
(println (loop [n 10000000 x 1 y 2]
           (if (= n 0) [x y] (recur (- n 1) y x))))
(println (let [v (loop [i 0 v []]
                   (if (= i 3) v (recur (+ i 1) (conj v (fn [] i)))))]
           [((nth v 0)) ((nth v 1)) ((nth v 2))]))
(println ((fn [x] (if (= x 0) 42 (recur (- x 1)))) 1000))
(println (let [x 42] (loop [y x i 2]
           (if (= i 0) [x y] (recur (- y 1) (- i 1))))))
"""
want = "[1 2]\n[0 1 2]\n42\n[42 40]\n"
bad = """(recur 1)
(loop [x 1] (recur))
(loop [x 1] (+ 1 (recur 2)))
(loop [x 1] (do (recur 1) 2))
(+ 3 4)
"""
if os.environ.get("CLOJURE_REFERENCE"):
    proc = subprocess.run(["java", "-cp", os.environ["CLOJURE_REFERENCE"],
                           "clojure.main", "-"], input=source, capture_output=True,
                          text=True, timeout=60)
    assert (proc.returncode, proc.stdout, proc.stderr) == (0, want, ""), proc
    print("Reference Clojure agreed on loop results")

resource.setrlimit(resource.RLIMIT_STACK, (2 * 1024 * 1024, resource.getrlimit(resource.RLIMIT_STACK)[1]))
for tier in ("t1", "t2", "auto"):
    # Use a file to suppress the REPL's nil results from println.
    p = subprocess.run([binary, "--tier", tier, "/dev/stdin"],
                       input=source.replace("[((nth v", "(collect-garbage) [((nth v"),
                       capture_output=True, text=True, timeout=90)
    assert (p.returncode, p.stdout, p.stderr) == (0, want, ""), p
    p = subprocess.run([binary, "--tier", tier], input=bad,
                       capture_output=True, text=True, timeout=10)
    assert p.returncode == 0 and p.stdout == "7\n", p
    errors = p.stderr.splitlines()
    assert len(errors) == 4 and all(f"<stdin>:{i}:" in line and "recur" in line
                                    for i, line in enumerate(errors, 1)), p
    print(f"{tier}: 10M iterations, swaps, closure capture, GC and invalid recur passed")
