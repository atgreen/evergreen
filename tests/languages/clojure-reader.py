# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Exercise Clojure reader syntax before evaluation and macro expansion."""
import subprocess

from clojure_reference import binary, compare

compare(r"""
(require '[clojure.edn :as edn])
(prn [5. -5.e2 1e400 -1e400 1e-400 -0.0 01.0 5.M])
(prn (mapv #(try (edn/read-string %) (catch Throwable e :bad))
           ["5." "-5.e2" "1e400" "-1e400" "1e-400" "-0.0" "01.0" "5.M"
            "1e++2" "1e+-2" "1e-" "2.2.2" "1e2D" "2.0f"]))
""", """[5.0 -500.0 ##Inf ##-Inf 0.0 -0.0 1.0 5M]
[5.0 -500.0 ##Inf ##-Inf 0.0 -0.0 1.0 5M :bad :bad :bad :bad :bad :bad]
""", "float literals, exponent signs, overflow and underflow in source and EDN")

compare(r"""
#_(println :ignored)
(prn [1 #_2 3 #_4] (#_1) {:k #_1 2} [#_#_1 2 3])
(prn '#_ignored :kept)
(prn [\a \space \newline \tab \return \formfeed \backspace \u03bb \o141 \, \] \\])
(prn [(= \a (first "abc")) (= \u00e9 \é) (= "aλ" "\141\u03bb")])
(println (str \a \space \u03bb))
#_:discarded
""", r"""[1 3] () {:k 2} [3]
:kept
[\a \space \newline \tab \return \formfeed \backspace \λ \a \, \] \\]
[true true true]
a λ
""", "discard at boundaries, named characters, Unicode and octal literals")

for src in ("#_", r"\unknown", r"\u123", r"\ud800", r"\o400", r'"\u0xyz"', r'"\400"',
            "1e++2", "1e+-2", "1e-", "2.2.2", "1e2D", "2.0f"):
    p = subprocess.run([binary, "-"], input=src, capture_output=True, text=True, timeout=20)
    assert p.returncode == 1 and "<stdin>:1:1" in p.stderr, (src, p)

for src in ("#?[:default 1]", "#?(:else)", "#?(bad 1)", "#?(:none 2)",
            "#?(:default 1 1/0)", "#?(:default 1 (2 3])",
            "#?@(:default [1])", "[#?@(:default 1)]"):
    p = subprocess.run([binary, "-"], input=src, capture_output=True, text=True, timeout=20)
    assert p.returncode == 1 and "<stdin>:1:" in p.stderr, (src, p)

for tier in ("t1", "t2", "auto"):
    p = subprocess.run([binary, "--tier", tier, "-"], text=True, capture_output=True, timeout=20,
                       input="""(prn [#?(:default 1 (:ignored) (:other))
                                     #?(:default false :else)
                                     #?(:default nil #foreign x)
                                     #?@(:default [2 3] 4)])""")
    assert (p.returncode, p.stdout, p.stderr) == (0, "[1 false nil 2 3]\n", ""), p

compare("""
(prn [0x2a -0X2A 052 +42 -3/6 6/3 4/6 ##Inf ##-Inf ##NaN])
(println ##Inf ##-Inf ##NaN)
(prn [(str ##Inf) (str ##-Inf) (str ##NaN)])
(require '[clojure.edn :as edn])
(prn (edn/read-string "[##Inf ##-Inf ##NaN 0x2a 1/2]"))
""", """[42 -42 42 42 -1/2 2 2/3 ##Inf ##-Inf ##NaN]
##Inf ##-Inf ##NaN
["Infinity" "-Infinity" "NaN"]
[##Inf ##-Inf ##NaN 42 1/2]
""", "radices, exact ratios, symbolic floats and their string conversions")

for src in ("#?(:default #foreign 42)", "1/0", "0x", "09", "##Unknown", "1/1N", "2.2N", "1.2.3M", "1eM",
            "1r0", "37r1", "02r10", "2r12", "2r-1", "16r", "16rffN"):
    p = subprocess.run([binary, "-"], input=src, capture_output=True, text=True, timeout=20)
    assert p.returncode == 1 and "<stdin>:1:" in p.stderr, (src, p)

compare("""
(require '[clojure.edn :as e])
(prn [1N -1N 0x2aN 9223372036854775808 1.20M -0.0M 1e10M 1e-7M -1.23e-3M])
(prn [(str 1N) (str 0.50M) (str 9223372036854775808) (str 1e-7M)])
(prn [(= 1N 1) (= 1M 1) (= 1M 1.0M) (= 1/2 0.5M)
      (get {1N :ok} 1) (get {0.50M :half} 0.5M)])
(prn (map (fn [x] [(number? x) (integer? x) (int? x) (rational? x) (decimal? x)])
          [1N 0.50M]))
(prn (e/read-string "[1N -3.4M 1e-10M]"))
(prn [(bigint "12345678901234567890") (bigint -1.25M) (bigdec "1.23450") (bigdec 1/8)])
""", """[1N -1N 42N 9223372036854775808N 1.20M 0.0M 1E+10M 1E-7M -0.00123M]
["1" "0.50" "9223372036854775808" "1E-7"]
[true false true false :ok :half]
([true true false true false] [true false false true true])
[1N -3.4M 1E-10M]
[12345678901234567890N -1N 1.23450M 0.125M]
""", "exact integer and decimal tags, scale, hashing and EDN reading")

compare(r"""
(prn [2r0010 -2R11 +3r20 8r17 16rFF 36rN 36rAN 36rM 10r9223372036854775808])
(prn [(char 65) (char 65N) (char 65.5) (char 65.2M) (char 131/2) (char \A)
      (try (int (char -0.9)) (catch Exception e :range)) (int (char 65535))
      (try (char 65536) (catch Exception e :range))
      (try (char -1) (catch Exception e :range))
      (try (char nil) (catch Exception e :type))])
""", r"""[2 -3 6 15 255 23 383 22 9223372036854775808N]
[\A \A \A \A \A \A :range 65535 :range :range :type]
""", "radix literals, numeric character conversion and range checks")
