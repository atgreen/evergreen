# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Check directory creation and error behavior in both compilation phases."""
from pathlib import Path
import subprocess
import sys
import tempfile

binary = Path(__file__).resolve().parents[2] / "target/release/egcl"
image = Path(sys.argv[1]).resolve()
for mode, env in [(["--script"], None), (["--cold-file", image], {"PATH": "/nonexistent"})]:
    with tempfile.TemporaryDirectory() as directory:
        root = Path(directory)
        (root / "base").mkdir()
        (root / "via-link").symlink_to("base")
        (root / "base" / "file").write_text("keep")
        (root / "driver.lisp").write_text("""
(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun create-tree (path)
    (let ((*default-pathname-defaults* (truename "via-link")))
      (multiple-value-bind (result created) (ensure-directories-exist path)
        (list (eq result path) created (nth-value 1 (ensure-directories-exist path)))))))
(defmacro make-cache () (list 'quote (create-tree "compiler/λ/unit.fasl")))
(defun main ()
  (values (make-cache)
          (create-tree (pathname "run/λ/"))
          (handler-case (ensure-directories-exist "base/file/sub/out")
            (file-error (c) (namestring (file-error-pathname c))))
          (handler-case (ensure-directories-exist "absent/*/out")
            (file-error () :wild))))
""")
        run = subprocess.run([binary, *mode, "driver.lisp"], cwd=root, env=env,
                             text=True, capture_output=True, timeout=90)
        expected = '(T T NIL)\n(T T NIL)\n"base/file/sub/out"\n:WILD\n'
        assert (run.returncode, run.stdout, run.stderr) == (0, expected, ""), run
        for phase in ("compiler", "run"):
            leaf = root / "base" / phase / "λ"
            assert leaf.is_dir() and not list(leaf.iterdir())
        assert not (root / "absent").exists()
        assert (root / "base" / "file").read_text() == "keep"
print("Directory creation, repeated requests and errors passed in both drivers.")
