# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Check ordering, float literals, NaN and Infinity, and a shadowed operator."""
from hashlib import sha256
import os
from pathlib import Path
import random
import subprocess

from clojure_reference import binary, compare

compare(r"""
(prn [(= ##NaN ##NaN) (not= ##NaN ##NaN) (== ##NaN ##NaN)
      (apply = (list ##NaN ##NaN)) (apply = [##NaN ##NaN])
      ((identity =) ##NaN ##NaN) (not= ##NaN ##NaN ##NaN)])
(prn [(= [##NaN] [##NaN]) (= (vector ##NaN) (vector ##NaN))
      (= (list ##NaN) (list ##NaN)) (= {:x ##NaN} {:x ##NaN})
      (= #{##NaN} #{##NaN}) (= '(##NaN) '(##NaN))])
(defn boxed [x] [(= x x) (not= x x) (identical? x x) (= [x] [x]) (= x ##NaN)])
(prn (boxed ##NaN))
(def inf (* 1e308 10.0))
(def nan (- inf inf))
(prn (boxed nan))
(prn (let [x ##NaN] [(= x x) (not= x x) (identical? x x) (= [x] [x])]))
(prn [(identical? ##Inf ##Inf) (identical? ##-Inf ##-Inf) (identical? ##NaN ##NaN)
      (identical? Double/NaN Double/NaN) (identical? (read-string "##NaN") (read-string "##NaN"))
      (= (parse-double "NaN") (parse-double "NaN"))
      (let [= (fn [_ _] :local)] (= ##NaN ##NaN))])
""", """[false false false true false true false]
[false true true false false false]
[true false true true false]
[true false true true false]
[false true false false]
[true true true false true false :local]
""", "NaN identity in primitive comparisons, calls, collections, locals and the reader")

compare(r"""
(defn kind [x] (cond (instance? java.lang.Integer x) :int (instance? Long x) :long (instance? Short x) :short :else :other))
(prn (mapv kind [(int 1) (int \a) (int 0N) (int 0M) (int 0.0) (int 1/3) (apply int [42]) 1 (short 1)]))
(let [i (int 1) xs (int-array (int 3) [0 i 2])]
  (prn (mapv kind [(+ i i) (inc i) (bit-and i 1) (long i) (abs i) (apply max [i 0])]))
  (prn (mapv kind xs) (kind (aget xs i)) (kind (get xs i)) (kind (nth xs i)))
  (prn (kind (aset xs i 5)) (kind (aget xs i)) (vec xs))
  (prn (mapv kind (int-array 2)) (mapv kind (int-array 2 0)))
  (prn (get [0 42] i) (get {1 42} i) (get {i 42} 1) (case i 1 :ok :bad)))
(prn (format "%x %d %c" (int -1) (int 42) (int 65)))
(prn (mapv #(try (int %) (catch Throwable e :bad)) [2147483647.1 -2147483648.1 ##Inf ##-Inf ##NaN]))
(prn (int? (int 1)) (nat-int? (int 0)) (even? (int 2)) (bit-shift-left (int 1) (int 3)))
(prn (try (int 2147483647.1) (catch Throwable e :range))
     (try (clojure.core/int -2147483648.1) (catch Throwable e :range))
     (try (let [d 2147483647.1] (int d)) (catch Throwable e :range))
     (try (apply int [2147483647.1]) (catch Throwable e :range))
     (let [int (fn [_] :shadow)] (int 2147483647.1)))
(prn (mapv (fn [i] [(get [10 20] i) (contains? [10 20] i)]) [(int 1) (byte 1) (short 1) 1N]))
(prn (let [i (int 1)] [([10 20] i) (assoc [0 1] i :x) (nth [0 42] i)]))
(prn (mapv kind (into-array Integer/TYPE [0 1 2])))
(prn (deref (promise) (int 2) :timeout) (await-for (int 5000) (agent nil)))
""", """[:int :int :int :int :int :int :int :long :short]
[:long :long :long :long :long :int]
[:int :int :int] :int :int :int
:int :int [0 5 2]
[:int :int] [:int :int]
42 42 42 :ok
"ffffffff 42 A"
[2147483647 -2147483648 :bad :bad 0]
true true true 8
:range :range :range 2147483647 :shadow
[[20 true] [nil false] [nil false] [20 true]]
[20 [0 :x] 42]
[:int :int :int]
:timeout true
""", "integer casts, boxed rounding, arrays, vector indexes, formats and timeouts")

