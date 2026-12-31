# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Compare reader templates and Clojure code generation."""
import subprocess

from clojure_reference import binary, compare

compare("""
(let [log (atom [])]
  (prn (condp (do (swap! log conj :pred) get)
              (do (swap! log conj :expr) :n)
         {:n false} :false
         {:n 0} :>> inc
         (throw (ex-info "unreachable" {}))) @log))
(prn (try (condp = 9) (catch IllegalArgumentException e (ex-message e))))
(prn (var? (defonce state nil)) (defonce state (throw (ex-info "twice" {}))) state)
(declare ^:dynamic *x*)
(binding [*x* :temp]
  (prn (var? (defonce ^:dynamic *x* :root)) *x*))
(prn *x*)
""", """1 [:pred :expr]
"No matching clause: 9"
true nil nil
true :temp
:root
""", "condp evaluation order, handler values and defonce root bindings")

compare("""
(defmacro ^:featured plus
  "Add several forms."
  {:leading 1}
  ([x] x)
  ([x y & more] (list* '+ x y more))
  {:trailing 2})
(defmacro described "One form." {:example :kept} [x] x)
(prn (mapv (meta #'plus) [:name :macro :doc :featured :leading :trailing :arglists]))
(prn (mapv (meta #'described) [:macro :doc :example :arglists]))
(prn [(plus 1) (plus 10 20 12) (described :ok)])
""", """[plus true "Add several forms." true 1 2 ([x] [x y & more])]
[true "One form." :kept ([x])]
[1 42 :ok]
""", "macro documentation, attribute maps and explicit argument lists")

compare("""
(prn [(comment) (comment missing (throw (ex-info "unused" {})))
      (macroexpand-1 '(comment (println :unused)))
      (let [comment inc] (comment 41))])
""", "[nil nil nil 42]\n", "comment ignores its body and can be shadowed")

compare("""
(let [calls (atom []) sym :shadow]
  (prn [(case (do (swap! calls conj :once) :b)
          (:a :b) (do (swap! calls conj :chosen) :hit)
          :x (throw (ex-info "unused" {}))
          (swap! calls conj :miss))
        @calls (case 'sym sym :literal :other)
        (case false nil :absent false :falsey) (case 0 nil)]))
(defn collide [x] (case x "Aa" :a "BB" :b :other))
(prn (mapv collide ["BB" "Aa" "cc"]))
(defn unread [] (lazy-seq (throw (ex-info "forced" {}))))
(prn [(case (unread) (0 1N) :hit :miss)
      (case (unread) :default)
      (case 1N 1 :hit :miss)
      (case 1 () :ignored 1 :hit :miss)
      (try (eval '(case 1 () :ignored :miss)) (catch Throwable e :empty))
      (try (case (unread) :x :hit :miss) (catch Throwable e :forced))])
(prn [(case '(1 2) [1 2] :sequential :no)
      (case 5 5N :integer :no) (case 5.0 5 :integer :other)
      (case ##NaN ##NaN :bad :nan)
      (loop [n 10000] (case n 0 :done (recur (dec n))))
      (let [case (fn [x y] (+ x y))] (case 2 3))])
(prn [(try (eval '(case 1 (1 2) :a 2 :b)) (catch Throwable e :duplicate))
      (try (eval '(case 1 1 :a 1N :b)) (catch Throwable e :duplicate))
      (try (case :unknown 1 :one) (catch IllegalArgumentException e (ex-message e)))])
""", """[:hit [:once :chosen] :literal :falsey nil]
[:b :a :other]
[:miss :default :hit :hit :empty :forced]
[:sequential :integer :other :nan :done 5]
[:duplicate :duplicate "No matching clause: :unknown"]
""", "case dispatch, grouped literals, collisions, errors, shadowing and tail recursion")

compare("""
(let [calls (atom []) fs (atom []) i 3.8
      inc (fn [_] 99) long (fn [_] 0)]
  (prn [(dotimes [i (do (swap! calls conj :count) i)]
          (swap! calls conj i)
          (swap! fs conj (fn [] i)))
        @calls (mapv (fn [f] (f)) @fs) i]))
(prn [(dotimes [_ -1] (throw (ex-info "never" {}))) (dotimes [i 5])
      (let [dotimes (fn [a b] [a b])] (dotimes 1 2))
      (try (eval '(dotimes [i 2 3] i)) (catch Throwable e :bad))
      (try (eval '(dotimes [i] i)) (catch Throwable e :bad))])
""", """[nil [:count 0 1 2] [0 1 2] 3.8]
[nil nil [1 2] :bad :bad]
""", "dotimes count evaluation, closures, shadowing and malformed bindings")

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

compare("""
(println [(and) (or) (and 0 [] :yes) (or false nil 0) (and nil :no) (or nil false)])
(println (or (do (println :once) :ok) (println :skipped)))
(println (and (do (println :once) false) (println :skipped)))
(println [(not nil) (not false) (not 0) (nil? false) (some? false) (some? nil)])
(println [(when true 1 2) (when false :no) (when-not nil 42) (if-not [] :no :yes)])
(println [(cond) (cond false 0 nil 1) (cond false 1 :else 2 true (println :skipped))])
(println (loop [i 0] (cond (= i 1000) i :else (and true (or nil (recur (inc i)))))))
(println (let [when +] [(when 1 2) (clojure.core/when true 42) (-> 1 (when 2))]))
(println (macroexpand-1 '(when ready (go))))
(println (macroexpand-1 '(if-not ready :wait)))
""", """[true nil :yes 0 nil false]
:once
:ok
:once
false
[true true false false true false]
[2 nil 42 :yes]
[nil nil 2]
1000
[3 42 3]
(if ready (do (go)))
(clojure.core/if-not ready :wait nil)
""", "short-circuit values, side effects, tail recursion and macro shadowing")

