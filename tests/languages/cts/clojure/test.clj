;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
;; Test-only adapter. Each process loads exactly one upstream test namespace.
(ns clojure.test (:require clojure.walk))

(def tests (atom []))
(def passed (atom 0))
(def failed (atom 0))

(defmacro deftest [name & body]
  `(swap! tests conj (fn [] ~@body)))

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

(defn run-tests []
  (doseq [test @tests] (test))
  (println "CTS" (count @tests) @passed @failed 0))