compare("""
(prn Long/MIN_VALUE Long/MAX_VALUE (abs Long/MIN_VALUE) (= java.lang.Long/MAX_VALUE Long/MAX_VALUE))
(prn (instance? Byte Byte/MAX_VALUE) (instance? Short Short/MIN_VALUE) Byte/MIN_VALUE Short/MAX_VALUE)
(prn (= 4.9e-324 Double/MIN_VALUE) (= 1.7976931348623157e308 Double/MAX_VALUE)
     (zero? (float Double/MIN_VALUE)) (try (float Double/MAX_VALUE) (catch IllegalArgumentException e :range)))
(prn (pos? Float/MIN_VALUE) (< Float/MIN_VALUE Float/MIN_NORMAL Float/MAX_VALUE)
     (instance? Float Float/MAX_VALUE) (instance? Double Double/MIN_VALUE))
(prn (NaN? Float/NaN) (NaN? Double/NaN) Float/NEGATIVE_INFINITY Double/POSITIVE_INFINITY)
(prn [Byte/SIZE Short/SIZE Long/SIZE Float/SIZE Double/SIZE])
(prn (resolve 'Long/MAX_VALUE) (try (eval '(var Long/MAX_VALUE)) (catch Throwable e :bad)))
(prn (instance? Integer Integer/MAX_VALUE) (instance? java.lang.Integer Long/SIZE)
     (format "%x" Integer/MIN_VALUE) (= Integer/MAX_VALUE 2147483647)
     (get {Integer/MIN_VALUE :min} -2147483648))
(prn (mapv #(* 8 %) [Byte/BYTES Short/BYTES Integer/BYTES Long/BYTES Float/BYTES Double/BYTES]))
(prn (< 0.0 Double/MIN_VALUE Double/MIN_NORMAL Double/MAX_VALUE) Double/NEGATIVE_INFINITY Float/POSITIVE_INFINITY)
(prn (try (eval 'Long/UNKNOWN) (catch Throwable e :bad)))
""", """-9223372036854775808 9223372036854775807 -9223372036854775808 true
true true -128 32767
true true true :range
true true true true
true true ##-Inf ##Inf
[8 16 64 32 64]
nil :bad
true true "80000000" true :min
[8 16 32 64 32 64]
true ##-Inf ##Inf
:bad
""", "numeric limit fields, small integer types, special values and invalid fields")

compare("""
(let [n (float ##NaN)]
  (prn (NaN? n) (instance? Float n) (NaN? (float n)) (NaN? (double n)) (str n) (NaN? (+ 1 n)) (NaN? (abs n)) (count #{n})))
(prn (mapv (fn [n] (try (instance? Float (float n)) (catch IllegalArgumentException e :range)))
           [3.4028234663852886e38 -3.4028234663852886e38 3.402823466385289e38 -3.402823466385289e38
            1e39M 99999999999999999999999999999999999999999N ##Inf ##-Inf]))
(prn (mapv float [1/3 1N 0.5M -0.0 -1e-60 1e-60]))
(prn (mapv #(= 1.0 (float %)) [1.00000005960464477539062500001M 1.000000059604644775390625M]))
(prn (try (float ##Inf) (catch IllegalArgumentException e :range)))
(prn (mapv #(= (float %) (if (< % 16777218) 16777216.0 16777220.0)) [16777217 16777219]))
""", """true true true true "NaN" true true 1
[true true :range :range :range :range :range :range]
[0.33333334 1.0 0.5 -0.0 -0.0 0.0]
[true true]
:range
[true true]
""", "single precision NaN, signed underflow, midpoint rounding and range checks")


