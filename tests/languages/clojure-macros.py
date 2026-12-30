# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Compare reader templates and Clojure code generation."""
from clojure_reference import compare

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
