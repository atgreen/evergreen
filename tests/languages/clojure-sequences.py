# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Check traversal without confusing an empty sequence and a nil item."""
from clojure_reference import compare

compare("""
(let [calls (atom 0)
      xs (lazy-seq (swap! calls inc) (list 1))
      items [nil "hi" [] (seq [1]) (subvec [1 2] 1) (seq (subvec [1 2] 1))
             (list) (cons 1 [2]) (range 3) (range 0 3 0.5) (range) (repeat 3 1) xs
             (object-array 1) (seq (object-array 1)) (seq "abc") (transient [1])
             (sorted-map :x 1) (reify clojure.lang.Seqable (seq [_] (seq [1])))]]
  (prn (mapv counted? items))
  (prn (mapv reversible? items))
  (prn (mapv seqable? items))
  (prn @calls))
""", """[false false true true true true true false true false false false false false true true true true false]
[false false true false true false false false false false false false false false false false false true false]
[true true true true true true true true true true true true true true true true false true true]
0
""", "collection predicates without realizing lazy or unbounded inputs")

compare("""
(prn (list? (interleave)) (interleave nil) (take 5 (interleave (range) (repeat :x))))
(let [calls (atom 0) xs (repeatedly #(swap! calls inc))
      ys (interpose false xs)]
  (prn @calls (first ys) @calls (second ys) @calls (nth ys 2) @calls))
(let [xf (interpose nil)]
  (prn (into [] xf [1 2 3]) (into [] xf [4 5])
       (into [] (comp xf (take 2)) [1 2 3])))
""", """true () (0 :x 1 :x 2)
0 1 1 false 2 2 2
[1 nil 2 nil 3] [4 nil 5] [1 nil]
""", "lazy interleaving, separator lookahead and early termination")

compare("""
(def seen (atom []))
(defn pairs [i] (lazy-seq (swap! seen conj i) (cons (quot i 2) (pairs (inc i)))))
(let [xs (distinct (pairs 0))]
  (prn [(realized? xs) @seen (first xs) @seen (vec (take 3 xs)) @seen]))
(prn (vec (distinct [nil false nil false :x 1 1N 1.0])))
(prn (vec (distinct (concat (repeat 10000 nil) [false :end]))))
(let [xf (distinct) items [nil nil false false 1 2 1]]
  (prn (into [] xf items) (into [] xf items)))
(prn (mapv meta (distinct [^{:v 1} [1] ^{:v 2} [1]])))
(reset! seen [])
(prn (into [] (comp (distinct) (take 2)) (pairs 0)) @seen)
""", """[false [] 0 [0] [0 1 2] [0 1 2 3 4]]
[nil false :x 1 1.0]
[nil false :end]
[nil false 1 2] [nil false 1 2]
[{:v 1}]
[0 1] [0 1 2]
""", "distinct keeps first occurrences, defers reads and resets between reductions")

compare("""
(def calls (atom []))
(defn stream [i] (lazy-seq (swap! calls conj i) (cons i (stream (inc i)))))
(let [xs (take-while #(< % 3) (stream 0))]
  (prn [@calls (first xs) @calls (vec xs) @calls]))
(reset! calls [])
(let [xs (take-nth 3 (stream 0))]
  (prn [@calls (first xs) @calls (vec (take 3 xs)) @calls]))
(prn (mapv #(vec (take 4 (take-nth % (range 8)))) [0 -2 2N 1.5]))
(prn (mapv (fn [n] (try (into [] (take-nth n) (range 8)) (catch Throwable e :bad))) [0 -2 2N 1.5 3/2 nil]))
(prn (mapv (fn [n] (try (take-last n (range 5)) (catch Throwable e :bad))) [-2 0 2 3N 1.5 nil 2147483648]))
(prn (take-last 2 [nil false :a]) (butlast [nil false]) (butlast [1]) (not-empty [nil]))
(reset! calls [])
(prn (into [] (comp (take-while #(< % 7)) (take-nth 2) (take 2)) (stream 0)) @calls)
(reset! calls [])
(prn (into [] (take-while #(< % 3)) (stream 0)) @calls)
(let [xf (take-nth 2)]
  (prn (into [] xf (range 5)) (into [] xf (range 5))))
(prn (vec (take-while identity [0 :yes false nil]))
     (into [] (take-while identity) [0 :yes nil false]))
(let [v (with-meta [false] {:tag 1})]
  (prn (identical? v (not-empty v)) (not-empty []) (butlast [nil nil false])))
""", """[[] 0 [0] [0 1 2] [0 1 2 3]]
[[] 0 [0] [0 3 6] [0 1 2 3 4 5 6]]
[[0 0 0 0] [0 0 0 0] [0 2 4 6] [0 2 4 6]]
[:bad [0 2 4 6] [0 2 4 6] [0 3 6] [0 3 6] :bad]
[nil nil (3 4) (2 3 4) (3 4) :bad :bad]
(false :a) (nil) nil [nil]
[0 2] [0 1 2]
[0 1 2] [0 1 2 3]
[0 2 4] [0 2 4]
[0 :yes] [0 :yes]
true nil (nil nil)
""", "take variants, lazy boundaries, transducer reuse and empty tails")

