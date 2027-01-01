# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Run unmodified jank-lang/clojure-test-suite test namespaces on native hosts."""
import argparse
import csv
from collections import Counter
from concurrent.futures import ThreadPoolExecutor
from hashlib import sha256
import io
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
from tempfile import TemporaryDirectory
from zipfile import ZipFile

from accept import jars, reference_jar
from clojure_reference import binary

URL = "https://github.com/jank-lang/clojure-test-suite.git"
PIN = "190712e94e1b5c8d26dc11229817a0e759b97831"
# Sorted namespace, test and assertion columns of the frozen JVM baseline.
REFERENCE_COUNTS = "47cecbc655257969739e2f0af626d460b340189be93e9555b21d34aa4d143572"
ADAPTER = Path(__file__).resolve().with_name("cts")
TIERS = ("auto", "t1", "t2")
BACKGROUND_TRACE = re.compile(
    r"^(?:T2-(?:admitted|declined|refused)\t[^\n]*"
    r"|live: promoted body [0-9]+ to T2 at heat [0-9]+"
    r"|live: entered T2 in the middle of a loop in body [0-9]+"
    r"|live: T2 body uses pool [0-9]+ entry [0-9]+, which the T1 body never linked"
    r"|live: a hot body was not registered for promotion \(counter 0x[0-9a-f]+\)"
    r"|live: body [0-9]+ is hot but cannot be promoted at an entry: "
    r"(?:kept only for inlining|rest parameter without a dispatcher)"
    r"|live: body [0-9]+ went back to T1 after guesses missed at Core sites [^\n]*)\n",
    re.M,
)
REQUIRED = {
    "clojure.core-test.aclone",
    "clojure.core-test.aget",
    "clojure.core-test.alength",
    "clojure.core-test.and",
    "clojure.core-test.any-qmark",
    "clojure.core-test.apply",
    "clojure.core-test.array-map",
    "clojure.core-test.as-minus-gt",
    "clojure.core-test.aset",
    "clojure.core-test.assert",
    "clojure.core-test.assoc",
    "clojure.core-test.assoc-bang",
    "clojure.core-test.assoc-in",
    "clojure.core-test.associative-qmark",
    "clojure.core-test.await",
    "clojure.core-test.bigdec",
    "clojure.core-test.bigint",
    "clojure.core-test.binding",
    "clojure.core-test.bit-and",
    "clojure.core-test.bit-and-not",
    "clojure.core-test.bit-clear",
    "clojure.core-test.bit-flip",
    "clojure.core-test.bit-not",
    "clojure.core-test.bit-or",
    "clojure.core-test.bit-set",
    "clojure.core-test.bit-shift-left",
    "clojure.core-test.bit-shift-right",
    "clojure.core-test.bit-test",
    "clojure.core-test.bit-xor",
    "clojure.core-test.boolean",
    "clojure.core-test.bound-fn",
    "clojure.core-test.bound-fn-star",
    "clojure.core-test.butlast",
    "clojure.core-test.byte-array",
    "clojure.core-test.bytes",
    "clojure.core-test.case",
    "clojure.core-test.cat",
    "clojure.core-test.char",
    "clojure.core-test.char-qmark",
    "clojure.core-test.class",
    "clojure.core-test.coll-qmark",
    "clojure.core-test.comment",
    "clojure.core-test.comp",
    "clojure.core-test.compare",
    "clojure.core-test.complement",
    "clojure.core-test.concat",
    "clojure.core-test.cond",
    "clojure.core-test.cond-minus-gt",
    "clojure.core-test.cond-minus-gt-gt",
    "clojure.core-test.condp",
    "clojure.core-test.conj",
    "clojure.core-test.conj-bang",
    "clojure.core-test.cons",
    "clojure.core-test.constantly",
    "clojure.core-test.contains-qmark",
    "clojure.core-test.count",
    "clojure.core-test.counted-qmark",
    "clojure.core-test.cycle",
    "clojure.core-test.dec",
    "clojure.core-test.decimal-qmark",
    "clojure.core-test.declare",
    "clojure.core-test.defmacro",
    "clojure.core-test.defmethod",
    "clojure.core-test.defmulti",
    "clojure.core-test.defn",
    "clojure.core-test.defn-minus",
    "clojure.core-test.defonce",
    "clojure.core-test.defprotocol",
    "clojure.core-test.defrecord",
    "clojure.core-test.deftype",
    "clojure.core-test.delay",
    "clojure.core-test.delay-qmark",
    "clojure.core-test.deliver",
    "clojure.core-test.denominator",
    "clojure.core-test.deref",
    "clojure.core-test.derive",
    "clojure.core-test.descendants",
    "clojure.core-test.destructure",
    "clojure.core-test.disj",
    "clojure.core-test.disj-bang",
    "clojure.core-test.dissoc",
    "clojure.core-test.dissoc-bang",
    "clojure.core-test.distinct",
    "clojure.core-test.doall",
    "clojure.core-test.doseq",
    "clojure.core-test.dotimes",
    "clojure.core-test.doto",
    "clojure.core-test.double-array",
    "clojure.core-test.double-qmark",
    "clojure.core-test.drop",
    "clojure.core-test.drop-last",
    "clojure.core-test.drop-while",
    "clojure.core-test.empty-qmark",
    "clojure.core-test.eq-eq",
    "clojure.core-test.eval",
    "clojure.core-test.even-qmark",
    "clojure.core-test.every-pred",
    "clojure.core-test.every-qmark",
    "clojure.core-test.ex-data",
    "clojure.core-test.ex-message",
    "clojure.core-test.extend-protocol",
    "clojure.core-test.false-qmark",
    "clojure.core-test.ffirst",
    "clojure.core-test.filter",
    "clojure.core-test.filterv",
    "clojure.core-test.find",
    "clojure.core-test.first",
    "clojure.core-test.flatten",
    "clojure.core-test.float-qmark",
    "clojure.core-test.fn",
    "clojure.core-test.fn-qmark",
    "clojure.core-test.fnext",
    "clojure.core-test.fnil",
    "clojure.core-test.for",
    "clojure.core-test.force",
    "clojure.core-test.format",
    "clojure.core-test.frequencies",
    "clojure.core-test.future",
    "clojure.core-test.gensym",
    "clojure.core-test.get",
    "clojure.core-test.get-in",
    "clojure.core-test.get-method",
    "clojure.core-test.group-by",
    "clojure.core-test.gt",
    "clojure.core-test.gt-eq",
    "clojure.core-test.hash",
    "clojure.core-test.hash-map",
    "clojure.core-test.hash-set",
    "clojure.core-test.ident-qmark",
    "clojure.core-test.identical-qmark",
    "clojure.core-test.identity",
    "clojure.core-test.if-let",
    "clojure.core-test.if-not",
    "clojure.core-test.if-some",
    "clojure.core-test.ifn-qmark",
    "clojure.core-test.inc",
    "clojure.core-test.int-qmark",
    "clojure.core-test.integer-qmark",
    "clojure.core-test.interleave",
    "clojure.core-test.intern",
    "clojure.core-test.interpose",
    "clojure.core-test.into",
    "clojure.core-test.into-array",
    "clojure.core-test.isa-qmark",
    "clojure.core-test.iterate",
    "clojure.core-test.keep",
    "clojure.core-test.key",
    "clojure.core-test.keys",
    "clojure.core-test.keyword",
    "clojure.core-test.keyword-qmark",
    "clojure.core-test.last",
    "clojure.core-test.lazy-seq",
    "clojure.core-test.let",
    "clojure.core-test.letfn",
    "clojure.core-test.list",
    "clojure.core-test.list-qmark",
    "clojure.core-test.list-star",
    "clojure.core-test.locking",
    "clojure.core-test.loop",
    "clojure.core-test.lt",
    "clojure.core-test.lt-eq",
    "clojure.core-test.make-array",
    "clojure.core-test.make-hierarchy",
    "clojure.core-test.map",
    "clojure.core-test.map-indexed",
    "clojure.core-test.map-qmark",
    "clojure.core-test.mapcat",
    "clojure.core-test.mapv",
    "clojure.core-test.max",
    "clojure.core-test.merge-with",
    "clojure.core-test.meta",
    "clojure.core-test.min",
    "clojure.core-test.min-key",
    "clojure.core-test.minus",
    "clojure.core-test.minus-gt",
    "clojure.core-test.minus-gt-gt",
    "clojure.core-test.mod",
    "clojure.core-test.name",
    "clojure.core-test.namespace",
    "clojure.core-test.nan-qmark",
    "clojure.core-test.neg-int-qmark",
    "clojure.core-test.neg-qmark",
    "clojure.core-test.next",
    "clojure.core-test.nfirst",
    "clojure.core-test.nil-qmark",
    "clojure.core-test.nnext",
    "clojure.core-test.not",
    "clojure.core-test.not-any-qmark",
    "clojure.core-test.not-empty",
    "clojure.core-test.not-every-qmark",
    "clojure.core-test.nth",
    "clojure.core-test.nthnext",
    "clojure.core-test.nthrest",
    "clojure.core-test.number-qmark",
    "clojure.core-test.numerator",
    "clojure.core-test.object-array",
    "clojure.core-test.odd-qmark",
    "clojure.core-test.or",
    "clojure.core-test.parents",
    "clojure.core-test.parse-boolean",
    "clojure.core-test.parse-double",
    "clojure.core-test.parse-long",
    "clojure.core-test.partial",
    "clojure.core-test.partition",
    "clojure.core-test.partition-all",
    "clojure.core-test.peek",
    "clojure.core-test.persistent-bang",
    "clojure.core-test.plus",
    "clojure.core-test.plus-squote",
    "clojure.core-test.pmap",
    "clojure.core-test.pop",
    "clojure.core-test.pop-bang",
    "clojure.core-test.pos-int-qmark",
    "clojure.core-test.pos-qmark",
    "clojure.core-test.pr-str",
    "clojure.core-test.print",
    "clojure.core-test.print-str",
    "clojure.core-test.println",
    "clojure.core-test.println-str",
    "clojure.core-test.prn",
    "clojure.core-test.prn-str",
    "clojure.core-test.promise",
    "clojure.core-test.proxy",
    "clojure.core-test.qualified-ident-qmark",
    "clojure.core-test.qualified-keyword-qmark",
    "clojure.core-test.qualified-symbol-qmark",
    "clojure.core-test.quot",
    "clojure.core-test.rand",
    "clojure.core-test.rand-int",
    "clojure.core-test.rand-nth",
    "clojure.core-test.random-sample",
    "clojure.core-test.random-uuid",
    "clojure.core-test.range",
    "clojure.core-test.ratio-qmark",
    "clojure.core-test.rational-qmark",
    "clojure.core-test.rationalize",
    "clojure.core-test.re-find",
    "clojure.core-test.re-matches",
    "clojure.core-test.re-pattern",
    "clojure.core-test.re-seq",
    "clojure.core-test.realized-qmark",
    "clojure.core-test.reduce",
    "clojure.core-test.reduce-kv",
    "clojure.core-test.reduced",
    "clojure.core-test.reify",
    "clojure.core-test.rem",
    "clojure.core-test.remove",
    "clojure.core-test.remove-watch",
    "clojure.core-test.repeatedly",
    "clojure.core-test.reset-bang",
    "clojure.core-test.rest",
    "clojure.core-test.reverse",
    "clojure.core-test.reversible-qmark",
    "clojure.core-test.rseq",
    "clojure.core-test.run-bang",
    "clojure.core-test.satisfies-qmark",
    "clojure.core-test.second",
    "clojure.core-test.select-keys",
    "clojure.core-test.send",
    "clojure.core-test.seq",
    "clojure.core-test.seq-qmark",
    "clojure.core-test.seqable-qmark",
    "clojure.core-test.sequential-qmark",
    "clojure.core-test.set",
    "clojure.core-test.set-qmark",
    "clojure.core-test.shuffle",
    "clojure.core-test.simple-ident-qmark",
    "clojure.core-test.simple-keyword-qmark",
    "clojure.core-test.simple-symbol-qmark",
    "clojure.core-test.slash",
    "clojure.core-test.slurp",
    "clojure.core-test.some",
    "clojure.core-test.some-fn",
    "clojure.core-test.some-minus-gt",
    "clojure.core-test.some-minus-gt-gt",
    "clojure.core-test.some-qmark",
    "clojure.core-test.sort",
    "clojure.core-test.sort-by",
    "clojure.core-test.sorted-map",
    "clojure.core-test.sorted-qmark",
    "clojure.core-test.special-symbol-qmark",
    "clojure.core-test.spit",
    "clojure.core-test.star",
    "clojure.core-test.star-squote",
    "clojure.core-test.str",
    "clojure.core-test.string-qmark",
    "clojure.core-test.subs",
    "clojure.core-test.subvec",
    "clojure.core-test.swap-bang",
    "clojure.core-test.symbol",
    "clojure.core-test.symbol-qmark",
    "clojure.core-test.take",
    "clojure.core-test.take-last",
    "clojure.core-test.take-nth",
    "clojure.core-test.take-while",
    "clojure.core-test.taps",
    "clojure.core-test.test",
    "clojure.core-test.to-array",
    "clojure.core-test.transduce",
    "clojure.core-test.transient",
    "clojure.core-test.true-qmark",
    "clojure.core-test.type",
    "clojure.core-test.underive",
    "clojure.core-test.unsigned-bit-shift-right",
    "clojure.core-test.update",
    "clojure.core-test.update-in",
    "clojure.core-test.update-vals",
    "clojure.core-test.uuid-qmark",
    "clojure.core-test.val",
    "clojure.core-test.vals",
    "clojure.core-test.var-qmark",
    "clojure.core-test.vary-meta",
    "clojure.core-test.vec",
    "clojure.core-test.vector",
    "clojure.core-test.vector-qmark",
    "clojure.core-test.volatile-bang",
    "clojure.core-test.vreset-bang",
    "clojure.core-test.vswap-bang",
    "clojure.core-test.when",
    "clojure.core-test.when-first",
    "clojure.core-test.when-let",
    "clojure.core-test.when-not",
    "clojure.core-test.when-some",
    "clojure.core-test.with-meta",
    "clojure.core-test.with-out-str",
    "clojure.core-test.with-precision",
    "clojure.core-test.with-redefs",
    "clojure.core-test.zero-qmark",
    "clojure.core-test.zipmap",
    "clojure.set-test.difference",
    "clojure.set-test.intersection",
    "clojure.set-test.union",
    "clojure.string-test.blank-qmark",
    "clojure.string-test.capitalize",
    "clojure.string-test.ends-with-qmark",
    "clojure.string-test.escape",
    "clojure.string-test.includes-qmark",
    "clojure.string-test.join",
    "clojure.string-test.lower-case",
    "clojure.string-test.replace",
    "clojure.string-test.reverse",
    "clojure.string-test.split",
    "clojure.string-test.split-lines",
    "clojure.string-test.starts-with-qmark",
    "clojure.string-test.trim",
    "clojure.string-test.upper-case",
}


