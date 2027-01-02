# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Start a saved native application without source or a host compiler."""
from pathlib import Path
import platform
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

# A restored application can reuse numeric scheduler slots. Saved
# descriptors must never name new workers, including the new main thread.
if sys.platform == "linux" and platform.machine() == "x86_64":
    with tempfile.TemporaryDirectory() as work:
        source = Path(work) / "session.lisp"
        source.write_text("""
(defparameter *old-thread* nil)
(defparameter *old-root* nil)
(defparameter *old-fiber* nil)
(defparameter *old-group* nil)
(defun start ()
  (let ((fresh (egcl-thread:make-thread (lambda () 42) :name "fresh")))
    (when (and (not (eq *old-root* (egcl-thread:current-thread)))
               (not (egcl-thread:thread-alive-p *old-root*))
               (not (egcl-thread:thread-alive-p *old-thread*))
               (null (egcl-thread:thread-name *old-thread*))
               (handler-case (progn (egcl-thread:join-thread *old-thread*) nil) (error () t))
               (handler-case (progn (egcl-fiber:cancel-fiber *old-fiber*) nil) (error () t))
               (handler-case (progn (egcl-fiber:finish-fibers *old-group*) nil) (error () t))
               (= 42 (egcl-thread:join-thread fresh)))
      (write-string "isolated"))))
(defun main ()
  (setq *old-root* (egcl-thread:current-thread)
        *old-thread* (egcl-thread:make-thread (lambda () 17))
        *old-fiber* (egcl-fiber:make-fiber (lambda () 18))
        *old-group* (egcl-fiber:start-fibers (list *old-fiber*) :carrier-count 1))
  (egcl-fiber:finish-fibers *old-group*)
  (egcl-thread:join-thread *old-thread*)
  (egcl-ext:save-lisp-and-die "session" :executable t :application t :toplevel #'start))
""")
        run([binary, "--cold-file", image, source], 0, "")
        run([Path(work) / "session"], 0, "isolated")

        # Quiescent state survives compiler handoffs. A forced shutdown
        # invalidates a live worker before its internal ID can be reused.
        repl = subprocess.run([binary, "--repl", image, str(image) + ".core"],
                              cwd=work, env={"PATH": "/nonexistent"},
                              input="""
(defparameter *root* (egcl-thread:current-thread))
(defparameter *fiber* (egcl-fiber:make-fiber (lambda () 42)))
(egcl-prim::%call-on-worker (lambda () 11))
(eq *root* (egcl-thread:current-thread))
(egcl-fiber:run-fibers (list *fiber*) :carrier-count 1)
(multiple-value-list (egcl-fiber:fiber-join *fiber*))
(defparameter *old* (egcl-thread:make-thread (lambda () (loop (egcl-thread:thread-yield)))))
(let ((new (egcl-thread:make-thread (lambda () 42)))) (list (egcl-thread:thread-alive-p *old*) (handler-case (egcl-thread:join-thread *old*) (error () :stale)) (egcl-thread:join-thread new)))
""", capture_output=True, text=True, timeout=90)
        assert repl.returncode == 0 and not repl.stderr, repl
        assert repl.stdout.splitlines() == [
            "*ROOT*", "*FIBER*", "11", "T", "(42)", "(42)", "*OLD*", "(NIL :STALE 42)"
        ], repl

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
(defparameter *saved-keys* (make-hash-table :test 'equal))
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
  (setf (gethash (copy-seq "key-19") *saved-keys*) 19
        (gethash (copy-seq "key-20") *saved-keys*) 20)
  (write-string "saving")
  (push 'initialize egcl-ext:*init-hooks*)
  ;; Replace an image binding with a closure, then restore it in a
  ;; different process with only the symbol keeping its capture alive.
  (let ((delta 1)) (defun saved-delta () delta))
  (let ((delta (lambda () (saved-delta))))
    (unwind-protect
        (egcl-ext:save-lisp-and-die #P"saved" :executable EXEC-P :application t
          :toplevel (lambda ()
                      (assert (= 19 (gethash (copy-seq "key-19") *saved-keys*)))
                      (assert (= 20 (gethash (copy-seq "key-20") *saved-keys*)))
                      (write-string (car (last (egcl-ext:raw-command-line-arguments))))
                      (egcl-ext:exit :code (+ (funcall delta) (car *state*)))))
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
        # A wrong stored checksum leaves the program itself intact. Only
        # the native Linux x64 standalone path can rely on save-time checks.
        if executable and sys.platform == "linux" and platform.machine() == "x86_64":
            changed = bytearray(clean)
            changed[start + 32] ^= 1
            probe = app.with_suffix(".checksum")
            probe.write_bytes(changed)
            probe.chmod(app.stat().st_mode)
            run([probe, "--", "embedded"], 42, "embedded")
            strict = subprocess.run([probe], cwd=work,
                                    env={"PATH": "/nonexistent", "EGCL_VERIFY_IMAGE": "1"},
                                    capture_output=True, text=True, timeout=30)
            assert strict.returncode == 1 and not strict.stdout
            assert "damaged application code" in strict.stderr, strict
        for offset, message in [(start + 40, "damaged application code"),
                                (-17 if executable else -1, "damaged core"),
                                (start + 31, "invalid application header")]:
            damaged = bytearray(clean)
            damaged[offset] ^= 1
            # Linux can still deny writes to a recently executed inode
            # with ETXTBSY. Give each corruption case its own inode.
            replacement = app.with_suffix(".damaged")
            replacement.write_bytes(damaged)
            replacement.chmod(app.stat().st_mode)
            replacement.replace(app)
            env = {"PATH": "/nonexistent"}
            if executable and message != "invalid application header":
                env["EGCL_VERIFY_IMAGE"] = "1"
            result = subprocess.run(command, cwd=work, env=env,
                                    capture_output=True, text=True, timeout=30)
            assert result.returncode == 1 and not result.stdout and message in result.stderr, result

# :STRIP-DOCSTRINGS empties the documentation tables and records the
# omission in *FEATURES*. Without it, docstrings and features survive.
for strip in (False, True):
    with tempfile.TemporaryDirectory() as work:
        source = Path(work) / "docs.lisp"
        source.write_text("""
(defpackage "DOCUMENTED" (:use) (:documentation "Package doc"))
(defvar *counter* 0)
(defun show ()
  (write (list (documentation 'show 'function)
               (documentation '*counter* 'variable)
               (documentation (find-package "DOCUMENTED") t)
               (and (member :egcl-no-docstrings *features*) t))))
(defun main ()
  (setf (documentation 'show 'function) "Show doc"
        (documentation '*counter* 'variable) "Counter doc")
  (egcl-ext:save-lisp-and-die "docs" :executable t :application t
                              :toplevel #'show :strip-docstrings STRIP))
""".replace("STRIP", "t" if strip else "nil"))
        run([binary, "--cold-file", image, source], 0, "")
        expected = '(NIL NIL NIL T)' if strip else '("Show doc" "Counter doc" "Package doc" NIL)'
        run([Path(work) / "docs"], 0, expected)
# :REPORT, or EGCL_IMAGE_REPORT for a save the caller does not write,
# lists the image's bytes by category. The sections are every byte of the
# file, each counted once.
for option in (True, False):
    with tempfile.TemporaryDirectory() as work:
        source = Path(work) / "sized.lisp"
        source.write_text("""
(defun twice (x) (list x x))
(defun show () (write (twice 21)))
(defun main ()
  (egcl-ext:save-lisp-and-die "sized" :executable t :application t :toplevel #'show REPORT))
""".replace("REPORT", ':report "sized.report"' if option else ""))
        env = {"PATH": "/nonexistent"}
        if not option:
            env["EGCL_IMAGE_REPORT"] = "sized.report"
        saved = subprocess.run([binary, "--cold-file", image, source], cwd=work, env=env,
                               capture_output=True, text=True, timeout=120)
        assert (saved.returncode, saved.stdout, saved.stderr) == (0, "", ""), saved
        run([Path(work) / "sized"], 0, "(21 21)")
        size = (Path(work) / "sized").stat().st_size
        report = (Path(work) / "sized.report").read_text()
        sections = report.split("## Sections")[1].split("\n## ")[0]
        rows = [line.split(None, 3) for line in sections.splitlines() if line[:13].strip().isdigit()]
        total = [int(row[0]) for row in rows if row[3] == "total of sections"]
        parts = [int(row[0]) for row in rows if row[3] != "total of sections"]
        assert f"bytes: {size}\n" in report and total == [size] and sum(parts) == size, report
        assert "unaccounted" not in report and "heap objects: cons cells" in report, report
print("Native application image and executable passed.")
