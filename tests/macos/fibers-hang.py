# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Diagnostic: write tests/sockets/fibers.py's checks to DIR/test.lisp,
with progress lines in the echo check."""
import shutil
import sys
from pathlib import Path

source = Path("tests/sockets/fibers.py").read_text()
namespace = {"__file__": "tests/sockets/fibers.py"}
exec(source.split("with tempfile")[0].replace("import harness", ""), namespace)
checks = (namespace["CHECKS"].replace("@SLEEP@", shutil.which("sleep") or "/bin/sleep")
          .replace("@WC@", shutil.which("wc") or "/usr/bin/wc")
          .replace("(prog1 (client i) (incf *clients-done*))",
                   '(prog1 (client i) (incf *clients-done*) (format t "client ~D done (~D)~%" i *clients-done*) (finish-output))'))
assert "client ~D done" in checks
Path(sys.argv[1], "test.lisp").write_text(checks + '\n(format t "done~%")\n')
