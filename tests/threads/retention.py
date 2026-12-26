# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
import os
import subprocess


def inspect(enabled, *forms):
    args = [os.environ.get("EGCL", "target/release/egcl"), "--no-init"]
    for form in forms:
        args.extend(["--eval", form])
    args.extend(["--eval", "(egcl-ext:exit)"])
    return subprocess.check_output(args, env=dict(os.environ, EGCL_RETAINING_PATHS=str(int(enabled))),
                                   text=True, timeout=15)


assert "Disabled" in inspect(False, "(egcl-ext:retaining-path (list 1))")
text = inspect(True,
    "(defparameter *hold* (vector (list (cons 4 5))))",
    "(egcl-ext:gc :full t)",
    "(egcl-ext:retaining-path (car (svref *hold* 0)) :from '*hold*)",
    "(egcl-ext:retaining-path (car (svref *hold* 0)))",
    "(egcl-ext:retaining-path (list 32) :limit 2)",
    "(defparameter *capture* (let ((x (list 1 2 3))) (lambda () x)))",
    "(egcl-ext:retaining-path (funcall *capture*) :from '*capture*)",
    "(defparameter *cache* (make-hash-table :weakness :value))",
    "(setf (gethash :a *cache*) (list 9 8))",
    "(egcl-ext:retaining-path (gethash :a *cache*) :from '*cache*)",
    """(let ((worker (egcl-thread:make-thread (lambda () (sleep 0.3)))))
           (write-line (egcl-ext:retaining-path *hold*))
           (egcl-thread:join-thread worker))""")
for part in ["*HOLD* Strong path", "vector[0] -> car[0]", "global[", "pause-us=",
             "Search limit reached edges=2", "closure-environment", "weak edge ignored",
             "quiescent single-threaded"]:
    assert part in text, (part, text)
print("PASS retaining paths")
