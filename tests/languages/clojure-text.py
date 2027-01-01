# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Check Clojure text processing and lazy group boundaries."""
import os
from pathlib import Path
import subprocess
from tempfile import TemporaryDirectory
from clojure_reference import binary, compare

compare(r"""
(prn (mapv (fn [i] (try (subs "abc" i) (catch Throwable e :bad)))
           [0 1N 1.5 1/2 2M 3 -1 4 4294967297 \a nil]))
(prn (subs "a😀x" 1 3) (subs "a😀x" 3) (subs "a😀x" 2 2))
(prn (subs "abc" -0.9) (subs "abc" 0 -0.9))
(prn (try (subs :key 1) (catch Throwable e :bad))
     (try (subs "abc" 2 1) (catch Throwable e :bad)))
""", """["abc" "bc" "bc" "abc" "c" "" :bad :bad :bad :bad :bad]
"😀" "x" ""
"abc" ""
:bad :bad
""", "substring bounds, numeric coercion and UTF-16 offsets")

compare(r"""
(let [a (gensym) b (gensym "x-") c (gensym "q/")]
  (prn (boolean (re-matches #"G__\d+" (name a)))
       (boolean (re-matches #"x-\d+" (name b)))
       (namespace c) (= (symbol (str c)) c) (= b (symbol (name b)))))
(prn (count (set (repeatedly 100 gensym))))
(prn (boolean (re-matches #"\d+" (name (gensym nil)))))
(defmacro once [expr]
  (let [v (gensym "tmp")] (list 'let [v expr] (list '+ v v))))
(let [tmp 4] (prn (once (inc tmp))))
""", """true true "q" true true
100
true
10
""", "generated symbols, prefixes and macro-local binding")

compare("""
(def m (re-matcher #"(a)?(b)" "b ab"))
(defn show-groups []
  (prn (mapv (fn [i] (try (nth m i :missing) (catch Throwable e :bad))) [-1 0 1 2 3]))
  (prn (mapv (fn [i] (try (nth m i) (catch Throwable e :bad))) [-1 0 1 2 3])))
(show-groups)
(dotimes [_ 3] (re-find m) (show-groups))
""", """[:missing :bad :bad :bad :missing]
[:bad :bad :bad :bad :bad]
[:missing "b" nil "b" :missing]
[:bad "b" nil "b" :bad]
[:missing "ab" "a" "b" :missing]
[:bad "ab" "a" "b" :bad]
[:missing :bad :bad :bad :missing]
[:bad :bad :bad :bad :bad]
""", "nth on optional regex groups, invalid indexes and exhausted matchers")

compare(r"""
(require '[clojure.string :as s])
(prn (mapv #(s/split "a::b::" #":" %) [-1 0 1 2 3 4 10]))
(prn (mapv #(s/split "ab" #"" %) [-1 0 1 2 3]))
(prn (s/split "" #"") (s/split "ab" #"(?=b)") (s/split "b" #"b"))
(prn (s/split ":a::" #"(:)" -1) (s/split "ab" #"(.)" 2) (s/split "abc" #"^"))
(prn (mapv (fn [n] (try (s/split "a:b:c" #":" n) (catch Throwable e :err)))
           [1.99 2N 2147483648 nil \a]))
(prn (try (s/split :a #":") (catch Throwable e :err))
     (try (s/split "a:b" ":") (catch Throwable e :err)))
""", r"""[["a" "" "b" "" ""] ["a" "" "b"] ["a::b::"] ["a" ":b::"] ["a" "" "b::"] ["a" "" "b" ":"] ["a" "" "b" "" ""]]
[["a" "b" ""] ["a" "b"] ["ab"] ["a" "b"] ["a" "b" ""]]
[""] ["a" "b"] []
["" "a" "" ""] ["" "b"] ["abc"]
[["a:b:c"] ["a" "b:c"] :err :err :err]
:err :err
""", "split limits, empty fields and zero-width delimiters")

