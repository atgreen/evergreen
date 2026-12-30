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
definition = Path(__file__).with_name("recovery-sum.lisp").resolve()
offset = definition.read_text().index("(defun run-sum")
cl_site = f"""(multiple-value-bind (file pos) (egcl-ext:definition-source #'run-sum)
 (and (equal file "{definition}") (= pos {offset})))""".replace("\n", "")
cases = {
    "egcl": (f"""
(load "{definition}")
{cl_site}
(egcl-ext:function-tier 'run-sum)
(loop repeat 40 until (eql 2 (egcl-ext:function-tier 'run-sum)) do (dotimes (i 100000) (run-sum 2)) (sleep 0.05))
(egcl-ext:function-tier 'run-sum)
(egcl-ext:gc :full t)
{cl_site}
""", "(list (run-sum {}) *previous*)", "(egcl-ext:function-tier 'run-sum)",
             ["T", "T", "1", "NIL", "2", "NIL", "T"]),
    "egscm": ("""
(import (evergreen diagnostics))
(define previous #f)
(define current #f)
(define (make-step offset)
  (lambda (x) (set! previous current) (set! current x)
    (+ x offset)))
(define step (make-step 40))
(define (warm n) (if (= n 0) 0 (begin (step 2) (warm (- n 1)))))
(procedure-tier step)
(step "bad")
(warm 2000000)
(procedure-tier step)
(collect-garbage)
(step "bad")
(step 2)
""", "(list (step {}) previous)", "(procedure-tier step)", ["1", "0", "2", "42"]),
    "egclj": ("""
(def previous nil)
(def current nil)
(defn make-step [offset] (fn [x] (def previous current) (def current x)
    (+ x offset)))
(def step (make-step 40))
(evergreen/function-tier step)
(step "bad")
(loop [n 10000000] (if (= n 0) 0 (do (step 2) (recur (- n 1)))))
(evergreen/function-tier step)
(collect-garbage)
(step "bad")
(step 2)
""", "[(step {}) previous]", "(evergreen/function-tier step)",
              ["#'user/previous", "#'user/current", "#'user/make-step", "#'user/step",
               "1", "0", "2", "nil", "42"]),
    # Warm until the background compiler has published T2. A fast loop
    # can otherwise finish before the worker has even started.
    "egpy": ("""
import evergreen, time
previous = None
current = None
def make_step(offset):
    def step(x):
        global previous, current
        previous = current
        current = x
        return x + offset
    return step

step = make_step(40)
step(2)
evergreen.function_tier(step)
step("bad")
for attempt in range(400):
    if evergreen.function_tier(step) == 2:
        break
    for i in range(100000):
        step(2)
    time.sleep(0.01)

evergreen.function_tier(step)
evergreen.collect_garbage()
step("bad")
step(2)
""", "print(step({}), previous)", "evergreen.function_tier(step)", ["42", "1", "2", "42"]),
}

for name, (source, call, tier, expected) in cases.items():
    left, right = {"egclj": "[]", "egpy": ""}.get(name, "()"), {"egclj": "]", "egpy": ""}.get(name, ")")
    left = left[:1]
    previous = 2
    for i, x in enumerate(inputs):
        source += call.format(x) + "\n" + tier + "\n"
        expected.extend([f"{left}{x + 40} {previous}{right}", "2" if i < 7 else "1"])
        previous = x
    source += call.format(2) + "\n"
    expected.append(f"{left}42 {previous}{right}")
    if name == "egcl":
        source += cl_site + "\n"
        expected.append("T")
        errors = []
    elif name == "egpy":
        source += 'step("bad")\n'
        row = source.splitlines().index("        return x + offset") + 1
        errors = [f'<stdin>:{row}:9: TypeError: can only concatenate str (not "int") to str'] * 3
    else:
        source += '(step "bad")\n'
        row = source.splitlines().index("    (+ x offset)))") + 1
        errors = [f"<stdin>:{row}:5: + requires numeric operands"] * 3
    options = {"egcl": ["--no-init", "--noinform"], "egpy": ["--tier", "auto", "-i"]}.get(
        name, ["--tier", "auto"])
    p = subprocess.run([root / "target/release" / name, *options], input=source, text=True,
                       capture_output=True, env={k: v for k, v in os.environ.items()
                                                 if k != "EGCL_AUTO_T2"}, timeout=90)
    assert (p.returncode, p.stdout.splitlines(), p.stderr.splitlines()) == (0, expected, errors), p
    print(f"{name}: T1 -> T2 -> GC -> eight misses -> T1, previous values preserved")

# A variable named + may change after the body using it was compiled.
# Python has no such binding, but a user class may define __add__ late.
for name, source in [
    ("egscm", "(define (sum x) (+ x 2))\n(sum 40)\n(set! + -)\n(sum 40)\n"),
    ("egclj", "(def sum (let [+ -] (fn [x] (+ x 2))))\n(sum 40)\n"),
]:
    for tier in ("t1", "t2", "auto"):
        p = subprocess.run([root / "target/release" / name, "--tier", tier],
                           input=source, text=True, capture_output=True, timeout=30)
        want = ["42", "38"] if name == "egscm" else ["#'user/sum", "38"]
        assert (p.returncode, p.stdout.splitlines(), p.stderr) == (0, want, ""), p
    print(f"{name}: redefined or shadowed + respected")
