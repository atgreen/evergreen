# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Compare destructuring and the scope of defaults across iteration."""
import subprocess
from clojure_reference import binary, compare

compare("""
(prn (let [{:person/keys [age name] :hobby/syms [title] :or {name :anon age 42}}
           {:person/age nil 'hobby/title "Code"}] [age name title]))
(prn (let [{:keys [:project/name :age] :syms [person/id]}
           {:project/name "Oak" :age 5 'person/id false}] [name age id]))
(prn (loop [{:data/keys [n]} {:data/n 3}] (if (pos? n) (recur {:data/n (dec n)}) n)))
(defn options [& {:person/keys [age] :as all}] [age all])
(def m {:person/age 25})
(prn (identical? m (second (options m))) (options nil) (options :x)
     (options :person/age 2 m) (options :person/age 2 nil) (options :person/age 2 [:person/age 3]))
(prn (mapv #(try (eval %) (catch Throwable e :bad))
           '[(let [{:p/keys [other/x]} {}] x) (let [{:p/keys [:x]} {}] x)
             (let [{:strs [p/x]} {}] x) (let [{:syms [:x]} {}] x)]))
""", """[nil :anon "Code"]
["Oak" 5 false]
0
true [nil nil] [nil :x] [25 #:person{:age 25}] [2 #:person{:age 2}] [3 #:person{:age 3}]
[:bad :bad :bad :bad]
""", "namespaced keys and symbols, invalid names and single argument identity")

compare("""
(def ^:dynamic *v* :root)
(def n 2)
(defn read-n [] n)
(prn (with-redefs [n 5 *v* n] [(read-n) *v* (with-redefs [n 8] (read-n)) (read-n)]) n *v*)
(prn (binding [*v* :thread]
       (with-redefs-fn {#'*v* false} (fn [] *v*))) *v*)
(prn (try (with-redefs [n nil] (throw (ex-info "x" {}))) (catch Throwable e (read-n))))
(def unassigned)
(prn (bound? #'unassigned) (with-redefs [unassigned false] unassigned) (bound? #'unassigned))
""", """[5 2 8 5] 2 :root
:thread :root
2
false false false
""", "temporary Var roots, parallel initialization, nesting and restoration")

compare("""
(def ^:dynamic *a* :root)
(def ^:dynamic *b* :base)
(def f (binding [*a* :captured]
         (let [g (bound-fn [v] (let [old *a*] (set! *a* v) [old *a* *b*]))]
           (set! *a* :changed)
           g)))
(binding [*a* :caller *b* :extra]
  (prn (f 1) (f 2) @(future (f 3)) *a* *b*))
(def bad (binding [*a* :bound] (bound-fn* (fn [] (throw (ex-info "no" {}))))))
(prn (try (bad) (catch Throwable e *a*)))
(prn ((bound-fn ([x] x) ([x & more] (count more))) 1 2 3))
(prn (apply (bound-fn [& xs] (first xs)) (range)))
""", """[:captured 1 :extra] [:captured 2 :extra] [:captured 3 :extra] :caller :extra
:root
2
0
""", "bound functions capture values and restore caller bindings across futures and throws")

compare("""
(def x)
(def y)
(def p x)
(prn (bound?) (bound? #'x) (thread-bound?) (thread-bound? #'x) (nil? x)
     (identical? x (var-get #'x)) (identical? x y) (ifn? x) (fn? x) (str x))
(prn (try (x 1) (catch IllegalStateException e (ex-message e))))
(def v (def x nil))
(prn (bound? #'x) (identical? v (def x)) (nil? x) (bound? #'x #'y) (str p))
(prn (declare) (declare a b) (:declared (meta #'a)) (:declared (meta #'b)))
(defn read-later [] (a))
(defn a [] :ok)
(prn (read-later) (:declared (meta #'a)))
(def ^:dynamic *flag*)
(prn (bound? #'*flag*) (binding [*flag* nil] [(bound? #'*flag*) (thread-bound? #'*flag*) (var-get #'*flag*)]) (bound? #'*flag*))
(prn (try (bound? nil) (catch Throwable e :error)))
(def z)
(set-validator! #'z number?)
(prn (bound? #'z) (try (alter-var-root #'z (constantly :oops)) (catch IllegalStateException e :bad))
     (bound? #'z) (alter-var-root #'z (constantly 7)) (bound? #'z))
(def watched (atom []))
(add-watch #'z :k (fn [_ _ before after] (swap! watched conj [before after])))
(declare z)
(prn z @watched (macroexpand-1 '(declare one two)))
""", """true false true false false true false true false "Unbound: #'user/x"
"Attempting to call unbound fn: #'user/x"
true true true false "Unbound: #'user/x"
nil #'user/b true true
:ok nil
false [true true nil] false
:error
false :bad false 7 true
7 [] (do (def one) (def two))
""", "unbound Vars, forward declarations, dynamic bindings and validators")

compare("""
(def ^:dynamic *score* 2)
(def scores {#'*score* :present})
(def seen (atom []))
(add-watch #'*score* :k (fn [k r old new] (swap! seen conj [k (= r #'*score*) old new])))
(binding [*score* 3] (set-validator! #'*score* even?))
(binding [*score* 10]
  (prn [(alter-var-root #'*score* + 2 2) *score*
        (try (set! *score* 3) (catch IllegalStateException e :bad))
        (var-set #'*score* 8) *score*]))
(prn [*score* @seen (try (binding [*score* 1] *score*) (catch IllegalStateException e :bad))
      (try (alter-var-root #'*score* inc) (catch IllegalStateException e :bad))])
(def ^:dynamic *score* 4)
(prn [*score* @seen (= even? (get-validator #'*score*))])
(remove-watch #'*score* :k)
(def jobs (mapv (fn [_] (future (dotimes [_ 25] (alter-var-root #'*score* + 2)))) (range 4)))
(run! deref jobs)
(prn [*score* (count @seen) (get scores #'*score*)])
""", """[6 10 :bad 8 8]
[6 [[:k true 2 6]] :bad :bad]
[4 [[:k true 2 6] [:k true 6 4]] true]
[204 2 :present]
""", "Var validators, root updates during binding, redefinition and concurrent writers")

