;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
(ns harvest)

(defprotocol Harvest
  (fruit-count [crop]))

(defrecord Orchard [trees per-tree]
  Harvest
  (fruit-count [crop] (* trees per-tree)))

(defrecord Basket [fruit])
(extend-type Basket
  Harvest
  (fruit-count [basket] (:fruit basket)))

(def orchard (->Orchard 4 10))
(def basket (->Basket 2))
(println (reduce + (map fruit-count [orchard basket])))
(println [(fruit-count orchard) (fruit-count (assoc orchard :trees 5))])
