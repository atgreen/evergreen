# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Check the plain Linux x86-64 bundle without a saved-unit profile."""
from pathlib import Path
import select
import subprocess
import tempfile
import time

binary = Path(__file__).resolve().parents[2] / "target/release/egcl"


def check(work, disabled):
    env = dict(HOME=str(work), PATH="/nonexistent")
    if disabled:
        env["EGCL_AUTO_T2"] = "0"
    with subprocess.Popen([binary], text=True, cwd=work, env=env, stdin=-1,
                          stdout=-1, stderr=-1) as proc:
        def call(form):
            print(form, file=proc.stdin, flush=True)
            assert select.select([proc.stdout], [], [], 15)[0], form
            result = proc.stdout.readline().strip()
            assert result, form
            return result

        def worker():
            return any(path.read_text().strip() == "egcl-t2"
                       for path in Path(f"/proc/{proc.pid}/task").glob("*/comm"))

        def promoted(name):
            deadline = time.monotonic() + 20
            while call(f"(egcl-ext:function-tier '{name})") != "2":
                assert time.monotonic() < deadline, name
                time.sleep(.02)

        try:
            assert call("(defun probe (x) (+ x 1))") == "PROBE"
            assert call("(dotimes (i 1023) (probe i))") == "NIL"
            assert call("(egcl-ext:function-invoke-count 'probe)") == "1023"
            assert call("(egcl-ext:function-tier 'probe)") == "1"
            assert not worker()
            assert call("(probe 41)") == "42"
            if disabled:
                assert call("(dotimes (i 20000) (probe i))") == "NIL"
                assert call("(egcl-ext:function-tier 'probe)") == "1"
                assert not worker()
            else:
                promoted("probe")
                assert worker()
                assert call("(probe 1.5)") == "2.5"
                assert call("(probe most-positive-fixnum)") == str(2**62)
                assert call('(egcl-ext:setenv "EGCL_TEST" "ok")') == '"ok"'
                assert call('(egcl-ext:getenv "EGCL_TEST")') == '"ok"'
                assert not worker()
                assert call('(load (compile-file "loop.lisp" :verbose nil))') == "T"
                assert call("(from-file 20000)") == "20000"
                # Cancel an unpublished job. Its original entry must
                # remain eligible once the next worker can start.
                assert call('(egcl-ext:unsetenv "EGCL_TEST")') == "NIL"
                promoted("from-file")
                assert call("(from-file 42)") == "42"
                # Neither 800 calls nor 16000 backedges reaches the
                # individual threshold. The combined rule admits both.
                assert call("(defun mixed (x) (dotimes (i 20 x) (incf x)))") == "MIXED"
                assert call("(dotimes (i 800) (mixed i))") == "NIL"
                promoted("mixed")
                assert call("(mixed 22)") == "42"
                assert call("(defun probe (x) (- x 1))") == "PROBE"
                assert call("(probe 41)") == "40"
            out, err = proc.communicate(timeout=15)
            assert (proc.returncode, out, err) == (0, "", ""), (out, err)
        finally:
            if proc.poll() is None:
                proc.kill()


with tempfile.TemporaryDirectory() as directory:
    work = Path(directory)
    (work / "loop.lisp").write_text("(defun from-file (n) (let ((x 0)) (dotimes (i n x) (incf x))))")
    for disabled in (False, True):
        check(work, disabled)
    # Worker creation can fail. Keep calling T1 without losing state.
    failed = subprocess.run([binary], cwd=work, text=True, capture_output=True,
                            env=dict(HOME=directory, PATH="/nonexistent", EGCL_WORKER_START="invalid"),
                            input="(defun cold (x) (1+ x))\n(dotimes (i 2000) (cold i))\n"
                                  "(list (egcl-ext:function-tier 'cold) (cold 41))\n",
                            check=True, timeout=15)
    assert failed.stdout.splitlines() == ["COLD", "NIL", "(1 42)"] and not failed.stderr, failed