def check_decimal_rounding():
    rng = random.Random(4805)

    def operand():
        return f"{rng.randint(-9999, 9999) or 1}e{rng.randint(-6, 3)}M"

    inputs = [f"[{rng.choice([1, 2, 3, 5, 12])} {operand()} {operand()}]" for _ in range(22)]
    program = """(defn check [mode p x y f]
  (try (prn [mode p x y (str (f x y))])
       (catch ArithmeticException e (prn [mode p x y :error]))))
(def inputs [""" + " ".join(inputs) + "])\n"
    for mode in "UP DOWN CEILING FLOOR HALF_UP HALF_DOWN HALF_EVEN UNNECESSARY".split():
        program += f"""(doseq [[p x y] inputs]
  (with-precision p :rounding {mode}
    (doseq [f [+ - * / quot rem mod]] (check :{mode} p x y f))))\n"""

    # Pin the ordered JVM 1.12.5 results, including scale and error positions.
    commands = [[binary, "--tier", tier, "-"] for tier in ("auto", "t1", "t2")]
    if "CLOJURE_REFERENCE" in os.environ:
        commands.append(["java", "-cp", os.environ["CLOJURE_REFERENCE"], "clojure.main", "-"])
    for command in commands:
        result = subprocess.run(command, input=program.encode(), capture_output=True, timeout=60)
        assert (result.returncode, result.stderr) == (0, b""), result
        assert len(result.stdout.splitlines()) == 1232
        assert sha256(result.stdout).hexdigest() == "7c642aa265afb9a3b7675b91b301bb55c7966971bf7223ab64acaac4fad2fe72", command
        print(f"{command[-2]}: 1232 seeded decimal operations passed")


check_decimal_rounding()

compare(r"""
(prn *math-context*)
(prn (with-precision 2 [(* 1.25M 1M) (* 1.35M 1M) (+ 99M 0.99M)
                        (* 9.99M 100M) (* 1.000M 1.000M) (- 123.4M 123.4M)]))
(prn (with-precision 3 [(/ 1M 3M) (/ -1M 6M) (/ 1.0000M 2M) (/ 1M 8M)
                        (/ 10000M 5M) (/ 1M 0.00002M) (/ 1.0M 1.00M) (/ 1.00M 1.0M)]))
(prn (with-precision 2 [(- 1.234M) (+ 1.234M) (* 1.234M) (inc 1.234M)
                        (dec 1.234M) (abs -1.234M) (/ 3M) (/ 1 3) (bigdec 1/3)]))
(prn (with-precision 0 [(* 1.250M 2M) (/ 1.00M 2M)]))
(prn (let [p 2] (with-precision p :rounding HALF_EVEN
       [(* 1.25M 1M) (with-precision 3 (/ 1M 3M)) (/ 1M 3M) (nil? *math-context*)])))
(prn (try (with-precision 1 :rounding UNNECESSARY (/ 1M 3M))
          (catch ArithmeticException e :inexact)))
(prn (try (with-precision -1 42) (catch Throwable e :negative)) *math-context*)
(prn (with-precision 2 [(- 123.4M 123.4M) (+ 123.4M -123.4M) (- 100M 99.9M) (- 99.9M 100M)
                        (abs 1.234M) (- 1.234M) (inc 123.45M) (dec 123.45M)]))
(prn (with-precision 2 [(bigdec 12345) (bigdec 12.345) (bigdec "123.456") (bigdec 1.234M) (bigdec 1/8)
                        (+ 1/3 0.001M) (/ 4M 3M) (* 0M 123.456M) (/ 0M 0.001M)]))
(prn (with-precision 2 [(try (quot 100M 1M) (catch ArithmeticException e :bad))
                        (try (rem 123M 1M) (catch ArithmeticException e :bad))
                        (quot 100M 3M) (rem 100M 3M) (mod -5M 3M)]))
(prn (with-precision 2 :rounding FLOOR [(- 3.12M) (- -3.12M) (- 4M 3.12M) (- 4M -3.12M)
                                       (- 0M 1.251M) (+ 0M -1.251M)]))
(prn (with-precision 3 (str *math-context*)) (with-precision 2 :rounding HALF_EVEN (str *math-context*)))
(prn (with-precision 2 [(/ 1M 2M) (/ 1.00M 2M) (/ 1.0000M 2M) (/ 1M 0.02M) (/ 1M 0.00001M)
                        (/ 999M 100M) (/ 100.0M 1M) (/ 1.0M 100M)]))
(prn (with-precision 3) (with-precision 2 1 42))
(prn (with-precision 2 [(- 123.4M 123) (- 123 123.4M) (rem 125.001M 10M)
   (quot 1000.0M 10M) (rem 1000.0M 10M) (/ 1M 10000M) (/ 100M 2M) (+ 0.00M 0M)]))
(prn (mapv #(try (with-precision % (* 1.25M 1M)) (catch Throwable e :error)) [1.5 2N 0 1 -1 :bad]))
(prn (with-precision 3 :rounding UNNECESSARY (try (/ 1M 8M) (catch Throwable e :error))))
(prn (with-precision 3 [(with-precision 0 (str *math-context*)) (str *math-context*)]))
(prn (with-precision 3 @(future (/ 1M 3M))) *math-context*)
""", r"""nil
[1.3M 1.4M 1.0E+2M 1.0E+3M 1.0M 3.4M]
[0.333M -0.167M 0.500M 0.125M 2.00E+3M 5E+4M 1M 1.0M]
[-1.2M 1.234M 1.234M 2.2M 0.23M 1.2M 0.33M 1/3 0.33M]
[2.500M 0.50M]
[1.2M 0.333M 0.33M false]
:inexact
:negative nil
[3.4M 0.0M 0M -0.1M 1.2M -1.2M 1.2E+2M 1.2E+2M]
[12345M 12.345M 123.456M 1.234M 0.13M 0.33M 1.3M 0.000M 0E+3M]
[1.0E+2M :bad 33M 1M 1M]
[-3.2M 3.1M 0.8M 7.1M -1.3M -1.3M]
"precision=3 roundingMode=HALF_UP" "precision=2 roundingMode=HALF_EVEN"
[0.5M 0.50M 0.50M 5E+1M 1E+5M 10M 1.0E+2M 0.01M]
nil 42
[0.4M 3M 5.001M 1.0E+2M 0.0M 0.0001M 50M 0.00M]
[:error :error 1.25M 1M :error :error]
0.125M
["precision=0 roundingMode=HALF_UP" "precision=3 roundingMode=HALF_UP"]
0.333M nil
""", "decimal precision, scale, context nesting, exceptional exits and future inheritance")

