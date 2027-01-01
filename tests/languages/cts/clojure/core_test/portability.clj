;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
(ns clojure.core-test.portability (:require [clojure.java.io :as io]))

;; Always try the test. A missing Var should surface as a load error.
(defmacro when-var-exists [sym & body] (cons 'do body))

(defmacro thrown? [& body]
  `(try ~@body false (~'catch ~'Throwable e# e#)))

(defn string-encoding [] :utf16)

(defn string-reader [text] (with-in-str text *in*))

;; The runner gives the suite a private temporary working directory.
;; Use distinct files even for nested bindings and concurrent tiers.
(defmacro with-temp-file [[path] & body]
  `(let [~path (str "cts-" (random-uuid) ".tmp")]
     (try
       (spit ~path "")
       ~@body
       (finally (io/delete-file ~path true)))))

;; Let a fresh promise time out to park this thread for the requested interval.
(defn sleep [ms] (deref (promise) ms nil))

(defn big-int? [n] (and (integer? n) (not (int? n))))

(defn lazy-seq? [xs] (instance? clojure.lang.LazySeq xs))
