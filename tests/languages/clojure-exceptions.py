# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Check native non-local exits, handler selection and cleanup order."""
import subprocess

from clojure_reference import binary, compare

compare(r"""
(def calls (atom []))
(defn checked [x] (assert (do (swap! calls conj :check) x) (swap! calls conj :message)))
(prn [(checked 0) @calls (try (checked nil) (catch AssertionError e :failed)) @calls])
(prn [(try (assert (= 1 2) "wrong") (catch AssertionError e (ex-message e)))
      (try (assert false) (catch Exception e :wrong) (catch AssertionError e (ex-message e)))
      (try (assert nil nil) (catch AssertionError e (ex-message e)))])
(set! *assert* false)
(defn unchecked [x] {:pre [false] :post [false]}
  (assert (swap! calls conj :omitted) (throw (ex-info "unused" {}))) x)
(prn [(nil? (macroexpand '(assert missing))) (try (checked false) (catch AssertionError e :failed))])
(set! *assert* true)
(prn [(unchecked 42) @calls (binding [*assert* false] (eval '(assert false)))])
""", r"""[nil [:check] :failed [:check :check :message]]
["Assert failed: wrong\n(= 1 2)" "Assert failed: false" "Assert failed: \nnil"]
[true :failed]
[42 [:check :check :message :check :message] nil]
""", "assertion messages, single evaluation, compile-time elision and function conditions")

compare("""
(defn guarded [x]
  (try
    (if (= x 0) (throw (ex-info "bad" {:input x})) (/ 42 x))
    (catch clojure.lang.ExceptionInfo e [(ex-message e) (get (ex-data e) :input)])
    (catch Exception e :other)
    (finally (println :cleanup x))))
(println (guarded 1))
(println (guarded 0))
(println (try (/ 1 0) (catch ArithmeticException e :division)))
(println
  (try
    (try
      (throw (ex-info "inner" {:n 42}))
      (catch Exception e (throw (ex-info "outer" {} e)))
      (finally (println :inner)))
    (catch Throwable e
      ;;gc
      [(ex-message e) (ex-message (ex-cause e)) (ex-data (ex-cause e))])
    (finally (println :outer))))
(println (try (try 1 (finally (throw (ex-info "cleanup" {}))))
              (catch Exception e (ex-message e))))
(println (try (loop [n 10000] (if (= 0 n) 42 (recur (dec n)))) (finally nil)))
""", """:cleanup 1
42
:cleanup 0
[bad 0]
:division
:inner
:outer
[outer inner {:n 42}]
cleanup
42
""", "native errors, cause retention, handler selection and finalization")

compare(r"""
(prn (mapv #(vector (ex-message %) (ex-data %) (ex-cause %))
            [(Exception.) (Exception. "") (java.lang.Exception. "hello")
             (RuntimeException. "run") (ex-info nil {}) (ex-info "oops" nil)]))
(prn (mapv #(try (throw %) (catch clojure.lang.ExceptionInfo e :info)
                            (catch RuntimeException e :runtime) (catch Exception e :checked))
           [(new Exception "x") (RuntimeException.) (ex-info nil nil)]))
(let [cause (Exception. "root") e (RuntimeException. "outer" cause)]
  (prn (ex-message e) (ex-message (ex-cause e)) (identical? cause (ex-cause e))
       (ex-message (Exception. cause))))
(prn (mapv #(try (ex-info "bad" {} %) :ok (catch Throwable e :bad)) [nil 1 :k "cause"]))
(prn (mapv #(try (ex-data (ex-info "x" %)) (catch Throwable e :bad)) [false nil [] #{} 1]))
(prn (mapv #(try (ex-message (ex-info % {})) (catch Throwable e :bad)) [false nil :x 1]))
(prn (mapv #(try (str %) (catch Throwable e :bad)) [(Exception.) (RuntimeException. "oops") (ex-info "x" {:x 1}) (ex-info nil {})]))
(prn (ex-message (Exception. (ex-info "oops" {:n 42}))))
(let [e (ex-info nil nil)]
  (prn (instance? Throwable e) (instance? java.lang.Exception e)
       (instance? RuntimeException e) (instance? clojure.lang.ExceptionInfo e)
       (instance? RuntimeException (new java.lang.Exception "checked"))))
""", r"""[[nil nil nil] ["" nil nil] ["hello" nil nil] ["run" nil nil] [nil {} nil] ["oops" {} nil]]
[:checked :runtime :info]
"outer" "root" true "java.lang.Exception: root"
[:ok :bad :bad :bad]
[:bad {} :bad :bad :bad]
[:bad nil :bad :bad]
["java.lang.Exception" "java.lang.RuntimeException: oops" "clojure.lang.ExceptionInfo: x {:x 1}" "clojure.lang.ExceptionInfo: null {}"]
"clojure.lang.ExceptionInfo: oops {:n 42}"
true true true true false
""", "native exception constructors, missing messages, causes and catch hierarchy")

bad = """
(throw (ex-info "uncaught" {}))
(try 42 (catch java.io.IOException e 0))
(try (finally 1) 2)
(loop [x 1] (try (recur 2) (finally nil)))
(+ 40 2)
"""
for tier in ("t1", "t2", "auto"):
    p = subprocess.run([binary, "--tier", tier], text=True, input=bad,
                       capture_output=True, timeout=20)
    assert (p.returncode, p.stdout, p.stderr.count("<stdin>:")) == (0, "42\n", 4), p
    for message in ("uncaught", "unsupported native catch type", "finally must be last",
                    "recur must be in tail position"):
        assert message in p.stderr, p
    print(f"{tier}: uncaught exception and malformed try recovery passed")
