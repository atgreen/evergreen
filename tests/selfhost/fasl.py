"""Transfer a macro provider and its consumer between isolated EGCL processes."""
from pathlib import Path
import subprocess
import sys
import tempfile
import zlib

root = Path(__file__).resolve().parents[2]
binary = root / "target/release/egcl"
image = Path(sys.argv[1]).resolve()


def run(directory, driver):
    (directory / "driver.lisp").write_text(driver)
    result = subprocess.run([binary, "--trace", "--cold-file", image, "driver.lisp"],
                            cwd=directory, env={"PATH": "/nonexistent"},
                            capture_output=True, text=True, timeout=360)
    assert (result.returncode, result.stdout) == (0, "42\n"), result
    return result.stderr


with tempfile.TemporaryDirectory() as build, tempfile.TemporaryDirectory() as fresh:
    producer, consumer = Path(build), Path(fresh)
    for name in ("package.lisp", "consumer.lisp"):
        (producer / name).write_bytes((root / "tests/asdf" / name).read_bytes())
    # Exercise a literal FORMAT plan and its private library import after
    # relocation, without the original source or compilation session.
    source = producer / "consumer.lisp"
    source.write_text(source.read_text().replace(
        "(add-offset 41)", '(values (parse-integer (format nil "~D" (add-offset #.(+ 40 1)))))'))
    run(producer, """
(defun main ()
  (multiple-value-bind (output warnings failure) (apply 'compile-file "package.lisp" nil)
    (assert (and output (not warnings) (not failure)))
    (load output))
  (load (make-string-input-stream
         "(defun build-consumer (input output) (compile-file input :output-file output))"))
  (load (funcall (find-symbol "BUILD-CONSUMER" :cl-user) "consumer.lisp" "other.fasl"))
  (funcall (find-symbol "ANSWER" :egcl-asdf-probe)))
""")
    assert (producer / "compiled.log").read_text() == "package\nconsumer\n"
    for name in ("package.fasl", "other.fasl"):
        data = (producer / name).read_bytes()
        assert data.startswith(b"\0EGF") and b"EGC1" in data
        assert int.from_bytes(data[48:52], "little") == zlib.adler32(data[52:])
        (consumer / name).write_bytes(data)
    original = (producer / "package.fasl").read_bytes()
    for name, offset in (("version", 4), ("build", 12), ("payload", -1)):
        data = bytearray(original)
        data[offset] ^= 1
        (consumer / name).write_bytes(data)
    # Damage the last object while preserving the outer checksum. The
    # preceding DEFPACKAGE must not execute before object verification.
    damaged = bytearray(original)
    damaged[damaged.index(b"EGC1")] ^= 1
    damaged[48:52] = zlib.adler32(damaged[52:]).to_bytes(4, "little")
    (consumer / "object").write_bytes(damaged)
    (consumer / "truncated").write_bytes(original[:-1])
    trace = run(consumer, """
(defun main ()
  (dolist (file '("version" "build" "payload" "truncated" "object"))
    (assert (handler-case (progn (load file) nil) (error () t)))
    (assert (null (find-package :egcl-asdf-probe))))
  (load "package.fasl")
  (load "other.fasl")
  (funcall (find-symbol "ANSWER" :egcl-asdf-probe)))
""")
    assert not (consumer / "compiled.log").exists()
    assert "helpers=2 " in trace.split("tier=T1")[-1], trace
print("Native FASL macro, consumer, source-free load and corruption checks passed.")
