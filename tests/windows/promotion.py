# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Check live T2 publication and a guard miss in the installed REPL."""
import subprocess
import sys
import time


with subprocess.Popen([*sys.argv[1:], "--no-init"], stdin=subprocess.PIPE,
                      stdout=subprocess.PIPE, text=True) as repl:
    def run(form):
        print(form, file=repl.stdin, flush=True)
        result = repl.stdout.readline().strip()
        assert result, (form, repl.poll())
        return result

    try:
        assert run("(defun mixed (x) (+ x 4))") == "MIXED"
        assert run("(egcl-ext:function-tier 'mixed)") == "1"
        assert run("(dotimes (i 10000) (mixed i))") == "NIL"
        deadline = time.monotonic() + 30
        while run("(egcl-ext:function-tier 'mixed)") != "2":
            assert time.monotonic() < deadline, "T2 never installed"
            time.sleep(0.05)
        assert run("(mixed 38)") == "42"
        assert run("(= 4.5d0 (mixed 0.5d0))") == "T"
        assert run("(= (1+ most-positive-fixnum) (mixed (- most-positive-fixnum 3)))") == "T"
        assert run("(mixed 38)") == "42"
        repl.communicate(":quit\n", timeout=30)
        assert repl.returncode == 0
    finally:
        if repl.poll() is None:
            repl.kill()
print("Windows T1 to T2 promotion and numeric fallback passed")
