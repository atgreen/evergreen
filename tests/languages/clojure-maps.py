# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Compare retained maps, collision buckets, vector keys and sets."""
import os
from pathlib import Path
import subprocess

binary = Path(__file__).resolve().parents[2] / "target/release/egclj"
program = """
(def a {"Aa" 1 "BB" 2 [1 2] 3 nil nil false 4})
(def b (assoc a [1 2] 42))
(def c (assoc b "Aa" -1))
(def s #{[1 2] "Aa" "BB" false nil})
(def d (conj s [1 2]))
;;gc
(println [(= [1 2] [1 2]) (= [2 1] [1 2]) (= (hash [1 2]) (hash [1 2]))])
(println [(count a) (count b) (get a [1 2]) (get b [1 2]) (get c [1 2])])
(println [(get a "Aa") (get a "BB") (get c "Aa") (get c "BB")])
(println [(get a nil :missing) (get a false) (get a :none :missing)])
(println [(contains? s nil) (contains? s false) (count d) (= d s) (get s [1 2])])
(println [(= {:a 1 :b 2} {:b 2 :a 1}) (get {{:a 1 :b 2} :yes} {:b 2 :a 1})])
(println [(count (conj s 6)) (count s) (get {#{1 2} 42} #{2 1})])
(def m (loop [i 0 m {}] (if (= i 10000) m (recur (+ i 1) (assoc m i (* i 2))))))
;;gc
(println [(count m) (get m 0) (get m 31) (get m 32) (get m 1024) (get m 9999)])
"""
want = """[true false true]
[5 5 3 42 42]
[1 2 -1 2]
[nil 4 :missing]
[true true 5 true [1 2]]
[true :yes]
[6 5 42]
[10000 0 62 64 2048 19998]
"""
if os.environ.get("CLOJURE_REFERENCE"):
    p = subprocess.run(["java", "-cp", os.environ["CLOJURE_REFERENCE"], "clojure.main", "-"],
                       input=program, text=True, capture_output=True, timeout=60)
    assert (p.returncode, p.stdout, p.stderr) == (0, want, ""), p
    print("Reference Clojure agreed on retained maps and sets")

for tier in ("t1", "t2", "auto"):
    p = subprocess.run([binary, "--tier", tier, "/dev/stdin"], text=True,
                       input=program.replace(";;gc", "(collect-garbage)") +
                       '(println (= (hash "Aa") (hash "BB")))\n',
                       capture_output=True, timeout=60)
    assert (p.returncode, p.stdout, p.stderr) == (0, want + "true\n", ""), p
    print(f"{tier}: collisions, equal keys, retained versions and map growth passed")
