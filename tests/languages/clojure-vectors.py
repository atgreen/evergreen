# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Retain versions across branch boundaries and measure allocation per update."""
import os
from pathlib import Path
import subprocess

from clojure_reference import compare

binary = Path(__file__).resolve().parents[2] / "target/release/egclj"
sizes = (32, 33, 1024, 1025, 32768, 32769)
program = """
(defn build [n]
  (loop [i 0 v []] (if (= i n) v (recur (+ i 1) (conj v i)))))
(defn check [n]
  (let [v (build n) j (- n 1)
        a (assoc v j -1) b (assoc a 0 -2) c (assoc b n -3)]
    ;;gc
    (println [(count v) (count c) (nth v 0) (nth a 0)
              (nth b 0) (nth v j) (nth a j) (nth b j) (nth c n)])))
""" + "".join(f"(check {n})\n" for n in sizes)
expected = "".join(f"[{n} {n+1} 0 0 -2 {n-1} -1 -1 -3]\n" for n in sizes)
measure = """
(defn measure [n]
  (let [v (build n) start (evergreen/allocated-bytes)
        changed (loop [i 0 x v]
                  (if (= i 1000) x (recur (+ 1 i) (assoc x 0 i))))
        used (- (evergreen/allocated-bytes) start)]
    (println [(nth changed 0) used])))
""" + "".join(f"(measure {n})\n" for n in sizes)
if os.environ.get("CLOJURE_REFERENCE"):
    p = subprocess.run(["java", "-cp", os.environ["CLOJURE_REFERENCE"], "clojure.main", "-"],
                       input=program, text=True, capture_output=True, timeout=60)
    assert (p.returncode, p.stdout, p.stderr) == (0, expected, ""), p
    print("Reference Clojure agreed on all retained versions")

for tier in ("t1", "t2", "auto"):
    p = subprocess.run([binary, "--tier", tier, "/dev/stdin"], text=True,
                       input=program.replace(";;gc", "(collect-garbage)") + measure,
                       capture_output=True, timeout=60)
    assert p.returncode == 0 and not p.stderr and p.stdout.startswith(expected), p
    rows = p.stdout[len(expected):].splitlines()
    assert len(rows) == len(sizes), p
    allocated = []
    for row in rows:
        result, used = map(int, row.strip("[]").split())
        assert result == 999 and used > 0, row
        allocated.append(used / 1000)
    # Copying all 32,769 tagged values would take over 256 KiB per update.
    assert max(allocated) < 8192 and allocated[-1] < 8 * allocated[0], allocated
    print(f"{tier}: mean bytes/update by size {dict(zip(sizes, allocated))}")

# Cross both vector leaf boundaries and the native call argument limit.
values = " ".join(f"(record-value {i})" for i in range(300))
compare("""
(def visits (atom []))
(defn record-value [x] (swap! visits conj x) x)
(def big [""" + values + """])
;;gc
(prn [(= big (range 300)) (= @visits big) (nth big 256) (count big)])
""", "[true true 256 300]\n", "large vector literals evaluate each element once in order")

compare("""
(prn [(peek nil) (pop nil) (peek []) (peek '()) (peek '(1 2)) (pop '(1 2))
      (peek [1 2]) (pop [1 2]) (pop (first {:a 1}))])
(prn [(meta (pop (with-meta [1] {:v 1}))) (meta (pop (with-meta '(1) {:l 2})))
      (try (pop []) (catch Exception e :empty))
      (try (pop '()) (catch Exception e :empty))
      (try (peek (range 3)) (catch Exception e :wrong))])
(defn shrink [n]
  (let [original (vec (range n)) shorter (pop original) again (conj shorter :new)]
    ;;gc
    (prn [(peek original) (count shorter) (peek shorter) (peek again)
          (= original (conj shorter (dec n)))])))
""" + "".join(f"(shrink {n})\n" for n in sizes),
        "[nil nil nil nil 1 (2) 2 [1] [:a]]\n[{:v 1} {:l 2} :empty :empty :wrong]\n"
        + "".join(f"[{n-1} {n-1} {n-2} :new true]\n" for n in sizes),
        "stack operations and retained vectors across root shrinkage")

compare(r"""
(def v [:a :b])
(prn [(v 1N) (get v 1N) (contains? v 1N) (assoc v 1N :c) (find v 1N)])
(prn [(v 4294967297) (get v 4294967297N) (assoc v 4294967297 :c)
      (find v 4294967297) (try (nth v 4294967297) (catch Throwable e :overflow))])
(prn [(nth v 1.5) (nth v (byte 1)) (get v 1.5 :missing) (get "ab" 1.5)])
""", r"""[:b :b true [:a :c] [1N :b]]
[:b :b [:a :c] [4294967297 :b] :overflow]
[:b :b :missing \b]
""", "numeric vector keys and checked nth conversion")
