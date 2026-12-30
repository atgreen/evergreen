# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Force an update conflict with a rendezvous so retries are observable."""
from clojure_reference import binary, compare

compare("""
(def a (atom 0))
(def ^:dynamic *request* :root)
(def gate (promise))
(defn worker [n] (binding [*request* n] (future @gate (loop [i 0] (if (= i 1000) *request* (do (swap! a inc) (recur (inc i))))))))
(def workers (vec (map worker (range 4))))
(println [(deref gate 10 :timeout) (realized? gate)])
(deliver gate :start)
;;gc
(println (vec (map deref workers)))
(println [@a *request* (future? (first workers)) (realized? (first workers))])
(def failed (future (throw (ex-info "oops" {:n 42}))))
(println (try @failed (catch Exception e (ex-data (ex-cause e)))))
(def started (promise))
(def resume (promise))
(def count-calls (atom 0))
(def total (atom 0))
(def slow (future
  (swap! total (fn [old]
                 (swap! count-calls inc)
                 (deliver started true)
                 @resume
                 (inc old)))))
@started
(swap! total + 41)
;;gc
(deliver resume true)
(println [@slow @total @count-calls @slow])
(println [(compare-and-set! total 2 0) (compare-and-set! total 42 8) @total])
(println [(reset! total nil) @total (compare-and-set! total nil false) @total])
(def p (promise))
(deliver p nil)
(deliver p 42)
(println [(realized? p) @p])
(def calls (atom 0))
(def xs (lazy-seq (swap! calls inc) (list 42)))
(def readers (vec (map (fn [n] (future (first xs))) (range 8))))
(println [(vec (map deref readers)) @calls (realized? xs)])
""", """[:timeout false]
[0 1 2 3]
[4000 :root true true]
{:n 42}
[42 42 2 42]
[false true 8]
[nil nil true false]
[true nil]
[[42 42 42 42 42 42 42 42] 1 true]
""", "atom contention, future errors, binding isolation and concurrent realization")

example = binary.parents[2] / "examples/clojure/histogram.clj"
compare(example.read_text(), "[[cedar 2] [fir 4] [pine 2]]\n", "concurrent histogram example")
