# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Require a live transfer before the first invocation of a saved loop returns."""
from pathlib import Path
import argparse
import json
import select
import subprocess
import tempfile
import time

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--heap-pair", action="store_true",
                    help="retain a heap alias across GC instead of borrowing a stack pair")
heap_pair = parser.parse_args().heap_pair
binary = Path(__file__).resolve().parents[2] / "target/release/egcl"
name = "LOOP-WORKER::ACCUMULATE-STEP"
trips = 100_000_000
with tempfile.TemporaryDirectory() as home:
    # Five million conses must force a collection even on large hosts.
    env = dict(PATH="/nonexistent", HOME=home, EGCL_AUTO_T2="adaptive", EGCL_HEAP_MAX="4G")
    with tempfile.TemporaryFile(mode="w+") as err, subprocess.Popen(
            [binary], cwd=home, env=env, stdin=subprocess.PIPE,
            stdout=subprocess.PIPE, stderr=err, text=True) as p:
        def call(form):
            print(form, file=p.stdin, flush=True)
            assert select.select([p.stdout], [], [], 60)[0], form
            result = p.stdout.readline().strip()
            if not result:
                err.seek(0)
                raise RuntimeError(form, p.poll(), err.read(500))
            return result

        try:
            # Restore the worker first without executing the tested definition.
            assert call("(dotimes (i 1024) (asdf:asdf-version))") == "NIL"
            deadline = time.monotonic() + 30
            while call("(egcl-ext:function-tier 'asdf:asdf-version)") != "2":
                assert time.monotonic() < deadline
                time.sleep(0.01)
            assert call(f"(egcl-ext:function-tier '{name})") == "1"
            # Keep a caller-owned multiple-value packet live during OSR.
            # Stop calling the entry candidate immediately after its second
            # sample. Its completed reply must not starve the loop's OSR job.
            result = call("(progn (dotimes (i 32768) (uiop/launch-program::%signal-to-exit-code 1)) "
                          "(multiple-value-call #'list (values :before 99) "
                          f"({name} {trips} 7 3) (values :after)))")
            assert result == f"(:BEFORE 99 {trips * 3 + 7} :AFTER)", result
            state = call(f"(list loop-worker::*calls* (egcl-ext:function-tier '{name}))")
            assert state == "(1 2)", state
            assert call(f"({name} 6 1 1.5)") == "10.0"
            assert call("loop-worker::*calls*") == "2"
            assert call(f"(egcl-ext:function-tier '{name})") == "1"
            # Warm the lender without entering the saved loop. Both fields
            # must survive while the reader suspends across OSR and GC.
            if heap_pair:
                call("(defparameter *retained-pair* nil)")
                call("(defun osr-reader (p n q) (values (when n (loop-worker::allocate-loop n (car p))) "
                     "(cdr q) (and (eq p q) (eq p *retained-pair*))))")
                call("(defun osr-lend (x y n) (declare (notinline osr-reader)) "
                     "(let ((p (cons x y))) (setq *retained-pair* p) (osr-reader p n p)))")
            else:
                call("(defun osr-reader (p n q) (values (when n (loop-worker::allocate-loop n (car p))) "
                     "(cdr q) (eq p q)))")
                call("(defun osr-lend (x y n) (declare (notinline osr-reader)) "
                     "(let ((p (cons x y))) (declare (dynamic-extent p)) (osr-reader p n p)))")
            deadline = time.monotonic() + 30
            while call("(egcl-ext:function-tier 'osr-lend)") != "2":
                assert time.monotonic() < deadline
                call("(dotimes (i 10000) (osr-lend nil nil nil))")
                time.sleep(.02)
            allocated = call("(let ((n (egcl-prim:clock 5))) (osr-lend nil nil nil) "
                             "(- (egcl-prim:clock 5) n))")
            if heap_pair:
                assert allocated == "16", allocated
            else:
                assert allocated == "0", allocated
            assert call("(egcl-ext:function-tier 'loop-worker::allocate-loop)") == "1"
            assert call("(egcl-ext:events-start)") == "T"
            result = call("(let ((x (list :kept)) (y (list :sibling))) "
                          "(multiple-value-bind (a b same) (osr-lend x y 5000000) "
                          "(list a (eq (cdr a) x) (eq b y) b same)))")
            assert result == "((4999999 :KEPT) T T (:SIBLING) T)", result
            assert call("(egcl-ext:function-tier 'osr-lend)") == "2"
            assert call("(egcl-ext:function-tier 'loop-worker::allocate-loop)") == "2"
            assert call("(egcl-ext:events-stop)") == "NIL"
            events = json.loads(json.loads(call("(egcl-ext:events-json nil)")))["events"]
            kinds = [e["kind"] for e in events]
            start = kinds.index("osr")
            end = kinds.index("promotion", start)
            assert any(e["kind"] == "gc-moved" and e["value"] > 0
                       for e in events[start:end]), kinds[:40]
            # A checked store must still signal after a live frame transfer.
            assert call("(egcl-ext:events-start)") == "T"
            assert call("(handler-case (progn (loop-worker::bounded-counter 50000001) :missed) "
                        "(type-error (c) (type-error-datum c)))") == "50000001"
            assert call("(egcl-ext:events-stop)") == "NIL"
            events = json.loads(json.loads(call("(egcl-ext:events-json nil)")))["events"]
            assert any(e["kind"] == "osr" for e in events), events[:10]
            # Remove the running definition on the very first trip after
            # submission. Even a ready result cannot be taken until the
            # following checkpoint. Keep the old callable for inspection.
            assert call("(defparameter *saved-loop* #'loop-worker::signal-loop)") == "*SAVED-LOOP*"
            assert call("(defun uiop/launch-program::%signal-to-exit-code (x) "
                        "(when (= x 16384) (fmakunbound 'loop-worker::signal-loop)) "
                        "(+ x 1))") == "UIOP/LAUNCH-PROGRAM::%SIGNAL-TO-EXIT-CODE"
            assert call("(funcall *saved-loop* 2000000 0)") == "2000000"
            assert call("(list (egcl-ext:function-tier 'loop-worker::signal-loop) "
                        "(egcl-ext:function-tier *saved-loop*))") == "(NIL 1)"
            # Train on fixnums, then overflow the guarded addition with
            # an optional argument. T1 must resume after evaluating its
            # default exactly once and preserve both return values.
            optional = "loop-worker::optional-step"
            assert call(f"(dotimes (i 12000) ({optional} i 1))") == "NIL"
            deadline = time.monotonic() + 30
            while call(f"(egcl-ext:function-tier '{optional})") != "2":
                assert time.monotonic() < deadline
                time.sleep(.01)
            assert call(f"(multiple-value-list ({optional} 41 1))") == "(42 T)"
            assert call(f"(multiple-value-bind (value supplied) ({optional} most-positive-fixnum) "
                        "(list (= value (1+ most-positive-fixnum)) supplied "
                        "loop-worker::*optional-defaults*))") == "(T NIL 1)"
            assert call(f"(egcl-ext:function-tier '{optional})") == "1"
            # With mixed operands a float call must stay in T2.
            mixed = "loop-worker::sum-row"
            call("(defparameter *rows* (vector "
                 "(loop-worker::make-reader-record :pad 1 :item 2) "
                 "(loop-worker::make-reader-record :pad 1 :item 2.5)))")
            assert call(f"(dotimes (i 12000) ({mixed} (aref *rows* (mod i 2))))") == "NIL"
            deadline = time.monotonic() + 30
            while call(f"(egcl-ext:function-tier '{mixed})") != "2":
                assert time.monotonic() < deadline
                time.sleep(.01)
            assert call(f"(list ({mixed} (aref *rows* 0)) ({mixed} (aref *rows* 1)))") == "(3 3.5)"
            assert call(f"(egcl-ext:function-tier '{mixed})") == "2"
            p.communicate(":quit\n", timeout=30)
            assert p.returncode == 0
        finally:
            if p.poll() is None:
                p.kill()
        err.seek(0)
        lines = err.readlines()
        assert any(line.startswith("OSR\t") and "LOOP-WORKER::ALLOCATE-LOOP" in line for line in lines)
        assert any(line.startswith("T2-backoff\t") and name in line for line in lines)
        rows = [line.rstrip().split("\t") for line in lines if name in line]
        stale = [line.split("\t") for line in lines if "LOOP-WORKER::SIGNAL-LOOP" in line]
        assert not any(r[0] == "OSR" for r in stale), stale
        assert [r[5] for r in stale if r[0] == "T1" and r[4] == "backedge"] == ["2000000"], stale
        [event] = [r for r in rows if r[0] == "OSR"]
        [entry] = [r for r in rows if r[0] == "T1" and r[4] == "entry"]
        [edge] = [r for r in rows if r[0] == "T1" and r[4] == "backedge"]
        assert event[1:3] == entry[1:3] == edge[1:3] and entry[5] == "1", rows
        # The second invocation deoptimizes at its first float addition.
        # Its six T1 backedges must follow an exact checkpoint multiple.
        count = int(edge[5]) - 6
        assert 0 < count < trips and count % 16384 == 0, rows
        print(f"One call, {count} T1 backedges, {trips - count} remaining trips in T2")
