# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Check traversal without confusing an empty sequence and a nil item."""
from clojure_reference import compare

compare("""
(def a [nil 2 3])
(def b (rest a))
(def c (cons 1 b))
(def m {c 42})
;;gc
(println [(seq a) b c (vec c) (get m '(1 2 3))])
(println [(first a) (second a) (rest b) (next b) (rest [1]) (next [1])])
(println [(rest nil) (next nil) (first nil) (second []) (seq []) (empty? ())])
(println [(seq? ()) (seq? a) (seq? b) (list? b) (list? c) (list? (cons 1 nil))])
(println [(nth a 0 :no) (nth c 1) (nth b 8 :no) (nth nil 2 :missing)])
(println [(apply + 40 [1 1]) (apply list 1 2 '(3 4)) (apply + nil)])
(println [(reduce + []) (reduce + [42]) (reduce - [8 3 2]) (reduce + 39 b)])
(println [(reverse c) (into [] c) (into () a) (into {} [[:answer 42]])])
(println [(= (seq {:x 1}) '([:x 1])) (= (into #{} a) #{nil 2 3})])
(println [(count b) (count c) (count (seq #{1 2 3})) (count (seq "abc"))])
(println (loop [i 0 total 0]
           (if (= i 10000) total (recur (+ i 1) (+ total (nth c 1))))))
""", """[(nil 2 3) (2 3) (1 2 3) [1 2 3] 42]
[nil 2 (3) (3) () nil]
[() nil nil nil nil true]
[true false true false false true]
[nil 2 :no :missing]
[42 (1 2 3 4) 0]
[0 42 3 44]
[(3 2 1) [1 2 3] (3 2 nil) {:answer 42}]
[true true]
[2 3 3 3]
20000
""", "sequence views, empty cases, apply and reduce")

compare("""
(defn from [n] (lazy-seq (cons n (from (inc n)))))
(def recorded (lazy-seq (println :started) (cons 40 (lazy-seq (println :tail) (list 2)))))
(println :before)
(println (first recorded))
;;gc
(println (first recorded))
(println (second recorded))
(println (reduce + recorded))
(println (take 0 (lazy-seq (println :unexpected) [42])))
(println (take 4 (drop 10000 (from 0))))
(println (take 4 (filter odd? (range))))
(println (take 3 (map + (range) (range 10 30 2))))
(println (map + (range) [1 2 3]))
(println (concat [] nil '(1) (range 2 5) []))
(println (take 5 (iterate (fn [x] (* 2 x)) 1)))
(println [(range 5 0 -2) (take 3 (range 1 3 0)) (range 5 5 0)])
(println (reduce + (take 10000 (range))))
(println (first (filter (fn [n] (= n 10000)) (range))))
(println [(= [1 2 3] (take 3 (from 1))) (get {(range 3) :ok} [0 1 2])])
""", """:before
:started
40
40
:tail
2
42
()
(10000 10001 10002 10003)
(1 3 5 7)
(10 13 16)
(1 3 5)
(1 2 3 4)
(1 2 4 8 16)
[(5 3 1) (1 1 1) ()]
49995000
10000
[true :ok]
""", "lazy realization, memoization, unbounded ranges and filtering")
