# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Compare native array identity, nested reads and writes with JVM Clojure."""
from clojure_reference import compare

compare("""
(doseq [v [##NaN ##Inf ##-Inf 1e40 1.00000005960464477539062500001M 1.000000059604644775390625M]]
  (prn (vec (float-array [v])) (vec (float-array 1 v))))
(doseq [v (float-array [##Inf ##-Inf ##NaN])]
  (prn (float v) (double v) (+ 1 v) (vec (double-array [v]))))
(let [xs (float-array 1)] (aset xs 0 ##Inf) (prn (vec xs)))
(prn (mapv infinite? (float-array [3.4028235677973362e38 3.4028235677973366e38 -3.4028235677973366e38])))
""", """[##NaN] [##NaN]
[##Inf] [##Inf]
[##-Inf] [##-Inf]
[##Inf] [##Inf]
[1.0000001] [1.0000001]
[1.0] [1.0]
##Inf ##Inf ##Inf [##Inf]
##-Inf ##-Inf ##-Inf [##-Inf]
##NaN ##NaN ##NaN [##NaN]
[##Inf]
[false true true]
""", "float array rounding, overflow, special values, widening and direct writes")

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

compare(r"""
(prn [(vec (byte-array [128 -1 -129])) (vec (short-array [32768 -32769]))
      (vec (int-array [4294967297 -2.9])) (vec (long-array [4294967297N 1.2]))])
(prn [(vec (boolean-array 3 [true false])) (vec (char-array "ab"))
      (vec (float-array 2 1.5)) (vec (double-array 3 [1 2.5]))
      (vec (int-array 3 (range))) (vec (byte-array 2 (byte -1)))])
(def data (object-array [(byte-array 2) (long-array [1 2])]))
(def snapshot (vec (aget data 1)))
(prn [(aset data 0 0 (byte 5)) (aset data 1 1 7) (aget data 0 0) snapshot])
(def dup (aclone (aget data 0)))
(aset dup 0 (byte 9))
;;gc
(prn [(vec dup) (vec (aget data 0)) (vec (aget data 1)) (identical? dup (bytes dup))
      (bytes nil) (instance? Byte (aget dup 0)) (instance? Short (aget (short-array 1) 0))])
(prn [(try (bytes [1]) (catch Throwable e :bad))
      (try (aset (byte-array 1) 0 1) (catch Throwable e :bad))
      (try (char-array [1]) (catch Throwable e :bad))
      (try (long-array -1) (catch Throwable e :bad))
      (try (boolean-array [0]) (catch Throwable e :bad))])
""", r"""[[-128 -1 127] [-32768 32767] [1 -2] [4294967297 1]]
[[true false false] [\a \b] [1.5 1.5] [1.0 2.5 0.0] [0 1 2] [-1 -1]]
[5 7 5 [1 2]]
[[9 0] [5 0] [1 7] true nil true true]
[:bad :bad :bad :bad :bad]
""", "primitive array initialization, narrowing, nested writes, copying and casts")

compare("""
(let [a (float-array 4) x 2.0]
  (aset a 0 1.0)
  (aset a 1 x)
  (aset a 2 (double 3))
  (aset a 3 (+ 3.0 1))
  (prn [(vec a)
        (try (apply aset [a 0 2.0]) (catch Throwable e :boxed))
        (try (aset a 0 (identity 2.0)) (catch Throwable e :boxed))
        (let [aset (fn [arr i v] (double? v))] (aset a 0 2.0))]))
""", "[[1.0 2.0 3.0 4.0] :boxed :boxed true]\n", "direct and boxed float array writes")

compare(r"""
(def grid (make-array String 2 2))
(aset grid 0 1 "x")
(def row (aget grid 0))
(def view (vec row))
(aset row 0 "y")
;;gc
(prn [view (vec (aget grid 1)) (identical? (to-array row) row)
      (instance? (class row) (aclone row)) (instance? (class (object-array 0)) row)
      (= (class grid) (class (into-array [row])))])
(prn [(vec (into-array [nil "a" 3])) (vec (make-array Integer/TYPE 2))
      (vec (into-array Byte/TYPE [1 2.5])) (vec (into-array Character/TYPE [65 \b]))
      (vec (into-array Boolean/TYPE [false true])) (vec (into-array Double/TYPE [1 2]))])
(prn [(try (aset grid 0 (object-array 2)) (catch Throwable e :row))
      (try (aset (aclone row) 0 42) (catch Throwable e :element))
      (try (into-array ["a" 1]) (catch Throwable e :mixed))
      (try (into-array Byte/TYPE [128]) (catch Throwable e :overflow))
      (try (make-array Object 0 -1) (catch Throwable e :size))
      (try (into-array Long/TYPE [nil]) (catch Throwable e :nil))])
""", r"""[["y" "x"] [nil nil] true true true true]
[[nil "a" 3] [0 0] [1 2] [\A \b] [false true] [1.0 2.0]]
[:row :element :mixed :overflow :size :nil]
""", "typed arrays, independent rows, casts and checked writes")
