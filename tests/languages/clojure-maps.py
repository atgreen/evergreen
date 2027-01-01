# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Compare retained maps, collision buckets, vector keys and sets."""
import os
import subprocess

from clojure_reference import binary, compare

compare("""
(let [calls (atom 0) m (with-meta (sorted-map :a 1 :b 2) {:tag 7})
      r (update-keys m #(do (swap! calls inc) (name %)))
      v (update-vals m inc)]
  (prn @calls (meta r) (meta v) (sorted? r) (sorted? v)
       (r "a") (:b v) (:b m)))
(prn (update-keys nil inc) (update-vals nil inc))
(prn (update-vals [10 20] inc) (= {0 2 1 3} (update-vals (subvec [0 1 2] 1) inc)))
(prn (update-keys {nil false} (constantly :k)))
(prn (try (update-keys {:a 1} (fn [_] (throw (ex-info "stop" {}))))
          (catch Throwable e :caught)))
""", """2 {:tag 7} {:tag 7} false false 1 3 2
{} {}
[11 21] true
{:k false}
:caught
""", "key and value transforms, metadata, nil and collection shape")

compare("""
(def v 1)
(def a (atom 1))
(def direct {#'v :var a :atom})
(def nested #{[:v #'v] {:ref #'v}})
(def v 2)
(reset! a 2)
;;gc
(prn [(get direct #'v) (get direct a) (contains? nested [:v #'v])
      (contains? nested {:ref #'v}) (get direct (atom 2))
      (count (assoc direct #'v :updated))])
""", "[:var :atom true true nil 2]\n", "stable reference keys across writes, redefinition and garbage collection")

compare("""
(defn pairs [acc k v] (conj acc [k v]))
(prn [(reduce-kv pairs [] [false nil :ok])
      (reduce-kv pairs [] (sorted-map 2 :b 1 :a 3 :c))
      (reduce-kv pairs [] (seq (array-map :x 1 :y 2)))])
(prn [(reduce-kv nil :init nil) (reduce-kv nil :empty #{})
      (try (reduce-kv pairs [] (list [:a 1])) (catch Throwable e :pair))
      (try (reduce-kv pairs [] (find {:x 42} :x)) (catch Throwable e :entry))])
(def guarded (cons (find {:x 42} :x) (lazy-seq (throw (ex-info "too far" {})))))
(prn (reduce-kv (fn [_ k v] (reduced [k v])) nil guarded))
""", """[[[0 false] [1 nil] [2 :ok]] [[1 :a] [2 :b] [3 :c]] [[:x 1] [:y 2]]]
[:init :empty :pair :entry]
[:x 42]
""", "reduce-kv vector indices, sorted keys, entry sequences and early termination")

compare("""
(prn [(zipmap [:a :a] (range)) (zipmap (range) [false])
      (= {nil 1 :x nil} (zipmap [nil :x :ignored] [1 nil]))])
(prn [(merge) (merge nil nil) (merge nil [:k 42]) (merge {:a {:x 1}} {:a {:y 2}})
      (try (merge {} [:x 1 2]) (catch Throwable e :bad-entry))])
(let [calls (atom [])
      f (fn [x y] (swap! calls conj [x y]) y)
      m (merge-with f {:k nil} {:k false} {:k 2} {:k nil} {:new 3})]
  (prn [@calls (contains? m :k) (:k m) (:new m)]))
(let [a (with-meta (sorted-map 2 4) {:tag :first})
      b (merge-with + a {1 3 2 5})]
  (prn [(sorted? b) (meta b) (vec b) (vec a)]))
(prn [(merge-with +) (merge-with + nil nil) (merge-with nil nil {:k 42})
      (try (merge-with + {} [[:a 1]]) (catch Throwable e :bad-entry))])
""", """[{:a 1} {0 false} true]
[nil nil {:k 42} {:a {:y 2}} :bad-entry]
[[[nil false] [false 2] [2 nil]] true nil 3]
[true {:tag :first} [[1 3] [2 9]] [[2 4]]]
[nil nil {:k 42} :bad-entry]
""", "zipmap bounds and duplicate keys, merge precedence and merge-with effects and metadata")