def reference(repo, work):
    if not repo.exists():
        subprocess.run(["git", "init", "-q", repo], check=True)
    git = ["git", "-C", repo]
    if subprocess.run([*git, "cat-file", "-e", PIN], capture_output=True).returncode:
        subprocess.run([*git, "fetch", "--depth=1", URL, PIN], check=True)
    # Read the pinned tree even if a local checkout has edits.
    data = subprocess.check_output([*git, "archive", "--format=zip", PIN, "test"])
    with ZipFile(io.BytesIO(data)) as archive:
        archive.extractall(work)
    cp = os.pathsep.join([*(reference_jar(*jar) for jar in jars), "test"])
    p = subprocess.run(["java", "-Xmx1g", "-cp", cp, "clojure.main", ADAPTER / "reference.clj"],
                       cwd=work, capture_output=True, text=True, timeout=180)
    return verify_reference(p)


def verify_reference(p):
    # clojure.test reports assertion failures on stdout, even when the
    # JVM process exits successfully. Preserve the failing rows for CI.
    failures = [line for line in p.stdout.splitlines()
                if line.startswith(("FAIL in ", "ERROR in "))
                or (line.startswith("CTS ") and not line.endswith(" 0 0"))]
    rows = re.findall(r"^CTS (\S+) (\d+) (\d+) 0 0$", p.stdout, re.M)
    counts = {ns: (int(tests), int(checks)) for ns, tests, checks in rows if tests != "0"}
    totals = (len(rows), len(counts), sum(t for t, _ in counts.values()),
              sum(c for _, c in counts.values()))
    manifest = "".join(f"{ns}\t{tests}\t{checks}\n" for ns, (tests, checks) in sorted(counts.items()))
    digest = sha256(manifest.encode()).hexdigest()
    if (digest != REFERENCE_COUNTS or failures or p.returncode or p.stderr
            or "SKIP -" in p.stdout or totals != (371, 369, 373, 10466)):
        details = "\n".join(failures) or p.stdout[-1000:]
        raise SystemExit(f"JVM reference failed or changed {totals} ({digest})\n"
                         f"{details}\n{p.stderr}")
    print("JVM reference: 369 test namespaces, 373 tests, 10466 assertions", flush=True)
    return counts


