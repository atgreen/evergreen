# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Compare destructuring and the scope of defaults across iteration."""
from clojure_reference import compare

compare("""
(println (let [[a b] [20 22]] (+ a b)))
(println (let [[a [b & more] :as all] [1 [2 3 4]]] [a b more all]))
(println (let [[a b & more] '(1)] [a b more]))
(println (let [{:keys [x y] :or {x 10 y 20} :as m} {:x nil}] [x y m]))
(println (let [{name :first [a b] :pair} {:first :x :pair [20 22]}] [name (+ a b)]))
(println (let [{:strs [a] :syms [b]} {"a" 1 'b 2}] [a b]))
(println ((fn [[x y] {:keys [z]}] (+ x y z)) [10 20] {:z 12}))
(println (loop [[x & xs] [1 2 3] n 0] (if x (recur xs (+ x n)) n)))
(println ((fn [[a b]] (if (= a 0) b (recur [(dec a) (inc b)]))) [10000 0]))
(println (loop [{:keys [x] :or {x (do (println :default) 1)}} {}] x))
(println (let [{:keys [x] :or {x (do (println :get) 1)}} {:x 42}] x))
(defn opts [& {:keys [a b] :or {b 2}}] [a b])
(println [(opts) (opts :a 40) (opts {:a 1 :b 2}) (opts :a 2 {:b 3})])
(println (let [{:keys [abc/a]} {:abc/a 42}] a))
(println (let [[x & ys :as all] (list 1 nil 3)] [x ys all]))
(println (let [[x y] (do (println :input) [40 2])] (+ x y)))
(def read-x (let [{:keys [x]} {:x 42}] (fn [] x)))
;;gc
(println (read-x))
""", """42
[1 2 (3 4) [1 [2 3 4]]]
[1 nil nil]
[nil 20 {:x nil}]
[:x 42]
[1 2]
42
6
10000
:default
:default
1
:get
42
[[nil 2] [40 2] [1 2] [2 3]]
42
[1 (nil 3) (1 nil 3)]
:input
42
42
""", "destructuring, map defaults, trailing options and recur")
