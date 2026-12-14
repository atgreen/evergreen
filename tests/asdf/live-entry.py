# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Observe two entry switches before the REPL gets another turn."""
from pathlib import Path
import subprocess
import tempfile

binary = Path(__file__).resolve().parents[2] / "target/release/egcl"
step = "uiop/launch-program::%signal-to-exit-code"
version = "asdf:asdf-version"
tiers = f"(list (egcl-ext:function-tier '{step}) (egcl-ext:function-tier '{version}))"


def run(forms):
    with tempfile.TemporaryDirectory() as home:
        result = subprocess.run([binary], cwd=home, input=forms, text=True, capture_output=True,
                                env=dict(PATH="/nonexistent", HOME=home, EGCL_AUTO_T2="adaptive"),
                                timeout=60)
    assert not result.returncode, result.stderr[:500]
    return result.stdout.splitlines(), result.stderr.splitlines()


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