compare("""
(let [v (with-meta [nil false :a 2 :a] {:tag :original})
      out (shuffle v)]
  (prn (vector? out) (= (frequencies v) (frequencies out)) (meta out) v))
(prn (mapv #(try (count (shuffle %)) (catch Throwable e :bad))
           [nil [] {} "ab" (range 4) '(1 2) (object-array [1 2]) (map inc [1 2]) (seq [1 2])]))
(prn (every? (fn [_] (= (vec (range 64)) (vec (sort (shuffle (range 64)))))) (range 8)))
(prn (count (shuffle (repeatedly 8 rand))))
""", """true true nil [nil false :a 2 :a]
[:bad 0 :bad :bad 4 2 :bad 2 2]
true
8
""", "shuffle input types, multiplicity, fresh vectors and random lazy inputs")

compare("""
(prn (mapv (fn [f] (mapv #(try (f %) (catch Throwable e :bad))
                          [nil 1 1N 2/4 -5/7 1.0M ##Inf ##NaN])) [numerator denominator]))
(let [n (numerator -3/7)]
  (prn (integer? n) (int? n) (instance? java.math.BigInteger n)
       (instance? clojure.lang.BigInt n) (bigint n) (abs n) (rationalize n) (- n)
       (get [:a :b] (denominator 1/2) :none) (get [:a :b] (numerator 1/2) :none)))
(prn (mapv (fn [v] (try (biginteger v) (catch Throwable e :bad)))
           [1 -2N "123" -3.99 2.50M 17/7 :a nil true]))
(prn (mapv rationalize [nil 1 1N 0.50M 1.50 0.1 1.0e-6 1.5e7 (float 0.1) (/ 1.0 3.0)]))
(prn (mapv (fn [v] (try (rationalize v) (catch Throwable e :bad)))
           [nil false :foo "4" ##NaN ##Inf ##-Inf 1 1.1]))
(prn (mapv (fn [x] (try (num x) (catch Throwable e :bad)))
           [nil 1 1.0 0.5M 1N 1/2 :foo "123" [] {} true]))
(prn (numerator 222222222222222222223/3) (denominator 1/222222222222222222223))
""", """[[:bad :bad :bad 1 -5 :bad :bad :bad] [:bad :bad :bad 2 7 :bad :bad :bad]]
true false true false -3N 3N -3 3N :none :b
[1 -2 123 -3 2 2 :bad :bad :bad]
[nil 1 1N 1/2 3/2 1/10 1/1000000 15000000N 2500000037252903/25000000000000000 3333333333333333/10000000000000000]
[nil :bad :bad :bad :bad :bad :bad 1 11/10]
[nil 1 1.0 0.5M 1N 1/2 :bad :bad :bad :bad :bad]
222222222222222222223 222222222222222222223
""", "ratio parts, arbitrary precision, decimal rationalization and numeric validation")