compare("""
(prn (partition 2N (range 5)) (partition 3N 2N [:x] [1 2 3 4]))
(prn (partitionv 2N 1N [:x] [:a :b :c]) (partitionv-all 2N (range 5)))
(prn (partition 2.0 [1 2 3 4]) (partitionv 2M [1 2 3 4]))
(prn (partition-all 1.5M (range 5)) (into [] (partition-all 1.5M) (range 5)))
(prn (into [] (partition-all 2N) (range 5)) (into [] (partitionv-all 2N) (range 5)))
(prn (mapv (fn [n] (try (let [xf (partition-all n)]
                     (try (into [] xf [1 2 3])
                       (catch IllegalArgumentException e :invalid)
                       (catch ArithmeticException e :overflow)))
                     (catch Throwable e :creation))) [nil -1 0 2N 2147483648 999999999999999999999N]))
""", """((0 1) (2 3)) ((1 2 3) (3 4 :x))
([:a :b] [:b :c] [:c :x]) ([0 1] [2 3] [4])
() ()
((0 1) (2 3) (4)) [[0] [1] [2] [3] [4]]
[[0 1] [2 3] [4]] [[0 1] [2 3] [4]]
[:creation :invalid [[1 2 3]] [[1 2] [3]] :overflow :creation]
""", "partition counts, padding and transducer validation timing")

compare("""
(prn (ffirst [[nil false]]) (nfirst [[nil false]]) (fnext [nil false]) (nnext [1 2 3]))
(prn (ffirst (partition-all 2 [:a :b :c])) (nfirst {:a false}))
(prn (mapv (fn [f] (f nil)) [ffirst fnext nfirst nnext]))
(prn (fnext (range)) (take 3 (nnext (range))))
(prn (try (ffirst [42]) (catch Throwable e :error)))
""", """nil (false) false (3)
:a (false)
[nil nil nil nil]
1 (2 3 4)
:error
""", "first and next combinations on nested, empty and infinite inputs")

compare(r"""
(defn source [seen n] (lazy-seq (swap! seen conj n) (cons n (source seen (inc n)))))
(def seen (atom []))
(def xs (source seen 0))
(def tail (nthrest xs 2))
(prn @seen (first tail) @seen (first (nthnext xs 3)) @seen)
(prn (nthrest [1 2] 0) (nthnext [1 2] 0) (nthrest nil 0) (nthrest nil 1) (nthnext nil nil))
(prn (nthrest "abc" 0) (nthnext "abc" 1) (nthrest '(nil false 1) 1.1M))
(prn (nthnext (range 10 0 -2) 3/2) (nthrest (repeat 4 :x) 2N))
(prn (first (nthnext (range 2147483647) 2000000000))
     (first (nthrest (repeat :ok) 2000000000)))
(prn (nthnext '(1 2) 999999999999999999999N)
     (try (nthrest [1 2] 2147483648) (catch ArithmeticException e :overflow)))
(prn (try (nthrest nil nil) (catch Throwable e :error))
     (try (nthnext [] nil) (catch Throwable e :error))
     (try (nthnext '() nil) (catch Throwable e :error)))
(def cold (source seen 10))
(prn (identical? cold (nthrest cold 0)) @seen (first (nthnext cold 0)) @seen)
(prn (try (nthrest (cons 1 (lazy-seq (throw (ex-info "boom" {})))) 1)
          :ok (catch Throwable e :error)))
""", r"""[0 1 2] 2 [0 1 2] 3 [0 1 2 3]
[1 2] (1 2) nil () nil
"abc" (\b \c) (1)
(6 4 2) (:x :x)
2000000000 :ok
nil :overflow
:error :error nil
true [0 1 2 3] 10 [0 1 2 3 10]
:error
""", "nthrest and nthnext identity, lazy boundaries, empty tails and direct jumps")