def execute(command, work, expected, *, trace_t2=False):
    env = {**os.environ, "EGCL_TRACE_LIVE": "1"} if trace_t2 else None
    try:
        p = subprocess.run(command, cwd=work, capture_output=True, text=True,
                           errors="replace", timeout=60, env=env)
    except subprocess.TimeoutExpired:
        return {"status": "timeout"}
    if trace_t2:
        # The trace also reports ordinary background compilation of the
        # host library. Keep all diagnostics from the forced frontend.
        p.stderr = BACKGROUND_TRACE.sub("", p.stderr)
        if "live: forced T2 kept a body in T1:" in p.stderr:
            return {"status": "fallback", "exit": p.returncode, "detail": p.stderr[:500]}
    output = (p.stderr + p.stdout).replace(str(work), ".").strip()
    rows = re.findall(r"^CTS (\d+) (\d+) (\d+) (\d+)$", p.stdout, re.M)
    if "SKIP -" in p.stdout:
        status = "skip"
    elif p.returncode or p.stderr or len(rows) != 1:
        status = "error"
    else:
        tests, passed, failed, errors = map(int, rows[0])
        if failed or errors:
            status = "fail"
        elif (tests, passed) != expected:
            status = "count mismatch"
        else:
            return {"status": "pass"}
    return {"status": status, "exit": p.returncode, "detail": output[:500]}


