# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Check Clojure text processing and lazy group boundaries."""
import os
from pathlib import Path
import subprocess
from tempfile import TemporaryDirectory
from clojure_reference import binary, compare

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
