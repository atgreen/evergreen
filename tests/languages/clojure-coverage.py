# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Inventory pinned Clojure and run portable behavioral probes on native hosts."""
import argparse
from collections import Counter
from hashlib import sha256
import os
from pathlib import Path
import shutil
import subprocess
import tempfile

from accept import jars, reference_jar
from clojure_reference import binary

INVENTORY = "25fcdb02ea9af7ffe4825a73f3da8c15ade1346e0e82457697957a5921469ab2"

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
        return "error", (p.stderr or f"exit {p.returncode}")[:300]
    if not p.stdout.strip() or (expected is not None and p.stdout != expected):
        return "wrong", p.stdout
    return "pass", p.stdout


def compare(args, cp, entries):
    import json
    cljn = Path(shutil.which(args.cljn) or args.cljn).resolve(strict=True)
    version = subprocess.check_output([cljn, "print-binary-version"], text=True).strip()
    tiers = ("auto", "t1", "t2")
    totals = Counter()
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
            results["cljn"] = check([cljn, "run"], script, expected)
            evergreen = all(results[t][0] == "pass" for t in tiers)
            native = results["cljn"][0] == "pass"
            group = {(True, True): "both", (False, True): "ClojureNative only",
                     (True, False): "Evergreen only", (False, False): "neither"}[evergreen, native]
            totals[group] += 1
            print(name, arity, group, flush=True)
            print(json.dumps(dict(name=name, arity=arity, source=script.read_text(),
                                  expected=expected, results=results, group=group),
                             ensure_ascii=False), file=out, flush=True)
    print(len(seen), "cases", dict(totals))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cljn", default=shutil.which("cljn") or "jank")
    parser.add_argument("--inventory-only", action="store_true")
    parser.add_argument("--out", type=Path, required=True)
    args = parser.parse_args()
    args.out.mkdir(parents=True, exist_ok=True)
    cp = os.pathsep.join(reference_jar(*jar) for jar in jars)
    entries = inventory(cp, args.out / "inventory.tsv")
    if not args.inventory_only:
        compare(args, cp, entries)
