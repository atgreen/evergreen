;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
;; Run only on the pinned JVM reference. Include namespaces with no public Vars.
(require '[clojure.java.io :as io] '[clojure.string :as str])
(import '[java.util.jar JarFile] '[java.io PushbackReader])

(defn source-namespace [jar entry]
  (when (re-find #"\.cljc?$" (.getName entry))
    (with-open [reader (PushbackReader. (io/reader (.getInputStream jar entry) :encoding "UTF-8"))]
      (binding [*read-eval* false]
        (let [[op name] (read {:read-cond :allow} reader)]
          (case op
            ns name
            in-ns (second name)
            (throw (ex-info "Unrecognized namespace declaration" {:entry entry}))))))))

(defn arity [params]
  (if (some #{'&} params)
    (str (count (take-while #(not= '& %) params)) "+")
    (str (count params))))

(defn var-kind [v]
  (cond (:macro (meta v)) "macro"
        (.isDynamic v) "dynamic"
        (:protocol (meta v)) "method"
        (and (map? @v) (= v (:var @v)) (:sigs @v)) "protocol"
        (instance? clojure.lang.MultiFn @v) "multimethod"
        (fn? @v) "function"
        :else "var"))

(defn parallel-signatures [jar]
  ;; The deprecated clojure.parallel source requires the obsolete jsr166y
  ;; library. Read its top-level defns without loading that external jar.
  (with-open [r (PushbackReader. (io/reader (.getInputStream jar (.getJarEntry jar "clojure/parallel.clj"))
                                            :encoding "UTF-8"))]
    (binding [*read-eval* false]
      (doall
        (for [form (take-while some? (repeatedly #(read r false nil)))
              :when (and (seq? form) (= 'defn (first form)))
              :let [[_ sym & body] form
                    args (drop-while #(or (string? %) (map? %)) body)]]
          [sym "source-function" (if (vector? (first args)) [(first args)] (map first args))])))))

(defn signatures [jar n]
  (if (= n 'clojure.parallel)
    (parallel-signatures jar)
    (do (require n)
        (for [[sym v] (ns-publics n)] [sym (var-kind v) (:arglists (meta v))]))))

(with-open [jar (JarFile. (first *command-line-args*))]
  (doseq [n (sort (set (keep #(source-namespace jar %) (enumeration-seq (.entries jar)))))]
    (println (str n "\tnamespace\t-"))
    (doseq [[sym kind args] (sort-by (comp str first) (signatures jar n))]
      (println (str n "/" sym "\t" kind "\t"
                    (if (seq args) (str/join "," (distinct (map arity args))) "-"))))))
