# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Tree traversal order, replacement, key conversion and type preservation."""
from clojure_reference import compare

compare("""
(def kinds (juxt ident? simple-ident? qualified-ident?
                 simple-keyword? qualified-keyword? simple-symbol? qualified-symbol?))
(doseq [x [nil :/ '/ ::key (with-meta 'a/b {:tag 'sym})]]
  (prn (kinds x)))
(prn (mapv qualified-ident? [(symbol "a/b/c") (keyword "a/b/c") "a/b" false {}]))
(prn (mapv simple-ident? [(symbol nil "x") (keyword nil "x") (symbol "ns" "x")]))
""", """[false false false false false false false]
[true true false true false false false]
[true true false false false true false]
[true false true false true false false]
[true false true false false false true]
[true true false false false]
[true true false]
""", "simple and qualified identifiers, standalone slash and metadata")

compare("""
(require '[clojure.walk :as w])
(prn (w/keywordize-keys {"a" [{"b" 1}]}))
(prn (w/stringify-keys {:a/b [{:c 1}]}))
(prn (w/walk inc reverse [1 2]))
(prn (w/prewalk-replace {:a [:b] :b :c} [:a]))
(prn (w/postwalk-replace {:a [:b] :b :c} [:a]))
(prn (w/postwalk-replace {:a nil :b false} [:a :b :c]))
(prn (w/postwalk (fn [x] (if (number? x) (inc x) x)) '([1] {:x 2} #{3})))
(prn (w/macroexpand-all '(do (when true (inc 41)))))
(prn (w/postwalk-demo [1 2]))
(prn (w/prewalk-demo '(1 [2])))
(defrecord Point [x])
(def r (w/postwalk (fn [v] (if (number? v) (inc v) v)) (->Point 1)))
(prn [(record? r) (:x r) (:hot (meta (w/prewalk identity ^:hot [1 2])))])
(prn [(w/stringify-keys r) (meta (w/keywordize-keys ^:hot {"x" 1}))])
(prn [(name :x/key) (namespace 'x/key) (name "/") (namespace :key)
      (= :a (keyword 'a)) (= :a/b (keyword "a" "b")) (= 'a/b (symbol :a/b))])
(prn [(coll? ()) (coll? "a") (string? "") (vector? []) (empty [1]) (empty #{:a}) (empty nil)])
""", """{:a [{:b 1}]}
{"b" [{"c" 1}]}
(3 2)
[[:c]]
[[:b]]
[nil false :c]
([2] {:x 3} #{4})
(do (if true (do (inc 41))))
Walked: 1
Walked: 2
Walked: [1 2]
[1 2]
Walked: (1 [2])
Walked: 1
Walked: [2]
Walked: 2
(1 [2])
[true 2 true]
[{"x" 2} nil]
["key" "x" "/" nil true true true]
[true false true true [] #{} nil]
""", "clojure.walk traversal, names and persistent collection types")