compare("""
(prn [(rand 0) (rand-int 0) (rand-int 1) (rand-int -1) (rand-int 1/2)
      (rand-nth nil) (rand-nth [false]) (rand-nth (list :ok)) (rand-nth "x")])
(prn [(every? #(and (double? %) (<= 0 %) (< % 1)) (repeatedly 32 rand))
      (every? #(< -5 % 1) (repeatedly 32 #(rand-int -5)))
      (every? #(and (double? %) (<= 0 %) (< % 1/2)) (repeatedly 32 #(rand 1/2)))])
(prn [(try (rand nil) (catch Throwable e :type))
      (try (rand-int "1") (catch Throwable e :type))
      (try (rand-nth []) (catch Throwable e :empty))
      (try (rand-nth #{:x}) (catch Throwable e :unordered))])
""", r"""[0.0 0 0 0 0 nil false :ok \x]
[true true true]
[:type :type :empty :unordered]
""", "random bounds, types, singleton selections and invalid inputs")

compare("""
(prn (mapv abs [-9223372036854775808 -1.00M -0.0 -3N -1/2 (byte -7) ##-Inf ##NaN]))
(defn parts [x y] [(quot x y) (rem x y) (mod x y)])
(prn [(parts -10 3) (parts 10 -3N) (parts 3 4/3) (parts -5.0 2)
      (parts -9223372036854775808 -1)])
(prn [(parts 10.00M 3) (parts 10 3.00M) (parts 1/2 1.0M)
      (parts 1.0 0.1) (parts 1 ##Inf)])
(prn (mapv (fn [f] (try (f 1 0.0) (catch ArithmeticException e :zero))) [quot rem mod]))
(prn [(try (quot 1/3 1M) (catch Throwable e :nonterminating))
      (try (abs :x) (catch Throwable e :invalid))])
""", """[-9223372036854775808 1.00M 0.0 3N 1/2 7 ##Inf ##NaN]
[[-3 -1 2] [-3N 1N -2N] [2N 1/3 1/3] [-2.0 -1.0 1.0] [-9223372036854775808 0 0]]
[[3.00M 1.00M 1.00M] [3M 1.00M 1.00M] [0M 0.5M 0.5M] [10.0 0.0 0.0] [0.0 ##NaN ##NaN]]
[:zero :zero :zero]
[:nonterminating :invalid]
""", "absolute value, truncated quotients, remainder signs, scales and division errors")

compare("""
(prn (mapv parse-boolean ["false" "true" "False" "true " "" "0"]))
(prn (mapv parse-long ["+42" "-0" "008" "١۲" "０１２" " 1" "2 " "0x10" "+" "1.0"
                       "9223372036854775807" "-9223372036854775808"
                       "9223372036854775808" "-9223372036854775809"]))
(prn (mapv parse-double ["  +.5 " "2." "1e3" "-4.5E-1f" "0x1.8p+1" "-0XAp-1D"
                         "NaN" "-Infinity" "1e9999999999" "-0.0" "1e-99999999"]))
(prn (mapv parse-double ["" "." "2e" "1.2.3" "2e3e4" "2d4" "1/2" "０１２" "0x1" "++3"]))
(prn [(= (parse-double "0x1.00000000000008p0") 1.0)
      (= (parse-double "0x1.00000000000009p0") 1.0000000000000002)
      (pos? (parse-double "4.9e-324")) (zero? (parse-double "2e-324"))])
(prn (mapv (fn [f] (try (f nil) (catch IllegalArgumentException e (ex-message e))))
           [parse-boolean parse-long parse-double]))
""", """[false true nil nil nil nil]
[42 0 8 12 12 nil nil nil nil nil 9223372036854775807 -9223372036854775808 nil nil]
[0.5 2.0 1000.0 -0.45 3.0 -5.0 ##NaN ##-Inf ##Inf -0.0 0.0]
[nil nil nil nil nil nil nil nil nil nil]
[true true true true]
["Expected string, got nil" "Expected string, got nil" "Expected string, got nil"]
""", "string parsers, Unicode decimal digits, overflow, hexadecimal and subnormal doubles")

