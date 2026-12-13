"""Check phase-local pathnames for a symlinked Lisp file."""
from pathlib import Path
import subprocess
import sys
import tempfile

binary = Path(__file__).resolve().parents[2] / "target/release/egcl"
image = Path(sys.argv[1]).resolve()
with tempfile.TemporaryDirectory() as directory:
    actual = Path(directory) / "real λ.lisp"
    alias = actual.with_name("via-link.lisp")
    alias.symlink_to(actual.name)
    actual.write_text("""
(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun paths ()
    (list (and *compile-file-pathname* (namestring *compile-file-pathname*))
          (and *compile-file-truename* (namestring *compile-file-truename*))
          (and *load-pathname* (namestring *load-pathname*))
          (and *load-truename* (namestring *load-truename*)))))
(defmacro compiled () (list 'quote (paths)))
(defparameter *loaded* (with-standard-io-syntax (paths)))
(defun main (n) (values (compiled) *loaded* (paths) n))
""")
    expected = (f'("{alias}" "{actual}" NIL NIL)\n'
                f'(NIL NIL "{alias}" "{actual}")\n(NIL NIL NIL NIL)\n42\n')
    for mode, env in [(["--script"], None), (["--cold-file", image], {"PATH": "/nonexistent"})]:
        result = subprocess.run([binary, *mode, alias.name, "42"], cwd=directory,
                                capture_output=True, text=True, timeout=90, env=env)
        assert (result.returncode, result.stdout, result.stderr) == (0, expected, ""), result
print("Compilation and loading preserve pathnames and truenames in both drivers.")
