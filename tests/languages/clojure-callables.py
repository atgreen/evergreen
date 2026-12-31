# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Lookup-capable values can occupy a function position in Clojure."""
from clojure_reference import compare

compare("""
(prn (update-in {} [:counts :pear] (fnil inc 0)))
(prn [((fnil :name {:name :missing}) nil)
      ((fnil vector 1) false nil)
      ((fnil vector 1 2) nil nil nil)
      ((fnil vector 1 2 3) nil false)
      (apply (fnil vector 1 2 3) [nil false nil nil 5])])
(prn [(try ((fnil vector 1)) (catch Throwable e :arity))
      (try ((fnil vector 1 2) nil) (catch Throwable e :arity))
      (try ((fnil vector 1 2 3) nil) (catch Throwable e :arity))
      (try (fnil vector) (catch Throwable e :arity))
      (try (fnil vector 1 2 3 4) (catch Throwable e :arity))])
(prn (apply (fnil (fn [& args] (take 5 args)) 1 2 3) (repeat nil)))
""", """{:counts {:pear 1}}
[:missing [false nil] [1 2 nil] [1 false] [1 false 3 nil 5]]
[:arity :arity :arity :arity :arity]
(1 2 3 nil nil)
""", "fnil defaults, missing keys, arities and lazy argument tails")

compare("""
(defn visits [combine n result]
  (let [log (atom [])
        f (apply combine
                 (map (fn [k] (fn [x] (swap! log conj (+ (* 10 k) x)) result)) (range n)))]
    [(f 1 2 3 4 5) @log]))
(prn (visits every-pred 2 :yes))
(prn (visits some-fn 3 false))
(prn (visits every-pred 4 0))
(prn (visits some-fn 4 nil))
(prn [((some-fn nil)) ((every-pred nil))
      ((some-fn :k) {:k false}) ((some-fn :k) {} {} {} {:k false})
      ((some-fn :k :j) {:j 1} {:k 2})
      ((some-fn #{0} nil) 0) ((every-pred :name nil) {})])
(defn guarded [] (concat [1 2 3 4 5 6] (lazy-seq (throw (ex-info "unused" {})))))
(prn [(apply (some-fn #{4}) (guarded)) (apply (every-pred #(< % 4)) (guarded))
      (try (apply some-fn []) (catch Throwable e :arity))
      (try (apply every-pred []) (catch Throwable e :arity))])
""", """[true [1 2 3 11 12 13 4 14 5 15]]
[nil [1 2 3 11 12 13 21 22 23 4 14 24 5 15 25]]
[true [1 2 3 11 12 13 21 22 23 31 32 33 4 5 14 15 24 25 34 35]]
[nil [1 2 3 11 12 13 21 22 23 31 32 33 4 5 14 15 24 25 34 35]]
[nil true false nil 2 0 false]
[4 false :arity :arity]
""", "some-fn and every-pred order, short-circuiting, falsey results and lazy apply")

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
