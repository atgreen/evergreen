# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Check transient edits, retained originals and invalidation against the JVM."""
from clojure_reference import compare

compare("""
(def start (with-meta (vec (range 1025)) {:source true}))
(def edit (transient start))
(def edit-copy (conj! (pop! edit) :last))
(assoc! edit-copy 0 :first 1 nil 2)
;;gc
(prn [(count edit) (nth edit 0) (edit 1024) (get edit 1 :absent)
      (contains? edit 2) (get edit 2 :absent) (nth edit 1025 :outside)])
(def out (persistent! edit-copy))
;;gc
(prn [(nth start 0) (peek start) (meta start) (peek out) (meta out)])
(defn rejected [f] (try (f) :accepted (catch Throwable e :invalid)))
(prn [(rejected #(conj! edit 1)) (rejected #(pop! edit-copy)) (rejected #(count edit))
      (rejected #(edit 0)) (rejected #(persistent! edit-copy)) (rejected #(nth edit 0))])
(def m (assoc! (transient (array-map :a 0)) :a 1 :b 2 :c))
(prn [(m :a) (:b m) (contains? m :c) (m :absent :missing) (find m :c) (ifn? m)])
(prn (persistent! (dissoc! (conj! m {:d 4}) :b :c :d)))
(def s (conj! (transient #{nil false}) :ok))
(prn [(contains? s nil) (s false) (s :other :missing) (persistent! (disj! s false nil))])
(prn [(rejected #(get m :a)) (rejected #(s :ok)) (rejected #(transient (sorted-set)))
      (rejected #(transient (sorted-map))) (rejected #(seq (transient [])))])
""", """[1025 :first :last nil true nil :outside]
[0 1024 {:source true} :last nil]
[:invalid :invalid :invalid :invalid :invalid :invalid]
[1 2 true :missing [:c nil] true]
{:a 1}
[true false :missing #{:ok}]
[:invalid :invalid :invalid :invalid :invalid]
""", "transient edits, GC, aliases, read access and invalidation")