def check_adapter(native, hosts, work):
    # A non-throwing expression must fail even when its result is truthy.
    # Keep this deliberate failure separate from upstream assertion counts.
    script = native / "check-adapter.clj"
    script.write_text("""(require '[clojure.test :refer [deftest is]] 'clojure.core-test.portability)
(deftest probe
  (is (p/thrown? (throw (ex-info "expected" {}))))
  (is (p/thrown? true)))
(ns adapter.other (:require [clojure.test :refer [deftest is]]))
(deftest probe (is false))
(clojure.test/run-tests 'user)
""")
    for tier in TIERS:
        result = execute([*hosts[tier], script], work, (1, 2), trace_t2=tier == "t2")
        if result["status"] != "fail" or result["detail"] != ":failed (p/thrown? true) nil\nCTS 1 1 1 0":
            raise SystemExit(f"{tier} exception assertion self-test failed: {result}")

    script.write_text("""(require '[clojure.test :refer [deftest is use-fixtures]])
(def events (atom []))
(defn wrap [tag]
  (fn [body]
    (swap! events conj tag)
    (try (body) (finally (swap! events conj :exit)))))
(use-fixtures :once (wrap :once))
(use-fixtures :each (wrap :outer) (wrap :inner))
(deftest a (swap! events conj :body) (is true))
(deftest b (swap! events conj :body) (is true))
(defn- tagged {:test #(do (swap! events conj :tagged) (is true))} [])
(ns adapter.other (:require [clojure.test :refer [use-fixtures]]))
(defn tagged {:test #(throw (ex-info "wrong namespace" {}))} [])
(use-fixtures :once (fn [body] (throw (ex-info "wrong namespace" {}))))
(clojure.test/run-tests 'user)
(when-not (= [:once :outer :inner :body :exit :exit :outer :inner :body :exit :exit
              :outer :inner :tagged :exit :exit :exit]
             @user/events)
  (throw (ex-info "wrong fixture order" {:events @user/events})))
(reset! user/events [])
(let [result (try (clojure.test/run-wrapped [(user/wrap :before)]
                    (fn [] (throw (ex-info "expected" {}))))
                  (catch Throwable e :caught))]
  (when-not (= [result @user/events] [:caught [:before :exit]])
    (throw (ex-info "failed fixture cleanup" {}))))
""")
    for tier in TIERS:
        result = execute([*hosts[tier], script], work, (3, 3), trace_t2=tier == "t2")
        if result["status"] != "pass":
            raise SystemExit(f"{tier} fixture self-test failed: {result}")

    script.write_text("""(require '[clojure.test :refer [deftest is]]
         '[clojure.core-test.portability :as p])
(deftest files
  (is (= :caught (try (p/with-temp-file [path]
                         (throw (ex-info "expected" {})))
                       (catch Throwable e :caught)))))
(clojure.test/run-tests 'user)
""")
    for tier in TIERS:
        result = execute([*hosts[tier], script], work, (1, 1), trace_t2=tier == "t2")
        if result["status"] != "pass" or any(work.glob("cts-*.tmp")):
            raise SystemExit(f"{tier} temporary file cleanup failed: {result}")


