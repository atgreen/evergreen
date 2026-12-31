# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Compare persistent ordered maps, sets and retained versions with Clojure."""
from random import Random

from clojure_reference import compare

compare("""
(prn [(compare "🌲" "雪") (compare "🌲" "🌱") (compare "x🌲" "x") (compare "🌲" "Ｚ")])
(def am (array-map :z 1 :b 2 :z 3 :a 4))
(prn [(keys am) (vals am) (seq (dissoc am :b)) (keys (assoc am :c 5)) (sorted? am)])
(def sm (with-meta (sorted-map 3 :c 1 :a 2 :b) {:source :test}))
(def bigger (assoc sm 4 :d))
(def smaller (dissoc bigger 2))
;;gc
(prn [sm bigger smaller (sorted? smaller) (meta smaller) (sorted? (empty sm))])
(prn [(keys (sorted-map nil :a 2 :b 1 :c)) (keys (sorted-map :x/a 1 :y/a 2 :z 3))])
(def desc (sorted-map-by > 3 :a 1 :b 2 :c))
(prn [(keys desc) (vals desc) (keys (into (empty desc) [[1 :a] [2 :b]]))])
(def by-length (sorted-map-by (fn [a b] (compare (count a) (count b))) "ab" 1 "zz" 2 "x" 3))
(prn [(seq by-length) (find by-length "xy") (get by-length "k") (dissoc by-length "xx")])
(prn [(sorted-set 3 1 2 1) (sorted-set-by > 3 2 1 1) (sorted? (sorted-set)) (sorted? #{})])
(def ss (sorted-set-by > 3 2 1))
(prn [(conj ss 4) (disj ss 2) ss (ss 2) (get ss 5 :missing) (= ss #{1 2 3})])
(prn [(compare nil 0) (compare 3 2) (compare [5] [1 2]) (compare 1 1.0)
      (compare false true) (compare :a :b) (compare "az" "ab")])
(prn [(try (sorted-map :a 1 0 2) (catch Exception e :bad))
      (try (sorted-map :a) (catch Exception e :bad))
      (try (array-map 1) (catch Exception e :bad))])
(prn [(rseq sm) (rseq ss) (rseq [nil true false]) (rseq []) (sort > [1 3 2])])
(require '[clojure.set :as sets])
(def a (with-meta [:x] {:id :a}))
(def b (with-meta [:x] {:id :b}))
(def c (with-meta [:x] {:id :c}))
(defn kept [xs] (:id (meta (get xs [:x]))))
(prn [(kept (conj #{a} b)) (kept (sets/union #{a} #{b})) (kept (sets/union #{a} #{b :pad}))
      (kept (sets/union #{a} #{b} #{c})) (kept (sets/union #{a} #{b} #{:x :y}))])
(defn seen [s] (:id (meta (first (filter vector? s)))))
(prn [(seen (sets/union #{a} #{b} #{c})) (seen (sets/union #{a} #{b} #{:x :y}))
      (seen (into #{a} [b])) (kept (into #{a} [b])) (kept (sets/union #{a} #{b} #{b}))])
""", """[16722 1 2 -9982]
[(:z :b :a) (3 2 4) ([:z 3] [:a 4]) (:z :b :a :c) false]
[{1 :a, 2 :b, 3 :c} {1 :a, 2 :b, 3 :c, 4 :d} {1 :a, 3 :c, 4 :d} true {:source :test} true]
[(nil 1 2) (:z :x/a :y/a)]
[(3 2 1) (:a :c :b) (2 1)]
[(["x" 3] ["ab" 2]) ["ab" 2] 3 {"x" 3}]
[#{1 2 3} #{3 2 1} true false]
[#{4 3 2 1} #{3 1} #{3 2 1} 2 :missing true]
[-1 1 -1 0 -1 -1 24]
[:bad :bad :bad]
[([3 :c] [2 :b] [1 :a]) (1 2 3) (false true nil) nil (3 2 1)]
[:a :a :b :b :b]
[:c :a :a :b :b]
""", "array maps, comparator equality, reverse traversal and set identity")

# Use a reproducible independent model for inserts, replacement and
# deletion. Keep both ascending and descending runs to force rotations.
rng = Random(404)
changes = [(k, k) for k in range(80)] + [(k, None) for k in reversed(range(0, 80, 2))]
changes += [(rng.randrange(100), rng.choice([None, rng.randrange(500)])) for _ in range(300)]
changes += [(k, None) for k in range(99, -1, -1)]
entries = {}
rows = []
inputs = []
for i, (k, v) in enumerate(changes):
    inputs.append(f"[{k} {v if v is not None else 'nil'}]")
    if v is None:
        entries.pop(k, None)
    else:
        entries[k] = v
    if i % 17 == 0 or i == len(changes) - 1:
        rows.append("[" + " ".join(f"[{key} {entries[key]}]" for key in sorted(entries)) + "]")
compare("(def changes [" + " ".join(inputs) + """])
(def history
  (loop [s (seq changes) i 0 m (sorted-map) versions []]
    (let [[k v] (first s)
          m (if (nil? v) (dissoc m k) (assoc m k v))
          more (next s)
          keep (or (zero? i) (nil? more))
          versions (if keep (conj versions m) versions)]
      (if more (recur more (if (= i 16) 0 (inc i)) m versions) versions))))
;;gc
(doseq [m history] (prn (vec m)))
""", "\n".join(rows) + "\n", "seeded ordered map updates, deletion, old versions and GC")

compare("""
(def m (sorted-map 2 :b 1 :a))
(def entries (seq m))
(prn [(mapv list? [entries (next entries) (seq #{1}) (seq (sorted-set 1))
                   (keys m) (vals m) (rseq [1 2]) (rseq m) (sort [2 1]) (sort [])])
      (keys entries) (vals (rseq m))])
(prn [(keys []) (vals "") (keys #{}) (keys (list (first m)))
      (try (let [xs (keys [[:a 1]])] (try (first xs) (catch Throwable e :late)))
           (catch Throwable e :early))])
""", """[[false false false false false false false false false true] (1 2) (:b :a)]
[nil nil nil (1) :late]
""", "traversal sequences, entry projection and deferred errors")
