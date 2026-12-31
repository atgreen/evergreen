# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Time a few egclj kernels: whole-process wall time, less an empty program.

    make egclj
    python3 bench/clojure/run.py --samples 5 --out clojure.jsonl

The kernels use only what the preview implements: = < + - *, if, loop
and recur, fn, float literals, vectors and maps.
"""
import argparse
import json
import os
from pathlib import Path
import statistics
import subprocess
import tempfile
import time

ROOT = Path(__file__).resolve().parents[2]
KERNELS = {
    "empty": ("(println 0)", "0"),
    "fib": ("""(defn fib [n] (if (= n 0) 0 (if (= n 1) 1 (+ (fib (- n 1)) (fib (- n 2))))))
(println (fib 30))""", "832040"),
    "count": ("""(println (loop [i 0 sum 0] (if (= i 30000000) sum (recur (+ i 1) (+ sum i)))))""",
              "449999985000000"),
    "calls": ("""(defn step [f x] (f x))
(println (loop [i 0 x 0] (if (= i 5000000) x (recur (+ i 1) (step (fn [y] (+ y 2)) x)))))""",
              "10000000"),
    "tak": ("""(defn tak [x y z] (if (< y x) (tak (tak (- x 1) y z) (tak (- y 1) z x) (tak (- z 1) x y)) z))
(println (loop [i 0 r 0] (if (= i 200) r (recur (+ i 1) (tak 18 12 6)))))""", "7"),
    "float": ("""(println (loop [i 0 x 0.0] (if (< i 20000000) (recur (+ i 1) (+ x (* 0.5 1.5))) x)))""",
              "1.5e7"),
    "vector": ("""(def v (loop [i 0 v []] (if (= i 300000) v (recur (+ i 1) (conj v i)))))
(println (loop [i 0 sum 0] (if (= i 300000) sum (recur (+ i 1) (+ sum (nth v i))))))""",
               "44999850000"),
    "map": ("""(def m (loop [i 0 m {}] (if (= i 100000) m (recur (+ i 1) (assoc m i (* i 2))))))
(println (loop [i 0 sum 0] (if (= i 100000) sum (recur (+ i 1) (+ sum (get m i))))))""",
            "9999900000"),
}


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--samples", type=int, default=5)
    ap.add_argument("--tiers", nargs="+", default=["t1", "t2", "auto"])
    ap.add_argument("--out", required=True, type=Path)
    a = ap.parse_args()
    binary = Path(os.environ.get("EGCLJ", ROOT / "target/release/egclj")).resolve()
    rev = subprocess.check_output(["git", "-C", ROOT, "rev-parse", "HEAD"], text=True).strip()
    rows, failed = [], False
    with tempfile.TemporaryDirectory() as work:
        for name, (source, want) in KERNELS.items():
            path = Path(work) / f"{name}.clj"
            path.write_text(source + "\n")
            for tier in a.tiers:
                times = []
                for _ in range(a.samples):
                    start = time.perf_counter_ns()
                    p = subprocess.run([binary, "--tier", tier, path], capture_output=True,
                                       text=True, timeout=300)
                    times.append((time.perf_counter_ns() - start) / 1e6)
                    if (p.returncode, p.stdout.strip(), p.stderr) != (0, want, ""):
                        failed = True
                        print(name, tier, "failed:", p.returncode, p.stdout[-80:], p.stderr[-200:])
                        break
                rows.append({"revision": rev, "kernel": name, "tier": tier, "ms": times})
    a.out.write_text("".join(json.dumps(r) + "\n" for r in rows))
    base = {r["tier"]: statistics.median(r["ms"]) for r in rows if r["kernel"] == "empty" and r["ms"]}
    print(f"{'kernel':8}" + "".join(f"{t:>10}" for t in a.tiers) + "   median ms, less the empty program")
    for name in KERNELS:
        cells = []
        for tier in a.tiers:
            ms = next(r["ms"] for r in rows if r["kernel"] == name and r["tier"] == tier)
            value = statistics.median(ms) if ms else float("nan")
            cells.append(f"{value if name == 'empty' else value - base.get(tier, 0):10.0f}")
        print(f"{name:8}" + "".join(cells))
    raise SystemExit(failed)


if __name__ == "__main__":
    main()
