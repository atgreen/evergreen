# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Compare adaptive and fixed background promotion in the same profiled image."""
from pathlib import Path
import select
import subprocess
import tempfile
import time

binary = Path(__file__).resolve().parents[2] / "target/release/egcl"


def check(work, mode):
    env = dict(HOME=work, PATH="/nonexistent", EGCL_AUTO_T2=mode)
    with subprocess.Popen([binary], cwd=work, env=env, text=True, stdin=subprocess.PIPE,
                          stdout=subprocess.PIPE, stderr=subprocess.PIPE) as p:
        def run(form):
            print(form, file=p.stdin, flush=True)
            assert select.select([p.stdout], [], [], 30)[0], form
            value = p.stdout.readline().strip()
            assert value, (form, p.poll())
            return value

        try:
            assert run("(defun mixed (x) (dotimes (i 20 x) (incf x)))") == "MIXED"
            assert run("(dotimes (i 800) (mixed i))") == "NIL"
            # A cold worker restore may exceed the stale timeout. Keep
            # the second function cold until the first result is published.
            if mode == "adaptive":
                deadline = time.monotonic() + 20
                while run("(egcl-ext:function-tier 'mixed)") != "2":
                    assert time.monotonic() < deadline, mode
                    time.sleep(0.005)
            # A saved function qualifies in either mode.
            assert run("(dotimes (i 1024) (asdf:asdf-version))") == "NIL"
            deadline = time.monotonic() + 20
            while run("(egcl-ext:function-tier 'asdf:asdf-version)") != "2":
                assert time.monotonic() < deadline, mode
                time.sleep(0.005)
            tiers = run("(list (egcl-ext:function-tier 'mixed) (mixed 22))")
            out, err = p.communicate(":quit\n", timeout=30)
            assert not p.returncode and not out, (out, err[:500])
            rows = [line for line in err.splitlines() if not line.startswith("T1\t")]
            assert tiers == ("(2 42)" if mode == "adaptive" else "(1 42)"), (tiers, rows)
            if mode == "adaptive":
                # Library lookups during input can independently trigger
                # live promotion. Keep checking every boundary publication.
                rows = [row for row in rows if not (
                    row.startswith("T2\t") and '\tlive-entry\t"EGCL-' in row)]
                assert rows[0].endswith('\t1\thelper-combined\t16800\t"COMMON-LISP-USER::MIXED"'), rows
                rows.pop(0)
            assert len(rows) == 1 and rows[0].endswith('\tbackground-entry\t1024\t"ASDF/UPGRADE::ASDF-VERSION"'), rows
            print(mode, tiers)
        finally:
            if p.poll() is None:
                p.kill()


with tempfile.TemporaryDirectory() as directory:
    for policy in ("background", "adaptive"):
        check(directory, policy)