compare(r"""
(require '[clojure.string :as s])
(doseq [f [s/replace s/replace-first]]
  (prn (f "b ab" #"(a)?b" "<$1>") (f "a" #"(a)" "$12") (f "abc" #"" "_"))
  (prn (f "a b" #"." (constantly "$0")) (f "abc" #"(a)" (s/re-quote-replacement "$1\\")))
  (prn (f [:a] "a" "b") (f :a #"a" "b") (f "aba" #"(a)(b)" (fn [[_ a b]] (str b a))))
  (prn (mapv (fn [r] (try (f "abc" #"(a)" r) (catch Throwable e :bad)))
             ["$00" "$01" "$0" "$" "$x" "$2" "a\\" "\\a" "\\$0" (constantly \a)])))
(prn (s/replace "a b a" #"[ab]" {"a" "1" "b" "2"}))
(prn (s/replace "x" #"z" "$") (s/replace "ab" "a" "$1"))
""", r""""<> <a>" "a2" "_a_b_c_"
"$0$0$0" "$1\\bc"
"[:b]" ":b" "baa"
["abc" "abc" "abc" :bad :bad :bad :bad "abc" "$0bc" :bad]
"<> ab" "a2" "_abc"
"$0 b" "$1\\bc"
"[:b]" ":b" "baa"
["abc" "abc" "abc" :bad :bad :bad :bad "abc" "$0bc" :bad]
"1 2 1"
"x" "$1b"
""", "regex replacement templates, callbacks and object conversion")

compare(r"""
(prn (re-matches #"([a-z]+)-(\d+)" "abc-42") (re-matches #"ab" "abcd"))
(prn (re-find #"(a)?b" "xb") (re-find #"^x" "ab") (re-find #"(?i)abc" "-ABC"))
(prn (vec (re-seq #"(cat)|(dog)" "catdog")) (vec (re-seq #"" "abc")))
(def m (re-matcher #"\b([A-Z])(\w+)" "Ada Grace"))
(prn (re-find m) (re-groups m) (re-find m) (re-find m))
(prn (try (re-groups m) :ok (catch Throwable e :err)))
(prn (re-find #"(?m)^abc$" "foo\nabc\nx") (re-find #"(?s)a.c" "a\nc"))
(prn (re-find #"<(.+?)>" "<a><b>") (re-find #"[^a-z]+" "ab 34"))
(prn (re-find #"a(?=b)" "ab") (re-find #"a(?!b)" "abac"))
(prn (re-find #"(?:ab){2,3}" "-ababab") (re-matches #"a|ab" "ab"))
(let [p #"\d+"] (prn (str p) (pr-str p) (identical? p (re-pattern p)) (string? p)))
(prn (try (re-pattern "a(") :ok (catch Throwable e :bad)))
(prn (re-seq #"abc" "a") (take 2 (re-seq #"\w+" "mat sat back")))
(println #"\s+")
(prn (re-pattern "a\"b"))
""", r"""["abc-42" "abc" "42"] nil
["b" nil] nil "ABC"
[["cat" "cat" nil] ["dog" nil "dog"]] ["" "" "" ""]
["Ada" "A" "da"] ["Ada" "A" "da"] ["Grace" "G" "race"] nil
:err
"abc" "a\nc"
["<a>" "a"] " 34"
"a" "a"
"ababab" "ab"
"\\d+" "#\"\\d+\"" true false
:bad
nil ("mat" "sat")
#"\s+"
#"a\"b"
""", "regex literals, captures, matcher progress, lookahead, flags and full matches")

