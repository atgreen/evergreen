# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Compare persistent record identity and protocol methods with Clojure."""
from clojure_reference import compare

compare("""
(ns demo)
(defrecord Point [x y])
(defrecord Other [x y])
(def p (->Point 20 22))
(def q (map->Point {:x 20 :y 22 :color :red}))
(def more (assoc p :z 7))
;;gc
(println p)
(println [(:x p) (get p :y) (count q) (:color q) (:z p) (:z more)])
(println [(record? p) (map? p) (ifn? p) (instance? Point p) (instance? Other p) (= (type p) Point)])
(println [(= (Point. 20 22) p) (= p (->Other 20 22)) (= p {:x 20 :y 22}) (= {:x 20 :y 22} p)])
(println [(get {p :ok} (map->Point {:y 22 :x 20})) (= p (dissoc more :z))])
(println [(record? (dissoc q :x)) (= (dissoc q :x) {:color :red :y 22})])
(println [(record? (assoc p :x 0)) (record? (conj p [:x 0])) (:y (map->Point {:x 99}))])
(println [(contains? (map->Point {}) :x) (get (meta (assoc (with-meta p {:hot 42}) :x 1)) :hot)])
(println (let [{:keys [x y]} p] (+ x y)))
(println [(type p) (class p) (seq q)])
(println [(meta (map->Point (with-meta {:x 1} {:a 2})))
          (meta (dissoc (with-meta p {:a 2}) :x))])
(def collision (assoc (assoc q "Aa" 1) "BB" 2))
(def smaller (dissoc collision "Aa" :color))
(println [(get smaller "Aa") (get smaller "BB") (get collision "Aa") (count smaller)])
(println [(class nil) (type nil) (instance? Object nil) (instance? Long 42) (instance? Number 42)])
(println [(= String (class "input")) (type (with-meta [] {:type :tag})) (= Boolean (class false))])
""", """#demo.Point{:x 20, :y 22}
[20 22 3 :red nil 7]
[true true false true false true]
[true false false false]
[:ok true]
[false true]
[true true nil]
[true 42]
42
[demo.Point demo.Point ([:x 20] [:y 22] [:color :red])]
[nil {:a 2}]
[nil 2 1 3]
[nil nil false true true]
[true :tag true]
""", "record factories, fields, type identity, metadata, collisions and persistent updates")
