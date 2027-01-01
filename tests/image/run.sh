#!/usr/bin/env bash
# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

# SAVE-LISP-AND-DIE from the ASDF REPL after loading code at run time
# (what asdf:make of a program does): closures, redefinitions, SETF
# functions, generic functions, structures, threads and a restored
# working directory, run from another directory, over an existing file.
set -uo pipefail
cd "$(dirname "$0")/../.."
egcl=$(realpath "${EGCL:-target/release/egcl}")
work=$(mktemp -d "${TMPDIR:-target}/egcl-image.XXXXXX")
trap 'rm -rf "$work"' EXIT
cat > "$work/app.lisp" <<'LISP'
(defpackage :app (:use :cl) (:local-nicknames (:image-cl :cl)))
(in-package :app)
(let ((n 10)) (defun counter () (incf n)))
(defun twice (f x) (funcall f (funcall f x)))
(defun add1 (x) (+ x 1))
(defun add1 (x) (+ x 100))
(defvar *cell* (list 0))
(defun cell () (car *cell*))
(defun (setf cell) (v) (setf (car *cell*) v))
(defgeneric area (s))
(defstruct sq side)
(defmethod area ((s sq)) (* (sq-side s) (sq-side s)))
(defmethod area ((s number)) (* s 2))
(defun main ()
  (let ((*package* (find-package :app)))
    (assert (eq 'cl:car (read-from-string "image-cl:car"))))
  (setf (cell) 7)
  (format t "~A ~A ~A ~A ~A ~A ~A~%" (counter) (counter) (twice #'add1 1) (cell)
          (list (area (make-sq :side 3)) (area 5))
          (egcl-thread:join-thread (egcl-thread:make-thread (lambda () (restart-case (twice #'add1 2) (r () 0)))))
          (equal (namestring *default-pathname-defaults*) (namestring (uiop:getcwd)))))
LISP
touch "$work/app"
(cd "$work" && "$egcl" --no-init --eval '(load (compile-file "app.lisp"))' \
   --eval '(egcl-ext:save-lisp-and-die "app" :executable t :application t :toplevel (function app::main))' >/dev/null 2>&1)
mkdir -p "$work/elsewhere"
actual=$(cd "$work/elsewhere" && ../app 2>&1)
expected="11 12 201 7 (9 10) 202 T"
if [[ "$actual" == "$expected" ]]; then
    echo "PASS saved image after run-time loading"
else
    echo "FAIL saved image: expected '$expected', got '$actual'"
    exit 1
fi

if [[ $(uname -sm) == "Linux x86_64" ]]; then
    actual=$(cd "$work/elsewhere" && EGCL_VERIFY_IMAGE=1 ../app 2>&1)
    [[ "$actual" == "$expected" ]] || { echo "FAIL verified application $actual"; exit 1; }
    echo "PASS fully verified application matches normal launch"

    cp -f tests/image/collection.lisp "$work/" || exit 1
    (cd "$work" && "$egcl" --no-init --load collection.lisp \
        --eval '(egcl-ext:save-lisp-and-die "collect" :executable t :application t :toplevel (function check-collection))' \
        >collection.log 2>&1) || { cat "$work/collection.log"; exit 1; }
    actual=$("$work/collect") && [[ $actual == SURVIVED ]] || exit 1
    actual=$(EGCL_VERIFY_IMAGE=1 "$work/collect") && [[ $actual == SURVIVED ]] || exit 1
    echo "PASS saved heap and nested stack roots across full collections"

    cp -f tests/image/identities.lisp "$work/" || exit 1
    (cd "$work" && "$egcl" --no-init --load identities.lisp \
        --eval '(egcl-ext:save-lisp-and-die "identities" :executable t :application t :toplevel (function check-keys))' \
        >identities.log 2>&1) || { cat "$work/identities.log"; exit 1; }
    actual=$("$work/identities") && [[ $actual == HASH-OK ]] || exit 1
    actual=$(EGCL_VERIFY_IMAGE=1 "$work/identities") && [[ $actual == HASH-OK ]] || exit 1
    echo "PASS saved EQ table after removing alternate keys and collecting"
fi

# Save again from a restored image: its toplevel loads more code and
# saves. The restored code is written out from the first image's helper
# section together with the code loaded since.
cat > "$work/more.lisp" <<'LISP'
(in-package :app)
(defun add2 (x) (+ x 2))
(defun main2 () (format t "~A ~A~%" (twice #'add2 1) (area (make-sq :side 4))))
LISP
cat > "$work/stage.lisp" <<'LISP'
(in-package :app)
(defun resave ()
  ;; The compressed code for the next save belongs to the running image,
  ;; even if another file has taken its place on disk.
  #+linux
  (progn
    (rename-file "stage" "stage.old")
    (with-open-file (s "stage" :direction :output)
      (write-string "replacement" s)))
  (load (compile-file "more.lisp"))
  (egcl-ext:save-lisp-and-die "app2" :executable t :application t :toplevel (intern "MAIN2" "APP")))
LISP
(cd "$work" && "$egcl" --no-init --eval '(load (compile-file "app.lisp"))' \
   --eval '(load (compile-file "stage.lisp"))' \
   --eval '(egcl-ext:save-lisp-and-die "stage" :executable t :toplevel (intern "RESAVE" "APP"))' >/dev/null 2>&1)
(cd "$work" && ./stage >/dev/null 2>&1) || exit 1
if [[ $(uname -s) == Linux ]]; then
    [[ -x "$work/stage.old" && $(cat "$work/stage") == replacement ]] || exit 1
    echo "PASS replaced the running image before re-saving"
fi
actual=$(cd "$work/elsewhere" && ../app2 2>&1)
expected="5 16"
if [[ "$actual" == "$expected" ]]; then
    echo "PASS image saved again after restoring"
else
    echo "FAIL resaved image: expected '$expected', got '$actual'"
    exit 1
fi

# Check callback restoration on Linux x86-64 and AArch64.
if [[ $("$egcl" --no-init --eval '(and (member :linux *features*) (or (member :x86-64 *features*) (member :arm64 *features*)) t)' --eval '(uiop:quit)') == T ]]; then
    cat > "$work/callback.lisp" <<'LISP'
(defvar *callback* (egcl-ffi:make-callback #'1+ :int '(:int)))
(defvar *old-pointer* (egcl-ffi:callback-pointer *callback*))
(defun call-restored ()
  (assert (handler-case (progn (egcl-ffi:pointer-address *old-pointer*) nil)
            (egcl-ffi:ffi-error () t)))
  (assert (= 42 (egcl-ffi:foreign-call (egcl-ffi:callback-pointer *callback*)
                                       :int '(:int) '(41))))
  (format t "PASS restored callback~%"))
LISP
    (cd "$work" && "$egcl" --no-init --load callback.lisp \
        --eval '(egcl-ext:save-lisp-and-die "callback" :executable t :application t :toplevel (function call-restored))' \
        >callback.log 2>&1 && ./callback) || { cat "$work/callback.log"; exit 1; }
fi
