# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Inventory pinned Clojure and run portable behavioral probes on native hosts."""
import argparse
from collections import Counter, defaultdict
import csv
from hashlib import sha256
import os
from pathlib import Path
import shutil
import subprocess
import tempfile

from accept import jars, reference_jar
from clojure_reference import binary

INVENTORY = "25fcdb02ea9af7ffe4825a73f3da8c15ade1346e0e82457697957a5921469ab2"
PROBE_DIGEST = "0aa44b4047a3adf4439e84a9d14ef4154a1c96c2b8fafc5258c61a1fb4fdf10a"

# (namespace/name, declared arity, expression). Each probe runs in a fresh
# process. Keep the reference's output simple, ordered and deterministic.
PROBES = [
    ("reader/anonymous", "-", "(#(+ % %2) 40 2)"),
    ("reader/discard", "-", "[1 #_2 3]"),
    ("reader/character", "-", r'(= \a (first "a"))'),
    ("special/loop", "-", "(loop [i 0] (if (= i 42) i (recur (inc i))))"),
    ("clojure.core/+", "2", "(+ 2147483647 1)"),
    ("clojure.core/if-some", "2", "(if-some [x false] x)"),
    ("clojure.core/->", "1+", "(-> 40 inc inc)"),
    ("clojure.core/cond->", "1+", "(cond-> 40 false dec true (+ 2))"),
    ("clojure.core/assoc-in", "3", "(assoc-in {} [:a 0] 42)"),
    ("clojure.core/get-in", "3", "(get-in {:a [nil]} [:a 0] :missing)"),
    ("clojure.core/update-in", "3+", "(update-in {:a [40]} [:a 0] + 1 1)"),
    ("clojure.core/reduce", "2", "(reduce + (take 4 (range)))"),
    ("clojure.core/into", "3", "(into [] (map inc) [1 2 3])"),
    ("clojure.core/for", "2", "(vec (for [x (range 4) :when (odd? x)] (* x x)))"),
    ("clojure.core/partition", "2", "(vec (partition 2 (range 5)))"),
    ("clojure.core/some", "2", "(some #{42} [10 42])"),
    ("clojure.core/group-by", "2", "(get (group-by even? [1 2 3]) false)"),
    ("clojure.core/deref", "1", "(deref (atom 42))"),
    ("clojure.string/blank?", "1", '(clojure.string/blank? "　")'),
    ("clojure.string/trim", "1", '(clojure.string/trim " Ada ")'),
    ("clojure.string/join", "1", '(clojure.string/join [1 nil 2])'),
    ("clojure.string/join", "2", '(clojure.string/join "|" ["a" nil "b"])'),
    ("clojure.string/index-of", "3", '(clojure.string/index-of "abcabc" "bc" 2)'),
    ("clojure.string/split-lines", "1", r'(clojure.string/split-lines "a\r\nb\n")'),
    ("clojure.string/replace", "3", '(clojure.string/replace "abcabc" "bc" "d")'),
    ("clojure.set/union", "2", "(= #{1 2 3} (clojure.set/union #{1 2} #{2 3}))"),
    ("clojure.walk/keywordize-keys", "1", '(clojure.walk/keywordize-keys {"a" 42})'),
    ("clojure.edn/read-string", "1", '(clojure.edn/read-string "[1 :ok]")'),
    ("clojure.core/dotimes", "1+", "(dotimes [i 0])"),
    ("clojure.core/dotimes", "1+", "(let [a (atom [])] (dotimes [i 3] (swap! a conj i)) @a)"),
    ("clojure.core/case", "1+", "(try (case :x) (catch Throwable e :missing))"),
    ("clojure.core/case", "1+", "(case :b (:a :b) :found :other)"),
    ("clojure.core/every?", "2", "(every? even? [2 4 6])"),
    ("clojure.core/not-every?", "2", "(not-every? even? [2 3])"),
    ("clojure.core/complement", "1", "(mapv (complement :done) [{} {:done 0}])"),
    ("clojure.core/partial", "1", "(partial :key)"),
    ("clojure.core/partial", "2", "((partial + 40) 2)"),
    ("clojure.core/partial", "3", "((partial vector 1 2) 3)"),
    ("clojure.core/partial", "4", "((partial vector 1 2 3))"),
    ("clojure.core/partial", "4+", "((partial vector 1 2 3 4) 5 6)"),
    ("clojure.core/juxt", "1", "((juxt inc) 41)"),
    ("clojure.core/juxt", "2", "((juxt :x :y) {:x 42})"),
    ("clojure.core/juxt", "3", "((juxt str min max) 4 2 1 3)"),
    ("clojure.core/juxt", "3+", "((juxt + * min max) 1 2 3 4)"),
    ("clojure.core/juxt", "1", "(try ((juxt nil)) (catch Throwable e :invalid))"),
    ("clojure.core/min", "1", "(min :only)"),
    ("clojure.core/min", "2", "(min 4 4.0)"),
    ("clojure.core/min", "2+", "(min 2 1 3)"),
    ("clojure.core/max", "1", "(max 42)"),
    ("clojure.core/max", "2", "(max 3 4)"),
    ("clojure.core/max", "2+", "(max 1 4 2 3)"),
    ("clojure.core/min-key", "2", "(min-key nil 42)"),
    ("clojure.core/min-key", "3", '(min-key count "a" "b")'),
    ("clojure.core/min-key", "3+", '(min-key count "aa" "b" "c")'),
    ("clojure.core/max-key", "2", "(max-key nil 42)"),
    ("clojure.core/max-key", "3", '(max-key count "a" "bb")'),
    ("clojure.core/max-key", "3+", '(max-key count "aa" "bb" "c")'),
    ("clojure.core/promise", "0", "(let [p (promise)] [(ifn? p) (fn? p)])"),
    ("clojure.core/deliver", "2", "(let [p (promise)] (deliver p nil) (deliver p 2) @p)"),
    ("clojure.core/assert", "1", "(assert 0)"),
    ("clojure.core/assert", "2", '(try (assert false "oops") (catch Throwable e :failed))'),
    ("clojure.core/*assert*", "-", "(binding [*assert* false] *assert*)"),
    ("clojure.core/var-set", "2", "(binding [*assert* true] (var-set #'*assert* false) *assert*)"),
    ("special/set!", "-", "(binding [*assert* true] (set! *assert* false) *assert*)"),
    ("clojure.core/parse-boolean", "1", '(mapv parse-boolean ["true" "false" "False"])'),
    ("clojure.core/parse-long", "1", '(mapv parse-long ["-42" "007" "9223372036854775808"])'),
    ("clojure.core/parse-double", "1", '(mapv parse-double ["1e3" "0x1.8p1" "0.2.3"])'),
    ("clojure.core/abs", "1", "(abs -9223372036854775808)"),
    ("clojure.core/quot", "2", "(quot -10 3)"),
    ("clojure.core/rem", "2", "(rem -10 3)"),
    ("clojure.core/mod", "2", "(mod -10 3)"),
]


