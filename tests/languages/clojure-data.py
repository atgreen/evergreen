# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Check structural differences, presence, result shapes and protocol dispatch."""
from hashlib import sha256
import os
import subprocess

from clojure_reference import binary, compare

compare("""
(require '[clojure.data :as d :refer [diff]])
(prn (mapv d/equality-partition [nil false "s" 1 '(1) [] {} #{} (int-array [1])]))
(prn (diff {} {:a nil}) (diff {:a false} {:a true}) (diff {:a {}} {:a {:b 1}}))
(prn (diff [1 2] [1 3]) (diff [1] [1 nil]) (diff [1 nil] [2 nil]))
(prn (diff '(1 2) [1 2]) (diff {:x [1 2]} {:x [1]}) (diff #{1 2} #{1 3}))
(prn (diff (int-array [1 2]) [1 3]) (diff (object-array [false nil]) [false 1]))
""", """[:atom :atom :atom :atom :sequential :sequential :map :set :sequential]
(nil {:a nil} nil) ({:a false} {:a true} nil) ({:a nil} {:a {:b 1}} nil)
[[nil 2] [nil 3] [1]] [nil [nil nil] [1]] [[1] [2] [nil nil]]
[nil nil (1 2)] ({:x [nil 2]} nil {:x [1]}) [#{2} #{3} #{1}]
[[nil 2] [nil 3] [1]] [[nil nil] [nil 1] [false]]
""", "clojure.data differences for missing and nil values, sets, arrays and mixed sequences")

compare("""
(require '[clojure.data :as d])
(deftype Sample [x]
  d/EqualityPartition (equality-partition [_] :sample)
  d/Diff (diff-similar [_ other] [x (.-x other) :both]))
(let [x (Sample. 1) y (Sample. 2)]
  (prn (d/equality-partition x) (satisfies? d/Diff x) (satisfies? d/EqualityPartition x))
  (prn (d/diff x y) (d/diff [x] [y]) (d/diff {:a x} {:a y}))
  (prn (identical? x (last (d/diff x x)))))
(defrecord Pair [n])
(prn (d/equality-partition (->Pair 2)) (d/diff (->Pair 2) {:n 2}))
(prn (d/diff-similar {} {}) (d/diff {} {}) (d/diff-similar [] []) (d/diff [] []))
(prn (mapv #(satisfies? d/Diff %) [nil 42 :ok [] {} #{}]))
(prn (mapv #(extends? d/EqualityPartition %) [Object nil Long String]))
""", """:sample true true
[1 2 :both] [[1] [2] [:both]] ({:a 1} {:a 2} {:a :both})
true
:map (nil nil {:n 2})
[nil nil nil] [nil nil {}] [nil nil nil] [nil nil []]
[true true true true true true]
[true true false false]
""", "clojure.data custom comparison protocols, nested dispatch and equal inputs")

# Pin the ordered Clojure 1.12.5 output. Sort unordered members and tag
# collection kinds so an empty map cannot pass as an empty vector.
matrix = """
(require '[clojure.data :as d])
(def values [nil false true :key "s" 1 1.0 [] () {} #{} [nil] [false] [1 nil] [2 false] [false 1] [1 2]
             '(1 2) {:a false} {:a nil} {:a 2} #{1} #{false} #{nil} #{1 nil} [[1]] [[:k 1] nil]])
(defn serialize [x]
  (cond (map? x) [:map (mapv (fn [k] [k (serialize (get x k))]) (sort (keys x)))]
        (set? x) [:set (vec (sort (map pr-str x)))]
        (sequential? x) [(if (vector? x) :vector :seq) (mapv serialize x)]
        :else x))
(doseq [a values b values]
  (doseq [[x y] [[a b] [[a 1] [b 2]] [{:a a :b 2} {:a b :b 3}] [{:a [a] :c b} {:a [b] :b a}]]]
    (prn (serialize (d/diff x y)))))
"""
commands = {mode: [binary, "--tier", mode, "/dev/stdin"] for mode in ("t1", "t2", "auto")}
if reference := os.environ.get("CLOJURE_REFERENCE"):
    commands["JVM"] = ["java", "-cp", reference, "clojure.main", "-"]
for mode, command in commands.items():
    p = subprocess.run(command, input=matrix, text=True, capture_output=True, timeout=60)
    assert (p.returncode, p.stderr, len(p.stdout.splitlines())) == (0, "", 2916), (mode, p.stderr)
    digest = sha256(p.stdout.encode()).hexdigest()
    assert digest == "a68526a9491ed9766dfc7dbbfc4e38e37fa4d55676f2b4ca4d891bf125efb331", (mode, digest)
    print(f"{mode}: 2916 clojure.data/diff combinations passed")
