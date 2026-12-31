# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Check fixed and variadic dispatch, named recursion and branch-local recur."""
import os
import subprocess

from clojure_reference import binary, compare

compare("""
(prn [((fn [_ _ _] _) 1 2 3)
      ((fn [x x] x) 1 false)
      (apply (fn [x & x] x) [1 2 3])
      (((fn [x x] (fn [] x)) 1 2))
      ((fn [x x] (if (pos? x) (recur 42 (dec x)) x)) 9 2)])
""", "[3 false (2 3) 2 0]\n", "repeated parameter names shadow earlier positions")

program = """
(defn choose ([x & xs] [:more x xs]) ([] :zero) ([x] [:one x]))
(println [(choose) (choose 1) (choose 1 2 3)])
(defn capture [n]
  (fn sum ([] (sum 1)) ([x] (+ n x)) ([x y & zs] [n x y zs])))
(def plus41 (capture 41))
;;gc
(println [(plus41) (plus41 2) (plus41 3 4) (plus41 3 4 5 6)])
(println [((fn [& args] args)) ((fn [& args] args) nil false)])
(println ((fn step [n & xs] (if (= n 0) xs (recur (- n 1) xs))) 100000 1 2))
(println ((fn local [n] (if (= n 0) 42 ((fn [] (local (- n 1)))))) 8))
(println ((fn [n & xs] (if (= n 0) xs (recur 0 [42]))) 1 2))
"""
want = """[:zero [:one 1] [:more 1 (2 3)]]
[42 43 [41 3 4 nil] [41 3 4 (5 6)]]
[nil (nil false)]
(1 2)
42
[42]
"""
bad = """
((fn ([x] x) ([x y] x)))
(fn ([x] x) ([y] y))
(fn ([x y] x) ([x & y] x))
(fn [x &] x)
(fn [x & y z] x)
(fn ([x & xs] x) ([a b & ys] b))
(fn [x & xs] (recur x))
(+ 40 2)
"""
if os.environ.get("CLOJURE_REFERENCE"):
    p = subprocess.run(["java", "-cp", os.environ["CLOJURE_REFERENCE"], "clojure.main", "-"],
                       input=program, text=True, capture_output=True, timeout=60)
    assert (p.returncode, p.stdout, p.stderr) == (0, want, ""), p
    print("Reference Clojure agreed on dispatch and variadic recur")

for tier in ("t1", "t2", "auto"):
    p = subprocess.run([binary, "--tier", tier, "/dev/stdin"], text=True,
                       input=program.replace(";;gc", "(collect-garbage)"),
                       capture_output=True, timeout=60)
    assert (p.returncode, p.stdout, p.stderr) == (0, want, ""), p
    p = subprocess.run([binary, "--tier", tier], input=bad, text=True,
                       capture_output=True, timeout=30)
    assert (p.returncode, p.stdout, p.stderr.count("<stdin>:")) == (0, "42\n", 7), p
    for message in ("no function body", "duplicate function arity", "fixed arity exceeds",
                    "one binding after &", "multiple variadic", "wrong recur arity"):
        assert message in p.stderr, p
    print(f"{tier}: arity dispatch, captured named functions, recur and recovery passed")

compare("""
(println [(#(+ 40 2)) (#(+ % %1) 21) (#(- %3 %1) 1 :ignored 43)])
(println [(#(vector % %& %2) 1 2 3 4) (#(vec %&)) (#(vec %&) nil false)])
(println (let [% 40] (map #(+ % 1) [1 2 3])))
(println (#(get {:x [%1 %2]} :x) 1 2))
(println (#(apply + %&) 20 22))
""", """[42 42 42]
[[1 (3 4) 2] [] [nil false]]
(2 3 4)
[1 2]
42
""", "anonymous function arguments, omitted positions and rest arguments")

