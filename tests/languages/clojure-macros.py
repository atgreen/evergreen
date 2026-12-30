# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Compare reader templates and Clojure code generation."""
import subprocess

from clojure_reference import binary, compare

compare("""
(println `[if let fn def do quote + foo bar/baz :ok])
(let [x 42 more [2 3]] (println `(a ~x ~@more)))
(println `{:value ~(+ 40 2)})
(println `[~@(list 1 2) 3])
(println (= (first `[x#]) (first `[x#])))
(println (let [v `[x# x#]] (= (first v) (second v))))
(println [(hash-map :x 1 :x 2) (hash-set 1 1)])
(println `[~(do (println :once) 42) ~@[nil false]])
""", """[if clojure.core/let clojure.core/fn def do quote clojure.core/+ user/foo bar/baz :ok]
(user/a 42 2 3)
{:value 42}
[1 2 3]
false
true
[{:x 2} #{1}]
:once
[42 nil false]
""", "syntax quote, splicing, qualified names and fresh identities")

compare("""
(defmacro twice [x] `(let [n# ~x] (+ n# n#)))
(defmacro unless [test & body] `(if ~test nil (do ~@body)))
(defmacro add-two [x] (list '+ x 2))
(defmacro outer [x] (list 'add-two x))
(defmacro local-info [] [(count &form) (contains? &env 'x)])
(defmacro choose ([] :zero) ([x] x))
;;gc
(println (let [n 21 + -] (twice (do (println :once) n))))
(println (unless false (println :called) (add-two 40)))
(println (unless true (println :skipped)))
(println (let [x 1] ((fn [] (local-info)))))
(println [(choose) (choose 42)])
(println (macroexpand-1 '(outer 40)))
(println (macroexpand '(outer 40)))
(println (let [twice (fn [x] (+ x 1))] (twice 41)))
(defmacro advance [n] `(recur (inc ~n)))
(println (loop [i 0] (if (= i 10000) i (advance i))))
(ns consumer)
(println (user/twice 21))
""", """:once
42
:called
42
nil
[1 true]
[:zero 42]
(add-two 40)
(+ 40 2)
42
10000
42
""", "native macro functions, lexical shadowing, expansion and generated recur")

errors = """(defmacro bad [] '(unknown 1))
(bad)
(defmacro spins [] '(spins))
(spins)
(defmacro)
`~@[1 2]
(defmacro id [x] x)
(id 42)
(defn id [x] (inc x))
(id 41)
"""
for tier in ("t1", "t2", "auto"):
    p = subprocess.run([binary, "--tier", tier], input=errors, text=True,
                       capture_output=True, timeout=30)
    assert p.returncode == 0 and p.stdout.splitlines() == [
        "#'user/bad", "#'user/spins", "#'user/id", "42", "#'user/id", "42"], p
    assert p.stderr.count("<stdin>:") == 4, p
    for message in ("<stdin>:2:1: unbound name unknown", "expansion limit", "missing macro body",
                    "splice outside a collection"):
        assert message in p.stderr, p
    print(f"{tier}: macro diagnostics, redefinition and recovery passed")