compare("""
(defn membership [x]
  (mapv (fn [k] (try (contains? x k) (catch Throwable _ :invalid)))
        [nil 0 1.2 4294967296 0N -1 :key]))
(prn (mapv membership [nil [1 2] (int-array [1 2]) "ab" (list 0 1) (transient [1 2])]))
(prn [(get "ab" :key :missing) (get (int-array 1) nil :missing)
      (get '(1 2) 0 :missing) (contains? [nil] 0) (contains? #{false} false)])
""", """[[false false false false false false false] [false true false true true false false] [:invalid true true true true false :invalid] [:invalid true true true true false :invalid] [:invalid :invalid :invalid :invalid :invalid :invalid :invalid] [false true false true true false false]]
[:missing :missing :missing true true]
""", "contains? distinguishes absent keys, invalid indices and unsupported collections")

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

compare("""
(def original ^:root {:rows [^:row {:n 40 :value nil} {:n false}]})
(def changed (update-in original '(:rows 0 :n) + 1 1))
(def extended (assoc-in changed [:rows 2 :n] 43))
;;gc
(println [(get-in original [:rows 0 :n]) (get-in changed [:rows 0 :n])
          (get-in extended [:rows 2 :n]) (count (:rows original))])
(println [(get-in original [:rows 0 :value] :missing)
          (get-in original [:rows 1 :n] :missing)
          (get-in original [:rows 0 :value :x] :missing)
          (get-in original [:rows 2 :n])])
(println [(:root (meta extended)) (:row (meta (get-in extended [:rows 0])))])
(println [(get-in 42 []) (get-in nil nil :missing) (assoc-in {} [] 42)
          (update-in {} [] vector)])
(println [(assoc-in nil [:new :k] false) (update-in {} [:new :k] vector 1 2 3 4)
          (update [1] 0 inc) (update nil :x (fn [old] (if (nil? old) 42 0)))])
(println (-> {:user {:name :ada}} (update :user :name) (update :user {:ada :ok})))
(println (get-in {:text "abc"} [:text 1]))
(println (get-in {} (cons :absent (lazy-seq (println :skipped) [:x])) :missing))
(println (update-in {:a [1]} [:a 0] (fn [x] (println :once) (inc x))))
""", """[40 42 43 2]
[nil false :missing nil]
[true true]
[42 nil {nil 42} {nil [nil]}]
[{:new {:k false}} {:new {:k [nil 1 2 3 4]}} [2] {:x 42}]
{:user :ok}
b
:missing
:once
{:a [2]}
""", "nested lookup, path creation, persistent updates and callable values")

compare("""
(def item (first {:a nil}))
(prn [(map-entry? item) (vector? item) (key item) (val item) (map-entry? [:a nil])])
(prn [(find {:a nil} :a) (find {} :a) (find nil :a) (find [:a :b] 1) (find [:a] 7)])
(prn [(find [:a] 0N) (find [:a] 0.0) (find {1 :hi} 1N) (find {1N :hi} 1)])
(prn [(map-entry? (assoc item 0 :b)) (map-entry? (conj item 7)) (= [:a nil] item)
      (get {item :ok} [:a nil]) (item 0)])
(prn [(try (key [1 2]) (catch Exception e :invalid))
      (try (val nil) (catch Exception e :invalid))
      (try (find #{:a} :a) (catch Exception e :invalid))
      (try (find "ab" 0) (catch Exception e :invalid))])
(prn [(map-entry? (vec item)) (try (with-meta item {}) (catch Exception e :throws))
      (map-entry? (find [1] 0)) (find (assoc {1 :a} 1N :b) 1N)])
""", """[true true :a nil false]
[[:a nil] nil nil [1 :b] nil]
[[0N :a] nil [1 :hi] [1N :hi]]
[false false true :ok :a]
[:invalid :invalid :invalid :invalid]
[false :throws true [1 :b]]
""", "map entry identity, vector operations, find and invalid key and val inputs")

compare("""
(prn [(assoc nil :x 1 :x 2) (assoc [] 0 :a 1 :b 0 :c)
      (assoc (sorted-map) 3 1 2 2 1 3)])
(prn [(conj {:x 1} {:x 2} nil) (conj {} (seq {:a 1})) (conj {} [:x 3])
      (try (conj {} '([:x 1])) (catch Exception e :bad))
      (try (conj {} []) (catch Exception e :bad))
      (try (assoc {} :x 1 :y) (catch Exception e :bad))])
""", """[{:x 2} [:c :b] {1 3, 2 2, 3 1}]
[{:x 2} {:a 1} {:x 3} :bad :bad :bad]
""", "variadic assoc and map conj with entries and invalid pairs")
