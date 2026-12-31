# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Compare quoting, list persistence and cross-collection map keys."""
import os
from pathlib import Path
import subprocess

binary = Path(__file__).resolve().parents[2] / "target/release/egclj"
program = """
(def a '(foo x :ok))
(def b (conj a 1))
(def c (list nil false b))
(def m {c 42})
;;gc
(println [a b c])
(println ["bad" (list "inner" 42)])
(prn ["bad" (list "inner" 42)])
(println (let [x 10] [(quote x) x (symbol? 'x) (symbol? :x)]))
(println [(= [] ()) (= nil ()) (= [] nil) (list? ()) (list? nil)])
(println [(count a) (count b) (count c) (count ()) (count nil)])
(println [(= [1 2] '(1 2)) (= '(1 2) [1 2]) (= '(1) [1 2])])
(println [(= (hash c) (hash [nil false [1 'foo 'x :ok]]))
          (get m [nil false [1 'foo 'x :ok]]) (get {[:key] :ok} '(:key))])
(println [(contains? '#{(foo x :ok)} '[foo x :ok])
          (get '{symbol [foo (a b)]} 'symbol)])
(println [(conj nil 42) (sequential? '()) (sequential? :a) (sequential? [])])
(def many (loop [i 0 xs ()] (if (= i 10000) xs (recur (+ i 1) (conj xs i)))))
;;gc
(println [(count many) (count (conj many :extra)) (count many)])
"""
want = """[(foo x :ok) (1 foo x :ok) (nil false (1 foo x :ok))]
[bad (inner 42)]
["bad" ("inner" 42)]
[x 10 true false]
[true false false true false]
[3 4 3 0 0]
[true true false]
[true 42 :ok]
[true [foo (a b)]]
[(42) true false true]
[10000 10001 10000]
"""
if os.environ.get("CLOJURE_REFERENCE"):
    p = subprocess.run(["java", "-cp", os.environ["CLOJURE_REFERENCE"], "clojure.main", "-"],
                       input=program, text=True, capture_output=True, timeout=60)
    assert (p.returncode, p.stdout, p.stderr) == (0, want, ""), p
    print("Reference Clojure agreed on lists, quoted data and sequence keys")

for tier in ("t1", "t2", "auto"):
    p = subprocess.run([binary, "--tier", tier, "/dev/stdin"], text=True,
                       input=program.replace(";;gc", "(collect-garbage)"),
                       capture_output=True, timeout=60)
    assert (p.returncode, p.stdout, p.stderr) == (0, want, ""), p
    p = subprocess.run([binary, "--tier", tier], input="(quote a b)\n'answer\n'",
                       text=True, capture_output=True, timeout=30)
    assert (p.returncode, p.stdout) == (0, "answer\n"), p
    assert "quote takes one" in p.stderr and "missing quoted form" in p.stderr, p
    print(f"{tier}: quoted data, persistent lists, mixed keys and recovery passed")
