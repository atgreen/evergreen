# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Compare metadata propagation and logical identity with reference Clojure."""
from clojure_reference import compare

compare("""
(prn (mapv special-symbol? '[& let let* import* clojure.core/import* clojure.core/if monitor-enter reify*]))
(def calls (atom 0))
(defn checked {:test #(swap! calls inc)} [] :ignored)
(prn (test #'checked) @calls (test #'inc) (test :x) (test nil))
(prn (test (with-meta [] {:test #(swap! calls inc)})) @calls)
(prn `[& catch finally reify* case* monitor-enter])
(prn (test (with-meta [] {:test false})))
""", """[true false true false true false true true]
:ok 1 :no-test :no-test :no-test
:ok 2
[& catch finally reify* case* monitor-enter]
:no-test
""", "special symbols, syntax quoting and metadata test dispatch")

compare("""
(def hits (atom []))
(let [n 42]
  (defn checked {:test #(swap! hits conj n)
                 :extra (do (swap! hits conj :init) (inc n))}
    [x] (+ x n)))
(let [m (meta #'checked)]
  (prn (:arglists m) (:extra m) (fn? (:test m)) @hits)
  ((:test m))
  (prn @hits (checked 1)))
""", """([x]) 43 true [:init]
[:init 42] 43
""", "defn attribute evaluation and lexical capture in metadata")

compare("""
(defn label [x] (get (meta x) :label))
(defn tag [x] (with-meta x {:label :a}))
(def v [20 22])
(def tagged (tag v))
(def changed (vary-meta tagged assoc :label :b))
(def table {tagged 42})
;;gc
(println [(label v) (label tagged) (label changed) (meta (with-meta tagged nil))])
(println [(= tagged changed) (= (hash v) (hash changed)) (get table v) (get table changed)])
(println [(label (vec tagged)) (label (into tagged [1])) (label (assoc tagged 0 21))])
(println [(label (assoc (tag {}) :q 8)) (label (conj (tag {}) [:k 9]))])
(println (map label (map (fn [x] (conj (tag x) 2))
                          ['() '(1) [] #{} (seq [1 2]) (cons 1 '(2)) (range 2)])))
(println (map label (map (fn [x] (rest (conj (tag x) 2)))
                          ['() '(1) [] #{} (seq [1 2]) (cons 1 '(2)) (range 2)])))
(println (map (fn [x] [(= x (tag x)) (= (hash x) (hash (tag x))) (get {(tag x) 42} x)])
              ['() '(1) [1] #{1} {:key 1}]))
(println [(count (tag '())) (seq (tag '())) (list? (tag '())) (tag '())])
(println [(get (meta ^:hot [1]) :hot) (label ^{:label :k} [])
          (label '^{:label :j} (1 2)) (label ^{:label :v} (list 1 2))])
(println (let [n 42] (label ^{:label n} [1])))
(println [(label ^{:label :map} {}) (label ^{:label :set} #{})
          (label (first '[^{:label :nested} [1]]))])
(defmacro inspect [form] (get (meta form) :label))
(defmacro emit [] (with-meta [1] {:label :macro}))
(println [(inspect ^{:label :seen} [1]) (label (emit))])
(def calls (atom 0))
(def s (lazy-seq (swap! calls inc) (list 42)))
(def t (tag s))
(println [@calls (realized? t) (label t) (first s) (first t) @calls])
""", """[nil :a :b nil]
[true true 42 42]
[nil :a :a]
[:a :a]
(:a :a :a :a nil nil nil)
(nil :a nil nil :a :a :a)
([true true 42] [true true 42] [true true 42] [true true 42] [true true 42])
[0 nil true ()]
[true :k :j nil]
42
[:map :set :nested]
[:seen :macro]
[1 true :a 42 42 1]
""", "metadata on persistent collections, sequence views, macros and lazy values")

compare("""
(defn hot [x] (get (meta x) :hot))
(println [(hot '^:hot x) (hot ^:hot (fn [x] x)) (hot ^:hot (fn foo [x] x))])
(println [(hot `^:hot x) (hot `^:hot [1 2]) (hot `^:hot (str 2))])
(def a (with-meta 'a {:hot true}))
(println [(hot a) (hot 'a) (= a 'a) (= (hash a) (hash 'a)) (get {a 42} 'a)])
(println [(symbol? a) (symbol? (with-meta a nil)) (= a (with-meta a nil))])
(defmacro is-hot [x] (hot x))
(defmacro local [x] (with-meta x {:hot true}))
(println [(is-hot ^:hot x) (let [x 42] (local x))])
(def f (fn [x] (+ x 40)))
(def g (with-meta f {:hot true}))
;;gc
(println [(g 2) (hot g) (hot f) (hot (with-meta g nil))])
(println (get (meta (let [x 42] `^{:x ~x} [1])) :x))
(println (get (meta (let [x 42] ^{:x x} (fn [] nil))) :x))
(println (let [a (with-meta 'a {:x 1})] [(get {a 42} 'a) (get {'a 42} a)]))
""", """[true true true]
[true true true]
[true nil true true 42]
[true true true]
[true 42]
[42 true nil nil]
42
42
[42 42]
""", "symbol identity, lexical macro references, function and syntax-quote metadata")

compare("""
(require '[clojure.string :as s])
(def ^{:name 'wrong :label :kept} value 42)
(prn (map (fn [v] (:name (meta v))) [#'inc #'/ #'s/trim #'when #'value]))
(prn (:label (meta #'value)))
(prn [(ns-name (:ns (meta #'s/trim))) (ns-name (:ns (meta #'/)))
      (identical? (the-ns 'clojure.string) (:ns (meta #'s/trim)))
      (ns-name 'clojure.core) (find-ns 'missing.namespace)
      (try (the-ns 'missing.namespace) (catch Throwable e :missing))])
(prn [(keyword nil) (keyword nil "abc") (keyword "abc" "name")])
(prn [(try (keyword "abc" nil) (catch Exception e :invalid))
      (try (keyword nil nil) (catch Exception e :invalid))
      (try (keyword 1 "abc") (catch Exception e :invalid))])
""", """(inc / trim when value)
:kept
[clojure.string clojure.core true clojure.core nil :missing]
[nil :abc :abc/name]
[:invalid :invalid :invalid]
""", "Var names, namespace aliases and invalid keyword names")
