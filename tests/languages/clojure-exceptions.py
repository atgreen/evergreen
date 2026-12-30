# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Check native non-local exits, handler selection and cleanup order."""
import subprocess

from clojure_reference import binary, compare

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