# Compare generated decimal and hexadecimal spellings to a separately
# read binary64 literal. A mismatch prints the offending input strings.
rng = random.Random(1729)
rows = []
for _ in range(64):
    text = f"{rng.randrange(10**18, 10**19)}e{rng.randrange(-342, 289)}"
    value = float(text)
    rows.append(f'["{text}" "{value.hex()}" {value!r}]')
compare("""
(prn (filterv (fn [[dec-text hex-text expected]]
                (not (= expected (parse-double dec-text) (parse-double hex-text))))
              [""" + " ".join(rows) + "]))", "[]\n", "seeded decimal and hexadecimal rounding")

compare("""
(prn [(min "only") (max 1/2 1/3 -1) (min 1N 1.0) (max 1M 1N)
      (min ##Inf 3 ##-Inf) (max ##NaN 4) (min 1 ##NaN 0)])
(prn [(min-key count "ab" "a" "c") (max-key count "ab" "a" "cd")
      (min-key nil :only) (max-key :v {:v 1} {:v 2})
      (min-key identity ##NaN 1) (max-key identity 2 ##NaN)])
(prn [(min-key identity ##-Inf 1 ##NaN) (min-key identity ##-Inf ##NaN 1)
      (max-key identity 1 2 ##NaN) (max-key identity 2 ##NaN 1)])
(prn [((juxt min max) 4 1 3 2) (try ((juxt nil)) (catch Throwable e :error))])
(let [calls (atom []) keyfn (fn [x] (swap! calls conj x) x)]
  (prn [(min-key keyfn 3 2 4 5 1) @calls]))
(prn [(try (apply max []) (catch Throwable e :arity))
      (try (apply min-key [identity]) (catch Throwable e :arity))
      (try (min nil 2) (catch Throwable e :invalid))
      (try (max-key identity "a" "b") (catch Throwable e :invalid))])
""", """["only" 1/2 1.0 1N ##-Inf ##NaN ##NaN]
["c" "cd" :only {:v 2} 1 ##NaN]
[##-Inf ##NaN 2 ##NaN]
[[1 4] :error]
[1 [3 2 4 5 1]]
[:arity :arity :invalid :invalid]
""", "min/max and keyed selection, tie order, NaN, effects and invalid calls")

binary = Path(__file__).resolve().parents[2] / "target/release/egclj"
program = """
(defn tests [a b] [(< a b) (> a b) (<= a b) (>= a b) (= a b)])
(println (tests 1 2) (tests 2 2) (tests 2.5 1.5) (tests 1 2.5) (tests (/ 1 2) 0.5))
(println (tests 4611686018427387903 4611686018427387904) (tests 100000000000000000001 1e20))
(def inf (* 1e308 10.0))
(def nan (- inf inf))
(println nan inf (- 0 inf) 1.5 (+ 1.5 2) (* 2 2.5) (- 1.5 1) 1e3 2.5e-3)
(println (tests nan 1.0) (tests 1 nan) (tests nan nan) (tests inf nan) (tests inf 1) (tests 1 inf))
(println (< 1 2 3) (< 1 3 2) (>= 3 3 1) (<= 1 1 2 2) (> 3 2 2) (< 5))
(println (let [< >] (< 1 2)) (let [>= (fn [a b] :mine)] (>= 1 2)))
(println (loop [i 0 n 0] (if (< i 10) (recur (+ i 1) (+ n i)) n)))
(defn tak [x y z] (if (< y x) (tak (tak (- x 1) y z) (tak (- y 1) z x) (tak (- z 1) x y)) z))
(println (tak 18 12 6))
(< 1 "a")
(>= "a" 1)
(< 1 2 "a")
"""
want = """[true false true false false] [false false true true true] [false true false true false] [true false true false false] [false false true true false]
[true false true false false] [false false true true false]
##NaN ##Inf ##-Inf 1.5 3.5 5.0 0.5 1000.0 0.0025
[false false false false false] [false false false false false] [false false false false true] [false false false false false] [false true false true false] [true false true false false]
true false true true false true
false :mine
45
7
"""
errors = ["<stdin>:14:1: < requires numeric operands", "<stdin>:15:1: >= requires numeric operands",
          "<stdin>:16:1: < requires numeric operands"]
