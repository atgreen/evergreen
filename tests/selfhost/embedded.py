# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""An executable reads its own data after the build input disappears."""
import subprocess
import tempfile
from pathlib import Path

root = Path(__file__).resolve().parents[2]
with tempfile.TemporaryDirectory() as directory:
    cwd = Path(directory)
    data = cwd / "message"
    data.write_bytes("λ😀\n".encode())
    source = cwd / "embed.lisp"
    source.write_text("""
(defun show ()
  (let ((name "/egcl-test/message"))
    (assert (egcl-ext:embedded-file-p name))
    (assert (probe-file name))
    (assert (integerp (file-write-date name)))
    (with-open-file (s name :element-type '(unsigned-byte 8))
      (assert (= 7 (file-length s)))
      (assert (= 206 (read-byte s)))
      (file-position s 0)
      (let ((v (make-array 7 :element-type '(unsigned-byte 8))))
        (assert (= 7 (read-sequence v s)))
        (assert (equal (coerce v 'list) '(206 187 240 159 152 128 10)))))
    (with-open-file (s name)
      (write-line (read-line s)))
    (egcl::%exit 0)))
(defun main ()
  (egcl-ext:embed-file "/egcl-test/message" "message")
  (egcl-ext:save-lisp-and-die "portable" :executable t :application t :toplevel #'show))
""")
    def run(*args):
        result = subprocess.run(args, cwd=cwd, text=True, capture_output=True,
                                env={"PATH": "/nonexistent"}, timeout=90)
        assert not result.returncode and not result.stderr, result
        return result.stdout
    run(root / "target/release/egcl", "--cold-file", root / "build/compiler.cold", source)
    source.unlink()
    data.unlink()
    assert run(cwd / "portable") == "λ😀\n"