def inventory(cp, output):
    script = Path(__file__).with_name("clojure-inventory.clj")
    raw = subprocess.check_output(["java", "-cp", cp, "clojure.main", script,
                                   cp.split(os.pathsep)[0]], timeout=60)
    output.write_bytes(raw)
    if sha256(raw).hexdigest() != INVENTORY:
        raise SystemExit(f"Inventory changed, review {output} before updating the pin")
    entries = {}
    for line in raw.decode().splitlines():
        name, kind, args = line.split("\t")
        if name in entries:
            raise SystemExit(f"Duplicate public name: {name}")
        entries[name] = (kind, args.split(","))
    groups = Counter(kind for kind, args in entries.values())
    print(groups["namespace"], "namespaces,", len(entries) - groups["namespace"],
          "public entries,", sum(len(a) for _, a in entries.values() if a != ["-"]),
          "declared arities")
    return entries


def check(cmd, path, expected=None):
    try:
        p = subprocess.run([*cmd, path.name], cwd=path.parent, timeout=30,
                           capture_output=True, text=True)
    except subprocess.TimeoutExpired:
        return "timeout", ""
    if p.returncode or p.stderr:
        return "error", (p.stderr or p.stdout or f"exit {p.returncode}")[:300]
    if not p.stdout.strip() or (expected is not None and p.stdout != expected):
        return "wrong", p.stdout
    return "pass", p.stdout


