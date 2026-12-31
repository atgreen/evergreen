# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Sets and joins, including keys whose values are nil or false."""
from clojure_reference import compare

compare("""
(ns orchard (:require [clojure.set :as s]))
(def a ^:kept #{nil false "Aa" "BB" 1})
(def b #{nil "BB" 2})
(def c (disj a nil "Aa"))
;;gc
(println [(set? c) (set? {}) (= c #{false "BB" 1}) (:kept (meta c))
          (contains? a nil) (contains? a "Aa") (disj nil 42)])
(println [(s/union) (= a (s/union a)) (= (s/union a b) (conj a 2))
          (= (s/union #{} a b #{3}) (conj a 2 3))])
(println [(= (s/intersection a) a) (= (s/intersection a b) #{nil "BB"})
          (= (s/intersection a b c) #{"BB"})])
(println [(= a (s/difference a)) (= (s/difference a b) #{false "Aa" 1})
          (= (s/difference a b c) #{"Aa"})])
(println [(s/subset? #{nil false} a) (s/superset? b a) (s/subset? #{} a)
          (= (s/select odd? #{1 2 3 4}) #{1 3})])
(def fruit #{{:id 1 :fruit :pear} {:id 2 :fruit :apple} {:id 3 :fruit :pear}})
(def price #{{:fruit :pear :amount 10} {:fruit :plum :amount 20}})
(def expected #{{:id 1 :fruit :pear :amount 10} {:id 3 :fruit :pear :amount 10}})
(println [(= (s/project fruit [:fruit]) #{{:fruit :pear} {:fruit :apple}})
          (= (s/rename fruit {:fruit :name}) #{{:id 1 :name :pear} {:id 2 :name :apple} {:id 3 :name :pear}})
          (= (s/rename-keys {:a false :b nil} {:a :b :b :a}) {:a nil :b false})])
(println [(= (s/map-invert {:a false :b nil}) {false :a nil :b})
          (count (get (s/index fruit [:fruit]) {:fruit :pear}))])
(println [(= (s/join fruit price) expected)
          (= (s/join price fruit) expected)
          (= (s/join fruit (s/rename price {:fruit :name}) {:fruit :name})
             #{{:id 1 :name :pear :fruit :pear :amount 10}
               {:id 3 :name :pear :fruit :pear :amount 10}})
          (count (s/join fruit #{{:a 1} {:a 2}})) (s/join #{} fruit)])
(println [(= (select-keys {:a nil :b false} [:a :c]) {:a nil})
          (= (set (keys {:a 1 :b 2})) #{:a :b}) (= (set (vals {:a 1 :b 2})) #{1 2})
          (keys {}) (vals nil)])
""", """[true false true true true true nil]
[#{} true true true]
[true true true]
[true true true]
[true false true true]
[true true true]
[true 2]
[true true true 6 #{}]
[true true true nil nil]
""", "clojure.set operations, nil and false keys, joins and cartesian products")
