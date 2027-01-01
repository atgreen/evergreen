# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Load script-relative namespaces with isolated aliases and referred names."""
import os
from pathlib import Path
import shutil
import subprocess
from tempfile import TemporaryDirectory

from clojure_reference import binary, compare

compare("""
(require '[clojure.string :as s :refer [trim]])
(def local 42)
(prn (= #'inc (resolve 'inc)) (= #'local (resolve 'user/local))
     (= #'trim (resolve 'trim)) (= #'trim (resolve 's/trim))
     (= #'trim (ns-resolve 'user 's/trim))
     (= #'inc (ns-resolve 'user {} 'inc)))
(prn (resolve 'absent) (resolve 'missing/x) (resolve '{inc false} 'inc)
     (resolve '{inc nil} 'inc) (= Exception (resolve 'java.lang.Exception)))
(prn (mapv (fn [x] (try (let [r (find-var x)] (cond (nil? r) nil (= r #'inc) :inc :else :other))
                        (catch Throwable e :bad)))
           ['inc 'user/inc 'clojure.core/inc 's/trim 'clojure.string/trim 'missing/x :x nil]))
(prn (mapv #(try (boolean (resolve %)) (catch Throwable e :bad)) [nil :x "foo" 123 'String 'java.lang.String 'String. 'if]))
(prn (try (ns-resolve 'missing 'inc) (catch Throwable e :missing)))
(defmacro resolve-at [sym] (list 'quote (resolve &env sym)))
(prn (let [inc 42] (resolve-at inc)) (= #'inc (resolve-at inc)) (= #'local (resolve-at local)))
(let [n (create-ns 'new.space)]
  (prn (boolean (ns-resolve n 'inc)) (boolean (ns-resolve n 'String)))
  (intern n 'v 42)
  (prn (binding [*ns* n] [(deref (resolve 'v)) (resolve 'local)])))
(defmacro resolved [] (resolve 'inc))
(prn (var? (resolved)) (= #'inc (resolved)) ((resolved) 41))
(prn (= #'inc (eval (list 'quote #'inc))) (= #'inc (eval #'inc)))
(def token String)
(prn (= #'token (resolve 'token)) (= #'token (get (ns-interns *ns*) 'token)))
""", """true true true true true true
nil nil nil nil true
[:bad nil :inc :bad :other :bad :bad :bad]
[:bad :bad :bad :bad true true false false]
:missing
nil true true
false true
[42 nil]
true true 42
true true
true true
""", "resolve, ns-resolve, find-var, aliases, shadowing and Vars as macro results")

compare("""
(let [n (create-ns 'trial.runtime)
      v (intern n (with-meta 'x {:label 1}))]
  (prn (identical? n (create-ns 'trial.runtime)) (var? v) (bound? v) (:label (meta v)))
  (prn (identical? v (intern 'trial.runtime 'x nil)) (bound? v) @v)
  (intern n 'x 42)
  (prn (identical? v (get (ns-interns n) 'x)) @v (:label (meta v)))
  (prn (try (intern n 'other/y 1) (catch Throwable e :bad))
       (try (intern n :bad) (catch Throwable e :bad))))
""", """true true false 1
true true nil
true 42 1
:bad :bad
""", "create-ns, intern, metadata and the difference between unbound and nil")

