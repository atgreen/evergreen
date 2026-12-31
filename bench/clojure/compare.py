# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Compare complete script runs, retaining failures and checking every answer."""
import argparse
from hashlib import sha256
import json
import os
from pathlib import Path
import platform
import random
import shutil
import statistics
import subprocess
import sys
import tempfile
import time

from run import KERNELS, ROOT

sys.path.insert(0, str(ROOT / "tests/languages"))
from accept import jars, reference_jar

# Keep this comparison stable as the standalone performance suite grows.
BASELINE = ("empty", "fib", "count", "calls", "vector", "map")
CASES = {
    **{name: KERNELS[name] for name in BASELINE},
    "lazy": ("""(println (->> (range) (filter odd?) (map inc) (take 10000) (reduce +)))""",
             "100010000"),
    "strings": ("""(require '[clojure.string :as s])
(println (count (s/join "," (map (fn [i] (s/trim " apple ")) (range 10000)))))""", "59999"),
    "grouping": ("""(def counts (frequencies (map even? (range 20000))))
(println [(get counts true) (get counts false)])""", "[10000 10000]"),
    "macro": ("""(defmacro advance [x] `(inc ~x))
(println (loop [i 0] (if (= i 100000) i (recur (advance i)))))""", "100000"),
    "overflow": ("(println (+ 2147483647 1))", "2147483648"),
}


def digest(path):
    return sha256(path.read_bytes()).hexdigest()


def run(command, script, expected):
    start = time.perf_counter_ns()
    try:
        p = subprocess.run([*command, script.name], cwd=script.parent, timeout=120,
                           text=True, capture_output=True)
    except subprocess.TimeoutExpired:
        return {"status": "timeout"}
    ms = (time.perf_counter_ns() - start) / 1e6
    if p.returncode or p.stderr or p.stdout != expected + "\n":
        return {"status": "error" if p.returncode or p.stderr else "wrong",
                "exit": p.returncode, "out": p.stdout[:300], "err": p.stderr[:300]}
    return {"status": "pass", "ms": round(ms, 3)}


def measure(args, work, out):
    def record(**fields):
        print(json.dumps(fields, ensure_ascii=False), file=out, flush=True)

    egclj = Path(shutil.copy2(ROOT / "target/release/egclj", work))
    cljn = Path(shutil.which(args.cljn) or args.cljn).resolve(strict=True)
    reference = os.pathsep.join(reference_jar(*jar) for jar in jars)
    version = subprocess.check_output([cljn, "print-binary-version"], text=True).strip()
    record(revision=subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=ROOT,
                                            text=True).strip(),
           platform=platform.platform(), egclj=digest(egclj), cljn=digest(cljn),
           binary_version=version, jvm=jars[0][1], seed=args.seed, samples=args.samples,
           cases=sha256(json.dumps(CASES, sort_keys=True).encode()).hexdigest())
    commands = {tier: [egclj, "--tier", tier] for tier in args.tiers}
    commands["cljn"] = [cljn, "run"]
    tasks = []
    failed = False
    for name, (src, expected) in CASES.items():
        script = work / (name + ".clj")
        script.write_text(src + "\n")
        result = run(["java", "-cp", reference, "clojure.main"], script, expected)
        if result["status"] != "pass":
            raise SystemExit(f"Reference failure on {name}: {result}")
        record(case=name, runtime="jvm", status="pass")
        for runtime, command in commands.items():
            result = run(command, script, expected)
            record(case=name, runtime=runtime, sample="check", **result)
            if result["status"] == "pass":
                tasks.append((name, runtime))
            else:
                failed = True
                print(name, runtime, result, flush=True)

    rng = random.Random(args.seed)
    for i in range(args.samples):
        rng.shuffle(tasks)
        for name, runtime in tasks:
            result = run(commands[runtime], work / (name + ".clj"), CASES[name][1])
            record(case=name, runtime=runtime, sample=i, **result)
            failed |= result["status"] != "pass"
        print(f"Round {i+1}/{args.samples}", flush=True)
    return failed


def paired_ratio(base, other):
    """Resample whole rounds, keeping measurements from the same round together."""
    rng = random.Random(42)
    def ratio(indices):
        return (statistics.median(other[i] for i in indices)
                / statistics.median(base[i] for i in indices))
    rounds = range(len(base))
    samples = sorted(ratio(rng.choices(rounds, k=len(base))) for _ in range(5000))
    return f"{ratio(rounds):.2f} [{samples[125]:.2f}, {samples[4874]:.2f}]"


def summarize(path):
    with path.open() as stream:
        info = json.loads(next(stream))
        rows = [json.loads(line) for line in stream]
    if info["cases"] != sha256(json.dumps(CASES, sort_keys=True).encode()).hexdigest():
        raise SystemExit("Use the matching benchmark revision for these results")
    runtimes = list(dict.fromkeys(row["runtime"] for row in rows if row["runtime"] != "jvm"))
    print("Whole-script median ± median absolute deviation in ms, including startup")
    print(" | ".join(["case", *runtimes, "CLJN/auto [95% CI]"]))
    shared = []
    for name in CASES:
        if [r["status"] for r in rows if r["case"] == name and r["runtime"] == "jvm"] != ["pass"]:
            raise SystemExit(f"Missing JVM reference on {name}")
        cells, times = [], {}
        for runtime in runtimes:
            runs = [row for row in rows if row["case"] == name and row["runtime"] == runtime]
            bad = next((row["status"] for row in runs if row["status"] != "pass"), None)
            if bad:
                cells.append(bad)
            elif [r["sample"] for r in runs] == ["check", *range(info["samples"])]:
                values = times[runtime] = [r["ms"] for r in runs[1:]]
                median = statistics.median(values)
                mad = statistics.median(abs(t - median) for t in values)
                cells.append(f"{median:.1f} ± {mad:.1f}")
            else:
                raise SystemExit(f"Incomplete results on {name} for {runtime}")
        ratio = "—"
        if "auto" in times and "cljn" in times:
            ratio = paired_ratio(times["auto"], times["cljn"])
            if name != "empty":
                shared.append(statistics.median(times["cljn"]) / statistics.median(times["auto"]))
        print(" | ".join([name, *cells, ratio]))
    if shared:
        print(f"Geometric mean across {len(shared)} shared workloads: {statistics.geometric_mean(shared):.2f}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cljn", default=shutil.which("cljn") or "jank")
    parser.add_argument("--tiers", nargs="+", choices=["auto", "t1", "t2"], default=["auto"])
    parser.add_argument("--seed", type=int, default=291)
    parser.add_argument("--samples", type=int, default=10)
    selection = parser.add_mutually_exclusive_group(required=True)
    selection.add_argument("--out", type=Path)
    selection.add_argument("--report", type=Path)
    args = parser.parse_args()
    if args.report:
        summarize(args.report)
        sys.exit(0)
    if args.samples < 1:
        parser.error("--samples must be positive")
    with tempfile.TemporaryDirectory() as tmp, args.out.open("w") as output:
        failed = measure(args, Path(tmp), output)
    summarize(args.out)
    sys.exit(int(failed))
