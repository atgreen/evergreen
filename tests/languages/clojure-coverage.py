# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Inventory pinned Clojure and run portable behavioral probes on native hosts."""
import argparse
from collections import Counter, defaultdict
import csv
from hashlib import sha256
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
from zipfile import ZipFile

from accept import jars, reference_jar
from clojure_reference import binary

INVENTORY = "25fcdb02ea9af7ffe4825a73f3da8c15ade1346e0e82457697957a5921469ab2"
PROBE_DIGEST = "ff4fb875879944231e4287e998c3753d818c86f22a96e87a3ea6d0c7dd8d55f1"

# (namespace/name, declared arity, expression). Each probe runs in a fresh
# process. Keep the reference's output simple, ordered and deterministic.
PROBES = [
    ("reader/anonymous", "-", "(#(+ % %2) 40 2)"),
    ("reader/discard", "-", "[1 #_2 3]"),
    ("reader/character", "-", r'(= \a (first "a"))'),
    ("special/loop", "-", "(loop [i 0] (if (= i 42) i (recur (inc i))))"),
    ("clojure.core/+", "2", "(+ 2147483647 1)"),
    ("clojure.core/if-some", "2", "(if-some [x false] x)"),
    ("clojure.core/->", "1+", "(-> 40 inc inc)"),
    ("clojure.core/cond->", "1+", "(cond-> 40 false dec true (+ 2))"),
    ("clojure.core/assoc-in", "3", "(assoc-in {} [:a 0] 42)"),
    ("clojure.core/get-in", "3", "(get-in {:a [nil]} [:a 0] :missing)"),
    ("clojure.core/update-in", "3+", "(update-in {:a [40]} [:a 0] + 1 1)"),
    ("clojure.core/reduce", "2", "(reduce + (take 4 (range)))"),
    ("clojure.core/into", "3", "(into [] (map inc) [1 2 3])"),
    ("clojure.core/for", "2", "(vec (for [x (range 4) :when (odd? x)] (* x x)))"),
    ("clojure.core/partition", "2", "(vec (partition 2 (range 5)))"),
    ("clojure.core/some", "2", "(some #{42} [10 42])"),
    ("clojure.core/group-by", "2", "(get (group-by even? [1 2 3]) false)"),
    ("clojure.core/deref", "1", "(deref (atom 42))"),
    ("clojure.string/blank?", "1", '(clojure.string/blank? "　")'),
    ("clojure.string/trim", "1", '(clojure.string/trim " Ada ")'),
    ("clojure.string/join", "1", '(clojure.string/join [1 nil 2])'),
    ("clojure.string/join", "2", '(clojure.string/join "|" ["a" nil "b"])'),
    ("clojure.string/index-of", "3", '(clojure.string/index-of "abcabc" "bc" 2)'),
    ("clojure.string/split-lines", "1", r'(clojure.string/split-lines "a\r\nb\n")'),
    ("clojure.string/replace", "3", '(clojure.string/replace "abcabc" "bc" "d")'),
    ("clojure.set/union", "2", "(= #{1 2 3} (clojure.set/union #{1 2} #{2 3}))"),
    ("clojure.walk/keywordize-keys", "1", '(clojure.walk/keywordize-keys {"a" 42})'),
    ("clojure.edn/read-string", "1", '(clojure.edn/read-string "[1 :ok]")'),
    ("clojure.core/dotimes", "1+", "(dotimes [i 0])"),
    ("clojure.core/dotimes", "1+", "(let [a (atom [])] (dotimes [i 3] (swap! a conj i)) @a)"),
    ("clojure.core/case", "1+", "(try (case :x) (catch Throwable e :missing))"),
    ("clojure.core/case", "1+", "(case :b (:a :b) :found :other)"),
    ("clojure.core/every?", "2", "(every? even? [2 4 6])"),
    ("clojure.core/not-every?", "2", "(not-every? even? [2 3])"),
    ("clojure.core/complement", "1", "(mapv (complement :done) [{} {:done 0}])"),
    ("clojure.core/partial", "1", "(partial :key)"),
    ("clojure.core/partial", "2", "((partial + 40) 2)"),
    ("clojure.core/partial", "3", "((partial vector 1 2) 3)"),
    ("clojure.core/partial", "4", "((partial vector 1 2 3))"),
    ("clojure.core/partial", "4+", "((partial vector 1 2 3 4) 5 6)"),
    ("clojure.core/juxt", "1", "((juxt inc) 41)"),
    ("clojure.core/juxt", "2", "((juxt :x :y) {:x 42})"),
    ("clojure.core/juxt", "3", "((juxt str min max) 4 2 1 3)"),
    ("clojure.core/juxt", "3+", "((juxt + * min max) 1 2 3 4)"),
    ("clojure.core/juxt", "1", "(try ((juxt nil)) (catch Throwable e :invalid))"),
    ("clojure.core/min", "1", "(min :only)"),
    ("clojure.core/min", "2", "(min 4 4.0)"),
    ("clojure.core/min", "2+", "(min 2 1 3)"),
    ("clojure.core/max", "1", "(max 42)"),
    ("clojure.core/max", "2", "(max 3 4)"),
    ("clojure.core/max", "2+", "(max 1 4 2 3)"),
    ("clojure.core/min-key", "2", "(min-key nil 42)"),
    ("clojure.core/min-key", "3", '(min-key count "a" "b")'),
    ("clojure.core/min-key", "3+", '(min-key count "aa" "b" "c")'),
    ("clojure.core/max-key", "2", "(max-key nil 42)"),
    ("clojure.core/max-key", "3", '(max-key count "a" "bb")'),
    ("clojure.core/max-key", "3+", '(max-key count "aa" "bb" "c")'),
    ("clojure.core/promise", "0", "(let [p (promise)] [(ifn? p) (fn? p)])"),
    ("clojure.core/deliver", "2", "(let [p (promise)] (deliver p nil) (deliver p 2) @p)"),
    ("clojure.core/assert", "1", "(assert 0)"),
    ("clojure.core/assert", "2", '(try (assert false "oops") (catch Throwable e :failed))'),
    ("clojure.core/*assert*", "-", "(binding [*assert* false] *assert*)"),
    ("clojure.core/var-set", "2", "(binding [*assert* true] (var-set #'*assert* false) *assert*)"),
    ("special/set!", "-", "(binding [*assert* true] (set! *assert* false) *assert*)"),
    ("clojure.core/parse-boolean", "1", '(mapv parse-boolean ["true" "false" "False"])'),
    ("clojure.core/parse-long", "1", '(mapv parse-long ["-42" "007" "9223372036854775808"])'),
    ("clojure.core/parse-double", "1", '(mapv parse-double ["1e3" "0x1.8p1" "0.2.3"])'),
    ("clojure.core/abs", "1", "(abs -9223372036854775808)"),
    ("clojure.core/quot", "2", "(quot -10 3)"),
    ("clojure.core/rem", "2", "(rem -10 3)"),
    ("clojure.core/mod", "2", "(mod -10 3)"),
    ("clojure.core/fnil", "2", "(update-in {} [:counts :pear] (fnil inc 0))"),
    ("clojure.core/fnil", "3", "((fnil vector 1 2) false nil nil)"),
    ("clojure.core/fnil", "4", "((fnil vector 1 2 3) nil false nil nil)"),
    ("clojure.core/some-fn", "1", "((some-fn :x) {:x false})"),
    ("clojure.core/some-fn", "2", "((some-fn :x :y) {:y 1} {:x 2})"),
    ("clojure.core/some-fn", "3", "((some-fn #{0} #{1} #{2}) 4 5 6 2)"),
    ("clojure.core/some-fn", "3+", "((some-fn :a :b :c :d) {} {} {} {:d 1} {:a 2})"),
    ("clojure.core/every-pred", "1", "((every-pred nil))"),
    ("clojure.core/every-pred", "2", "((every-pred number? pos?) 2 3 5)"),
    ("clojure.core/every-pred", "3", "((every-pred number? pos? even?) 2 4 6 7)"),
    ("clojure.core/every-pred", "3+", "((every-pred :a :b :c :d) {:a 0 :b 1 :c 2 :d false})"),
    ("clojure.core/constantly", "1", "(apply (constantly :ok) (range 1000))"),
    ("clojure.core/cycle", "1", "(take 5 (cycle [nil false]))"),
    ("clojure.core/reduce-kv", "3", "(reduce-kv (fn [a k v] (conj a [k v])) [] [false nil :x])"),
    ("clojure.core/comment", "0+", "(comment (inc missing-name))"),
    ("clojure.core/list*", "1", "(list* [[1] [2]])"),
    ("clojure.core/list*", "2", "(list* nil [1 2])"),
    ("clojure.core/list*", "3", "(list* :a :b nil)"),
    ("clojure.core/list*", "4", "(list* 1 2 3 [4 5])"),
    ("clojure.core/list*", "4+", "(list* 1 2 3 4 5 [6 7])"),
    ("clojure.core/tree-seq", "3", "(tree-seq vector? seq [1 [2 3]])"),
    ("clojure.core/flatten", "1", "(flatten [nil [] [1 false] {:k 1}])"),
    ("clojure.core/rand", "0", "(let [n (rand)] (and (double? n) (<= 0 n) (< n 1)))"),
    ("clojure.core/rand", "1", "(rand 0)"),
    ("clojure.core/rand-int", "1", "(rand-int 1)"),
    ("clojure.core/rand-nth", "1", "(rand-nth [false])"),
    ("clojure.core/random-sample", "1", "(into [] (random-sample 0) [1 2])"),
    ("clojure.core/random-sample", "2", "(random-sample 1 [nil 0 false])"),
    ("clojure.core/atom", "1", "@(atom false)"),
    ("clojure.core/atom", "1+", "(meta (atom 2 :meta {:id 1} :validator even?))"),
    ("clojure.core/swap!", "2", "(swap! (atom 41) inc)"),
    ("clojure.core/swap!", "3", "(swap! (atom 40) + 2)"),
    ("clojure.core/swap!", "4", "(swap! (atom 37) + 2 3)"),
    ("clojure.core/swap!", "4+", "(swap! (atom 1) + 2 3 4 5)"),
    ("clojure.core/swap-vals!", "2", "(swap-vals! (atom 41) inc)"),
    ("clojure.core/swap-vals!", "3", "(swap-vals! (atom 40) + 2)"),
    ("clojure.core/swap-vals!", "4", "(swap-vals! (atom 37) + 2 3)"),
    ("clojure.core/swap-vals!", "4+", "(swap-vals! (atom 1) + 2 3 4 5)"),
    ("clojure.core/reset!", "2", "(reset! (atom 0) nil)"),
    ("clojure.core/reset-vals!", "2", "(reset-vals! (atom nil) false)"),
    ("clojure.core/compare-and-set!", "3", "(let [a (atom nil)] [(compare-and-set! a nil false) (compare-and-set! a nil 2) @a])"),
    ("clojure.core/set-validator!", "2", "(let [a (atom 2)] (set-validator! a even?) (= even? (get-validator a)))"),
    ("clojure.core/get-validator", "1", "(get-validator (atom 42))"),
    ("clojure.core/add-watch", "3", "(let [a (atom 1) b (atom nil)] (add-watch a :k (fn [k _ x y] (reset! b [k x y]))) (swap! a inc) @b)"),
    ("clojure.core/remove-watch", "2", "(let [a (atom 1)] (= a (remove-watch a :missing)))"),
    ("clojure.core/ref", "1", "@(ref 42)"),
    ("clojure.core/ref", "1+", "(meta (ref 2 :meta {:id 1} :validator even?))"),
    ("clojure.core/ref-set", "2", "(let [r (ref 1)] (dosync (ref-set r 42)) @r)"),
    ("clojure.core/alter", "2+", "(let [r (ref 40)] (dosync (alter r + 2)))"),
    ("clojure.core/ensure", "1", "(let [r (ref :v)] (dosync (ensure r)))"),
    ("clojure.core/dosync", "0+", "(dosync (dosync :nested))"),
    ("clojure.core/agent", "1+", "@(agent 42 :validator even?)"),
    ("clojure.core/apply", "2", "(apply vector [1 2])"),
    ("clojure.core/apply", "3", "(apply vector 1 [2 3])"),
    ("clojure.core/apply", "4", "(apply vector 1 2 [3])"),
    ("clojure.core/apply", "5", "(apply vector 1 2 3 [4])"),
    ("clojure.core/apply", "5+", "(apply vector 1 2 3 4 5 [6 7])"),
    ("clojure.core/reduced", "1", "@(reduced false)"),
    ("clojure.core/reduced?", "1", "(reduced? (reduced nil))"),
    ("clojure.core/ensure-reduced", "1", "(let [r (reduced 1)] (identical? r (ensure-reduced r)))"),
    ("clojure.core/unreduced", "1", "(unreduced (reduced :done))"),
    ("clojure.core/keep", "1", "(into [] (keep :v) [{:v false} {} {:v 42}])"),
    ("clojure.core/keep", "2", "(keep identity [nil false 42])"),
    ("clojure.core/keep-indexed", "1", "(into [] (keep-indexed #(when %2 %1)) [nil :a false :b])"),
    ("clojure.core/keep-indexed", "2", "(keep-indexed #(when (odd? %1) %2) [1 false 3 4])"),
    ("clojure.core/map-indexed", "1", "(let [xf (map-indexed vector)] [(into [] xf [:a]) (into [] xf [:b])])"),
    ("clojure.core/map-indexed", "2", "(map-indexed vector [nil false])"),
    ("clojure.core/nthnext", "2", "[(nthnext [1 2] 0) (nthnext [1 2] 2)]"),
    ("clojure.core/nthrest", "2", "[(nthrest [1 2] 0) (nthrest [1 2] 2)]"),
    ("clojure.core/ffirst", "1", "(ffirst (partition-all 2 [:a :b :c]))"),
    ("clojure.core/fnext", "1", "(fnext [nil false])"),
    ("clojure.core/nfirst", "1", "(nfirst {:a false})"),
    ("clojure.core/nnext", "1", "(take 3 (nnext (range)))"),
    ("clojure.core/partition", "3", "(partition 2N 1N (range 4))"),
    ("clojure.core/partition", "4", "(partition 3 2 [:pad] [1 2 3 4])"),
    ("clojure.core/partition-all", "1", "(into [] (partition-all 2N) [1 2 3])"),
    ("clojure.core/partition-all", "2", "(partition-all 2 [false nil 1])"),
    ("clojure.core/partition-all", "3", "(partition-all 2 3 (range 5))"),
    ("clojure.core/partition-by", "1", "(into [] (partition-by odd?) [1 3 4 5])"),
    ("clojure.core/partition-by", "2", "(partition-by identity [nil nil false false nil])"),
    ("clojure.core/partitionv", "2", "(partitionv 2N [1 2 3])"),
    ("clojure.core/partitionv", "3", "(partitionv 2 1 [1 2 3])"),
    ("clojure.core/partitionv", "4", "(partitionv 2 2 [false] [1 2 3])"),
    ("clojure.core/partitionv-all", "1", "(into [] (partitionv-all 2) [1 2 3])"),
    ("clojure.core/partitionv-all", "2", "(partitionv-all 2 (range 3))"),
    ("clojure.core/partitionv-all", "3", "(partitionv-all 2 3 (range 4))"),
    ("reader/regex", "-", r'(str #"\d+")'),
    ("clojure.core/re-pattern", "1", r'(re-find (re-pattern "a\\.b") "a.b")'),
    ("clojure.core/re-matcher", "2", r'(re-find (re-matcher #"\d+" "ab42"))'),
    ("clojure.core/re-groups", "1", r'(let [m (re-matcher #"(a)?b" "b")] (re-find m) (re-groups m))'),
    ("clojure.core/re-find", "1", r'(let [m (re-matcher #"a" "aba")] [(re-find m) (re-find m) (re-find m)])'),
    ("clojure.core/re-find", "2", r'(re-find #"<(.+?)>" "<a><b>")'),
    ("clojure.core/re-matches", "2", r'(re-matches #"a|ab" "ab")'),
    ("clojure.core/re-seq", "2", r'(vec (re-seq #"(\d+)" "a21b42"))'),
    ("clojure.string/split", "2", r'(clojure.string/split "CamelCase" #"(?=[A-Z])")'),
    ("clojure.string/split", "3", r'(clojure.string/split "a::b:" #":" -1)'),
    ("clojure.string/replace", "3", r'(clojure.string/replace "a1 b2" #"(\w)(\d)" "$2$1")'),
    ("clojure.string/replace-first", "3", r'(clojure.string/replace-first "aba" #"a" (constantly "$0"))'),
    ("clojure.string/escape", "2", r'(clojure.string/escape "a&b" {\& "&amp;"})'),
    ("clojure.string/re-quote-replacement", "1", r'(clojure.string/re-quote-replacement "$1\\")'),
    ("clojure.core/ident?", "1", "(mapv ident? [:a 'a nil 1])"),
    ("clojure.core/simple-ident?", "1", "(mapv simple-ident? [:/ '/ ::x])"),
    ("clojure.core/qualified-ident?", "1", "(mapv qualified-ident? [:a/b 'a/b :b])"),
    ("clojure.core/simple-keyword?", "1", "(mapv simple-keyword? [:a :b/c 'a])"),
    ("clojure.core/qualified-keyword?", "1", "(mapv qualified-keyword? [::a :a 'b/c])"),
    ("clojure.core/simple-symbol?", "1", "(mapv simple-symbol? ['x 'a/x :x])"),
    ("clojure.core/qualified-symbol?", "1", "(qualified-symbol? (with-meta 'a/b {}))"),
    ("clojure.core/symbol", "1", '(symbol (keyword "a" "b"))'),
    ("clojure.core/symbol", "2", '(= (symbol nil "x/y") (symbol "x/y"))'),
    ("clojure.core/keyword", "1", '(keyword (symbol "a" "b"))'),
    ("clojure.core/keyword", "2", '(count (set [(keyword nil "x/y") :x/y]))'),
    ("clojure.core/name", "1", '(name (symbol nil "x/y"))'),
    ("clojure.core/namespace", "1", '(namespace (keyword "x/y" "z"))'),
    ("clojure.core/take-while", "1", "(into [] (take-while pos?) [2 1 0 3])"),
    ("clojure.core/take-while", "2", "(vec (take-while #(< % 4) (range)))"),
    ("clojure.core/take-nth", "1", "(into [] (take-nth -2) (range 7))"),
    ("clojure.core/take-nth", "2", "(take 3 (take-nth 4 (range)))"),
    ("clojure.core/take-last", "2", "(take-last 2 [1 nil false])"),
    ("clojure.core/butlast", "1", "(butlast [nil 2 3])"),
    ("clojure.core/not-empty", "1", '(mapv not-empty [nil "" [] [false] [nil]])'),
    ("clojure.core/nth", "2", '(let [m (re-matcher #"(a)b" "ab")] (re-find m) (nth m 1))'),
    ("clojure.core/nth", "3", '(let [m (re-matcher #"(a)?b" "b")] (re-find m) [(nth m 1 :no) (nth m 2 :no)])'),
    ("clojure.core/distinct", "0", "(into [] (distinct) [nil nil false false 1 1])"),
    ("clojure.core/distinct", "1", "(vec (distinct [3 1 2 1 3]))"),
    ("clojure.core/subs", "2", '(subs "hello" 2)'),
    ("clojure.core/subs", "3", '(subs "a😀b" 1 3)'),
    ("clojure.core/gensym", "0", r'(boolean (re-matches #"G__\d+" (name (gensym))))'),
    ("clojure.core/gensym", "1", r'(boolean (re-matches #"tmp\d+" (name (gensym "tmp"))))'),
    ("clojure.core/num", "1", "(mapv num [nil 1 1/3 1.0 2.0M 3N])"),
    ("clojure.core/biginteger", "1", '(biginteger "12345678901234567890")'),
    ("clojure.core/numerator", "1", "(numerator -6/8)"),
    ("clojure.core/denominator", "1", "(denominator -6/8)"),
    ("clojure.core/rationalize", "1", "(mapv rationalize [1.1 1.5M 1N 1/2])"),
    ("clojure.core/make-hierarchy", "0", "(count (make-hierarchy))"),
    ("clojure.core/derive", "2", "(do (derive ::dog ::pet) (isa? ::dog ::pet))"),
    ("clojure.core/derive", "3", "(parents (derive (make-hierarchy) :dog :pet) :dog)"),
    ("clojure.core/underive", "2", "(do (derive ::dog ::pet) (underive ::dog ::pet) (isa? ::dog ::pet))"),
    ("clojure.core/underive", "3", "(= (make-hierarchy) (underive (derive (make-hierarchy) :d :p) :d :p))"),
    ("clojure.core/isa?", "2", "(isa? [String] [Object])"),
    ("clojure.core/isa?", "3", "(isa? (derive (make-hierarchy) :b :a) [:b :c] [:a :c])"),
    ("clojure.core/parents", "1", "(do (derive ::a ::b) (= #{::b} (parents ::a)))"),
    ("clojure.core/parents", "2", "(parents (make-hierarchy) :a)"),
    ("clojure.core/ancestors", "1", "(contains? (ancestors Long) Number)"),
    ("clojure.core/ancestors", "2", "(ancestors (derive (make-hierarchy) :a :b) :a)"),
    ("clojure.core/descendants", "1", "(do (derive ::a ::b) (= #{::a} (descendants ::b)))"),
    ("clojure.core/descendants", "2", "(descendants (derive (make-hierarchy) :a :b) :b)"),
    ("clojure.core/*ns*", "-", "(binding [*ns* (the-ns 'clojure.core)] (ns-name *ns*))"),
    ("clojure.core/ns-name", "1", "(ns-name *ns*)"),
    ("clojure.core/find-ns", "1", "(identical? *ns* (find-ns 'user))"),
    ("clojure.core/the-ns", "1", "(ns-name (the-ns 'clojure.core))"),
    ("clojure.core/associative?", "1", "(mapv associative? [nil false [] {} #{} '()])"),
    ("clojure.core/instance?", "2", "(instance? clojure.lang.Associative [1 2])"),
    ("clojure.core/defmulti", "4+", '(do (defmulti greet "say hi" {:tagged true} :lang) (:tagged (meta (var greet))))'),
    ("clojure.core/defmethod", "2+", "(do (defmulti greet :lang) (defmethod greet :en [m] (:name m)) (greet {:lang :en :name :ada}))"),
    ("clojure.core/get-method", "2", "(do (defmulti label identity) (defmethod label :default [_] :other) ((get-method label :x) :x))"),
    ("clojure.core/methods", "1", "(do (defmulti tag identity) (defmethod tag :a [x] x) (contains? (methods tag) :a))"),
    ("clojure.core/prefer-method", "3", "(do (defmulti pick identity) (identical? pick (prefer-method pick :x :y)))"),
    ("clojure.core/prefers", "1", "(do (defmulti choose identity) (prefer-method choose :a :b) (prefers choose))"),
    ("clojure.core/remove-method", "2", "(do (defmulti show identity) (defmethod show nil [_] 1) (remove-method show nil) (get-method show nil))"),
    ("clojure.core/remove-all-methods", "1", "(do (defmulti all identity) (defmethod all :k [_] 1) (remove-all-methods all) (methods all))"),
    ("clojure.core/interleave", "0", "(interleave)"),
    ("clojure.core/interleave", "1", "(interleave [1 2])"),
    ("clojure.core/interleave", "2", "(interleave (range) [:a :b])"),
    ("clojure.core/interleave", "2+", "(interleave [:a] [nil 2] [false])"),
    ("clojure.core/interpose", "1", "(into [] (comp (interpose :sep) (take 2)) [1 2 3])"),
    ("clojure.core/interpose", "2", "(interpose nil [1 2 3])"),
    ("clojure.core/subvec", "2", "(subvec [1 2 3] 1)"),
    ("clojure.core/subvec", "3", "(subvec [10 20 30 40] 1 3)"),
    ("clojure.core/seqable?", "1", "(mapv seqable? [nil 1 [] (range) (object-array 1)])"),
    ("clojure.core/counted?", "1", "(mapv counted? [nil (range 4) (range 2147483648) (repeat 3 1)])"),
    ("clojure.core/reversible?", "1", "(mapv reversible? [[] (seq [1]) (sorted-set 1) #{1}])"),
    ("clojure.core/condp", "2+", "(condp get :n {:n 41} :>> inc :missing)"),
    ("clojure.core/condp", "2+", "(try (condp = 1) (catch Throwable e :missing))"),
    ("clojure.core/defonce", "2", "(do (defonce state false) (defonce state :again) state)"),
    ("clojure.core/bound-fn", "0+", "(do (def ^:dynamic *id* 0) ((binding [*id* 42] (bound-fn [] *id*))))"),
    ("clojure.core/bound-fn*", "1", "(do (def ^:dynamic *x* 1) (let [f (binding [*x* 7] (bound-fn* #(+ *x* %)))] (f 2)))"),
    ("clojure.core/update-keys", "2", "(update-keys {:a 1} name)"),
    ("clojure.core/update-vals", "2", "(update-vals {:a 1} inc)"),
    ("clojure.core/uuid?", "1", "(uuid? #uuid \"01234567-89ab-cdef-0123-456789abcdef\")"),
    ("clojure.core/parse-uuid", "1", "(parse-uuid \"0-0-0-0-0\")"),
    ("clojure.core/random-uuid", "0", "(let [u (random-uuid)] (and (uuid? u) (= u (parse-uuid (str u)))))"),
    ("clojure.core/special-symbol?", "1", "(mapv special-symbol? '[if let let* clojure.core/if])"),
    ("clojure.core/test", "1", "(do (defn checked {:test (fn [] 42)} []) (test #'checked))"),
    ("clojure.core/ns-interns", "1", "(do (def ^:private hidden 1) (identical? #'hidden (get (ns-interns *ns*) 'hidden)))"),
    ("clojure.core/ns-publics", "1", "(do (def ^:private hidden 1) (contains? (ns-publics 'user) 'hidden))"),
    ("clojure.core/with-redefs", "1+", "(do (def answer 42) [(with-redefs [answer 0] answer) answer])"),
    ("clojure.core/with-redefs", "1+", "(with-redefs [])"),
    ("clojure.core/with-redefs-fn", "2", "(do (def answer 1) [(with-redefs-fn {#'answer nil} (fn [] answer)) answer])"),
    ("clojure.core/create-ns", "1", "(ns-name (create-ns 'trial.runtime))"),
    ("clojure.core/intern", "2", "(bound? (intern (create-ns 'trial.runtime) 'answer))"),
    ("clojure.core/intern", "3", "(var-get (intern (create-ns 'trial.runtime) 'answer 42))"),
    ("clojure.core/locking", "1+", "(locking (atom nil))"),
    ("clojure.core/locking", "1+", "(let [lock (atom nil)] (locking lock (locking lock :ok)))"),
    ("clojure.core/pmap", "2", "(vec (pmap inc [1 2 3]))"),
    ("clojure.core/pmap", "2+", "(vec (pmap + (range) [4 5]))"),
    ("clojure.core/pcalls", "0+", "(pcalls)"),
    ("clojure.core/pcalls", "0+", "(vec (pcalls (fn [] nil) (fn [] false)))"),
    ("clojure.core/pvalues", "0+", "(pvalues)"),
    ("clojure.core/pvalues", "0+", "(vec (pvalues (+ 1 2) (* 2 3)))"),
    ("clojure.core/inst?", "1", "(inst? #inst \"1970-01-01T00:00:00Z\")"),
    ("clojure.core/inst-ms", "1", "(inst-ms #inst \"1969-12-31T23:59:59.999Z\")"),
    ("clojure.core/inst-ms*", "1", "(inst-ms* #inst \"1970-01-01T01:00:00+01:00\")"),
    ("clojure.core/shuffle", "1", "(let [xs [nil false 1 1]] (= (frequencies xs) (frequencies (shuffle xs))))"),
    ("clojure.core/format", "1+", "(format \"100%%\")"),
    ("clojure.core/format", "1+", "(format \"%2$s %1$04d %<x %3$.2f\" 42 \"Ada\" 1.25)"),
    ("clojure.core/printf", "1+", "(with-out-str (printf \"OK\"))"),
    ("clojure.core/printf", "1+", "(with-out-str (prn (printf \"%s=%d%n\" \"answer\" 42)))"),
    ("clojure.core/with-in-str", "1+", "(with-in-str \"\")"),
    ("clojure.core/with-in-str", "1+", "(with-in-str \"outer\" [(with-in-str \"inner\" (read-line)) (read-line)])"),
    ("clojure.core/read-line", "0", "(with-in-str \"雪\\r\\n\\nlast\" (vec (repeatedly 4 read-line)))"),
    ("clojure.core/slurp", "1+", "(with-in-str \"雪\\r\\nlast\" (slurp *in*))"),
    ("clojure.core/spit", "2+", "(let [p \"plain.txt\"] [(spit p :ok) (slurp p)])"),
    ("clojure.core/spit", "2+", "(let [p \"append.txt\"] (spit p \"雪\") [(spit p \"!\" :append true) (slurp p)])"),
    ("clojure.core/slurp", "1+", "(let [p \"utf8.txt\"] (spit p \"é雪\" :encoding \"UTF-8\") (slurp p :encoding \"UTF-8\"))"),
    ("clojure.java.io/delete-file", "1+", "(let [p \"delete.txt\"] (spit p \"x\") [(clojure.java.io/delete-file p) (clojure.java.io/delete-file p true)])"),
    ("clojure.core/with-open", "1+", "(with-open [])"),
    ("clojure.core/with-open", "1+", "(let [xs (atom []) f (fn [n] (reify java.io.Closeable (close [_] (swap! xs conj n))))] [(with-open [a (f 1) b (f 2)] :ok) @xs])"),
    ("clojure.java.io/reader", "1+", "(do (spit \"lines\" \"1\\n\\n雪\") (with-open [r (clojure.java.io/reader \"lines\")] (vec (line-seq r))))"),
    ("clojure.java.io/writer", "1+", "(do (with-open [w (clojure.java.io/writer \"out\" :encoding \"UTF-8\")] (binding [*out* w] (print \"雪\"))) (slurp \"out\"))"),
    ("clojure.core/line-seq", "1", "(do (require 'clojure.java.io) (spit \"lines\" \"a\\r\\nb\\rc\") (with-open [r (clojure.java.io/reader \"lines\")] (vec (line-seq r))))"),
    ("clojure.core/require", "0+", "(try (require) (catch Throwable e :missing))"),
    ("clojure.core/require", "0+", "(let [library 'clojure.string] (require library 'clojure.set))"),
    ("clojure.core/ex-info", "2", "(let [e (ex-info nil nil)] [(ex-message e) (ex-data e)])"),
    ("clojure.core/ex-info", "3", "(let [e (ex-info \"outer\" {:x 42} (ex-info \"inner\" {}))] [(ex-message e) (ex-message (ex-cause e)) (ex-data e)])"),
    ("clojure.core/ex-data", "1", "(mapv ex-data [nil (ex-info \"e\" {:key false})])"),
    ("clojure.core/ex-message", "1", "(mapv ex-message [(Exception.) (Exception. \"\") (RuntimeException. \"oops\") nil])"),
    ("clojure.core/ex-cause", "1", "(let [x (Exception. \"x\")] (identical? x (ex-cause (Exception. \"y\" x))))"),
    ("clojure.core/with-precision", "1+", "(with-precision 2)"),
    ("clojure.core/with-precision", "1+", "(with-precision 3 (/ 1M 3M))"),
    ("clojure.core/with-precision", "1+", "(with-precision 2 :rounding HALF_EVEN [(* 1.25M 1M) (* 1.35M 1M)])"),
    ("clojure.core/*math-context*", "-", "[(nil? *math-context*) (with-precision 4 (str *math-context*)) (nil? *math-context*)]"),
    ("clojure.edn/read-string", "2", "(clojure.edn/read-string {:eof :done} \" ;empty\")"),
    ("clojure.edn/read-string", "2", "(try (clojure.edn/read-string {} \" \") (catch Throwable e :bad))"),
    ("clojure.edn/read-string", "1", "(let [m (clojure.edn/read-string \"#:demo{:k 42 :_/x 1}\")] [(:demo/k m) (:x m)])"),
    ("reader/namespaced-map", "-", "(= #::{:k 42} {:user/k 42})"),
    ("clojure.edn/read", "0", "(with-in-str \"42\" (clojure.edn/read))"),
    ("clojure.edn/read", "1", "(with-in-str \"false\" (clojure.edn/read *in*))"),
    ("clojure.edn/read", "2", "(with-in-str \"\" (clojure.edn/read {:eof :end} *in*))"),
    ("clojure.core/*print-namespace-maps*", "-", "[(pr-str {:demo/x 1}) (binding [*print-namespace-maps* false] (pr-str {:demo/x 1}))]"),
    ("clojure.core/resolve", "1", "[(= #'inc (resolve 'inc)) (resolve 'unbound-symbol)]"),
    ("clojure.core/resolve", "2", "[(resolve '{inc nil} 'inc) (= #'inc (resolve {} 'inc))]"),
    ("clojure.core/ns-resolve", "2", "(= #'inc (ns-resolve 'clojure.core 'inc))"),
    ("clojure.core/ns-resolve", "3", "(ns-resolve *ns* '{inc false} 'inc)"),
    ("clojure.core/find-var", "1", "[(= #'inc (find-var 'clojure.core/inc)) (find-var 'clojure.core/missing)]"),
    ("clojure.core/eval", "1", "(= #'inc (eval (list 'quote #'inc)))"),
    ("clojure.core/let", "1+", "(let [{:person/keys [age] :or {age 0}} {:person/age 25}] age)"),
    ("clojure.core/fn", "0+", "((fn [& {:planet/syms [name]}] name) {'planet/name \"Mars\"})"),
    ("clojure.core/add-tap", "1", "(let [p (promise) f #(deliver p %)] [(add-tap f) (tap> 42) (deref p 5000 :timeout) (remove-tap f)])"),
    ("clojure.core/remove-tap", "1", "(let [f identity] [(add-tap f) (remove-tap f) (remove-tap f)])"),
    ("clojure.core/tap>", "1", "(let [p (promise) f #(deliver p [%])] (add-tap f) [(tap> nil) (deref p 5000 :timeout) (remove-tap f)])"),
    ("clojure.core/float", "1", "[(NaN? (float ##NaN)) (try (float ##Inf) (catch Throwable e :range)) (float -1e-60)]"),
    ("clojure.core/double", "1", "[(NaN? (double (float ##NaN))) (double 1/2)]"),
    ("clojure.core/float-array", "1", "(vec (float-array [##Inf ##-Inf ##NaN 1e40]))"),
    ("clojure.core/float-array", "2", "(vec (float-array 2 1.00000005960464477539062500001M))"),
    ("clojure.core/read-string", "1", "(read-string \"(+ 20 22)\")"),
    ("clojure.core/read-string", "2", "(read-string {:read-cond :allow :features #{:phone}} \"[#?(:phone 1 :default 2)]\")"),
    ("clojure.core/read", "0", "(with-in-str \"1 [2]\" [(read) (read)])"),
    ("clojure.core/read", "1", "(with-in-str \"#_1 2\" (read *in*))"),
    ("clojure.core/read", "2", "(with-in-str \"nil\" [(read {} *in*) (read {:eof false} *in*)])"),
    ("clojure.core/read", "3", "(with-in-str \"\" (read *in* false :end))"),
    ("clojure.core/read", "4", "(with-in-str \"42\" (read *in* true :end false))"),
    ("clojure.core/int", "1", "[(int 3/2) (int -1.9) (get [:a :b] (int 1)) (apply int [2147483647.1])]"),
    ("clojure.core/int-array", "1", "(vec (int-array [4294967297 -2.9]))"),
    ("clojure.core/int-array", "2", "(let [a (int-array 3 [1 2])] (aset a 2 42) (vec a))"),
    ("clojure.core/reader-conditional", "2", "(let [v (reader-conditional '(:mobile [1]) true)] [(:splicing? v) (:form v)])"),
    ("clojure.core/reader-conditional?", "1", "(reader-conditional? (read-string {:read-cond :preserve} \"#?(:mobile 1 :default 2)\"))"),
    ("clojure.core/tagged-literal", "2", "(let [t (tagged-literal 'demo/item {:n 42})] [(:tag t) (:form t)])"),
    ("clojure.core/tagged-literal?", "1", "(mapv tagged-literal? [nil 'demo/x (tagged-literal 'demo/x false)])"),
    ("clojure.core/boolean", "1", "(mapv boolean [nil false true 0 [] {} \"\"])"),
    ("clojure.core/boolean?", "1", "(mapv boolean? [nil false true 0 :yes])"),
    ("clojure.core/class?", "1", "(mapv class? [nil :x 1 (class 1) (class []) (class nil)])"),
    ("clojure.core/defrecord", "2+", "(let [k (defrecord Parcel [n])] [(= k (class (->Parcel 1))) (:n (map->Parcel {:n 2}))])"),
    ("clojure.core/deftype", "2+", "(let [k (deftype Token [id])] [(= k (class (->Token 1))) (.-id (->Token 2))])"),
    ("clojure.core/=", "1", "(= ##NaN)"),
    ("clojure.core/=", "2", "(= ##NaN ##NaN)"),
    ("clojure.core/=", "2+", "(= [1 2] '(1 2) (range 1 3))"),
    ("clojure.core/not=", "1", "(not= nil)"),
    ("clojure.core/not=", "2", "(not= ##NaN ##NaN)"),
    ("clojure.core/not=", "2+", "(not= :same :same :different)"),
    ("clojure.core/identical?", "2", "(let [a (atom 0)] [(identical? a a) (identical? a (atom 0))])"),
    ("clojure.core/definterface", "1+", "(class? (eval '(definterface Messenger (msg []))))"),
    ("clojure.core/proxy", "2+", "(let [s \"native\"] (str (proxy [Object] [] (toString [] s))))"),
    ("clojure.data/diff", "2", "(clojure.data/diff {:a [1 2]} {:a [1 3]})"),
    ("clojure.data/diff-similar", "2", "(clojure.data/diff-similar [1 nil] [2 nil])"),
    ("clojure.data/equality-partition", "1", "(mapv clojure.data/equality-partition [nil false :x '(1) [] {} #{1}])"),
    ("clojure.data/Diff", "-", "(mapv #(satisfies? clojure.data/Diff %) [nil 42 [] {} #{}])"),
    ("clojure.data/EqualityPartition", "-", "(mapv #(satisfies? clojure.data/EqualityPartition %) [nil \"abc\" [] {} #{}])"),
    ("clojure.zip/vector-zip", "1", "(clojure.zip/node (clojure.zip/vector-zip [10 20 30]))"),
    ("clojure.zip/seq-zip", "1", "(clojure.zip/node (clojure.zip/seq-zip '(a b)))"),
    ("clojure.zip/xml-zip", "1", "(clojure.zip/children (clojure.zip/xml-zip {:content [\"text\"]}))"),
    ("clojure.zip/zipper", "4", "(clojure.zip/node (clojure.zip/zipper vector? seq (fn [_ xs] (vec xs)) [1]))"),
    ("clojure.zip/make-node", "3", "(clojure.zip/make-node (clojure.zip/vector-zip [10 20 30]) [] '(3 4))"),
    ("clojure.zip/children", "1", "(clojure.zip/children (clojure.zip/vector-zip [10 20 30]))"),
    ("clojure.zip/node", "1", "(clojure.zip/node (-> (clojure.zip/vector-zip [10 20 30]) clojure.zip/down clojure.zip/right))"),
    ("clojure.zip/up", "1", "(clojure.zip/node (clojure.zip/up (-> (clojure.zip/vector-zip [10 20 30]) clojure.zip/down clojure.zip/right)))"),
    ("clojure.zip/down", "1", "(clojure.zip/node (clojure.zip/down (clojure.zip/vector-zip [10 20 30])))"),
    ("clojure.zip/left", "1", "(clojure.zip/node (clojure.zip/left (-> (clojure.zip/vector-zip [10 20 30]) clojure.zip/down clojure.zip/right)))"),
    ("clojure.zip/right", "1", "(clojure.zip/node (clojure.zip/right (-> (clojure.zip/vector-zip [10 20 30]) clojure.zip/down clojure.zip/right)))"),
    ("clojure.zip/leftmost", "1", "(clojure.zip/node (clojure.zip/leftmost (-> (clojure.zip/vector-zip [10 20 30]) clojure.zip/down clojure.zip/right)))"),
    ("clojure.zip/rightmost", "1", "(clojure.zip/node (clojure.zip/rightmost (-> (clojure.zip/vector-zip [10 20 30]) clojure.zip/down clojure.zip/right)))"),
    ("clojure.zip/next", "1", "(clojure.zip/node (clojure.zip/next (-> (clojure.zip/vector-zip [10 20 30]) clojure.zip/down clojure.zip/right)))"),
    ("clojure.zip/prev", "1", "(clojure.zip/node (clojure.zip/prev (-> (clojure.zip/vector-zip [10 20 30]) clojure.zip/down clojure.zip/right)))"),
    ("clojure.zip/root", "1", "(clojure.zip/root (-> (clojure.zip/vector-zip [10 20 30]) clojure.zip/down clojure.zip/right))"),
    ("clojure.zip/lefts", "1", "(clojure.zip/lefts (-> (clojure.zip/vector-zip [10 20 30]) clojure.zip/down clojure.zip/right))"),
    ("clojure.zip/rights", "1", "(clojure.zip/rights (-> (clojure.zip/vector-zip [10 20 30]) clojure.zip/down clojure.zip/right))"),
    ("clojure.zip/path", "1", "(clojure.zip/path (-> (clojure.zip/vector-zip [10 20 30]) clojure.zip/down clojure.zip/right))"),
    ("clojure.zip/branch?", "1", "(clojure.zip/branch? (-> (clojure.zip/vector-zip [10 20 30]) clojure.zip/down clojure.zip/right))"),
    ("clojure.zip/end?", "1", "(clojure.zip/end? (-> (-> (clojure.zip/vector-zip [10 20 30]) clojure.zip/down clojure.zip/right) clojure.zip/right clojure.zip/next))"),
]


