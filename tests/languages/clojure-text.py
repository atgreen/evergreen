# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Check Clojure text processing and lazy group boundaries."""
import os
from pathlib import Path
import subprocess
from tempfile import TemporaryDirectory
from clojure_reference import binary, compare

compare(r"""
(prn [(print-str "a" ["b" \c]) (pr-str "a" ["b" \c])
      (println-str) (prn-str) (binding [*print-readably* false] (pr-str "x"))])
(prn [(with-out-str (print "A") (print (with-out-str (pr "B"))) (newline) (flush))
      (with-out-str (try (with-out-str (print "gone") (throw (ex-info "oops" {})))
                         (catch Throwable e (print "ok"))))
      (with-out-str @(future (println "thread")))])
(prn [(pr-str "a\nb\t\"c\\d\r\f\b") (pr-str nil) (print-str) (pr-str)])
""", r"""["a [b c]" "\"a\" [\"b\" \\c]" "\n" "\n" "x"]
["A\"B\"\n" "ok" "thread\n"]
["\"a\\nb\\t\\\"c\\\\d\\r\\f\\b\"" "nil" "" ""]
""", "escaped output, nested capture, unwinding and conveyed writers")

compare("""
(prn [(str) (str nil "雪" :ok false 42) (apply str (reverse "abc"))])
(prn [(= #{1 2} (set [1 1 2])) (set nil) (frequencies nil)])
(prn (= (frequencies ["Aa" "BB" "Aa" nil false [1] '(1)])
        {"Aa" 2 "BB" 1 nil 1 false 1 [1] 2}))
(prn (remove (fn [x] x) [nil false 0 [] true]))
(prn (take 3 (remove even? (range))))
(prn (partition-by even? [0 2 3 4 6]))
(prn (partition-by first [[nil] [nil] [1] [nil]]))
(prn (partition-by first nil))
(prn (take 3 (first (partition-by (fn [x] 0) (range)))))
(def parts (partition-by even? (range)))
(prn (first parts))
;;gc
(prn (take 3 parts))
(prn (sort-by first [["雪" 3] ["a" 2] ["a" 1]]))
(prn (sort-by first - [[2] [1] [3]]))
(prn (sort-by :n (fn [a b] (= a 2)) [{:n 1} {:n 2}]))
(prn (sort-by first []))
(prn (run! println [1 2 3]))
""", """["" "雪:okfalse42" "cba"]
[true #{} {}]
true
(nil false)
(1 3 5)
((0 2) (3) (4 6))
(([nil] [nil]) ([1]) ([nil]))
()
(0 1 2)
(0)
((0) (1) (2))
(["a" 2] ["a" 1] ["雪" 3])
([1] [2] [3])
({:n 2} {:n 1})
()
1
2
3
nil
""", "text, lazy runs, stable sorting and counting equal or colliding keys")

with TemporaryDirectory() as tmp:
    source = Path(tmp) / "input.clj"
    source.write_text('(println (str (slurp *in*) "|" (slurp "words.txt")))\n')
    (Path(tmp) / "words.txt").write_bytes("雪\ncafé".encode())
    commands = [[binary, "--tier", tier] for tier in ("t1", "t2", "auto")]
    if "CLOJURE_REFERENCE" in os.environ:
        commands.append(["java", "-cp", os.environ["CLOJURE_REFERENCE"], "clojure.main"])
    for command in commands:
        p = subprocess.run([*command, source], cwd=tmp, input="π\n".encode(),
                           capture_output=True, timeout=30)
        assert (p.returncode, p.stdout, p.stderr) == (0, "π\n|雪\ncafé\n".encode(), b""), p
        print(f"{command[-1]}: UTF-8 stdin and relative file passed")

compare(r"""
(require '[clojure.string :as str])
(println (->> [" Ada " "" "Ada" "Grace"]
              (map str/trim)
              (remove str/blank?)
              frequencies
              (#(get % "Ada"))))
(prn (map str/blank? [nil "" " " "\t\n" "　" " " "a"]))
(prn [(str/triml "　café ") (str/trimr " 猫 \t") (str/trim-newline "a \r\n\n")])
(prn [(str/join [1 nil 2]) (str/join "|" ["a" nil "b"]) (str/join "," [])])
(prn [(str/reverse "a😀b") (str/capitalize "fOO") (str/upper-case "abc") (str/lower-case "XYZ")])
(prn [(str/includes? "abc" "") (str/starts-with? "abcd" "ab")
      (str/ends-with? "abc" "bc") (str/ends-with? "" "too long")])
(prn [(str/index-of "abcabc" "bc") (str/index-of "abcabc" "bc" 2)
      (str/last-index-of "abcabc" "bc") (str/last-index-of "abcabc" "bc" 2)
      (str/last-index-of "abc" "" -1) (str/index-of "abc" "" 9)])
(prn [(str/split-lines "a\r\nb\n\n") (str/split-lines "") (str/split-lines "\n")])
(ns names (:require [clojure.string :refer [join] :rename {join combine}]))
(println (combine "." ["a" "b"]))
""", """2
(true true true true true false false)
["café " " 猫" "a "]
["12" "a||b" ""]
["b😀a" "Foo" "ABC" "xyz"]
[true true true false]
[1 4 4 1 nil 3]
[["a" "b"] [""] []]
a.b
""", "clojure.string pipelines, Unicode whitespace and search offsets")

compare(r"""
(require '[clojure.string :as s])
(prn [(s/replace "abcabc" "bc" "d") (s/replace-first "abcabc" "bc" "d")
      (s/replace "aaaaa" "aa" "b") (s/replace "abc" "x" "y")])
(prn [(s/replace "aba" "" "_") (s/replace-first "abc" "" "_")
      (s/replace "" "" "x") (s/replace "aba" \a \b) (s/replace-first "aaa" \a \b)])
(prn [(s/escape "a&b!" {\& "and" \! false}) (s/escape "ab" {\a 123})])
(println (s/re-quote-replacement "$a\\b"))
""", r"""["adad" "adabc" "bba" "abc"]
["_a_b_a_" "_abc" "x" "bbb" "baa"]
["aandb!" "123b"]
\$a\\b
""", "literal string and character replacement, escaping and empty matches")

compare("""
(require '[clojure.string :as s])
(prn [(s/upper-case :a/b) (s/lower-case :FOO) (s/capitalize 1)
      (s/capitalize 'asDf/aSdf) (s/capitalize :FOO)])
(prn [(s/starts-with? :abc ":a") (s/ends-with? 'abc "c") (s/includes? 123 "2")])
(prn (map (fn [f] (try (f nil) :bad (catch Exception e :rejected)))
          [s/upper-case s/lower-case s/capitalize s/reverse s/split-lines s/trim]))
(prn [(try (s/starts-with? "ab" :a) (catch Exception e :rejected))
      (try (s/ends-with? "ab" nil) (catch Exception e :rejected))
      (try (s/includes? nil "") (catch Exception e :rejected))
      (try (s/reverse :abc) (catch Exception e :rejected))])
""", """[":A/B" ":foo" "1" "Asdf/asdf" ":foo"]
[true true true]
(:rejected :rejected :rejected :rejected :rejected :rejected)
[:rejected :rejected :rejected :rejected]
""", "string coercion for case and search, nil and invalid argument errors")

compare("""
(def calls (atom []))
(defn stop [x] (swap! calls conj x) (reduced :done))
(prn [(run! stop (range 2)) @calls])
(prn [(run! stop (cons 42 (lazy-seq (throw (ex-info "read past stop" {}))))) @calls])
""", """[nil [0]]
[nil [0 42]]
""", "run! honors reduced before fetching the next item")