def write_evidence(output, entries, cases, hosts):
    # This is an index of observed examples. Even a passing row can have
    # untested inputs, especially for variadic functions.
    signatures = {(name, arity): kind for name, (kind, arities) in entries.items()
                  if kind != "namespace" for arity in arities}
    grouped = defaultdict(list)
    for case in cases:
        key = case["name"], case["arity"]
        if key not in signatures:
            signatures[key] = key[0].split("/")[0]
        grouped[key].append(case["results"])
    with output.open("w", newline="") as stream:
        writer = csv.writer(stream, delimiter="\t", lineterminator="\n")
        writer.writerow(["name", "kind", "arity", "cases", *hosts])
        for (name, arity), kind in sorted(signatures.items()):
            rows = grouped.get((name, arity), [])
            outcomes = []
            for host in hosts:
                statuses = {r[host][0] for r in rows}
                outcomes.append(",".join(sorted(statuses)) or "untested")
            writer.writerow([name, kind, arity, len(rows), *outcomes])
    names = {name for name, arity in grouped if name in entries}
    arities = sum(name in entries and arity != "-" for name, arity in grouped)
    print(len(names), "public names exercised,", arities, "declared arities exercised")


def compare(args, cp, entries):
    import json
    manifest = "".join("\t".join(case) + "\n" for case in PROBES)
    digest = sha256(manifest.encode()).hexdigest()
    if digest != PROBE_DIGEST:
        raise SystemExit(f"Probe inputs changed ({digest}), review before updating the pin")
    tiers = ("auto", "t1", "t2")
    hosts = list(tiers)
    version = None
    if not args.evergreen_only:
        cljn = Path(shutil.which(args.cljn) or args.cljn).resolve(strict=True)
        version = subprocess.check_output([cljn, "print-binary-version"], text=True).strip()
        hosts.append("cljn")
    totals = Counter()
    cases = []
    seen = set()
    for name, arity, expr in PROBES:
        if not name.startswith(("reader/", "special/")) and arity not in entries[name][1]:
            raise SystemExit(f"{name} does not declare arity {arity}")
        if (name, arity, expr) in seen:
            raise SystemExit(f"Repeated probe for {name}")
        seen.add((name, arity, expr))
    with tempfile.TemporaryDirectory() as tmp, (args.out / "cases.jsonl").open("w") as out:
        exe = shutil.copy2(binary, tmp)
        script = Path(tmp) / "probe.clj"
        print(json.dumps(dict(egclj=sha256(Path(exe).read_bytes()).hexdigest(),
                              cljn=version, reference=jars[0][1])), file=out)
        for name, arity, expr in PROBES:
            ns = name.split("/")[0]
            prefix = f"(require '{ns})\n" if ns.startswith("clojure.") and ns != "clojure.core" else ""
            script.write_text(prefix + f"(prn {expr})\n")
            status, expected = check(["java", "-cp", cp, "clojure.main"], script)
            if status != "pass":
                raise SystemExit(f"Reference error on {expr}: {expected}")
            results = {tier: check([exe, "--tier", tier], script, expected) for tier in tiers}
            evergreen = all(results[t][0] == "pass" for t in tiers)
            if args.evergreen_only:
                group = "pass" if evergreen else "fail"
            else:
                results["cljn"] = check([cljn, "run"], script, expected)
                native = results["cljn"][0] == "pass"
                group = {(True, True): "both", (False, True): "ClojureNative only",
                         (True, False): "Evergreen only", (False, False): "neither"}[evergreen, native]
            totals[group] += 1
            print(name, arity, group, flush=True)
            case = dict(name=name, arity=arity, source=script.read_text(),
                        expected=expected, results=results, group=group)
            cases.append(case)
            print(json.dumps(case, ensure_ascii=False), file=out, flush=True)
    write_evidence(args.out / "evidence.tsv", entries, cases, hosts)
    print(len(seen), "cases", dict(totals))
    if totals["fail"]:
        raise SystemExit(f"Evergreen probe mismatch, see {args.out / 'cases.jsonl'}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--cljn", default=shutil.which("cljn") or "jank")
    mode.add_argument("--inventory-only", action="store_true")
    mode.add_argument("--evergreen-only", action="store_true", help="require all native probes to pass")
    parser.add_argument("--out", type=Path, required=True)
    args = parser.parse_args()
    args.out.mkdir(parents=True, exist_ok=True)
    cp = os.pathsep.join(reference_jar(*jar) for jar in jars)
    entries = inventory(cp, args.out / "inventory.tsv")
    if not args.inventory_only:
        compare(args, cp, entries)
