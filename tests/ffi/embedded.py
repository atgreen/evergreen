# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Build and save a linked pair, then execute after deleting the inputs."""
from pathlib import Path
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[2]
with tempfile.TemporaryDirectory() as tmp:
    work = Path(tmp)

    darwin = sys.platform == "darwin"

    def shared(name, code, *deps):
        # The library's own name is NAME.1: an ELF SONAME or a Mach-O
        # install name.
        own = ["-dynamiclib", "-install_name", name + ".1"] if darwin else ["-shared", "-Wl,-soname," + name + ".1"]
        subprocess.run(["cc", *own, "-fPIC", "-Werror", "-x", "c", "-", "-o", name, *deps],
                       cwd=work, text=True, input=code, check=True)

    shared("libegcldep.so", "int dep(void) { return 40; }")
    # Linux loads from a sealed memfd; macOS from a private copy that is
    # removed once dyld has mapped it.
    shared("libegclmain.so", """
#include <dlfcn.h>
#include <string.h>
extern int dep(void);
int answer(void) {
    Dl_info info;
    if (!dladdr(answer, &info) || !strstr(info.dli_fname, "/egcl-library."))
        return -1;
    return dep() + 2;
}
""", "-L.", "-legcldep") if darwin else shared("libegclmain.so", """
#define _GNU_SOURCE
#include <dlfcn.h>
#include <fcntl.h>
#include <stdio.h>
extern int dep(void);
int answer(void) {
    Dl_info info;
    int fd;
    if (!dladdr(answer, &info) || sscanf(info.dli_fname, "/proc/self/fd/%d", &fd) != 1)
        return -1;
    if (fcntl(fd, F_GET_SEALS) != (F_SEAL_WRITE|F_SEAL_GROW|F_SEAL_SHRINK|F_SEAL_SEAL))
        return -2;
    return dep() + 2;
}
""", "-L.", "-legcldep", "-ldl")
    (work / "fixture.lisp").write_text("""
(defun answer (name)
  (egcl-ffi:foreign-call
    (egcl-ffi:foreign-symbol-pointer "answer" (egcl-ffi:load-foreign-library name))
    :int nil nil))
(defvar *old-library* nil)
(defvar *old-symbol* nil)
(defvar *old-default* nil)
(defvar *fresh* nil)
(defvar *bytes* nil)
(defvar *old-data* nil)
(defun check-restore ()
  (dolist (p (list *old-symbol* *old-default* *old-data*))
    (assert (handler-case (progn (egcl-ffi:pointer-address p) nil)
              (egcl-ffi:ffi-error () t))))
  (assert (handler-case (progn (egcl-ffi:foreign-symbol-pointer "answer" *old-library*) nil)
            (egcl-ffi:ffi-error () t)))
  (setf *fresh* (egcl-ffi:foreign-symbol-pointer "abs")))
(defun start ()
  (egcl-ffi:with-pointer-to-vector-data (p *bytes*)
    (assert (= 42 (egcl-ffi:mem-ref p :uint8 3)))
    (setf (egcl-ffi:mem-ref p :uint8 3) 17)
    (assert (= 17 (aref *bytes* 3))))
  (assert (= 42 (egcl-ffi:foreign-call *fresh* :int '(:int) '(-42))))
  (assert (= 2 (length (egcl-ffi:embedded-foreign-libraries))))
  (assert (= 42 (answer "demo")))
  (assert (= 42 (answer "libegclmain.so.1")))
  (assert (= 42 (answer "libegclmain.so")))
  (write-line "42")
  (egcl::%exit 0))
(defun main ()
  (assert (handler-case (progn (egcl-ffi:embed-foreign-library "fixture.lisp") nil)
            (error () t)))
  (egcl-ffi:embed-foreign-library "libegclmain.so" :names '("demo"))
  (egcl-ffi:embed-foreign-library "libegcldep.so")
  (setf *old-library* (egcl-ffi:load-foreign-library "demo")
        *old-symbol* (egcl-ffi:foreign-symbol-pointer "answer" *old-library*)
        *old-default* (egcl-ffi:foreign-symbol-pointer "abs"))
  (push #'check-restore egcl-ext:*init-hooks*)
  (setf *bytes* (egcl-ffi:make-shareable-byte-vector 4))
  (egcl-ffi:with-pointer-to-vector-data (p *bytes*)
    (setf *old-data* p (egcl-ffi:mem-ref p :uint8 3) 42)
    (egcl-ext:save-lisp-and-die "app" :executable t :application t :toplevel #'start)))
""")

    def run(*args):
        result = subprocess.run(args, cwd=work, env={"PATH": "/nonexistent"},
                                text=True, capture_output=True, timeout=90)
        assert result.returncode == 0 and not result.stderr, result
        return result.stdout

    # The cold image lacks the bundled EGCL-FFI definitions, so compile
    # them with the fixture. The bundled REPL cannot save yet (eg2-tn4n).
    (work / "fixture.lisp").write_text((root / "lisp/ffi.lisp").read_text()
                                       + "\n(in-package :cl-user)\n"
                                       + (work / "fixture.lisp").read_text())
    run(root / "target/release/egcl", "--cold-file", root / "build/compiler.cold", "fixture.lisp")
    for name in ["fixture.lisp", "libegclmain.so", "libegcldep.so"]:
        (work / name).unlink()
    for _ in range(2):
        assert run(work / "app") == "42\n"
    print("Saved " + ("Mach-O pair returned 42 through a private copy, install name"
                      if darwin else "ELF pair returned 42 through sealed memfd, SONAME")
          + ", filename and alias")
