# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Exercise UIOP's exclusive file protocol and the shared read/write cursor."""
from pathlib import Path
import subprocess
import sys
import tempfile

binary = Path(__file__).resolve().parents[2] / "target/release/egcl"
image = Path(sys.argv[1]).resolve()
for mode, env in [(["--script"], None), (["--cold-file", image], {"PATH": "/nonexistent"})]:
    with tempfile.TemporaryDirectory() as directory:
        root = Path(directory)
        (root / "cache").mkdir()
        (root / "cache" / "old.fasl").write_text("new body")
        (root / "cache" / "unit.fasl").write_text("stale body")
        (root / "keep").write_text("untouched")
        (root / "collision").symlink_to("keep")
        (root / "driver.lisp").write_text("""
(eval-when (:compile-toplevel)
  (with-open-file (log "compiled.log" :direction :output :if-exists :append
                                      :if-does-not-exist :create)
    (write-line "package" log)))
(defun exclusive (name)
  (open name :direction :io :element-type :default :external-format :utf-8
             :if-exists nil :if-does-not-exist :create))
(defun check-octet-output ()
  (let ((v (make-array 6 :element-type '(unsigned-byte 8)
                         :initial-contents '(9 8 7 6 5 4)))
        (general (make-array 4102 :adjustable t :fill-pointer 4100 :initial-element 33)))
    (with-open-file (s "slices" :direction :io :element-type '(unsigned-byte 8)
                                :if-exists :supersede :if-does-not-exist :create)
      (write-sequence v s)
      (file-position s :start)
      (assert (= (read-byte s) 9))
      (assert (eq (write-sequence v s :start 3 :end 5) v))
      (assert (= (file-position s) 3))
      (assert (= (read-byte s) 6))
      (write-sequence v s :start 4 :end 4)
      (assert (handler-case (write-sequence v s :start -1) (type-error () t)))
      (assert (handler-case (write-sequence v s :start 3 :end 2) (type-error () t)))
      (assert (handler-case (write-sequence general s :end 4101) (type-error () t)))
      (assert (= (file-position s) 4))
      (assert (handler-case (write-sequence #(41 256 42) s) (type-error () t)))
      (assert (= (read-byte s) 4))
      (assert (eq general (write-sequence general s :start 1)))
      (assert (= (file-position s) 4105)))
    (let ((s (open "slices" :element-type '(unsigned-byte 8))))
      (assert (handler-case (write-sequence v s :start 1) (stream-error () t)))
      (close s)
      (assert (handler-case (write-sequence v s) (stream-error () t))))))
(defun main ()
  (check-octet-output)
  (multiple-value-bind (merged old new) (rename-file "cache/old.fasl" "unit")
    (assert (string= (namestring merged) "cache/unit.fasl"))
    (assert (string= (pathname-name old) "old"))
    (assert (string= (pathname-name new) "unit")))
  (assert (handler-case (progn (delete-file "cache/old.fasl") nil) (file-error () t)))
  (let ((stream (exclusive "λ.txt")))
    (with-open-stream (out stream)
      (write-line "λabc" out)
      (file-position out :start)
      (unless (eql (peek-char nil out) (read-char out)) (error "bad peek"))
      (write-string "Z" out))
    (with-open-file (log "λ.txt" :direction :output :if-exists :append
                                 :if-does-not-exist :create)
      (write-line "consumer" log))
    (with-open-file (raw "binary" :direction :output :element-type '(unsigned-byte 8)
                                  :if-exists :supersede)
      (write-byte 255 raw)
      (write-sequence '(99 0 128 10 77) raw :start 1 :end 4))
    (with-open-file (raw "binary" :element-type '(unsigned-byte 8))
      (let ((v (vector 1 2 3 4 5 6 7)))
        (assert (= (read-sequence v raw :start 2 :end 2) 2))
        (assert (= (read-sequence v raw :start 1 :end 3) 3))
        (assert (= (read-sequence v raw :start 4) 6))
        (assert (equal (coerce v 'list) '(1 255 0 4 128 10 7)))))
    (values (open-stream-p stream) (input-stream-p stream) (output-stream-p stream)
            (exclusive "λ.txt") (prog1 (exclusive "collision") (delete-file "collision"))
            (with-open-file (f "λ.txt") (read-line f))
            (handler-case (write-line "closed" stream) (stream-error () :closed))
            (handler-case (exclusive "missing/file") (file-error () :failed)))))
""")
        run = subprocess.run([binary, *mode, "driver.lisp"], cwd=root, env=env,
                             text=True, capture_output=True, timeout=120)
        expected = 'NIL\nT\nT\nNIL\nNIL\n"λZbc"\n:CLOSED\n:FAILED\n'
        assert (run.returncode, run.stdout, run.stderr) == (0, expected, ""), run
        assert (root / "λ.txt").read_bytes() == "λZbc\nconsumer\n".encode()
        assert (root / "compiled.log").read_bytes() == b"package\n"
        assert (root / "slices").read_bytes() == bytes([9, 6, 5, 6, 41, 4]) + bytes([33]) * 4099
        assert (root / "binary").read_bytes() == bytes([255, 0, 128, 10])
        assert (root / "cache" / "unit.fasl").read_text() == "new body"
        assert not (root / "collision").is_symlink()
        assert (root / "keep").read_text() == "untouched"
print("Exclusive creation, UTF-8 IO, append and binary output passed in both drivers.")
