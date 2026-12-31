# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Exercise Clojure reader syntax before evaluation and macro expansion."""
import subprocess

from clojure_reference import binary, compare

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

for src in ("#_", r"\unknown", r"\u123", r"\ud800", r"\o400", r'"\u0xyz"', r'"\400"'):
    p = subprocess.run([binary, "-"], input=src, capture_output=True, text=True, timeout=20)
    assert p.returncode == 1 and "<stdin>:1:1" in p.stderr, (src, p)

for src in ("#?[:default 1]", "#?(:else)", "#?(bad 1)", "#?(:none 2)",
            "#?@(:default [1])", "[#?@(:default 1)]"):
    p = subprocess.run([binary, "-"], input=src, capture_output=True, text=True, timeout=20)
    assert p.returncode == 1 and "<stdin>:1:" in p.stderr, (src, p)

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

for src in ("#?(:default #foreign 42)", "1/0", "0x", "09", "##Unknown"):
    p = subprocess.run([binary, "-"], input=src, capture_output=True, text=True, timeout=20)
    assert p.returncode == 1 and "<stdin>:1:" in p.stderr, (src, p)
