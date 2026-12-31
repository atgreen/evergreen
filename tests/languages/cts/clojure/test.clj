;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
;; Test-only adapter. A test namespace may load other test namespaces.
(ns clojure.test (:require clojure.walk))

(def tests (atom []))
(def passed (atom 0))
(def failed (atom 0))
(def fixtures (atom {}))

(defn use-fixtures [kind & wrappers]
  (when-not (#{:once :each} kind)
    (throw (ex-info "unknown fixture kind" {:kind kind})))
  (swap! fixtures assoc [(str (ns-name *ns*)) kind] wrappers)
  nil)

(defn run-wrapped [wrappers body]
  (if (seq wrappers)
    ((first wrappers) (fn [] (run-wrapped (next wrappers) body)))
    (body)))

(defmacro deftest [name & body]
  `(swap! tests conj (def ~name (fn [] ~@body))))

(defmacro testing [label & body]
  ;; Compile each group and assertion in its own function. Combining a
  ;; large table into one body can exceed the native T2 frame limit.
  `((fn [] ~label ~@body)))

(defn check [result form message]
  (if result
    (swap! passed inc)
    (do (swap! failed inc)
        (prn :failed form message)))
  result)

(defmacro is [form & message]
  ;; The portability library dispatches assert-expr on the literal
  ;; symbol p/thrown?, even in namespaces with no alias named p.
  (let [test (if (and (seq? form) (= 'p/thrown? (first form)))
               (cons 'clojure.core-test.portability/thrown? (rest form))
               form)]
    `(check ((fn [] ~test)) '~form ~(first message))))

(defmacro are [args expr & values]
  (let [width (count args)
        rows (partition width values)]
    (when (or (= 0 width) (not (= (count values) (* width (count rows)))))
      (throw (ex-info "Incomplete are row" {})))
    (cons 'do
          (map (fn [row]
                 (list 'clojure.test/is
                       (clojure.walk/postwalk-replace (into {} (map vector args row)) expr)))
               rows))))

(defn run-tests [ns-sym]
  (let [owner (str ns-sym)
        declared (filter #(= owner (namespace (symbol %))) @tests)
        registered (set declared)
        tagged (for [v (vals (ns-interns ns-sym))
                     :when (and (:test (meta v)) (not (contains? registered v)))]
                 (fn [] (clojure.core/test v)))
        selected (concat declared tagged)
        once (get @fixtures [owner :once])
        each (get @fixtures [owner :each])]
    (run-wrapped once (fn [] (doseq [test selected] (run-wrapped each test))))
    (println "CTS" (count selected) @passed @failed 0)))
