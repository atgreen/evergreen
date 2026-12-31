;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
(require '[clojure.java.io :as io] '[clojure.test :as t])
(def namespaces
  (for [file (sort (file-seq (io/file "test")))
        :when (.endsWith (.getName file) ".cljc")]
    (with-open [r (java.io.PushbackReader. (io/reader file))]
      (second (read {:read-cond :allow} r)))))
(doseq [n namespaces] (require n))
(doseq [n namespaces]
  (let [{:keys [test pass fail error]} (t/run-tests n)]
    (println "CTS" n test pass fail error)))
(shutdown-agents)