compare("""
(def ^:dynamic *slot* :root)
(def ^:dynamic *other* nil)
(prn [(try (set! *slot* :bad) (catch Throwable e :root-protected))
      (try (eval '(let [*slot* 1] (set! *slot* 4))) (catch Throwable e :local))
      *slot*])
(binding [*slot* :bound]
  (prn [(binding [*other* 1] (set! *slot* 2)) *slot*
        (binding [*slot* 3] (var-set #'*slot* 4)) *slot*])
  (prn [@(future (try (set! *slot* :bad) (catch Throwable e :inherited)))
        @(future (binding [*slot* 5] (set! *slot* 6))) *slot*]))
(prn *slot*)
""", """[:root-protected :local :root]
[2 2 4 2]
[:inherited 6 2]
:root
""", "set! and var-set respect local shadowing, binding ownership and restoration")

compare("""
(println (let [[a b] [20 22]] (+ a b)))
(println (let [[a [b & more] :as all] [1 [2 3 4]]] [a b more all]))
(println (let [[a b & more] '(1)] [a b more]))
(println (let [{:keys [x y] :or {x 10 y 20} :as m} {:x nil}] [x y m]))
(println (let [{name :first [a b] :pair} {:first :x :pair [20 22]}] [name (+ a b)]))
(println (let [{:strs [a] :syms [b]} {"a" 1 'b 2}] [a b]))
(println ((fn [[x y] {:keys [z]}] (+ x y z)) [10 20] {:z 12}))
(println (loop [[x & xs] [1 2 3] n 0] (if x (recur xs (+ x n)) n)))
(println ((fn [[a b]] (if (= a 0) b (recur [(dec a) (inc b)]))) [10000 0]))
(println (loop [{:keys [x] :or {x (do (println :default) 1)}} {}] x))
(println (let [{:keys [x] :or {x (do (println :get) 1)}} {:x 42}] x))
(defn opts [& {:keys [a b] :or {b 2}}] [a b])
(println [(opts) (opts :a 40) (opts {:a 1 :b 2}) (opts :a 2 {:b 3})])
(println (let [{:keys [abc/a]} {:abc/a 42}] a))
(println (let [[x & ys :as all] (list 1 nil 3)] [x ys all]))
(println (let [[x y] (do (println :input) [40 2])] (+ x y)))
(def read-x (let [{:keys [x]} {:x 42}] (fn [] x)))
;;gc
(println (read-x))
""", """42
[1 2 (3 4) [1 [2 3 4]]]
[1 nil nil]
[nil 20 {:x nil}]
[:x 42]
[1 2]
42
6
10000
:default
:default
1
:get
42
[[nil 2] [40 2] [1 2] [2 3]]
42
[1 (nil 3) (1 nil 3)]
:input
42
42
""", "destructuring, map defaults, trailing options and recur")

compare("""
(def ^:dynamic *x* 1)
(def ^{:dynamic true} *y* 2)
(defn read-x [] *x*)
(println [(var? #'*x*) (get (meta #'*x*) :dynamic) (read-x)])
(println (binding [*x* 42 *y* *x*] [(read-x) *y* @#'*x* (binding [*x* nil] (read-x))]))
(println (try (binding [*x* 88] (throw (ex-info "oops" {}))) (catch Exception e (read-x))))
(println [*x* *y*])
(def plain 12)
(println (try (binding [plain 8] plain) (catch Exception e :rejected)))
(def f (binding [*x* 7] (fn [] *x*)))
;;gc
(println [(f) (binding [*x* false] (f)) (deref (var *x*))])
""", """[true true 1]
[42 1 42 nil]
1
[1 2]
:rejected
[1 false 1]
""", "dynamic Vars, parallel initializers, deref and exceptional restoration")

# The reference retains the old root but installs the new metadata if
# compilation succeeds and evaluating the initializer then throws.
compare("""
(def ^:previous v 42)
(try (def ^:updated v (throw (ex-info "bad" {}))) (catch Exception e nil))
(println [v (get (meta #'v) :previous) (get (meta #'v) :updated)])
""", "[42 nil true]\n", "Var metadata after a throwing initializer")

bad = """
(def ^:dynamic *v* 42)
(def *v* missing)
(binding [*v* 7] *v*)
(defn *v* [x] missing)
(get (meta #'*v*) :dynamic)
(let [] (def *v* 0) missing)
(get (meta #'*v*) :dynamic)
(defmacro *v* [x] missing)
(binding [*v* 8] *v*)
*v*
"""
for tier in ("t1", "t2", "auto"):
    p = subprocess.run([binary, "--tier", tier], input=bad, text=True,
                       capture_output=True, timeout=30)
    assert (p.returncode, p.stdout.splitlines(), p.stderr.count("unbound name missing"),
            p.stderr.count("<stdin>:")) == (0, ["#'user/*v*", "7", "true", "true", "8", "42"], 4, 4), p
    print(f"{tier}: rejected def, defn, nested def and defmacro retain dynamic Var and metadata")
