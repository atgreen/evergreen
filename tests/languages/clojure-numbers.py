# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Check ordering, float literals, NaN and Infinity, and a shadowed operator."""
from pathlib import Path
import subprocess

from clojure_reference import compare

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
[true false true false false] [false true false true false]
##NaN ##Inf ##-Inf 1.5 3.5 5.0 0.5 1000.0 0.0025
[false false false false false] [false false false false false] [false false false false false] [false false false false false] [false true false true false] [true false true false false]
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
