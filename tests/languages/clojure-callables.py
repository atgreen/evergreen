# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Lookup-capable values can occupy a function position in Clojure."""
from clojure_reference import compare

compare("""
(prn [(mapv (complement :hidden) [{} {:hidden false} {:hidden 0}])
      ((complement =) 1 1 1 2) ((complement (constantly nil)))])
(prn [(partial :x) ((partial vector 1 2 3 4) 5 6) ((partial :x {}) :missing)])
(let [calls (atom [])
      record (fn [x] (fn [& args] (swap! calls conj x) (vec args)))
      both (juxt (record :a) (record :b) :k identity)]
  (prn [@calls (both {:k 42}) @calls]))
(prn [((juxt + *)) ((juxt + vector) 1 2 3 4 5)])
(defn current [x] (inc x))
(def saved (juxt #'current (partial #'current 1)))
(defn current [& xs] (apply + xs))
(prn (saved 10))
(let [fs [(juxt nil) (partial 1 :x) (complement nil)]]
  (prn (mapv (fn [f] (try (f) (catch Throwable e :error))) fs)))
""", """[[true true false] true true]
[:x [1 2 3 4 5 6] :missing]
[[] [[{:k 42}] [{:k 42}] 42 {:k 42}] [:a :b]]
[[0 1] [15 [1 2 3 4 5]]]
[10 11]
[:error :error :error]
""", "complement, partial and juxt preserve argument order, effects and late Var resolution")

compare("""
(println (map ifn? [nil false 1 :x 'x {} [] #{} '() #'inc inc]))
(println [('x {'x 42}) ('x nil 42) (:key nil :none) (#{} :key)])
(println [(:n {:n 42}) ({:n false} :n :missing) (#{1 2} 2) ([42] 0)])
(println (let [key :n table {:n 42}] [(key table) (table key) (apply key [table])]))
(println [(map :age [{:age 42} {}]) (filter #{2 3} [1 2 3 4]) (map [20 22] [1 0])])
(println (reduce :k [{:k 42} 0]))
(defn use-it [f] (f :n))
(def table {:n 20})
(defn fetch [] (table :n))
(println [(fetch) (use-it #'table)])
(def table {:n 42})
;;gc
(println [(fetch) (use-it #'table) (#'inc 41)])
(println (let [+ :k] (+ {:k 42} 7)))
(println (let [a (atom {:n 42}) r (ref {:n 42})] [(swap! a :n) (dosync (alter r :n))]))
(println [(try (#{1 2} 0 :missing) (catch Exception e :error))
          (try ([1] 2 99) (catch Exception e :error))
          (try (let [x nil] (x 42)) (catch Exception e :error))])
""", """(false false false true true true true true false true true)
[42 42 :none nil]
[42 false 2 42]
[42 42 42]
[(42 nil) (2 3) (22 20)]
42
[20 20]
[42 42 42]
42
[42 42]
[:error :error :error]
""", "callable symbols, keywords, collections, Vars, shadowing and errors")

compare(r"""
(prn (map boolean [nil false true 0 "" [] {}]))
(prn (map boolean? [nil false true 0 :true]))
(prn (map true? [true false nil :true 1]))
(prn (map false? [false true nil :false 0]))
(prn (map char? [\x "x" 120 nil]))
(prn [(any? nil) (any? (range)) ((constantly false)) ((constantly :ok) 1 2 3)])
(prn [(= 1) (= 1 1 1) (= 1 1 2) (not= 1) (not= 1 1) (not= 1 2 1)])
(prn [(apply = [nil nil nil]) (apply not= [false false nil])])
""", """(false false true true true true true)
(false true true false false)
(true false false false false)
(true false false false false)
(true false false false)
[true true false :ok]
[true true false false false true]
[true true]
""", "truth predicates, constant functions and variadic equality")