def inventory(cp, output):
    script = Path(__file__).with_name("clojure-inventory.clj")
    raw = subprocess.check_output(["java", "-cp", cp, "clojure.main", script,
                                   cp.split(os.pathsep)[0]], timeout=60)
    output.write_bytes(raw)
    if sha256(raw).hexdigest() != INVENTORY:
        raise SystemExit(f"Inventory changed, review {output} before updating the pin")
    entries = {}
    for line in raw.decode().splitlines():
        name, kind, args = line.split("\t")
        if name in entries:
            raise SystemExit(f"Duplicate public name: {name}")
        entries[name] = (kind, args.split(","))
    groups = Counter(kind for kind, args in entries.values())
    print(groups["namespace"], "namespaces,", len(entries) - groups["namespace"],
          "public entries,", sum(len(a) for _, a in entries.values() if a != ["-"]),
          "declared arities")
    return entries


def check(cmd, path, expected=None, *, after=()):
    try:
        # File probes must never see the output of a previous host or case.
        with tempfile.TemporaryDirectory(dir=path.parent) as work:
            shutil.copy2(path, work)
            p = subprocess.run([*cmd, path.name, *after], cwd=work, timeout=30,
                               capture_output=True, encoding="utf-8")
    except UnicodeDecodeError as error:
        # Keep a malformed response distinct from a valid replacement
        # character and let the rest of the comparison run.
        sample = error.object[max(0, error.start - 8):error.end + 8].hex(" ")
        return "error", f"Invalid UTF-8 at byte {error.start} near {sample}"
    except subprocess.TimeoutExpired:
        return "timeout", ""
    if p.returncode or p.stderr:
        return "error", (p.stderr or p.stdout or f"exit {p.returncode}")[:300]
    if not p.stdout.strip() or (expected is not None and p.stdout != expected):
        return "wrong", p.stdout
    return "pass", p.stdout


