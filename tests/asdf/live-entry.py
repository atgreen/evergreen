# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Observe two entry switches before the REPL gets another turn."""
from pathlib import Path
import platform
import subprocess
import tempfile

binary = Path(__file__).resolve().parents[2] / "target/release/egcl"
step = "uiop/launch-program::%signal-to-exit-code"
version = "asdf:asdf-version"
tiers = f"(list (egcl-ext:function-tier '{step}) (egcl-ext:function-tier '{version}))"


def run(forms, mode="adaptive", **options):
    with tempfile.TemporaryDirectory() as home:
        result = subprocess.run([binary], cwd=home, input=forms, text=True, capture_output=True,
                                env=dict(PATH="/nonexistent", HOME=home, EGCL_AUTO_T2=mode, **options),
                                timeout=60)
    assert not result.returncode, result.stderr[:500]
    return result.stdout.splitlines(), result.stderr.splitlines()


# The training input excludes earlier forms and startup. Both public
# diagnostics and the final log retain all calls across both resets.
out, log = run("""
(dotimes (i 8) (asdf:asdf-version))
(dotimes (i 11) (asdf:asdf-version))
(egcl-ext:function-invoke-count 'asdf:asdf-version)
""".lstrip(), mode="", EGCL_PROFILE_WORKLOAD="2")
rows = [row.split("\t") for row in log if row.endswith('"ASDF/UPGRADE::ASDF-VERSION"')]
assert [int(r[3]) for r in rows if r[0] == "T1-work"] == [11], rows
assert [int(r[5]) for r in rows if r[0] == "T1" and r[4] == "entry"] == [int(out[-1])]
assert int(out[-1]) >= 19
assert not any(row.startswith(("T2\t", "OSR\t")) for row in log)


# A cold session must also be able to join a worker that never loaded
# its compiler. Compare the same binary with the eager restore control.
for policy in ("background", "adaptive"):
    for options, expected in (({}, 0), ({"EGCL_WORKER_START": "eager"}, 1)):
        out, log = run("(+ 3 4)\n", policy, EGCL_TRACE_ENTRY_COST="1", **options)
        assert out == ["7"], out
        assert sum(row.startswith("T2-cost\trestore-us\t") for row in log) == expected
        assert not any("worker failed" in row or "worker panicked" in row for row in log)


# Between-form promotion must not cancel active workers. After a
# quiescent boundary the same main handle and cached results survive.
if platform.machine() == "x86_64":
    out, log = run("""
(defparameter *main-worker* (egcl-thread:current-thread))
(defparameter *gate* (list nil))
(defparameter *task* (egcl-thread:make-thread (lambda () (loop until (car *gate*) do (egcl-thread:thread-yield)) 42)))
(loop repeat 1024 do (asdf:asdf-version))
(egcl-ext:function-tier #'asdf:asdf-version)
(setf (car *gate*) t)
(egcl-thread:join-thread *task*)
(eq *main-worker* (egcl-thread:current-thread))
(egcl-ext:function-tier #'asdf:asdf-version)
(defparameter *f* (egcl-fiber:make-fiber (lambda () (values 45 46))))
(defparameter *g* (egcl-fiber:start-fibers (list *f*) :carrier-count 1))
(egcl-fiber:finish-fibers *g*)
(multiple-value-list (egcl-fiber:fiber-join *f*))
""", mode="1")
    assert out == ["*MAIN-WORKER*", "*GATE*", "*TASK*", "NIL", "1", "T",
                   "42", "T", "T", "2", "*F*", "*G*", "(45)", "(45 46)"], (out, log[:5])
    assert any(row.startswith("T2\t") and "ASDF/UPGRADE::ASDF-VERSION" in row
               for row in log), log[:5]


out, log = run(f"""{tiers}
(let ((x 0) (v nil)) (dotimes (i 2000000) (setq v ({version}) x ({step} x))) (list x (stringp v) {tiers}))
{tiers}
({step} 0.5)
""")
assert out == ["(1 1)", "(256000000 T (2 2))", "(2 2)", "128.5"], (out, log[:5])
for name in (step.upper(), "ASDF/UPGRADE::ASDF-VERSION"):
    rows = [line.split("\t") for line in log if line.endswith(f'"{name}"')]
    [event] = [r for r in rows if r[0] == "T2" and r[3] == "live-entry"]
    [entry] = [r for r in rows if r[0] == "T1" and r[4] == "entry"]
    assert event[1:3] == entry[1:3] and 0 < int(entry[5]) < 2000000, rows
    print(name, entry[5], "baseline entries")

# Unbind immediately after submission, before the next sampled entry.
out, log = run(f"""(defparameter *old* #'{step})
(let ((x 0)) (dotimes (i 200000) (setq x (funcall *old* x)) (when (= i 32767) (fmakunbound '{step}))) (list x (egcl-ext:function-tier *old*)))
""")
assert out == ["*OLD*", "(25600000 1)"], (out, log[:5])
assert not any(line.startswith("T2\t") and step.upper() in line for line in log)
