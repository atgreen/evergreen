# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Compare resident T2 range proofs with unbounded integer arithmetic."""
from pathlib import Path
import platform
import subprocess
import tempfile

binary = Path(__file__).resolve().parents[2] / "target/release/egcl"
lo, hi = -(1 << 62), (1 << 62) - 1
points = [lo, lo + 1, lo + 4, -2, -1, 0, 1, 2, hi - 4, hi - 1, hi]
forms = [f"""(let ((a (cons {x} {x})))
  (loop for y in '({" ".join(map(str, points))}) for b = (cons y y)
        collect (list (car (egcl.xc::arithmetic-proof :add a b))
                      (car (egcl.xc::arithmetic-proof :sub a b))
                      (car (egcl.xc::comparison-ranges :next a b nil 1))
                      (car (egcl.xc::comparison-ranges :next a b nil 4)))))"""
         for x in points]

# Exercise the compiler's own variable shifts, including negative
# dividends and the largest count accepted by the x86-64 fast path.
shifts = [(0, 0), (1, 3), (0, 62), (61, 62), (62, 62)]
forms.extend(f"""(let ((inst (egcl.xc::make-instruction :op :ash-right)))
  (loop for counts in '({" ".join(f"({a} . {b})" for a, b in shifts)})
        collect (egcl.xc::instruction-range inst (list (cons {x} {x}) counts) nil)))"""
             for x in points)

# Widen at the backedge, then recover the exact exit value. Compare by
# operation ID so a different block order cannot affect this check.
forms.append("""
(let ((core (egcl.xc::make-core-function
             :name 'probe :arity 0 :homes 3
             :operations '((1 :constant 0 0) (2 :constant 1 10) (3 :constant 2 1)
                           (4 :label head) (5 :poll) (6 :exit-ge 0 1 done)
                           (7 :add 0 0 2) (8 :jump head) (9 :label done) (10 :return 0)))))
  (multiple-value-bind (cfg regions analysis) (egcl.xc::build-analyzed-ssa core 1 1)
    (let ((inputs (make-array 11 :initial-element nil)))
      (dolist (b (egcl.xc::cfg-blocks cfg))
        (dolist (inst (egcl.xc::bb-instructions b))
          (setf (aref inputs (egcl.xc::instruction-id inst))
                (first (gethash inst (egcl.xc::range-analysis-inputs analysis))))))
      (list (length regions) (hash-table-count (egcl.xc::range-analysis-safe analysis))
            (aref inputs 6) (aref inputs 7) (aref inputs 10)))))
""")


def bounds(n):
    return str(n) if lo <= n <= hi else "NIL"


def expect(x, y):
    return f"({bounds(x+y)} {bounds(x-y)} {x if x+1 <= y else 'NIL'} {x if x+4 <= y else 'NIL'})"


with tempfile.TemporaryDirectory() as directory:
    p = subprocess.run([binary], cwd=directory, env=dict(PATH="/nonexistent", HOME=directory),
                       text=True, input="\n".join(forms) + "\n", capture_output=True,
                       timeout=60, check=True)
lines = p.stdout.splitlines()
assert lines and lines.pop() == "(1 1 (0 . 10) (0 . 9) (10 . 10))", (p.stdout, p.stderr[:500])
assert len(lines) == 2 * len(points), (p.stdout, p.stderr[:500])
for x, line in zip(points, lines[len(points):]):
    ranges = [sorted((x >> a, x >> b)) for a, b in shifts]
    expected = "(" + " ".join(f"({a} . {b})" for a, b in ranges) + ")"
    assert line == expected, (x, line, expected)
for x, line in zip(points, lines):
    expected = "(" + " ".join(expect(x, y) for y in points) + ")"
    assert line == expected, (x, line, expected)
print(f"Resident arithmetic and branch bounds passed for {len(points)**2} endpoint pairs.")

# Exercise native execution of folded literals across both signs of the
# tagged-word boundary. These closed objects have no external references.
forms = """
(defun run-fold (value)
  (let* ((core (egcl.xc::make-core-function
                :name 'probe :arity 0 :homes 2
                :operations (list (list 1 :constant 0 value) '(2 :constant 1 0)
                                  '(3 :add 0 0 1) '(4 :return 0))))
         (machine (egcl.xc::build-selected-ssa core 1 1))
         (sites (egcl.xc::machine-function-sites machine))
         (bytes (coerce (#+arm64 egcl.xc::emit-selected-stack-aarch64
                         #-arm64 egcl.xc::emit-selected-stack machine) 'simple-vector)))
    (assert (eq (egcl.xc::machine-op-opcode (gethash 3 sites)) :literal))
    (funcall (egcl-prim:install-code bytes (vector #() #() #() #())))))
"""
values = points + [-(1 << 30) - 1, -(1 << 30), (1 << 30) - 1, 1 << 30, 2047, 2048]
for v in values:
    forms += f"""(let ((r (cons {v} {v})))
  (list (run-fold {v}) (egcl.xc::target-immediate :x64 :add r)
        (egcl.xc::target-immediate :arm64 :sub r)))\n"""
with tempfile.TemporaryDirectory() as directory:
    p = subprocess.run([binary], cwd=directory, env=dict(PATH="/nonexistent", HOME=directory),
                       text=True, input=forms, capture_output=True, timeout=60, check=True)
expected = ["RUN-FOLD"]
for v in values:
    x64 = v * 2 if -(1 << 31) <= v * 2 < 1 << 31 else "NIL"
    arm64 = v * 2 if 0 <= v * 2 < 4096 else "NIL"
    expected.append(f"({v} {x64} {arm64})")
assert p.stdout.splitlines() == expected, (p.stdout, p.stderr[:500])
print("Resident T2 literal execution and both immediate encodings passed.")

# The Linux bundles retain Core for ASH. Check that the public binding
# enters the assigned body before and after a collection.
if platform.system() == "Linux" and platform.machine() in ("x86_64", "aarch64"):
    with tempfile.TemporaryDirectory() as directory:
        p = subprocess.run([binary, "--no-init"], cwd=directory,
                           env=dict(PATH="/nonexistent", HOME=directory,
                                    EGCL_FORCE_T2="EGCL-NUMBERS::%ASH"),
                           input="""(egcl-ext:function-tier 'ash)
(funcall (symbol-function 'ash) 21 1)
(progn (egcl-ext:gc) (integer-length (funcall (symbol-function 'ash) 1 130)))
(egcl-ext:function-tier 'ash)
""", capture_output=True, text=True, timeout=60, check=True)
    assert p.stdout.splitlines() == ["2", "42", "131", "2"], (p.stdout, p.stderr)
    print("Forced ASH stayed in T2 across collection.")
