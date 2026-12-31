# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Portable EDN input, explicit tag handlers and rejection of executable forms."""
import os
from pathlib import Path
import subprocess
from tempfile import TemporaryDirectory
from clojure_reference import binary, compare

compare(r"""
(require '[clojure.edn :as edn])
(let [id #uuid "01234567-89AB-CDEF-0123-456789ABCDEF"
      another (parse-uuid (str id))]
  (prn id (str id) (instance? java.util.UUID id) (uuid? another))
  (println id)
  (prn (get {id :ok} another) (hash id) (compare id #uuid "ffffffff-ffff-ffff-ffff-ffffffffffff"))
  (prn (edn/read-string (pr-str id)) (edn/read-string {:readers {'uuid identity}} (pr-str id))))
(prn (mapv #(try (parse-uuid %) (catch Throwable e :bad))
           [nil 1 "" "0-0-0-0-0" "+5-4-3-2-1" "5-4-3-DEADBEEF0002-9000000001" "1-2-3-4-5-6" "1-2-3-4-"]))
(let [u (random-uuid)]
  (prn (uuid? u) (= u (parse-uuid (str u))) (boolean (re-matches #".{14}4...-[89ab].{16}" (str u)))))
(prn (try (edn/read-string "#uuid \"invalid\"") (catch Throwable e :bad)))
""", """#uuid "01234567-89ab-cdef-0123-456789abcdef" "01234567-89ab-cdef-0123-456789abcdef" true true
#uuid "01234567-89ab-cdef-0123-456789abcdef"
:ok 0 1
#uuid "01234567-89ab-cdef-0123-456789abcdef" "01234567-89ab-cdef-0123-456789abcdef"
[:bad :bad nil #uuid "00000000-0000-0000-0000-000000000000" #uuid "00000005-0004-0003-0002-000000000001" #uuid "00000005-0004-0003-0002-009000000001" nil nil]
true true true
:bad
""", "UUID literals, EDN tag overrides, abbreviated fields, hash, order and v4 generation")

compare(r"""
(require '[clojure.edn :as e])
(prn (e/read-string "[1 :ok]"))
(prn (e/read-string "{:items [false nil #_1 2 #{:ok}]}"))
(prn (e/read-string "(println :must-stay-data)"))
(prn [(e/read-string "") (e/read-string nil) (e/read-string {:eof false} " ;none")])
(prn (e/read-string {:readers {'app/count inc}} "#app/count 41"))
(prn (e/read-string {:default vector} "#demo/value {:x 42}"))
(prn (e/read-string "1 2"))
(prn (e/read-string "'quoted"))
""", """[1 :ok]
{:items [false nil 2 #{:ok}]}
(println :must-stay-data)
[nil nil false]
42
[demo/value {:x 42}]
1
'quoted
""", "EDN collections, data lists, end-of-input and tagged values")

for bad in ("#=(println 42)", "#unknown 42", "#(+ % 1)", "#'x", "@v", "::local",
            "{:a 1 :a 2}", "#{1 1}", "[1 2"):
    proc = subprocess.run([binary, "-"], text=True, timeout=20, capture_output=True,
                          input=f"""(require 'clojure.edn)
(println (clojure.edn/read-string "{bad}"))
""")
    assert proc.returncode == 1 and not proc.stdout and "<stdin>:2:" in proc.stderr, proc

with TemporaryDirectory() as directory:
    program = Path(directory) / "input.clj"
    program.write_text("""
(require '[clojure.edn :as e])
(prn [(e/read) (e/read *in*) (e/read {:eof :done} *in*)])
""")
    commands = [[binary, "--tier", tier] for tier in ("t1", "t2", "auto")]
    if os.environ.get("CLOJURE_REFERENCE"):
        commands.append(["java", "-cp", os.environ["CLOJURE_REFERENCE"], "clojure.main"])
    for command in commands:
        proc = subprocess.run([*command, program], input="nil [1 2]\n", text=True,
                              capture_output=True, timeout=30)
        assert (proc.returncode, proc.stdout, proc.stderr) == (0, "[nil [1 2] :done]\n", ""), proc
        print(f"{command[-1]}: successive EDN reads and explicit EOF passed")
