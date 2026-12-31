# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Sets and joins, including keys whose values are nil or false."""
import argparse
import os
from pathlib import Path
import subprocess
from tempfile import TemporaryDirectory
from zipfile import ZipFile

from clojure_reference import binary, compare

program = """
(ns orchard (:require [clojure.set :as s]))
(def a ^:kept #{nil false "Aa" "BB" 1})
(def b #{nil "BB" 2})
(def c (disj a nil "Aa"))
;;gc
(println [(set? c) (set? {}) (= c #{false "BB" 1}) (:kept (meta c))
          (contains? a nil) (contains? a "Aa") (disj nil 42)])
(println [(s/union) (= a (s/union a)) (= (s/union a b) (conj a 2))
          (= (s/union #{} a b #{3}) (conj a 2 3))])
(println [(= (s/intersection a) a) (= (s/intersection a b) #{nil "BB"})
          (= (s/intersection a b c) #{"BB"})])
(println [(= a (s/difference a)) (= (s/difference a b) #{false "Aa" 1})
          (= (s/difference a b c) #{"Aa"})])
(println [(s/subset? #{nil false} a) (s/superset? b a) (s/subset? #{} a)
          (= (s/select odd? #{1 2 3 4}) #{1 3})])
(def fruit #{{:id 1 :fruit :pear} {:id 2 :fruit :apple} {:id 3 :fruit :pear}})
(def price #{{:fruit :pear :amount 10} {:fruit :plum :amount 20}})
(def expected #{{:id 1 :fruit :pear :amount 10} {:id 3 :fruit :pear :amount 10}})
(println [(= (s/project fruit [:fruit]) #{{:fruit :pear} {:fruit :apple}})
          (= (s/rename fruit {:fruit :name}) #{{:id 1 :name :pear} {:id 2 :name :apple} {:id 3 :name :pear}})
          (= (s/rename-keys {:a false :b nil} {:a :b :b :a}) {:a nil :b false})])
(println [(= (s/map-invert {:a false :b nil}) {false :a nil :b})
          (count (get (s/index fruit [:fruit]) {:fruit :pear}))])
(println [(= (s/join fruit price) expected)
          (= (s/join price fruit) expected)
          (= (s/join fruit (s/rename price {:fruit :name}) {:fruit :name})
             #{{:id 1 :name :pear :fruit :pear :amount 10}
               {:id 3 :name :pear :fruit :pear :amount 10}})
          (count (s/join fruit #{{:a 1} {:a 2}})) (s/join #{} fruit)])
(println [(= (select-keys {:a nil :b false} [:a :c]) {:a nil})
          (= (set (keys {:a 1 :b 2})) #{:a :b}) (= (set (vals {:a 1 :b 2})) #{1 2})
          (keys {}) (vals nil)])
"""
expected = """[true false true true true true nil]
[#{} true true true]
[true true true]
[true true true]
[true false true true]
[true true true]
[true 2]
[true true true 6 #{}]
[true true true nil nil]
"""


def upstream():
    from accept import jars, reference_jar

    classpath = [reference_jar(*jar) for jar in jars]
    os.environ["CLOJURE_REFERENCE"] = os.pathsep.join(classpath)
    template = """(require '[clojure.template :as t])
(prn (t/apply-template '[x] '(+ x 1) [41]))
(t/do-template [n] (prn (inc n)) 1 41)
"""
    output = "(+ 41 1)\n2\n42\n"
    jvm = subprocess.run(["java", "-cp", os.environ["CLOJURE_REFERENCE"], "clojure.main", "-"],
                         input=template, capture_output=True, text=True, timeout=60, check=True)
    assert (jvm.stdout, jvm.stderr) == (output, ""), jvm
    with TemporaryDirectory() as directory, ZipFile(classpath[0]) as jar:
        root = Path(directory)
        jar.extract("clojure/template.clj", root)
        source = jar.read("clojure/set.clj")
        (root / "set.clj").write_bytes(source)
        # require would otherwise resolve Evergreen's preinstalled clojure.set.
        assert source.count(b"clojure.set") == 1
        (root / "pinned_set.clj").write_bytes(source.replace(b"clojure.set", b"pinned-set"))
        (root / "check.clj").write_text(program.replace("clojure.set", "pinned-set"))
        (root / "template.clj").write_text(template)
        for tier in ("auto", "t1", "t2"):
            for file, want in (("set.clj", ""), ("check.clj", expected), ("template.clj", output)):
                p = subprocess.run([binary, "--tier", tier, root / file], text=True,
                                   capture_output=True, timeout=60)
                assert (p.returncode, p.stdout, p.stderr) == (0, want, ""), p
            print(f"{tier}: upstream clojure.set and clojure.template passed")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--upstream", action="store_true", help="also run the pinned jar sources")
    if parser.parse_args().upstream:
        if not __debug__:
            raise SystemExit("Upstream comparisons require Python assertions")
        upstream()
    compare(program, expected, "clojure.set operations, nil and false keys, joins and cartesian products")