compare("""
(defn direct? [xs] (try (drop 2147483648 xs) false (catch ArithmeticException e true)))
(prn (mapv direct? [[1] (seq [1]) [] (range 3) (range 3N) (range 1.0 3)
                    (range 3000000000) (repeat 1) (repeat 2 1) '(1) (map inc [1])]))
(prn (mapv #(chunked-seq? (drop 1 %)) [[1 2] (range 3) (range 3N) '(1 2)]))
(prn (drop 1.1M [1 2 3]) (drop 1/3 (range 8 -1 -2)) (drop 2 (repeat 4 false)))
(prn (drop 999999999999999999N '(1 2)) (drop -999999999999999999999N [1 2]))
(prn (let [s (seq [1 2])] (identical? s (drop 0 s)))
     (let [s (repeat 5)] (identical? s (drop 99 s))))
(prn (first (drop 2000000000 (range 2147483647))) (first (drop 1000000000 (repeat 9))))
(prn (try (drop-last nil [1]) :ok (catch Throwable e :error))
     (try (drop nil '(1)) :ok (catch Throwable e :error)))
(def xs (with-meta (repeat 3 :x) {:label 1}))
(prn (meta xs) (meta (drop 0 xs)) (meta (drop 1 xs)) (vec (rest xs)))
(prn (mapv #(try (drop % [1 2]) :ok (catch IllegalArgumentException e :bad) (catch ArithmeticException e :overflow) (catch Throwable e :other)) [##NaN ##Inf 2147483647 2147483648 1.0e30 9223372036854775809N]))
(prn (mapv #(try (first (drop 2147483647 %)) (catch Throwable e :overflow)) [(rest [1 2]) (seq [1 2]) (range 2)]))
""", """[true true true true false false false true true false false]
[true true false false]
(3) (6 4 2 0) (false false)
() (1 2)
true true
2000000000 9
:error :ok
{:label 1} {:label 1} nil [:x :x]
[:ok :bad :ok :overflow :bad :overflow]
[:overflow nil nil]
""", "direct drop on vectors, fixed integer ranges and repeated values")

compare("""
(prn (keep identity [nil false 42]) (keep :x [{:x false} {} {:x 0}]))
(prn (keep-indexed (fn [i x] (when x i)) [nil :a false :b]))
(prn (map-indexed vector [nil false]) (map-indexed (fn [i x] nil) [:a]))
(def seen (atom []))
(def ys (keep-indexed (fn [i x] (swap! seen conj i) (when (>= i 32) [i x]))
                      (rest (vec (range 70)))))
(prn [(count @seen) (first ys) (count @seen) (last ys) (count @seen) (first ys)])
(prn (take 3 (map-indexed vector (filter odd? (range)))))
(prn (first (keep #(when (= % 10000) %) (range))))
(def xf (keep-indexed (fn [i x] (when (odd? i) x))))
(prn (into [] xf [:a false :b]) (sequence xf [:x 7]))
(def pairs (map-indexed vector))
(prn (into [] pairs [nil false]) (transduce pairs conj [:a]))
(prn (into [] (comp (keep identity) pairs (take 2)) [nil false nil :x :y]))
""", """(false 42) (false 0)
(1 3)
([0 nil] [1 false]) (nil)
[0 [32 33] 63 [68 69] 69 [32 33]]
([0 1] [1 3] [2 5])
10000
[false] (7)
[[0 nil] [1 false]] [[0 :a]]
[[0 false] [1 :x]]
""", "keep and indexed transformations preserve false, input positions and chunk boundaries")

