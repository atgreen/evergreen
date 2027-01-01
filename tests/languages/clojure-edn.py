# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Portable EDN input, explicit tag handlers and rejection of executable forms."""
from hashlib import sha256
import os
import random
from pathlib import Path
import subprocess
from tempfile import TemporaryDirectory
from clojure_reference import binary, compare

compare(r"""
(require '[clojure.edn :as e] '[clojure.string :as s])
(prn (mapv (fn [v] (mapv #(try (e/read-string % v) (catch Throwable e :bad))
                           [{} nil {:eof :end} {:eof nil}])) ["" nil " " "nil" "#_1" ";comment"]))
(prn (mapv #(try (e/read-string %) (catch Throwable e :bad))
           ["#_ ^String \"\"" "^:t 1" "^:ok nil" "#_ ^:t {}" "-1/2" "+02/03" "#:foo{:x 1 :foo/x 2}"
            "#::alias{:x 1}" "#:foo/bar{}" "#:foo[]" "#:foo{:x}" "#:nil{}" "#:foo ;note\n{}"]))
(let [m (e/read-string "#:foo{:a 1 :_/b 2 :other/c 3 d 4 _/e 5 :f {:x 6} 7 8}")]
  (prn (mapv m [:foo/a :b :other/c 'foo/d 'e :foo/f 7])))
(prn (= #:foo{:x 1} {:foo/x 1}) (= #::{:x 1} {:user/x 1})
     (= #::s{:x 1} {:clojure.string/x 1}) (= '#:foo{a 2} '{foo/a 2}))
(prn (mapv #(try (e/read-string %) (catch Throwable e :bad))
   [":" ":/" "/" "foo/" "/foo" ":/foo" ":foo/" "a//" "foo/bar/baz" ":foo/bar/baz" "x:" ":x:" "x::y" "a:/b" ":b/3" "x/2" "a//b" ":9" "a/b/"]))
(prn (mapv #(try (e/read-string %) (catch Throwable e :bad))
   ["5." "5.e2" "5.M" ".5" "1e++2" "1e+-2" "-1e400" "1.0e-400" "01.0" "9223372036854775808" ";hello\r42" ";abc\r\n7"]))
(prn (mapv #(try (e/read-string %) (catch Throwable e :bad))
    ["'foo" "foo@bar" "foo~bar" "foo^bar" "foo#bar" "a::" ":a::b" ":foo/1a" "a/-12" "a/+" "a/::b" "foo//bar" "a/b//c" "a///"]))
(prn (.getTime #inst "1970") (. #inst "1969-12-31T23:59:59.999Z" getTime))
""", r"""[[:bad :bad :end nil] [nil nil nil nil] [:bad :bad :end nil] [nil :bad nil nil] [:bad :bad :end nil] [:bad :bad :end nil]]
[:bad :bad :bad nil -1/2 2/3 :bad :bad :bad :bad :bad :bad :bad]
[1 2 3 4 5 {:x 6} 8]
true true true true
[:bad :/ / :bad :bad :bad :bad a// foo/bar/baz :foo/bar/baz :bad :bad :bad :bad :bad :bad a//b :9 :bad]
[5.0 500.0 5M .5 :bad :bad ##-Inf 0.0 1.0 9223372036854775808N 42 7]
['foo :bad :bad foo foo#bar :bad :bad :bad a/-12 a/+ :bad foo//bar a/b//c a///]
0 -1
""", "EDN namespaced keys, signed numbers, tokens, explicit EOF, discard and date accessors")

compare(r"""
(require '[clojure.edn :as e])
(let [x #inst "2010-11-12T13:14:15.666-05:00" y #inst "2010-11-12T18:14:15.666Z"]
  (prn x (= x y) (inst? x) (inst? "today") (inst-ms x) (inst-ms* x))
  (prn (get {x :same} y) (compare x #inst "2011") (instance? java.util.Date x))
  (prn (e/read-string (pr-str x)) (e/read-string {:readers {'inst identity}} "#inst \"custom\"")))
(prn (inst-ms #inst "0000") (inst-ms (e/read-string "#inst \"0000\"")))
(prn (mapv inst-ms [#inst "1970" #inst "1969-12-31T23:59:59.999Z" #inst "2000-02-29T01:00:00+01:00"]))
(prn (mapv #(try (e/read-string (str "#inst " (pr-str %))) (catch Throwable e :bad))
           ["2023-02-29" "2020-13" "2020-01-01T24:00:00" "2020-01-01T00:00:00+2500"]))
""", """#inst "2010-11-12T18:14:15.666-00:00" true true false 1289585655666 1289585655666
:same -1 true
#inst "2010-11-12T18:14:15.666-00:00" "custom"
-62135769600000 -62167392000000
[0 -1 951782400000]
[:bad :bad :bad :bad]
""", "instant offsets, EDN overrides, epoch boundaries and invalid dates")

# Pin the JVM's UTC text, epoch milliseconds and hash together.
rng = random.Random(4567)
dates = ["0001", "0000", "1582-10-04", "1582-10-05", "1582-10-15", "2000-01-01T00:00:00.999+23:59"]
for _ in range(120):
    dates.append(f"{rng.randint(1,9999):04d}-{rng.randint(1,12):02d}-{rng.randint(1,28):02d}"
                 f"T{rng.randint(0,23):02d}:{rng.randint(0,59):02d}:{rng.randint(0,59):02d}."
                 f"{rng.randint(0,999999):06d}{rng.choice('+-')}{rng.randint(0,14):02d}:30")
program = '(doseq [t [' + ' '.join(f'#inst "{s}"' for s in dates) + ']] (prn t (inst-ms t) (hash t)))'
commands = [[binary, "--tier", tier] for tier in ("auto", "t1", "t2")]
if os.environ.get("CLOJURE_REFERENCE"):
    commands.append(["java", "-cp", os.environ["CLOJURE_REFERENCE"], "clojure.main"])
for command in commands:
    result = subprocess.run([*command, "-"], input=program, text=True, capture_output=True, timeout=30)
    assert result.returncode == 0 and not result.stderr, result
    assert sha256(result.stdout.encode()).hexdigest() == "f8b8ddbf66cf8ca8b9a7bb9c64dc78380a0f895aad4f4f842b8d8988cb51804d", result
    print(f"{command[-1]}: {len(dates)} instant samples passed")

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

compare(r"""
(require '[clojure.edn :as edn])
(prn *print-namespace-maps* (pr-str {:demo/x 1}) (str {:demo/x 1})
     (binding [*print-namespace-maps* false] (pr-str {:demo/x 1})))
(prn (print-str {'foo/a "text"}) (pr-str {:a/b {:c/d 2}}) (pr-str {:foo// 1}) (pr-str {}))
(doseq [m [{:foo/a 1 :foo/b 2} {'foo/a 1 :foo/b 2} {:foo/a 1 :b 2}
           {:foo/a 1 :bar/b 2} {:foo/a 1 2 3} #{:foo/a}]]
  (let [s (pr-str m)]
    (prn (= "#:" (subs s 0 2)) (= m (edn/read-string s)))))
""", r"""true "#:demo{:x 1}" "#:demo{:x 1}" "{:demo/x 1}"
"#:foo{a text}" "#:a{:b #:c{:d 2}}" "#:foo{:/ 1}" "{}"
true true
true true
false true
false true
false true
false true
""", "shared map prefixes, dynamic printing and readable EDN round trips")
