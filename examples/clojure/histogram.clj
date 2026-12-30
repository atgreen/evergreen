;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
;; Build with make egclj, then run target/release/egclj examples/clojure/histogram.clj

(def counts (atom {}))
(defn record-word [table word]
  (assoc table word (inc (get table word 0))))

;; Each future handles one batch. swap! may retry, so record-word has
;; no side effects and always builds its answer from the supplied map.
(defn submit [batch]
  (future (reduce (fn [_ word] (swap! counts record-word word)) nil batch)))

(def jobs (vec (map submit [["cedar" "fir" "pine"]
                            ["pine" "fir" "fir"]
                            ["cedar" "fir"]])))
(reduce (fn [_ job] @job) nil jobs)
(println (vec (map (fn [word] [word (get @counts word)])
                   ["cedar" "fir" "pine"])))