with TemporaryDirectory() as directory:
    root = Path(directory)
    app = root / "app"
    lib = app / "demo"
    lib.mkdir(parents=True)
    exe = shutil.copy(binary, root)
    (lib / "fruit_box.clj").write_text("""
(ns demo.fruit-box)
(println :loaded)
(def loaded-in (ns-name *ns*))
(defmacro caller [] (str (ns-name *ns*)))
(def ^:private secret 20)
(defn- read-secret [] secret)
(def n (read-secret))
(defn plus [x] (+ n x))
(defmacro twice [x] `(+ ~x ~x))
(defrecord Box [count])
(definterface Describe (describe [value]))
(defn info [x] (.describe x 21))
(defn value [box] (:count box))
""")
    (lib / "report.clj").write_text("""
(ns demo.report (:require [demo.fruit-box :as b :refer [plus]]))
(def loaded-in (ns-name *ns*))
(defn make-report [x] [(plus x) (b/twice 21) (b/value (b/->Box 42))])
""")
    (lib / "fruit_box.cljc").write_text("(ns demo.fruit-box)\nmissing")
    (lib / "shared.cljc").write_text("""
(ns demo.shared (:require [demo.fruit-box #?(:cljs :refer-macros :default :refer) [twice]]))
#?(:cljs (println :unreachable))
(def result [#?(:jank (#cpp (:member foreign)) :default (twice 21) :cljs #js {})
             #?@(:default [1 2]) #?@(:default (3 4))
             #?(:cljs 0) #?(:default nil) #?(:default false)
             #?(:egclj :portable :clj :portable)
             #?(:default :first :egclj :later) #?@(:cljs [:skipped])])
""")
    (lib / "runtime.clj").write_text("(ns demo.runtime) (println :runtime) (def value 42)")
    main = app / "main.clj"
    main.write_text("""
(prn (ns-name *ns*))
(ns demo.main (:require [demo.report :as r]
                        [demo.fruit-box :as f :refer [twice plus] :rename {plus add}]))
(require '[demo.fruit-box :as box] 'demo.shared)
(prn [f/loaded-in r/loaded-in (f/caller) (identical? *ns* (find-ns 'demo.main))
      (binding [*ns* (the-ns 'user)] (ns-name *ns*)) (ns-name *ns*)])
(prn demo.shared/result)
(println (r/make-report 22))
(println [(f/plus 22) (add 22) (twice 21) (box/value (f/->Box 42))])
(println [(= #'add #'f/plus) (demo.fruit-box/plus 22)])
(prn (class? demo.fruit_box.Describe) (nil? (resolve 'Describe))
     (= demo.fruit_box.Describe (resolve 'demo.fruit_box.Describe)))
(prn (f/info (reify demo.fruit_box.Describe (describe [_ x] (* 2 x)))))
(prn (let [p (proxy [demo.fruit_box.Describe] [] (describe [v] [v]))]
       [(instance? demo.fruit_box.Describe p) (.describe p 7)]))
(prn [(identical? #'f/plus (get (ns-publics 'demo.fruit-box) 'plus))
      (contains? (ns-interns (the-ns 'demo.fruit-box)) 'secret)
      (contains? (ns-publics 'demo.fruit-box) 'secret)
      (contains? (ns-interns *ns*) 'add)
      (try (ns-interns 'not.loaded) (catch Throwable e :missing))])
(println [::fruit ::f/fruit])
(ns demo.all (:require [demo.fruit-box :refer :all]))
(println [(plus 22) (twice 21) (value (->Box 42))])
(defn load-library [spec] (require spec))
(prn (load-library '[demo.runtime :as rt]))
(require (symbol "demo.runtime"))
(prn rt/value (try (require) (catch Throwable e :missing))
     (try (load-library 'demo.unknown) (catch Throwable e :bad)) (ns-name *ns*))
""")
    expected = ('user\n:loaded\n[demo.fruit-box demo.report "demo.main" true user demo.main]\n'
                "[42 1 2 3 4 nil false :portable :first]\n[42 42 42]\n[42 42 42 42]\n"
                "[true 42]\ntrue true true\n42\n[true [7]]\n[true true false false :missing]\n"
                "[:demo.main/fruit :demo.fruit-box/fruit]\n[42 42 42]\n"
                ":runtime\nnil\n42 :missing :bad demo.all\n")
    reference = os.environ.get("CLOJURE_REFERENCE")
    if reference:
        p = subprocess.run(["java", "-cp", reference + os.pathsep + str(app), "clojure.main", main],
                           cwd=root, text=True, capture_output=True, timeout=60)
        assert (p.returncode, p.stdout, p.stderr) == (0, expected, ""), p
        print("Reference Clojure agreed on file loading, aliases, renaming and macros")

    for tier in ("t1", "t2", "auto"):
        p = subprocess.run([exe, "--tier", tier, "app/main.clj"], cwd=root, text=True,
                           capture_output=True, env={"HOME": directory, "PATH": ""}, timeout=30)
        assert (p.returncode, p.stdout, p.stderr) == (0, expected, ""), p
        print(f"{tier}: isolated namespace loader, macro and record imports passed")

    (lib / "a.clj").write_text("(ns demo.a (:require demo.b))")
    (lib / "b.clj").write_text("(ns demo.b (:require demo.a))")
    (lib / "broken.clj").write_text("(ns demo.broken)\n(def leaked 42) (definterface Ghost (go []))\nmissing")
    (lib / "other.clj").write_text("(ns wrong)")
    (lib / "private.clj").write_text("(ns demo.private) (def ^:private hidden 42)")
    bad = """
(require 'demo.a)
(require 'demo.other)
(require 'demo.broken)
(resolve 'demo.broken.Ghost)
(ns-name *ns*)
demo.broken/leaked
(require 'demo.unknown)
(require '[demo.private :refer [hidden]])
(require '[demo.fruit-box :as f] '[demo.report :as f])
(f/plus 22)
(require '[demo.fruit-box :as f])
(f/plus 22)
(ns different (:require [demo.fruit-box :refer :all]))
secret
(f/plus 22)
(ns user)
demo.fruit-box/secret
demo.fruit-box/read-secret
(require '[demo.fruit-box :refer [read-secret]])
::unknown/fruit
(f/plus 22)
"""
    for tier in ("t1", "t2", "auto"):
        p = subprocess.run([exe, "--tier", tier], cwd=app, text=True, input=bad,
                           capture_output=True, env={"HOME": directory, "PATH": ""}, timeout=30)
        assert (p.returncode, p.stdout.splitlines()) == (0, ["nil", "user", ":loaded", "nil", "42", "nil", "nil", "42"]), p
        assert p.stderr.count("unbound name f/plus") == 2, p
        assert "private Var demo.fruit-box/read-secret" in p.stderr, p
        assert "no public Var demo.fruit-box/read-secret" in p.stderr, p
        for message in ("circular require", "must start with", "broken.clj:3:1",
                        "unbound name demo.broken/leaked", "cannot load demo.unknown",
                        "no public Var", "private Var", "unbound name secret",
                        "invalid namespace keyword", "conflicting import"):
            assert message in p.stderr, p
        print(f"{tier}: cycles, rollback, missing files, aliases and namespace isolation passed")

    host = """
(ns demo.bad (:import java.util.Date))
(import java.util.Date)
(java.lang.System/currentTimeMillis)
(System/exit 1)
(new java.util.Date)
(.length "abc")
(java.util.Date.)
(+ 20 22)
"""
    for tier in ("t1", "t2", "auto"):
        p = subprocess.run([exe, "--tier", tier], cwd=root, text=True, input=host,
                           capture_output=True, env={"HOME": directory, "PATH": ""}, timeout=30)
        assert (p.returncode, p.stdout, p.stderr.count("Java interop is unavailable"),
                p.stderr.count("<stdin>:")) == (0, "42\n", 7, 7), p
        print(f"{tier}: unavailable Java facilities explained with REPL recovery")
