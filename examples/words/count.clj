;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
(ns words)

(def whitespace (set " \t\n\r"))

(defn words [text]
  (let [runs (partition-by (fn [ch] (contains? whitespace ch)) text)
        tokens (remove (fn [run] (whitespace (first run))) runs)]
    (map (fn [run] (apply str run)) tokens)))

(def counts (frequencies (words (slurp *in*))))
(run! (fn [[word n]] (println word n)) (sort-by first counts))