compare(r"""
(prn (re-find #"(a|aa)*b" (apply str (repeat 48 "a"))))
(prn (re-matches #"(a|aa)*b" "aaab") (re-matches #"(a+?)(a+)" "aaaa"))
(prn (re-find #"(?i:[a-z]+):[0-9]{2,4}" "ABC:01234"))
(prn (re-find #"a(?=b(c))" "abc") (re-find #"(a)?(b|c)" "c"))
(prn (vec (re-seq #"\b" "abc def")) (vec (re-seq #"a*" "ab")))
(prn (mapv (fn [s] (try (re-pattern s) :ok (catch Throwable e :bad)))
           ["[" "(" "a{3,2}" "[z-a]" "\\" "*"]))
""", r"""nil
["aaab" "a"] ["aaaa" "a" "aaa"]
"ABC:0123"
["a" "c"] ["c" nil "c"]
["" "" "" ""] ["a" "" ""]
[:bad :bad :bad :bad :bad :bad]
""", "regex branch order, repeated input, boundaries and invalid patterns")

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

    source.write_text(r"""
(require '[clojure.java.io :as io])
(let [p "roundtrip-雪.txt"]
 (prn (spit p "old contents") (spit p "é\r\n雪" :encoding "UTF-8") (slurp p))
 (prn (spit p "…" :append true) (slurp p :encoding "utf8"))
 (prn (mapv (fn [x] (spit p x) (slurp p)) [nil false :k [1 "two"] 1/3]))
 (prn (io/delete-file p) (io/delete-file p true) (try (io/delete-file p) (catch Throwable e :bad)))
 (prn (spit p "" :append true) (slurp p))
 (prn (mapv (fn [f] (try (f) :ok (catch Throwable e :bad)))
            [#(slurp p :encoding "UNKNOWN") #(spit p "a" :encoding "UNKNOWN")
             #(spit p "hi" :append) #(slurp p :encoding) #(slurp nil) #(spit nil "")]))
 (prn (io/delete-file p true)))
""")
    expected = r"""nil nil "é\r\n雪"
nil "é\r\n雪…"
["" "false" ":k" "[1 \"two\"]" "1/3"]
true true :bad
nil ""
[:bad :bad :bad :bad :bad :bad]
true
""".encode()
    for command in commands:
        p = subprocess.run([*command, source], cwd=tmp, capture_output=True, timeout=30)
        assert (p.returncode, p.stdout, p.stderr) == (0, expected, b""), p
        assert not (Path(tmp) / "roundtrip-雪.txt").exists()
        print(f"{command[-1]}: UTF-8 overwrite, append, errors and cleanup passed")

    source.write_text(r"""
(require '[clojure.java.io :as io])
(defn resource [events x]
  (reify java.io.Closeable (close [_] (swap! events conj x))))
(let [events (atom [])]
  (prn (with-open [a (resource events :a) b (resource events :b)]
         (swap! events conj :body) :ok) @events)
  (prn (try (with-open [c (resource events :c) d (throw (ex-info "x" {}))] nil)
            (catch Throwable e (ex-message e))) @events)
  (prn (try (with-open [x (resource events :x)] (throw (ex-info "y" {})))
            (catch Throwable e (ex-message e))) @events)
  (prn (with-open []) (with-open [] 1 2)))
(let [p "open.txt"]
 (with-open [out (io/writer p)] (binding [*out* out] (print "a\r\nb\rc\nd")))
 (with-open [in (io/reader p :encoding "UTF-8")]
   (binding [*in* in]
     (let [xs (line-seq in)]
       (prn [(read-line) (first xs) (first xs) (read-line) (vec xs) (read-line)]))))
 (with-open [out (io/writer p :append true)] (binding [*out* out] (println "雪")))
 (prn (with-open [in (io/reader p)] (vec (line-seq in))))
 (let [xs (with-open [in (io/reader p)] (line-seq in))]
   (prn (first xs) (try (second xs) (catch Throwable e :closed))))
 (spit p "")
 (prn (with-open [in (io/reader p)] (line-seq in)))
 (io/delete-file p))
""")
    expected = """:ok [:body :b :a]
"x" [:body :b :a :c]
"y" [:body :b :a :c :x]
nil 2
["b" "a" "a" "c" ["a" "d"] nil]
["a" "b" "c" "d雪"]
"a" :closed
nil
""".encode()
    for command in commands:
        p = subprocess.run([*command, source], cwd=tmp, capture_output=True, timeout=30)
        assert (p.returncode, p.stdout, p.stderr) == (0, expected, b""), p
        assert not (Path(tmp) / "open.txt").exists()
        print(f"{command[-1]}: resource cleanup and lazy line reads passed")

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