def write_evidence(output, entries, cases, hosts):
    # This is an index of observed examples. Even a passing row can have
    # untested inputs, especially for variadic functions.
    signatures = {(name, arity): kind for name, (kind, arities) in entries.items()
                  if kind != "namespace" for arity in arities}
    grouped = defaultdict(list)
    for case in cases:
        key = case["name"], case["arity"]
        if key not in signatures:
            signatures[key] = key[0].split("/")[0]
        grouped[key].append(case["results"])
    with output.open("w", newline="") as stream:
        writer = csv.writer(stream, delimiter="\t", lineterminator="\n")
        writer.writerow(["name", "kind", "arity", "cases", *hosts])
        for (name, arity), kind in sorted(signatures.items()):
            rows = grouped.get((name, arity), [])
            outcomes = []
            for host in hosts:
                statuses = {r[host][0] for r in rows}
                outcomes.append(",".join(sorted(statuses)) or "untested")
            writer.writerow([name, kind, arity, len(rows), *outcomes])
    names = {name for name, arity in grouped if name in entries}
    arities = sum(name in entries and arity != "-" for name, arity in grouped)
    print(len(names), "public names exercised,", arities, "declared arities exercised")


def load_sources(jar_path, entries, output):
    """Measure direct loads separately from tests of the installed native APIs."""
    loaded = set()
    failures = []
    with (tempfile.TemporaryDirectory(dir=output.parent.resolve()) as tmp,
          ZipFile(jar_path) as jar, output.open("w") as out):
        root = Path(tmp)
        exe = Path(shutil.copy2(binary, root))
        print("egclj", sha256(exe.read_bytes()).hexdigest())
        for path in jar.namelist():
            if path.startswith("clojure/") and path.endswith((".clj", ".cljc")):
                jar.extract(path, root)
        writer = csv.writer(out, delimiter="\t", lineterminator="\n")
        writer.writerow(["namespace", "tier", "status", "diagnostic"])
        for name, (kind, _) in entries.items():
            if kind != "namespace":
                continue
            path = name.replace(".", "/").replace("-", "_") + ".clj"
            # Run as a script at the source root so require can find siblings.
            # Requiring the target by name could select a built-in instead.
            script = root / (name + ".clj")
            script.write_bytes(jar.read(path))
            outcomes = set()
            for tier in ("auto", "t1", "t2"):
                p = subprocess.run([exe, "--tier", tier, script.name], cwd=root, timeout=30,
                                   text=True, capture_output=True)
                detail = p.stderr.strip().replace(str(root) + "/", "")
                if p.returncode == 0 and not p.stderr:
                    status = "loaded"
                elif p.returncode == 1 and p.stderr:
                    status = "blocked"
                else:
                    status = f"unexpected exit {p.returncode}"
                    failures.append((name, tier, status))
                writer.writerow([name, tier, status, detail])
                outcomes.add((status, detail))
            if len(outcomes) != 1:
                failures.append((name, "tiers disagree"))
                continue
            status, detail = outcomes.pop()
            if status == "loaded":
                loaded.add(name)
            print(name, status, detail, flush=True)
    print(len(loaded), "sources loaded on all three tiers")
    missing = {"clojure.template", "clojure.set"} - loaded
    if failures or missing:
        raise SystemExit(f"Source load regressions: {failures}, missing {sorted(missing)}")


