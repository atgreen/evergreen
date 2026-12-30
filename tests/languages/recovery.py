# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Exercise the live helper retry policy with real source in each language."""
import os
from pathlib import Path
import subprocess

root = Path(__file__).resolve().parents[2]
# The live helper keeps an eight-entry MissLog in runtime/src/code/helpers.rs.
# Check the whole sequence. Replaying the writes before + would make the
# recorded previous value equal the current input instead.
inputs = [9223372036854775800 + i for i in range(1, 9)]
cases = {
    "egcl": ("""
(defparameter *previous* nil)
(defparameter *current* nil)
(defparameter *capture* (let ((offset 40)) (lambda () offset)))
(defun run-sum (x) (setf *previous* *current* *current* x) (+ x (funcall *capture*)))
(egcl-ext:function-tier 'run-sum)
(loop repeat 40 until (eql 2 (egcl-ext:function-tier 'run-sum)) do (dotimes (i 100000) (run-sum 2)) (sleep 0.05))
(egcl-ext:function-tier 'run-sum)
(egcl-ext:gc :full t)
""", "(list (run-sum {}) *previous*)", "(egcl-ext:function-tier 'run-sum)",
             ["*PREVIOUS*", "*CURRENT*", "*CAPTURE*", "RUN-SUM", "1", "NIL", "2", "NIL"]),
    "egs": ("""
(import (evergreen diagnostics))
(define previous #f)
(define current #f)
(define (make-step offset)
  (lambda (x) (set! previous current) (set! current x) (+ x offset)))
(define step (make-step 40))
(define (warm n) (if (= n 0) 0 (begin (step 2) (warm (- n 1)))))
(procedure-tier step)
(warm 2000000)
(procedure-tier step)
(collect-garbage)
""", "(list (step {}) previous)", "(procedure-tier step)", ["1", "0", "2"]),
    "egclj": ("""
(def previous nil)
(def current nil)
(defn make-step [offset] (fn [x] (def previous current) (def current x) (+ x offset)))
(def step (make-step 40))
(evergreen/function-tier step)
(loop [n 10000000] (if (= n 0) 0 (do (step 2) (recur (- n 1)))))
(evergreen/function-tier step)
(collect-garbage)
""", "[(step {}) previous]", "(evergreen/function-tier step)",
              ["#'user/previous", "#'user/current", "#'user/make-step", "#'user/step",
               "1", "0", "2", "nil"]),
}

for name, (source, call, tier, expected) in cases.items():
    left, right = "[]" if name == "egclj" else "()"
    previous = 2
    for i, x in enumerate(inputs):
        source += call.format(x) + "\n" + tier + "\n"
        expected.extend([f"{left}{x + 40} {previous}{right}", "2" if i < 7 else "1"])
        previous = x
    source += call.format(2) + "\n"
    expected.append(f"{left}42 {previous}{right}")
    options = ["--no-init", "--noinform"] if name == "egcl" else ["--tier", "auto"]
    p = subprocess.run([root / "target/release" / name, *options], input=source, text=True,
                       capture_output=True, env={k: v for k, v in os.environ.items()
                                                 if k != "EGCL_AUTO_T2"}, timeout=90)
    assert (p.returncode, p.stdout.splitlines(), p.stderr) == (0, expected, ""), p
    print(f"{name}: T1 -> T2 -> GC -> eight misses -> T1, previous values preserved")

# A variable named + may change after the body using it was compiled.
for name, source in [
    ("egs", "(define (sum x) (+ x 2))\n(sum 40)\n(set! + -)\n(sum 40)\n"),
    ("egclj", "(def sum (let [+ -] (fn [x] (+ x 2))))\n(sum 40)\n"),
]:
    for tier in ("t1", "t2", "auto"):
        p = subprocess.run([root / "target/release" / name, "--tier", tier],
                           input=source, text=True, capture_output=True, timeout=30)
        want = ["42", "38"] if name == "egs" else ["#'user/sum", "38"]
        assert (p.returncode, p.stdout.splitlines(), p.stderr) == (0, want, ""), p
    print(f"{name}: redefined or shadowed + respected")