compare(r"""
(def xs (vec (range 70)))
(defn audit [coll]
  (let [seen (atom 0)
        ys (map (fn [x] (swap! seen inc) x) coll)]
    [(chunked-seq? coll) (chunked-seq? (seq coll))
     (first ys) @seen (chunked-seq? (seq ys))]))
(prn (mapv audit [xs (rest xs) (range 70) (rest (range 70)) (range) (range 0 5 0)]))
(prn (mapv audit [(filter odd? xs) (concat [1 2] xs) (sequence (map inc) xs)
                  (map + xs xs) '(3 2) "abc" []]))
(def seen (atom []))
(def ys (filter (fn [x] (swap! seen conj x) (> x 35)) xs))
(prn [(count @seen) (first ys) (count @seen) (nth ys 28) (count @seen)])
(prn (mapv (fn [coll]
             (let [n (atom 0) s (mapcat (fn [x] (swap! n inc) [x]) coll)]
               [@n (first s) @n]))
           [xs (range 50) (range) (iterate inc 1)]))
(prn (try (first (map #(if (= % 20) (throw (ex-info "boom" {})) %) xs))
          (catch Throwable e :caught)))
""", r"""[[false true 0 32 true] [true true 1 31 true] [true true 0 32 true] [true true 1 32 true] [false false 0 1 false] [false false 0 1 false]]
[[false true 1 16 true] [false true 1 2 true] [false true 1 32 true] [false false 0 1 false] [false false 3 1 false] [false false \a 1 false] [false false nil 0 false]]
[0 36 64 64 70]
[[32 0 32] [32 0 32] [4 0 4] [4 1 4]]
:caught
""", "chunked map, filter, concat and mapcat callback timing")

compare("""
(prn (drop-last [nil false :a]) (drop-last nil) (drop-last 8 [1 2])
     (drop-last -1 [1 2]) (drop-last 1.1M [1 2 3 4]) (drop-last 3N (range 5)))
(def visits (atom []))
(defn source [n] (lazy-seq (swap! visits conj n) (cons n (source (inc n)))))
(def xs (drop-last 2 (source 10)))
(prn @visits (first xs) @visits (take 3 xs))
(prn (try (vec (drop-last :bad [1])) (catch Throwable e :error)))
(def calls (atom []))
(defn skip [x] (swap! calls conj x) x)
(def ys (drop-while skip [1 2 false 3 nil]))
(prn @calls (first ys) @calls (vec ys) @calls)
(def xf (drop-while skip))
(prn (into [] xf [1 nil 2]) (sequence xf [2 3 false 4]) (into [] xf []) (vec @calls))
(prn (take 2 (drop-while #(< % 5000) (range))) (drop-while odd? [1 3 5]))
""", """(nil false) () () (1 2) (1 2) (0 1)
[] 10 [10 11 12] (10 11 12)
:error
[] false [1 2 false] [false 3 nil] [1 2 false]
[nil 2] (false 4) [] [1 2 false 1 nil 2 3 false]
(5000 5001) ()
""", "drop-last lookahead and drop-while predicate lifetime and reuse")

compare("""
(doseq [n [3N 1.1M 3/2 -1 999999999999999999999N]]
  (let [xs '(0 1 2 3 4 5)]
    (prn (vec (drop n xs)) (into [] (drop n) xs)
         (vec (take n xs)) (into [] (take n) xs))))
(prn (into [] (drop nil) []) (try (vec (drop nil [])) (catch Throwable e :error)))
""", """[3 4 5] [3 4 5] [0 1 2] [0 1 2]
[2 3 4 5] [2 3 4 5] [0 1] [0 1]
[2 3 4 5] [2 3 4 5] [0 1] [0 1]
[0 1 2 3 4 5] [0 1 2 3 4 5] [] []
[] [] [0 1 2 3 4 5] [0 1 2 3 4 5]
[] :error
""", "numeric counts in lazy and transducer take and drop")