for invalid, message in (("#(inc %x)", "argument literal"), ("#(map #(+ % 1) %)", "nested")):
    p = subprocess.run([binary, "-"], input=invalid, text=True, capture_output=True, timeout=30)
    assert p.returncode == 1 and message in p.stderr and "<stdin>:1:" in p.stderr, p

compare("""
(defn branches ([] :empty) ([x] [:one x]) ([x & xs] [x (first xs)]))
(prn [(apply branches nil) (apply branches [42]) (apply branches 1 (range))])
(prn (apply (fn [& args] (first args)) (range)))
(prn (apply (fn step [n & xs] (if (= n 0) (first xs) (step 0 42))) 1 (range)))
(prn (apply (fn [a b & xs] [a b (take 2 xs)]) 1 2 3 (range)))
(def marked (with-meta branches {:key :value}))
;;gc
(prn [(apply marked (range)) (apply #'branches (range))])
(prn (try (apply (fn [& xs] (first xs))
                 (cons 42 (lazy-seq (throw (ex-info "lookahead" {})))))
          (catch Exception e :lookahead)))
(prn (apply (fn [& xs] (first xs))
            (cons 42 (cons 43 (lazy-seq (throw (ex-info "read past second" {})))))))
""", """[:empty [:one 42] [1 0]]
0
42
[1 2 (3 0)]
[[0 1] [0 1]]
:lookahead
42
""", "lazy apply, variadic arity selection, metadata, Vars and named recursion")

compare("""
(def calls (atom []))
(defn checked
  "Only returns positive values."
  {:example 42}
  ([x] {:pre [(pos? x)]} (swap! calls conj x) x)
  ([x y] {:post [(pos? %)]} (swap! calls conj [x y]) (- x y))
  {:more true})
(prn [(:doc (meta #'checked)) (:example (meta #'checked)) (:more (meta #'checked))
      (:arglists (meta #'checked))])
(prn [(checked 3) (checked 4 1)
      (try (checked 0) (catch Exception e :wrong) (catch AssertionError e :pre))
      (try (checked 2 3) (catch Throwable e :post)) @calls])
(prn [((fn [x] {:answer x}) 42)
      ((fn [[x]] {:pre [(some? x)] :post [(= % x)]} x) [false])
      ((fn [x] {:pre [(<= 0 x)]} (if (pos? x) (recur (dec x)) x)) 2)])
""", """["Only returns positive values." 42 true ([x] [x y])]
[3 3 :pre :post [3 [4 1] [2 3]]]
[{:answer 42} false 0]
""", "defn documentation, attributes, argument lists and per-arity contracts")

compare("""
(defmacro env-count [] (count &env))
(prn (letfn [(f [x] (env-count)) (g [] (env-count))] [(env-count) (f 1) (g)]))
(prn (macroexpand-1 '(letfn [(f [x] (g x)) (g [x] x)] (f :ok))))
(defn pair [tag]
  (letfn [(left [n] (if (zero? n) [:left tag] (right (dec n))))
          (right [n] (if (zero? n) [:right tag] (left (dec n))))]
    [left right]))
(def p (pair 7))
(def q (pair 9))
;;gc
(prn [((first p) 5) ((second q) 5) ((second p) 4)])
(prn (letfn [(self [] self) (other [] self)] [(identical? self (self)) (identical? self (other))]))
(prn (letfn [(f [f] f) (g ([] :zero) ([n] (if (zero? n) (g) (recur (dec n)))))]
       [(f :arg) (g 5000) (letfn [(f [] (g))] (f))]))
(prn (letfn [(foo [x & xs] [x (first xs)])] (apply foo (range))))
""", """[2 3 2]
(letfn* [f (clojure.core/fn f [x] (g x)) g (clojure.core/fn g [x] x)] (f :ok))
[[:right 7] [:left 9] [:right 7]]
[true true]
[:arg :zero :zero]
[0 1]
""", "letfn expansion, forward references, captured siblings, shadowing and variadic apply")