for tier in ("t1", "t2", "auto"):
    p = subprocess.run([binary, "--tier", tier], input=program, text=True, capture_output=True,
                       timeout=60)
    got = [line for line in p.stdout.splitlines() if not line.startswith("#'") and line != "nil"]
    assert (p.returncode, got, p.stderr.splitlines()) == (0, want.splitlines(), errors), p
    print(f"{tier}: ordering, floats, NaN and shadowed operators passed")

compare(r"""
(prn (map (fn [n] [(neg? n) (zero? n) (pos? n)]) [-1 0 1 1/2 -0.0 ##Inf ##-Inf ##NaN]))
(prn (map (fn [x] [(integer? x) (int? x) (ratio? x) (rational? x) (float? x) (double? x)])
          [nil 1 1/3 1.0 (float 2.5) (double 1) 9223372036854775808]))
(prn (map (fn [n] [(nat-int? n) (pos-int? n) (neg-int? n)]) [nil -1 0 1 1.0 1/3]))
(prn [(int \a) (int -1.9) (int 3/2) (int ##NaN) (int 2147483647) (int -2147483648)])
(prn [(try (int 2147483648) (catch Exception e :overflow))
      (try (int 2147483647.1) (catch Exception e :overflow))
      (try (int nil) (catch Exception e :invalid))
      (try (zero? "0") (catch Exception e :invalid))])
(prn [(float 1.5) (double 2) (= 1.5 (float 1.5)) (str (float 1.5)) (= 0.0 -0.0)
      (get {(float 1.5) :ok} 1.5) (float 0.1)])
(prn [(NaN? ##NaN) (NaN? 1/2) (infinite? ##-Inf) (infinite? ##NaN)])
""", """([true false false] [false true false] [false false true] [false false true] [false true false] [false false true] [true false false] [false false false])
([false false false false false false] [true true false true false false] [false false true true false false] [false false false false true true] [false false false false true false] [false false false false true true] [true false false true false false])
([false false false] [false false true] [true false false] [true true false] [false false false] [false false false])
[97 -1 1 0 2147483647 -2147483648]
[:overflow :overflow :invalid :invalid]
[1.5 2.0 true "1.5" true :ok 0.1]
[true false true false]
""", "numeric predicates, integer conversion and type boundaries")

compare("""
(prn [(+ 2N 3) (- 0N) (* 3N 4N) (/ 4N 2) (/ 3N 2) (+ 1/2 2N)])
(prn [(+ 1.00M 2M) (- 0.00M 1) (* 1.20M 2.0M) (/ 1.00M 2) (/ 2M 2.00M)])
(prn [(+ 0.1M 0.2M) (+ 1M 1/2) (* 2M 0.5) (inc 1.00M) (dec -1N)])
(prn [(== 1 1N 1.0 1M) (< 1N 1.5M 2.0) (<= 0M 0N) (> 2M 1N) (= 1M 1)])
(prn [(try (/ 1M 3M) (catch ArithmeticException e :nonterminating))
      (try (+ 9223372036854775807 1) (catch ArithmeticException e :overflow))
      (try (inc 9223372036854775807) (catch ArithmeticException e :overflow))
      (try (* 4294967296 4294967296) (catch ArithmeticException e :overflow))])
(prn [(+' 9223372036854775807 1) (dec' -9223372036854775808) (*' 4294967296 4294967296)])
(prn [(apply + [1N 2 3]) (reduce + [1M 2 3]) (apply * [1.00M 2 3])])
(prn [(+ 1/2 1/2) (* 1/2 4) (/ 2 1/2) (/ -9223372036854775808 -1) (/ 0 1/2)])
(prn [(/ 1.0 0.0) (/ 0.0 0.0) (/ 0M 0.01M) (/ 1M 0.01M) (/ 1M 0.20M)])
(prn [(even? 4N) (odd? 1N) (range 1.0M 2M 0.25M) (range 0N 3N)])
(prn [(long -1.9M) (long 3/2) (long 1N) (long 9223372036854775808.0) (long ##NaN)
      (try (long 9223372036854775808) (catch Exception e :overflow))
      (try (long ##Inf) (catch Exception e :overflow))])
(prn [(< nil) (== "x") (>= :word) (< 2 1 nil) (== 2 1 nil)
      (try (<= 1 2 nil) (catch Exception e :invalid))])
(prn [(== 1/3 0.3333333333333333) (== 9223372036854775807 9.223372036854776e18)
      (> 100000000000000000001 1e20) (<= 100000000000000000001 1e20)])
(defn product [x y] (try (* x y) (catch ArithmeticException e :overflow)))
(prn [(product 4294967296 4294967296) (product 3N 4) (product 1.00M 3)])
""", """[5N 0N 12N 2N 3/2 5/2]
[3.00M -1.00M 2.400M 0.50M 1M]
[0.3M 1.5M 1.0 2.00M -2N]
[true true true true false]
[:nonterminating :overflow :overflow :overflow]
[9223372036854775808N -9223372036854775809N 18446744073709551616N]
[6N 6M 6.00M]
[1N 2N 4N 9223372036854775808N 0N]
[##Inf ##NaN 0E+2M 1E+2M 5M]
[true true (1.0M 1.25M 1.50M 1.75M) (0N 1N 2N)]
[-1 1 1 9223372036854775807 0 :overflow :overflow]
[true true true false false :invalid]
[true true false true]
[:overflow 12N 3.00M]
""", "exact arithmetic, decimal scale, checked and promoting operations")