compare("""
(def visits (atom []))
(defn branch [x] (swap! visits conj [:branch x]) (vector? x))
(defn children [x] (swap! visits conj [:children x]) x)
(def tree (tree-seq branch children [[1] 2]))
(prn [@visits (first tree) @visits])
(prn [(vec tree) @visits])
(def draws (atom 0))
(defn stream [] (lazy-seq (cons (swap! draws inc) (stream))))
(def many (tree-seq keyword? (fn [_] (stream)) :root))
(prn [@draws (first many) @draws (nth many 5) @draws])
(prn [(flatten [nil false [] [1 2] {:a 3}]) (flatten :leaf)
      (first (flatten (loop [n 2000 x 42] (if (zero? n) x (recur (dec n) [x])))))
      (take 4 (tree-seq number? #(list (inc %)) 0))])
""", """[[] [[1] 2] [[:branch [[1] 2]] [:children [[1] 2]]]]
[[[[1] 2] [1] 1 2] [[:branch [[1] 2]] [:children [[1] 2]] [:branch [1]] [:children [1]] [:branch 1] [:branch 2]]]
[0 :root 4 5 6]
[(nil false 1 2 {:a 3}) () 42 (0 1 2 3)]
""", "tree-seq depth-first effects, bounded child lookahead and deep flatten")

compare("""
(defn observe [n]
  (let [calls (atom 0) xs (lazy-seq (swap! calls inc) [:end])
        result (apply list* (concat (range n) [xs]))]
    [@calls (first result) (last result) @calls]))
(prn (mapv observe (range 6)))
(prn [(list* []) (list? (list* :x nil)) (list? (list* :x []))
      (take 6 (list* 0 1 2 3 (range 4 20)))
      (try (list*) (catch Throwable e :arity))
      (try (list* :x :y :z :w 1) (catch Throwable e :tail))])
""", """[[1 :end :end 1] [0 0 :end 1] [0 0 :end 1] [0 0 :end 1] [1 0 :end 1] [1 0 :end 1]]
[nil true false (0 1 2 3 4 5) :arity :tail]
""", "list* prefix lengths, lazy tail effects, empty input and bad arguments")

compare("""
(let [seen (atom [])
      xs (cycle (lazy-seq (swap! seen conj :first)
                          (cons 1 (lazy-seq (swap! seen conj :second) (list 2)))))]
  (prn [@seen (first xs) @seen (vec (take 5 xs)) @seen]))
(prn [(cycle nil) (list? (cycle [])) (vec (take 4 (cycle [false nil])))
      (vec (take 3 (cycle (range)))) (try (cycle 42) (catch Throwable e :invalid))])
(prn (apply (constantly :ok)
            (concat [1 2 3 4 5 6] (lazy-seq (throw (ex-info "unused" {}))))))
(prn (apply (with-meta (constantly false) {:flag true}) (take 1000 (cycle [1 2]))))
""", """[[:first] 1 [:first] [1 2 1 2 1] [:first :second]]
[() true [false nil false nil] [0 1 2] :invalid]
:ok
false
""", "cycle replays its source and constantly ignores the lazy argument tail")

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

compare("""
(println [(some #{42} [10 42]) (some (fn [x] false) [1]) (some even? (range))
          (not-any? odd? []) (every? even? nil) (not-every? even? [2 1])])
(println [(some :value [{:value nil} {:value false} {:value 0}])
          (every? :value [{:value 1} {:value false}])])
(println (some (fn [x] (println x) (if (= x 1) :stop nil)) (range 3)))
(def groups (group-by :k [{:k nil} {:k false} {:k nil}]))
(println [(get groups nil) (get groups false) (get (group-by even? [1 2 3]) false)])
(println [(partition 2 (range 5)) (partition 3 1 [1 2 3 4])
          (partition 3 3 [:pad] [1 2 3 4]) (partition 3 3 nil [1])])
(println [(partition-all 2 (range 5)) (partition-all 2 3 (range 5))
          (take 2 (partition 2 (range))) (partitionv 2 [1 2]) (partitionv-all 2 [1 2 3])])
""", """[42 nil true true true true]
[0 false]
0
1
:stop
[[{:k nil} {:k nil}] [{:k false}] [1 3]]
[((0 1) (2 3)) ((1 2 3) (2 3 4)) ((1 2 3) (4 :pad)) ((1))]
[((0 1) (2 3) (4)) ((0 1) (3 4)) ((0 1) (2 3)) ([1 2]) ([1 2] [3])]
""", "short-circuit predicates, stable grouping, overlapping and padded partitions")