def compare(args, cp, entries):
    import json
    manifest = "".join("\t".join(case) + "\n" for case in PROBES)
    digest = sha256(manifest.encode()).hexdigest()
    if digest != PROBE_DIGEST:
        raise SystemExit(f"Probe inputs changed ({digest}), review before updating the pin")
    tiers = ("auto", "t1", "t2")
    hosts = list(tiers)
    version = None
    if not args.evergreen_only:
        cljn = Path(shutil.which(args.cljn) or args.cljn).resolve(strict=True)
        version = subprocess.check_output([cljn, "print-binary-version"], text=True).strip()
        hosts.append("cljn")
    totals = Counter()
    cases = []
    seen = set()
    for name, arity, expr in PROBES:
        if not name.startswith(("reader/", "special/")) and arity not in entries[name][1]:
            raise SystemExit(f"{name} does not declare arity {arity}")
        if (name, arity, expr) in seen:
            raise SystemExit(f"Repeated probe for {name}")
        seen.add((name, arity, expr))
    with tempfile.TemporaryDirectory() as tmp, (args.out / "cases.jsonl").open("w") as out:
        exe = shutil.copy2(binary, tmp)
        script = Path(tmp) / "probe.clj"
        print(json.dumps(dict(egclj=sha256(Path(exe).read_bytes()).hexdigest(),
                              cljn=version, reference=jars[0][1])), file=out)
        for name, arity, expr in PROBES:
            ns = name.split("/")[0]
            prefix = f"(require '{ns})\n" if ns.startswith("clojure.") and ns != "clojure.core" else ""
            script.write_text(prefix + f"(prn {expr})\n")
            # Load the same source on every host. Release the JVM's worker
            # pools after a parallel probe instead of waiting for idle expiry.
            status, expected = check(["java", "-cp", cp, "clojure.main", "-i"], script,
                                     after=("-e", "(shutdown-agents)"))
            if status != "pass":
                raise SystemExit(f"Reference error on {expr}: {expected}")
            results = {tier: check([exe, "--tier", tier], script, expected) for tier in tiers}
            evergreen = all(results[t][0] == "pass" for t in tiers)
            if args.evergreen_only:
                group = "pass" if evergreen else "fail"
            else:
                results["cljn"] = check([cljn, "run"], script, expected)
                native = results["cljn"][0] == "pass"
                group = {(True, True): "both", (False, True): "ClojureNative only",
                         (True, False): "Evergreen only", (False, False): "neither"}[evergreen, native]
            totals[group] += 1
            print(name, arity, group, flush=True)
            case = dict(name=name, arity=arity, source=script.read_text(),
                        expected=expected, results=results, group=group)
            cases.append(case)
            print(json.dumps(case, ensure_ascii=False), file=out, flush=True)
    write_evidence(args.out / "evidence.tsv", entries, cases, hosts)
    print(len(seen), "cases", dict(totals))
    if totals["fail"]:
        raise SystemExit(f"Evergreen probe mismatch, see {args.out / 'cases.jsonl'}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--cljn", default=shutil.which("cljn") or "jank")
    mode.add_argument("--inventory-only", action="store_true")
    mode.add_argument("--load-sources", action="store_true",
                      help="report direct loads of unmodified library sources on all native tiers")
    mode.add_argument("--evergreen-only", action="store_true", help="require all native probes to pass")
    parser.add_argument("--out", type=Path, required=True)
    args = parser.parse_args()
    args.out.mkdir(parents=True, exist_ok=True)
    cp = os.pathsep.join(reference_jar(*jar) for jar in jars)
    entries = inventory(cp, args.out / "inventory.tsv")
    if args.load_sources:
        load_sources(cp.split(os.pathsep)[0], entries, args.out / "sources.tsv")
    elif not args.inventory_only:
        compare(args, cp, entries)
