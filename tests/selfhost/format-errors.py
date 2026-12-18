# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Exercise Lisp FORMAT failures through the native reader and compiler."""
from pathlib import Path
import subprocess
import sys

binary = Path(__file__).resolve().parents[2] / "target/release/egcl"
image = Path(sys.argv[1]).resolve()


def check(form, expected, failure="unsupported FORMAT"):
    p = subprocess.run([binary, "--repl", image, str(image) + ".core"],
                       env={"PATH": "/nonexistent"}, text=True, input=form + "\n",
                       capture_output=True, timeout=30)
    if expected is None:
        assert failure in p.stderr and not p.stdout, (form, p)
    else:
        assert (p.returncode, p.stdout, p.stderr) == (0, expected + "\n", ""), (form, p)


for control in ["~0R", "~1R", "~37R", "~258R", "~2", "~@<", "~:>",
                "~@<~}", "~@<~@[~:>~]", "~@{~@:>", "~@[~}", "~{~]", "~{x~}"]:
    check(f'(format nil "{control}" (list 1))', None)
# Printing a cycle without *PRINT-CIRCLE* signals a catchable error.
for arm in ["car", "cdr"]:
    check(f'(let ((x (list 1))) (setf ({arm} x) x) (format nil "~S" x))', None,
          "Circular structure")
check('(let ((x (list 1))) (setf (cdr x) x) (let ((*print-circle* t)) (format nil "~S" x)))',
      '"#1=(1 . #1#)"')
check('(let ((x (list 1))) (setf (cdr x) x) (format nil "~{~D~}" x))', None)
check('(format nil "~2R" -4611686018427387904)', '"-1' + '0' * 62 + '"')
check('(format nil "~3D" (list 1))', '"(1)"')
check('(format nil "~5D|~:D" 42 1234567)', '"   42|1,234,567"')
check('(format nil "~@<~@<text~:>~@:>")', '"text"')
check(r'(let ((p #P"a\"b.lisp")) (equal (namestring p) (format nil "~A" p)))', "T")
check(r'(let ((p #P"a\"b.lisp")) (equal (namestring p) (namestring (read-from-string (format nil "~S" p)))))', "T")
# Integer strings need no format plan, output stream or cycle tables.
check("(let ((n (egcl-prim:clock 5))) (dotimes (i 1000) (princ-to-string i)) "
      "(< (- (egcl-prim:clock 5) n) 128000))", "T")
print("Native FORMAT delimiter, radix and cycle checks passed.")