def write_table(path, counts, hosts, statuses):
    path.parent.mkdir(parents=True, exist_ok=True)
    with path.open("w", newline="") as stream:
        table = csv.writer(stream, delimiter="\t", lineterminator="\n")
        table.writerow(["namespace", "JVM tests", "JVM assertions", *hosts])
        for ns, reference in sorted(counts.items()):
            table.writerow([ns, *reference, *statuses.get(ns, ["untested"] * len(hosts))])


def install_clj_readers(work, native):
    # require prefers .clj over .cljc. Give every pinned source the same
    # reader, including helpers loaded by other tests. Keep the explicit
    # portability adapter. Evaluate ns before reading qualified keywords.
    for source in (work / "test").rglob("*.cljc"):
        relative = source.relative_to(work / "test")
        loader = native / relative.with_suffix(".clj")
        if loader.is_file():
            continue
        ns = ".".join(relative.with_suffix("").parts).replace("_", "-")
        path = source.relative_to(work).as_posix()
        loader.write_text(f"""(ns {ns})
(with-in-str (slurp "{path}")
  (let [end (Object.)
        opts {{:read-cond :allow :features #{{:clj}} :eof end}}]
    (loop []
      (let [form (read opts *in*)]
        (when-not (identical? form end)
          (eval form)
          (recur))))))
""")