compare(r"""
(prn (format "%2$s has %1$04d (%<x%%) %s" 42 "Ada"))
(prn (format "[%-6.3S][%+05d][%#08x][%,d]" "clojure" -8 255 1234567))
(prn (format "%b %B %b %s %s %c %C" nil false 0 nil :ok \x \z))
(prn (format "%x %o %x" -1 -1 (biginteger -2)))
(prn (format "%s %d %f %.2f" [1 2] 42 1.25 3.14159))
(prn (with-out-str (printf "Hello %s%n" "World")))
(prn (mapv #(try (format % "no") (catch Throwable e :bad)) ["%d" "%q" "%1$s %2$s" "%" "%<s" "%05s"]))
(prn (format "%+.2f %(07d %b %.3s" 2.675 -19 0 "a😀b"))
(prn (format "%.2f %,10.2f %X %x %x" -0.0 12345.675M -1 (byte -1) (short -1)))
(prn (format "%+f %f %f [%5.2f]" ##Inf ##-Inf ##NaN nil))
(prn (with-out-str (prn (printf "ok"))))
(prn (mapv #(try (format % nil) (catch Throwable e :bad)) ["%.2d" "%.1x" "%.1c" "%#d" "%,x" "%+x" "%<%" "%1$%" "%1$n" "%-s" "%.0b" "%05d"]))
""", r""""Ada has 0042 (2a%) 42"
"[CLO   ][-0008][0x0000ff][1,234,567]"
"false FALSE true null :ok x Z"
"ffffffffffffffff 1777777777777777777777 -2"
"[1 2] 42 1.250000 3.14"
"Hello World\n"
[:bad :bad :bad :bad :bad :bad]
"+2.68 (00019) true a😀"
"-0.00  12,345.68 FFFFFFFFFFFFFFFF ff ffff"
"+Infinity -Infinity NaN [   nu]"
"oknil\n"
[:bad :bad :bad :bad :bad "null" :bad "%" "\n" :bad "" " null"]
""", "format indexing, padding, rounding, nil, invalid fields and printf capture")

compare(r"""
(prn (with-in-str "a\r\nb\rc\n\nlast" (vec (repeatedly 6 read-line))))
(prn (with-in-str "outer" [(with-in-str "inner" (read-line)) (read-line)]))
(prn (with-in-str "" (read-line)) (with-in-str "x"))
(prn (with-in-str "tail\nmore" [(read-line) (slurp *in*)]))
(prn (with-in-str "back" [(try (with-in-str "inner" (throw (ex-info "oops" {})))
                              (catch Throwable e :ok)) (read-line)]))
(prn (let [xs (atom 0)] [(with-in-str (do (swap! xs inc) "x\n") [(read-line) (read-line)]) @xs]))
(prn (with-in-str "11\r\n22\r33" (slurp *in*)))
""", r"""["a" "b" "c" "" "last" nil]
["inner" "outer"]
nil nil
["tail" "more"]
[:ok "back"]
[["x" nil] 1]
"11\r\n22\r33"
""", "line terminators, EOF and nested or unwound input bindings")

compare(r"""
(prn (with-in-str "one\ntwo" [@(future (read-line)) (read-line)]))
(prn (with-in-str "outer" [@(future (with-in-str "42" (read))) (read-line)]))
""", """["one" "two"]
[42 "outer"]
""", "inherited and rebound input streams in futures")