compare(r"""
(def b (byte 1))
(def s (short 1))
(prn [(instance? Byte b) (instance? Short s) (instance? Number b) (instance? Short b)
      (integer? b) (rational? s) (int? b) (pos-int? s) (neg-int? (byte -1))
      (nat-int? b) (even? (short 2)) (odd? b)])
(prn [(= b s 1 1N) (= (hash b) (hash s) (hash 1)) (get {b :a} 1) (get {1 :a} s)
      (= (sorted-map b :a) {1 :a}) (= [b s] [1 1])])
(prn [(get [0 1] b) (nth "ab" s)
      (try ([1 2] s) (catch Throwable e :invalid))
      (try (assoc [0] b 2) (catch Throwable e :invalid)) (find [0 1] b)
      (+ b s) (inc (byte 127)) (+ s 1.0M) (bigint b) (str b s)])
(prn [(byte -128) (short -32768) (short 32767) (byte 127) (byte -1.9)
      (short 3/2) (byte \a) (short 10N) (short 10.9M)])
(prn [(try (byte 127.1) (catch Throwable e :range))
      (try (short -32768.1) (catch Throwable e :range))
      (try (byte 128) (catch Throwable e :range))
      (try (short 32768) (catch Throwable e :range))])
""", r"""[true true true false true true true true true true true true]
[true true :a :a true true]
[nil \b :invalid :invalid nil 2 128 2.0M 1N "11"]
[-128 -32768 32767 127 -1 1 97 10 10]
[:range :range :range :range]
""", "signed byte and short classes, boundaries, arithmetic and collection keys")

compare("""
(prn [(bit-and -1 15 7 3) (bit-or (byte 1) (short 2) 4) (bit-xor 7 3 1)
      (bit-and-not 15 3 4) (bit-not -9223372036854775808)])
(prn [(bit-shift-left 1 63) (bit-shift-left 1 64) (bit-shift-left 1 -1)
      (bit-shift-left -9223372036854775808 1) (bit-shift-right -1 1)
      (unsigned-bit-shift-right -1 1) (unsigned-bit-shift-right -1 64)])
(prn [(bit-test -1 63) (bit-test 1 64) (bit-flip 0 -1)
      (bit-clear -1 63) (bit-set 0 2147483648)])
(prn [(try (bit-not 1N) (catch Throwable e :bad))
      (try (bit-and 1 1.0) (catch Throwable e :bad))
      (try (bit-set 1 nil) (catch Throwable e :bad))
      (try (bit-shift-left 1 1/2) (catch Throwable e :bad))
      (try (apply bit-or [1]) (catch Throwable e :arity))])
""", """[3 7 5 8 9223372036854775807]
[-9223372036854775808 1 -9223372036854775808 0 -1 9223372036854775807 -1]
[true true -9223372036854775808 9223372036854775807 1]
[:bad :bad :bad :bad :arity]
""", "64-bit bit operations, masked distances and invalid operands")