compare("""
(println (if-let [[a b] (do (println :once) [20 22])] (+ a b) :no))
(println (let [x :outer] [(if-let [x false] x x) (if-some [x false] x :no)
                          (if-some [x nil] x x) (if-let [x nil] x)]))
(println [(when-let [{:keys [x]} {:x 42}] :first x) (when-let [x false] :no)
          (when-some [x false] :first x) (when-some [x nil] :no)])
(println [(when-first [x [nil]] [x]) (when-first [x []] :no)])
(println (loop [xs [1 2 3]] (if-let [s (seq xs)] (recur (rest s)) :done)))
""", """:once
42
[:outer false :outer nil]
[42 nil false nil]
[[nil] nil]
:done
""", "conditional binding, destructuring, false versus nil and lexical scope")

compare("""
(println [(-> 42) (-> 10 (- 3) inc) (->> 10 (- 3) inc) (-> {:x [42]} :x first)])
(println (->> (range) (filter odd?) (take 3) (reduce +)))
(println (as-> 5 n (+ 2 n) (- 10 n) [n]))
(println [(some-> false not) (some-> {:x nil} :x (println :skipped))
          (some->> [1 2 3] (map inc) (reduce +))])
(println (cond-> (do (println :start) 5)
           (do (println :a) true) inc
           false (println :skipped)
           (do (println :b) true) (* 7)))
(println (cond->> [1 2 3] true (map inc) nil reverse true (take 2)))
(println (macroexpand-1 '(->> xs (map inc) first)))
(defmacro guarded [x] `(when-some [v# ~x] (-> v# inc)))
(ns consumer)
(println (let [nil? (fn [x] true)] (user/guarded 41)))
""", """[42 8 -6 42]
9
[3]
[true nil 9]
:start
:a
:b
42
(2 3)
(first (map inc xs))
42
""", "threading order, conditional steps and syntax-quoted core macros")

invalid = """(if-let [x] 42)
(cond false 0 true)
(cond-> 42 true)
(loop [x 0] (and (recur 1) true))
(when true 42)
"""
for tier in ("t1", "t2", "auto"):
    p = subprocess.run([binary, "--tier", tier], input=invalid, text=True,
                       capture_output=True, timeout=30)
    assert (p.returncode, p.stdout) == (0, "42\n"), p
    assert p.stderr.count("<stdin>:") == 4, p
    for message in ("binding vector with two forms", "cond requires test",
                    "conditional threading requires test", "recur must be in tail position"):
        assert message in p.stderr, p
    print(f"{tier}: invalid core macro calls and recovery passed")

compare("""
(def x 41)
(def ^:dynamic *n* 41)
(prn [(eval (list '+ 40 2)) (eval "(+ 1 2)") (eval '(when true :ok))])
(prn [(let [x 12] (eval '(inc x))) (binding [*n* 0] (eval '(inc *n*)))])
(prn [(eval '[x (+ 1 2)]) (eval '{:a (inc x)}) (eval '#{(+ 20 22)})])
(prn [(fn? (eval (fn [] 42))) ((eval '(fn [x] (+ x 1))) 41)])
(prn [(try (eval '(let [x] x)) (catch Throwable e :invalid))
      (try (let [y 42] (eval 'y)) (catch Throwable e :unbound))
      (eval '(loop [x 0] (if (< x 42) (recur (inc x)) x)))])
(prn (var? (eval '(def answer 42))))
(prn answer)
""", """[42 "(+ 1 2)" :ok]
[42 1]
[[41 3] {:a 42} #{42}]
[true 42]
[:invalid :unbound 42]
true
42
""", "evaluating data, independent lexical scope, dynamic bindings and recovery")

compare("""
(def calls (atom []))
(def target (atom []))
(def result (doto (do (swap! calls conj :start) target)
              (swap! conj 1)
              (swap! conj 2)))
(prn [(identical? result target) @result @calls])
(prn [(doto 1 inc inc) (doto nil) (doto {:a 1} :a) @(doto (promise) (deliver 42))])
(prn (try (doto target
            (swap! conj 3)
            (as-> v (throw (ex-info "stop" {})))
            (swap! conj 4))
          (catch Throwable e @target)))
(prn [(let [doto inc] (doto 2)) (try (eval '(doto)) (catch Throwable e :missing))])
""", """[true [1 2] [:start]]
[1 nil {:a 1} 42]
[1 2 3]
[3 :missing]
""", "doto evaluation order, identity, shadowing and exception propagation")

compare("""
(defn- ^:tagged internal "test" ([] :empty) ([x] (inc x)))
(def tags (meta #'internal))
(prn [(internal) (internal 41) (:private tags) (:tagged tags) (:doc tags) (:arglists tags)])
(let [form (macroexpand-1 '(defn- ^:tagged example [x] x))]
  (prn [(first form) (:tagged (meta (second form))) (:private (meta (second form)))]))
""", """[:empty 42 true true "test" ([] [x])]
[clojure.core/defn true true]
""", "private definitions retain name metadata, documentation and arities")