compare("""
(println (vec (for [x (range 4) :when (odd? x)] (* x x))))
(println (take 3 (for [i (range) :when (odd? i) :let [j (inc i)]] [i j])))
(println (for [[a b] [[10 1] [20 2]] x (range 4) :while (not (= x b))] (+ a x)))
(println (first (for [x (range) :when (= x 10000)] x)))
(println (let [seq + first - rest *] (for [x [nil false 1]] x)))
(println (doseq [x [1 2] y [3 4] :when (odd? y)] (println [x y])))
(println (doseq [] (println :once)))
(println [(doseq [] :value) (doseq [:let [x 42]] x)])
(doseq [:let [start 40] n [1 2] :while (odd? n)] (println (+ start n)))
""", """[1 9]
([1 2] [3 4] [5 6])
(10 20 21)
10000
(nil false 1)
[1 3]
[2 3]
nil
:once
nil
[:value 42]
41
""", "lazy and eager comprehensions, nested bindings and scoped modifiers")

compare("""
(prn (map (fn [args] (try (apply range args) :ok (catch Exception e :error)))
          [[nil] [1 nil] [nil 1] [1 2 nil] [1 "x"] ["a"] [0 5 0]]))
(prn [(take 3 (range)) (take 3 (range 0 5 0)) (range 1 1 0) (range 5 0 -2)])
""", """(:error :error :error :error :error :error :ok)
[(0 1 2) (0 0 0) () (5 3 1)]
""", "eager range validation and absent versus explicit nil bounds")

compare("""
(prn [(take 3 (repeat nil)) (repeat 3.9 :a) (repeat -1 :b) (repeat 2N [42])])
(prn [(try (repeat true :a) (catch Exception e :invalid))
      (try (repeat nil :a) (catch Exception e :invalid))])
(def counter (atom 0))
(def xs (repeatedly #(swap! counter inc)))
(prn [(realized? xs) @counter (first xs) (realized? xs) @counter])
;;gc
(prn [(first xs) (vec (take 3 xs)) @counter (vec (take 2 xs)) @counter])
(prn [(vec (repeatedly 1.5 #(swap! counter inc))) @counter
      (vec (repeatedly 0 #(swap! counter inc))) @counter])
(prn [(instance? clojure.lang.LazySeq xs) (instance? clojure.lang.LazySeq (repeat 1))])
(prn [(try (first (repeatedly 42)) (catch Exception e :invalid))
      (try (first (repeatedly nil +)) (catch Exception e :invalid))])
(prn [(last []) (last nil) (last (repeat 2 :end)) (last "abc")])
(def calls (atom 0))
(def counted (repeatedly #(swap! calls inc)))
(prn [(identical? counted (doall 0 counted)) @calls (dorun 2 counted) @calls])
(prn [(vec (doall (take 3 counted))) @calls (dorun (take 2 counted)) @calls])
""", r"""[(nil nil nil) (:a :a :a) () ([42] [42])]
[:invalid :invalid]
[false 0 1 true 1]
[1 [1 2 3] 3 [1 2] 3]
[[4 5] 5 [] 5]
[true false]
[:invalid :invalid]
[nil nil :end \c]
[true 1 nil 3]
[[1 2 3] 3 nil 3]
""", "repeat, repeatedly, last and bounded realization with effects")

compare("""
(def visits (atom []))
(def result (mapv (fn [x] (swap! visits conj x) x) '(nil 2 3)))
(prn [@visits result (filterv identity [nil false 0 1])])
(prn [(mapv + (range) [10 20]) (mapv + [1] [2] [3]) (mapv + [1] [2] [3] [4] [5])])
(prn [(vector? (mapv inc nil)) (vector? (filterv odd? []))
      (try (mapv inc 4) (catch Exception e :invalid))])
""", """[[nil 2 3] [nil 2 3] [0 1]]
[[10 21] [6] [15]]
[true true :invalid]
""", "eager mapv and filterv, shortest collection and invalid input")
