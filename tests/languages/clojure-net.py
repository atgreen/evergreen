# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Exercise the native TCP extension on loopback only."""
import subprocess

from clojure_reference import binary

echo = binary.parents[2] / "examples/clojure/echo.clj"
checks = """
(require '[evergreen.net :as net])
(defn attempt [f] (try (f) (catch Throwable e (or (net/error-kind e) :error))))
(def listener (net/listen 0))
(with-open [s listener]
  (prn (attempt #(net/accept s {:timeout-ms 20})))
  (with-open [c (net/connect "127.0.0.1" (net/local-port s) {:timeout-ms 2000})
              p (net/accept s {:timeout-ms 2000 :read-timeout-ms 50})]
    (prn (= (net/peer-port c) (net/local-port s)) (= (net/local-port c) (net/peer-port p)))
    (prn (attempt #(binding [*in* p] (read-line))))
    (binding [*out* c] (println "ok") (flush))
    (net/close! c)
    (prn (binding [*in* p] [(read-line) (read-line)]))))
(prn (attempt #(net/local-port listener)) (net/close! listener))
"""
for tier in ("t1", "t2", "auto"):
    for source, expected in [(echo.read_text(), "Hello, 🌲\n"),
                             (checks, ':timeout\ntrue true\n:timeout\n["ok" nil]\n:error nil\n')]:
        p = subprocess.run([binary, "--tier", tier, "/dev/stdin"], text=True,
                           input=source, capture_output=True, timeout=20)
        assert (p.returncode, p.stdout, p.stderr) == (0, expected, ""), p
    print(f"{tier}: TCP echo, timeouts, recovery and cleanup passed")
