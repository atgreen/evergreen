# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Compare native array identity, nested reads and writes with JVM Clojure."""
from clojure_reference import compare

compare("""
(def token (Object.))
(def a (object-array [nil false token]))
(def b (object-array a))
(def observed (seq a))
(def before (vec a))
(def outer (object-array [a b]))
(def shallow (aclone outer))
;;gc
(prn [(identical? a (to-array a)) (identical? a b) (= a b) (identical? token (aget b 2))
      (identical? token (Object.)) (identical? a (aget shallow 0)) (= outer shallow)])
(prn [(aset outer 0 0 :x) (aget shallow 0 0) (first observed) (first before) (aget b 0)])
(prn [(count a) (alength a) (nth a 0) (get a 1 :absent) (contains? a 2)
      (contains? a 3) (coll? a) (vector? a) (seq? a)])
(prn [(vec (object-array 2)) (vec (to-array "ab")) (vec (object-array nil))])
(defn share [n]
  (let [arr (object-array n) v (vec arr) more (conj v :extra) saved (into [] arr)]
    (aset arr 0 :changed)
    [(first v) (first more) (peek more) (first saved) (alength arr)]))
(prn (mapv share [1 31 32 33]))
(prn [(get a 4294967296) (get a ##NaN) (get a ##Inf :none) (conj (vec (object-array 0)) 1)])
(prn [(try (aget a -1) (catch Throwable e :bounds))
      (try (aset a 3 :x) (catch Throwable e :bounds))
      (try (aget outer 0 1 0) (catch Throwable e :bad))
      (try (alength []) (catch Throwable e :bad))
      (try (object-array -1) (catch Throwable e :bad))])
""", r"""[true false false true false true false]
[:x :x :x :x nil]
[3 3 :x false true false false false false]
[[nil nil] [\a \b] []]
[[:changed nil :extra nil 1] [:changed nil :extra nil 31] [:changed :changed :extra nil 32] [nil nil :extra nil 33]]
[:x :x :none [1]]
[:bounds :bounds :bad :bad :bad]
""", "array copies, mutation, nested indexing, snapshots and GC")
