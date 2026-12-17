#!/usr/bin/env python3
# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""CLOSE :ABORT T leaves the file system as it was (CLHS CLOSE, GitHub #1003).

A file the stream created is deleted, and a file it would replace keeps
its old contents, for every :IF-EXISTS mode, including through
WITH-OPEN-FILE. SBCL deletes the old file on an aborted :SUPERSEDE, so
this is checked here rather than against it in tests/library.
"""
import pathlib
import subprocess
import tempfile

ROOT = pathlib.Path(__file__).resolve().parents[2]
EGCL = ROOT / "target/release/egcl"

with tempfile.TemporaryDirectory() as tmp:
    work = pathlib.Path(tmp)
    script = work / "close.lisp"
    script.write_text(f"""
(defun path (label) (format nil "{work}/~(~a~).txt" label))
(defun contents (p) (if (probe-file p) (with-open-file (s p) (or (read-line s nil) :empty)) :no-file))
(defun try (mode abort)
  (let ((p (path (format nil "~a-~a" mode abort))))
    (unless (eq mode :new)
      (with-open-file (s p :direction :output :if-exists :supersede) (write-line "old" s)))
    (ignore-errors
      (let ((s (if (eq mode :new) (open p :direction :output)
                   (open p :direction :output :if-exists mode))))
        (unwind-protect (progn (write-line "new" s) (when abort (error "boom")))
          (close s :abort abort))))
    (contents p)))
(dolist (abort '(t nil))
  (format t "~a~{{ ~s~}}~%" (if abort "abort" "normal")
          (mapcar (lambda (m) (try m abort)) '(:new :supersede :rename-and-delete :new-version :rename))))
(let ((p (path "wof")))
  (with-open-file (s p :direction :output :if-exists :supersede) (write-line "kept" s))
  (ignore-errors (with-open-file (s p :direction :output :if-exists :supersede)
                   (write-line "lost" s) (error "boom")))
  (format t "with-open-file ~s~%" (contents p)))
(format t "backup ~s~%" (contents (concatenate 'string (path "rename-nil") ".bak")))
""")
    result = subprocess.run([EGCL, "--no-init", "--load", script, "--eval", "(uiop:quit)"],
                            capture_output=True, text=True, timeout=120)
    assert result.returncode == 0, result
    lines = result.stdout.splitlines()[-4:]
    assert lines == [
        'abort :NO-FILE "old" "old" "old" "old"',
        'normal "new" "new" "new" "new" "new"',
        'with-open-file "kept"',
        'backup "old"',
    ], result
    leftovers = [p.name for p in work.iterdir() if ".egcl-" in p.name]
    assert not leftovers, leftovers
print("CLOSE :ABORT kept or removed files correctly for every :IF-EXISTS mode.")