def run(args, work):
    if args.out is None:
        filename = "clj-branches.jsonl" if args.clj_branches else "suite.jsonl"
        args.out = Path("build/clojure") / filename
    if args.table and args.table.resolve() == args.out.resolve():
        raise SystemExit("Use separate paths for JSONL results and the TSV table")
    counts = reference(args.suite, work)
    default = counts.keys() - REQUIRED if args.clj_branches else REQUIRED
    names = sorted(counts if args.all else args.names or default)
    if set(names) - counts.keys():
        raise SystemExit(f"Unknown namespaces: {set(names) - counts.keys()}")
    print(f"Selected {len(names)}/{len(counts)} namespaces, "
          f"{sum(counts[n][1] for n in names)} reference assertions", flush=True)
    exe = Path(shutil.copy2(binary, work))
    hosts = {tier: [exe, "--tier", tier] for tier in TIERS}
    meta = {"suite": PIN, "reference": jars[0][1], "egclj": sha256(exe.read_bytes()).hexdigest()}
    if args.clj_branches:
        print("Diagnostic only. Enabling :clj in tests and dependencies via read and eval.", flush=True)
        meta["diagnostic"] = "read/eval with :clj in tests and dependencies"
    if args.cljn:
        cljn = Path(shutil.which(args.cljn) or args.cljn).resolve(strict=True)
        hosts["cljn"] = [cljn, "--module-path", work / "test", "run"]
        meta["cljn"] = subprocess.check_output([cljn, "print-binary-version"], text=True).strip()
    # Only Evergreen uses the adapter and the .clj override of portability.cljc.
    native = work / "native"
    shutil.copytree(work / "test", native)
    shutil.copytree(ADAPTER / "clojure", native / "clojure", dirs_exist_ok=True)
    check_adapter(native, hosts, work)
    if args.clj_branches:
        install_clj_readers(work, native)

    def check(pair):
        ns, host = pair
        if host == "cljn":
            script = work / f"{ns}.clj"
            code = f"""(require '[clojure.test :as t] '{ns})
(let [r (t/run-tests '{ns})]
  (println "CTS" (:test r) (:pass r) (:fail r) (:error r)))
"""
        else:
            script = native / f"{ns}-{host}.clj"
            code = f"(require '{ns})\n(clojure.test/run-tests '{ns})\n"
        script.write_text(code)
        return execute([*hosts[host], script], work, counts[ns], trace_t2=host == "t2")

    args.out.parent.mkdir(parents=True, exist_ok=True)
    totals = {host: Counter() for host in hosts}
    common = Counter()
    statuses = {}
    with args.out.open("w") as out, ThreadPoolExecutor(args.jobs) as pool:
        print(json.dumps(meta), file=out)
        results = pool.map(check, ((ns, host) for ns in names for host in hosts))
        for ns in names:
            row = {host: next(results) for host in hosts}
            statuses[ns] = [row[host]["status"] for host in hosts]
            print(json.dumps({"namespace": ns, "reference": counts[ns], **row}), file=out, flush=True)
            for host, result in row.items():
                totals[host][result["status"]] += 1
            evergreen = all(row[t]["status"] == "pass" for t in TIERS)
            if args.cljn:
                cljn_ok = row["cljn"]["status"] == "pass"
                labels = {(True, True): "both", (False, False): "neither",
                          (True, False): "Evergreen only", (False, True): "ClojureNative only"}
                common[labels[evergreen, cljn_ok]] += 1
    if args.table:
        labels = [f"{h} (:clj)" for h in hosts] if args.clj_branches else hosts
        write_table(args.table, counts, labels, statuses)
    for host, total in totals.items():
        print(host, dict(total))
    if common:
        print("Complete namespaces matching JVM counts", dict(common))
    if any(c["pass"] != len(names) for c in totals.values()):
        raise SystemExit(f"Incomplete results in {args.out}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--suite", type=Path, default=Path("build/clojure-test-suite"))
    parser.add_argument("--out", type=Path)
    parser.add_argument("--table", type=Path, help="write all reference rows, including untested namespaces")
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--cljn", help="also run the supplied cljn or jank executable")
    mode.add_argument("--clj-branches", action="store_true",
                      help="diagnose :clj conditionals in test files, defaulting to non-required groups")
    parser.add_argument("--jobs", type=int, default=2)
    group = parser.add_mutually_exclusive_group()
    group.add_argument("--all", action="store_true", help="attempt every test namespace")
    group.add_argument("--names", nargs="+", help="specific fully qualified test namespaces")
    with TemporaryDirectory() as directory:
        run(parser.parse_args(), Path(directory))
