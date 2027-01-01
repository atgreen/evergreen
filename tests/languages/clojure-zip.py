# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Compare tree navigation and reconstruction with Clojure."""
from clojure_reference import compare

compare("""
(require '[clojure.zip :as z])
(def t (z/vector-zip [1 [:a nil []] false [2 [3]]]))
(loop [x t seen []]
 (if (z/end? x)
   (prn seen (= (z/root x) (z/node t)) (identical? x (z/next x)) (z/prev x) (meta x))
   (recur (z/next x) (conj seen (z/node x)))))
(let [x (-> t z/down z/right z/down z/right)]
 (prn (z/path x) (z/lefts x) (z/rights x) (z/branch? x))
 (prn (mapv #(some-> x % z/node) [z/up z/left z/right z/leftmost z/rightmost z/prev z/next]))
 (prn (identical? (z/root x) (z/node t)) (z/node (-> x z/up z/right z/prev))))
(prn (sort (keys (meta t))) (z/path t) (z/end? t))
(prn (try (z/children (z/down t)) (catch Throwable t (ex-message t))))
(prn (mapv (fn [x] [(z/branch? x) (when (z/branch? x) (z/children x)) (some? (z/down x))])
           [(z/seq-zip '()) (z/seq-zip '(1 2)) (z/seq-zip [1]) (z/vector-zip []) (z/xml-zip "txt")
            (z/xml-zip {:tag :root :content ["text"]})]))
(let [x (z/zipper #(when (vector? %) :branch) seq (fn [node xs] [node (vec xs)]) [1 2])]
 (prn (z/branch? x) (z/make-node x :here [3 4]) (z/children x)))
(prn (= {:tag :x :content []} (z/root (z/xml-zip {:tag :x :content []}))))
""", """[[1 [:a nil []] false [2 [3]]] 1 [:a nil []] :a nil [] false [2 [3]] 2 [3] 3] true true nil nil
[[1 [:a nil []] false [2 [3]]] [:a nil []]] (:a) ([]) false
[[:a nil []] :a [] :a [] :a []]
true []
(:zip/branch? :zip/children :zip/make-node) nil false
"called children on a leaf node"
[[true () true] [true (1 2) true] [false nil false] [true nil false] [false nil false] [true ("text") true]]
:branch [:here [3 4]] (1 2)
true
""", "zipper paths, siblings, traversal, end markers, custom callbacks and empty branches")
