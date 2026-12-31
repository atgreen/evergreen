# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Compare reduced values, transducer composition, early exits and completion."""
from clojure_reference import compare

compare("""
(def input [nil false :x :x])
(prn [(random-sample 0 input) (random-sample 1 input)
      (into [] (random-sample -1) input) (into [] (random-sample 2) input)])
(prn [(take 3 (random-sample 1 (range)))
      (into [] (comp (random-sample 1) (take 3)) (range))])
(def pending (random-sample nil [:x]))
(prn [(random-sample nil []) (into [] (random-sample nil) [])
      (try (first pending) (catch Throwable e :bad))
      (try (into [] (random-sample nil) input) (catch Throwable e :bad))])
""", """[() (nil false :x :x) [] [nil false :x :x]]
[(0 1 2) [0 1 2]]
[() [] :bad :bad]
""", "random-sample probability boundaries, deferred checks and bounded consumption")

compare("""
(println [(into) (into nil) (into [] (map inc) [1 2 3])])
(println [(conj) (conj [1]) (conj [] 1 2 3) (conj () 1 2)])
(println [(identity false) ((comp) :ok) ((comp inc +) 20 21)])
(def a (reduced false))
(println [(reduced? a) (reduced? false) @a @(ensure-reduced a) (unreduced a) (unreduced nil)])
(println (reduce (fn [total i] (if (= i 3) (reduced total) (+ total i))) 0 (range)))
(println (reduce (fn [a b] (reduced nil)) [1 2 3]))
(println (reduce (fn [a b] (reduced :early)) 0 (cons 1 (lazy-seq (println :too-far) [2]))))
(def xf (comp (filter odd?) (map inc) (drop 1) (take 3)))
(println [(into [] xf (range)) (into [] xf (range))])
(println (transduce xf + (range)))
(println (transduce (remove nil?) (completing conj reverse) [false] [nil 1 2]))
(println (into [] (take 0) (range)))
(println (transduce (map inc) (fn ([] 42) ([n] (println :complete) n) ([n x] (+ n x))) []))
(println (into [] (map :id) [{:id 42} {}]))
(println [(transduce (partition-all 2) conj [1 2 3]) (into [] (partition-by odd?) [1 3 4 6 7])])
(println (into [] (comp (partition-all 2) (take 1)) (range)))
(println (into [] (comp (take 3) (partition-all 2)) (range)))
""", """[[] nil [2 3 4]]
[[] [1] [1 2 3] (2 1)]
[false :ok 42]
[true false false false false nil]
3
nil
:early
[[4 6 8] [4 6 8]]
18
(2 1 false)
[]
:complete
42
[42 nil]
[[[1 2] [3]] [[1 3] [4 6] [7]]]
[[0 1]]
[[0 1] [2]]
""", "reduction, composition, per-run state, buffering and exactly-once completion")
