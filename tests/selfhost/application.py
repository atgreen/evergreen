# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Start a saved native application without source or a host compiler."""
from pathlib import Path
import subprocess
import sys
import tempfile

binary = Path(__file__).resolve().parents[2] / "target/release/egcl"
image = Path(sys.argv[1]).resolve()


def run(command, status, output):
    p = subprocess.run(command, cwd=work, env={"PATH": "/nonexistent"},
                       capture_output=True, text=True, timeout=120)
    assert (p.returncode, p.stdout, p.stderr) == (status, output, ""), p


with tempfile.TemporaryDirectory() as work:
    source = Path(work) / "hooks.lisp"
    source.write_text("(defun main () egcl-ext:*init-hooks*)")
    run([binary, "--cold-file", image, source], 0, "NIL\n")
    repl = subprocess.run([binary, "--repl", image, str(image) + ".core"],
                          cwd=work, env={"PATH": "/nonexistent"},
                          input="egcl-ext:*init-hooks*\n", capture_output=True,
                          text=True, timeout=90)
    assert (repl.returncode, repl.stdout, repl.stderr) == (0, "NIL\n", ""), repl

# Preserve identity and recursive policy, but never the saving owner's depth.
with tempfile.TemporaryDirectory() as work:
    source = Path(work) / "lock.lisp"
    source.write_text("""
(defparameter *lock* (egcl-thread:make-mutex :name "shared" :recursive t))
(defparameter *alias* *lock*)
(defun start ()
  (when (and (eq *lock* *alias*)
             (handler-case (egcl-thread:release-mutex *lock*) (error () t))
             (egcl-thread:with-mutex (*lock* :waitp nil)
               (egcl-thread:with-mutex (*alias* :waitp nil) t)))
    (write-string "restored")))
(defun main ()
  (egcl-thread:grab-mutex *lock*)
  (egcl-ext:save-lisp-and-die "lock" :executable t :application t :toplevel #'start))
""")
    run([binary, "--cold-file", image, source], 0, "")
    run([Path(work) / "lock"], 0, "restored")

for executable in (False, True):
    with tempfile.TemporaryDirectory() as work:
        source = Path(work) / "app.lisp"
        app = Path(work) / "saved"
        source.write_text("""
(defparameter *state* (list 40))
(defun removed () 99)
(defun saved-delta () 99)
(defun initialize () (egcl::%exit 98))
(fmakunbound 'initialize)
(defun initialize ()
  (handler-case (removed)
    (undefined-function (c)
      (when (eq (cell-error-name c) 'removed) (incf (car *state*))))))
(defun main ()
  (fmakunbound 'removed)
  (write-string "saving")
  (push 'initialize egcl-ext:*init-hooks*)
  ;; Replace an image binding with a closure, then restore it in a
  ;; different process with only the symbol keeping its capture alive.
  (let ((delta 1)) (defun saved-delta () delta))
  (let ((delta (lambda () (saved-delta))))
    (unwind-protect
        (egcl-ext:save-lisp-and-die #P"saved" :executable EXEC-P :application t
          :toplevel (lambda ()
                      (write-string (car (last (egcl-ext:raw-command-line-arguments))))
                      (egcl::%exit (+ (funcall delta) (car *state*)))))
      (write-string "cleanup"))))
""".replace("EXEC-P", "t" if executable else "nil"))
        run([binary, "--cold-file", image, source], 0, "savingcleanup")
        source.unlink()
        command = [app] if executable else [binary, "--image", app]
        for arg in ["first", "second λ", "--version"]:
            run([*command, "--", arg], 42, arg)
        clean = app.read_bytes()
        if executable:
            assert clean[-8:] == b"EGCLAPP1"
            run([app, "--version"], 42, "--version")
        start = int.from_bytes(clean[-16:-8], "little") if executable else 0
        assert clean[start:start + 8] == b"EGUNIT02"
        for offset, message in [(start + 40, "damaged application code"),
                                (-17 if executable else -1, "damaged core"),
                                (start + 31, "invalid application header")]:
            damaged = bytearray(clean)
            damaged[offset] ^= 1
            app.write_bytes(damaged)
            result = subprocess.run(command, cwd=work, env={"PATH": "/nonexistent"},
                                    capture_output=True, text=True, timeout=30)
            assert result.returncode == 1 and not result.stdout and message in result.stderr, result
print("Native application image and executable passed.")
