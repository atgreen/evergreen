#!/usr/bin/env bash
# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

set -euo pipefail
root=$(cd "$(dirname "$0")/../.." && pwd)
case ${1:-egcl} in
  reader) cd "$root"
          exec sbcl --noinform --no-sysinit --no-userinit --script tests/asdf/read-package.lisp ;;
  source)
        implementation="Evergreen Common Lisp"
        image=$(realpath "${EGCL_IMAGE:-$root/build/compiler.cold}")
        command=(env PATH=/nonexistent "$root/target/release/egcl" --cold-file "$image" load.lisp) ;;
  native|method|lookup|definition|reexport|frob|lists|characters|strings|timestamps|hooks|classes|conditions|version|os|environment|identity|directory|shortcut|paths|unix|filesystem|rmdir|stdio|command|processors|process|quit|syntax)
        image=${EGCL_IMAGE:-"$root/build/compiler.cold"}
        image=$(realpath "$image")
        bin="$root/target/release/egcl"
        if [[ $1 != native ]]; then
            work=$(mktemp -d)
            trap 'rm -rf -- "$work"' EXIT
        fi
        if [[ $1 == command ]]; then
            cd "$work"
            sed '/^;;;; Generic support for configuration files/,$d' "$root/lisp/asdf.lisp" >command.lisp
            cat >>command.lisp <<'LISP'
(in-package :cl-user)
(defun main ()
  (uiop/run-program:run-program "printf hello; printf warning >&2; exit 7"
    :output :string :error-output :string :ignore-error-status t))
LISP
            env -i PATH=/nonexistent "$bin" --cold-file "$image" command.lisp >result
            printf '%s\n' '"hello"' '"warning"' 7 | diff -u - result
            exit 0
        fi
        if [[ $1 == processors ]]; then
            cd "$work"
            sed '/^;;;; Run-program: synchronously/,$d' "$root/lisp/asdf.lisp" >processors.lisp
            cat >>processors.lisp <<'LISP'
(in-package :cl-user)
(defun main ()
  (values (uiop/run-program:slurp-input-stream
           :line (make-string-input-stream "zero
one
two") :at 1)
          (with-output-to-string (out)
            (uiop/run-program:vomit-output-stream "hello" out))
          (uiop/run-program:slurp-input-stream
           'string (make-string-input-stream "abc"))))
LISP
            env -i PATH=/nonexistent "$bin" --cold-file "$image" processors.lisp >result
            printf '%s\n' '"one"' '"hello"' '"abc"' | diff -u - result
            exit 0
        fi
        if [[ $1 == process ]]; then
            cd "$work"
            sed '/^  (defun process-info-pid /,$d' "$root/lisp/asdf.lisp" >process.lisp
            cat >>process.lisp <<'LISP'
)
(in-package :cl-user)
(defun main ()
  (let ((p (make-instance 'uiop/launch-program:process-info)))
    (setf (slot-value p 'uiop/launch-program::input-stream) 42)
    (values (typep p 'uiop/launch-program:process-info)
            (uiop/launch-program:process-info-input p)
            (uiop/launch-program:process-info-output p)
            (uiop/launch-program:process-info-error-output p))))
LISP
            env -i PATH=/nonexistent "$bin" --cold-file "$image" process.lisp >result
            printf 'T\n42\nNIL\nNIL\n' | diff -u - result
            exit 0
        fi
        if [[ $1 == quit ]]; then
            sed '/^  (defun die (code format /,$d' "$root/lisp/asdf.lisp" >"$work/quit.lisp"
            cd "$work"
            cat >>quit.lisp <<'LISP'
)
(in-package :cl-user)
(defun main ()
  (unwind-protect (uiop/image:quit 37) (write-string "cleanup")))
LISP
            status=0
            env -i PATH=/nonexistent "$bin" --cold-file "$image" quit.lisp >result || status=$?
            [[ $status == 37 ]]
            diff -u <(printf cleanup) result
            exit 0
        fi
        if [[ $1 == syntax ]]; then
            sed '/^  (defun slurp-stream-lines /,$d' "$root/lisp/asdf.lisp" >"$work/syntax.lisp"
            cd "$work"
            # Close the WITH-UPGRADABILITY surrounding the stream helpers.
            cat >>syntax.lisp <<'LISP'
)
(in-package :cl-user)
(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun safe-probe ()
    (list (uiop/stream:with-safe-io-syntax ()
            (list (readtable-case *readtable*) *read-eval* *print-readably*
                  *read-default-float-format* (package-name *package*)))
          (multiple-value-list (uiop/stream:safe-read-from-string "xx (car :ok) " :start 3))
          (multiple-value-list (uiop/stream:safe-read-from-string "xx :ok  " :start 3))
          (multiple-value-list (uiop/stream:safe-read-from-string "xx :ok  " :start 3 :preserve-whitespace t))
          (let ((s (make-array 1 :element-type 'character :adjustable t :fill-pointer 0))
                (out (make-string-output-stream)))
            (flet ((emit (stream) (write-string "λabc" stream)))
              (uiop/stream::call-with-output s #'emit)
              (uiop/stream::call-with-output out #'emit)
              (list (fill-pointer s) (copy-seq s) (get-output-stream-string out)
                    (uiop/stream::call-with-output nil #'emit))))
          (let* ((input (make-string-input-stream "io"))
                 (*terminal-io* (make-two-way-stream input (make-string-output-stream))))
            (list (uiop/stream::call-with-input t #'read-char)
                  (uiop/stream::call-with-input *query-io* #'read-char)
                  (uiop/stream::call-with-input "λ" #'read-char)))
          (namestring (uiop/stream:null-device-pathname))
          (uiop/stream:with-null-input (in) (read-char in nil :end))
          (uiop/stream:with-null-output (out)
            (write-string "discard" out)
            (uiop/stream:finish-outputs out)
            :done)
          (with-output-to-string (out)
            (uiop/stream:copy-stream-to-stream (make-string-input-stream "λabcd") out :buffer-size 2))
          (with-output-to-string (out)
            (uiop/stream:copy-stream-to-stream (make-string-input-stream "λ") out :linewise t :prefix ">"))
          (uiop/stream:slurp-stream-string (make-string-input-stream "slurp"))
          (handler-case (uiop/stream:safe-read-from-string "#.(+ 2 3)") (error () :disabled)))))
(defmacro compile-safe () (list 'quote (safe-probe)))
(defun main () (values (compile-safe) (safe-probe)))
LISP
            env -i PATH=/nonexistent "$bin" --cold-file "$image" syntax.lisp >result
            expected='((:UPCASE NIL NIL DOUBLE-FLOAT "COMMON-LISP") ((CAR :OK) 12) (:OK 7) (:OK 6) (4 "λabc" "λabc" "λabc") (#\i #\o #\λ) "/dev/null" :END :DONE "λabcd" ">λ" "slurp" :DISABLED)'
            printf '%s\n' "$expected" "$expected" | diff -u - result
            exit 0
        fi
        if [[ $1 == stdio ]]; then
            sed '/^;;; Encodings (mostly hooks only/,$d' "$root/lisp/asdf.lisp" >"$work/stdio.lisp"
            cd "$work"
            cat >>stdio.lisp <<'LISP'
(in-package :cl-user)
(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun standard-bindings ()
    (list (eq uiop/stream:*stdin* *standard-input*)
          (eq uiop/stream:*stdout* *standard-output*)
          (eq uiop/stream:*stderr* *error-output*)
          (not (eq *standard-output* *error-output*)))))
(defmacro compile-bindings () (list 'quote (standard-bindings)))
(defun main ()
  (let ((before (standard-bindings)))
    (let ((*standard-input* (make-string-input-stream "abc"))
          (*standard-output* (make-string-output-stream))
          (*error-output* (make-string-output-stream)))
      (uiop/stream:setup-stdin)
      (uiop/stream:setup-stdout)
      (uiop/stream:setup-stderr)
      (values (compile-bindings) before (standard-bindings)))))
LISP
            env -i PATH=/nonexistent "$bin" --cold-file "$image" stdio.lisp >result
            printf '(T T T T)\n%.0s' 1 2 3 | diff -u - result
            exit 0
        fi
        if [[ $1 == rmdir ]]; then
            sed '/^;;;; Utilities related to streams/,$d' "$root/lisp/asdf.lisp" >"$work/rmdir.lisp"
            cd "$work"
            mkdir compile-λ run-λ occupied target
            echo keep >occupied/file
            ln -s target link
            cat >>rmdir.lisp <<'LISP'
(in-package :cl-user)
(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun try-directory (name)
    (handler-case (uiop/filesystem:delete-empty-directory (pathname name))
      (file-error (c) (namestring (file-error-pathname c)))))
  (defun removal-probe (dir)
    (list (try-directory dir) (try-directory dir)
          (try-directory "occupied/") (try-directory "link/")
          (handler-case (egcl-ext:delete-directory 42)
            (type-error () :bad-type)))))
(defmacro compile-removal () (list 'quote (removal-probe "compile-λ/")))
(defun main () (values (compile-removal) (removal-probe "run-λ/")))
LISP
            env -i PATH=/nonexistent "$bin" --cold-file "$image" rmdir.lisp >result
            printf '(T "%s/" "occupied/" "link/" :BAD-TYPE)\n' compile-λ run-λ | diff -u - result
            [[ ! -e compile-λ && ! -e run-λ && -L link && -d target ]]
            grep -Fxq keep occupied/file
            exit 0
        fi
        if [[ $1 == filesystem ]]; then
            sed '/^;;; Pathname defaults/,$d' "$root/lisp/asdf.lisp" >"$work/filesystem.lisp"
            cd "$work"
            cat >>filesystem.lisp <<'LISP'
(in-package :cl-user)
(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun os-probe ()
    (let ((path (pathname "/foo/bar.lisp")))
      (list (uiop/os:os-cond ((uiop/os:os-windows-p) :windows)
                             ((uiop/os:os-unix-p) :unix))
            (eq path (uiop/pathname:directorize-pathname-host-device path))
            (namestring (uiop/pathname:wilden path))
            (namestring (uiop/pathname:parse-unix-namestring "/src/./lib/../name.lisp"))
            (namestring (uiop/pathname:parse-unix-namestring "dir/cache" :ensure-directory t))
            (namestring (uiop/pathname:parse-unix-namestring :FOO :type "lisp"))
            (uiop/filesystem:native-namestring (uiop/filesystem:parse-native-namestring "x/y.txt"))))))
(defmacro compile-os () (list 'quote (os-probe)))
(defun main () (values (compile-os) (os-probe)))
LISP
            env -i PATH=/nonexistent "$bin" --cold-file "$image" filesystem.lisp >result
            expected='(:UNIX T "/foo/**/*.*" "/src/name.lisp" "dir/cache/" "foo.lisp" "x/y.txt")'
            printf '%s\n' "$expected" "$expected" | diff -u - result
            exit 0
        fi
        if [[ $1 == unix ]]; then
            sed '/^;;; Absolute and relative pathnames/,$d' "$root/lisp/asdf.lisp" >"$work/unix.lisp"
            cd "$work"
            cat >>unix.lisp <<'LISP'
(in-package :cl-user)
(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun unix-probe ()
    (list (multiple-value-list
           (uiop/pathname:split-unix-namestring-directory-components "/α/./../dir//text.lisp"))
          (multiple-value-list
           (uiop/pathname:split-unix-namestring-directory-components "a/../b" :dot-dot :up :ensure-directory t))
          (multiple-value-list (uiop/pathname:split-name-type ".init"))
          (multiple-value-list (uiop/pathname:split-name-type "x.a.b"))
          (uiop/pathname:unix-namestring (pathname "/src/../foo.lisp"))
          (string-downcase :ASDF)
          (string-downcase "ÆBΣZ" :start 1 :end 3))))
(defmacro expand-unix () (list 'quote (unix-probe)))
(defun main () (values (expand-unix) (unix-probe)))
LISP
            env -i PATH=/nonexistent "$bin" --cold-file "$image" unix.lisp >result
            expected='((:ABSOLUTE ("α" :BACK "dir") "text.lisp" NIL) (:RELATIVE ("a" :UP "b") NIL NIL) (".init" NIL) ("x.a" "b") "/src/../foo.lisp" "asdf" "ÆbσZ")'
            printf '%s\n' "$expected" "$expected" | diff -u - result
            exit 0
        fi
        if [[ $1 == paths ]]; then
            sed '/^;;; Some pathname predicates/,$d' "$root/lisp/asdf.lisp" >"$work/paths.lisp"
            cd "$work"
            cat >>paths.lisp <<'LISP'
(in-package :cl-user)
(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun merge-probe ()
    (let ((base (pathname "/src/λ/code.lisp")))
      (list (namestring *default-pathname-defaults*)
            (namestring (user-homedir-pathname))
            (namestring (uiop/pathname:merge-pathnames* "d/foo" base))
            (namestring (uiop/pathname:merge-pathnames* "/other/bar.c" base))
            (namestring (uiop/pathname:merge-pathnames* nil base))
            (uiop/pathname:with-pathname-defaults (base)
              (namestring (uiop/pathname:merge-pathnames* ".init")))
            (uiop/pathname:with-pathname-defaults ()
              (namestring (uiop/pathname:merge-pathnames* "file")))
            (namestring *default-pathname-defaults*)))))
(defmacro host-merge () (list 'quote (merge-probe)))
(defun main () (values (host-merge) (merge-probe)))
LISP
            env -i PATH=/nonexistent HOME=/tmp/λ "$bin" --cold-file "$image" paths.lisp >result
            here=$(pwd -P)/
            expected="(\"$here\" \"/tmp/λ/\" \"/src/λ/d/foo.lisp\" \"/other/bar.c\" \"/src/λ/code.lisp\" \"/src/λ/.init.lisp\" \"file\" \"$here\")"
            printf '%s\n' "$expected" "$expected" | diff -u - result
            exit 0
        fi
        if [[ $1 == shortcut ]]; then
            sed '/^;;;; Portability layer around Common Lisp pathnames/,$d' "$root/lisp/asdf.lisp" >"$work/shortcut.lisp"
            cd "$work"
            python3 - <<'PY'
from pathlib import Path
from struct import pack
guid = bytes([1, 20, 2, 0, 0, 0, 0, 0, 192, 0, 0, 0, 0, 0, 0, 70])
name = b"library.lisp"
data = pack("<I", 76) + guid + pack("<I", 8) + bytes(52) + pack("<H", len(name)) + name
Path("file.lnk").write_bytes(data)
Path("short.lnk").write_bytes(data[:22])
Path("bad.lnk").write_bytes(data[:4] + bytes(16) + data[20:])
Path("octets").write_bytes(b"abc\0\xff")
PY
            cat >expected <<'RESULT'
NIL
(0 3 (9 97 98 9) T 5 :EOF T 97)
T
T
(97 98)
RESULT
            env -i PATH=/nonexistent "$bin" --cold-file "$image" "$root/tests/asdf/octets.lisp" >result
            diff -u expected result
            cat >>shortcut.lisp <<'LISP'
(in-package :cl-user)
(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun shortcut-probe ()
    (list (uiop/os::parse-windows-shortcut "file.lnk")
          (uiop/os::parse-windows-shortcut "short.lnk")
          (uiop/os::parse-windows-shortcut "bad.lnk")
          (with-open-file (s "octets" :element-type '(unsigned-byte 8))
            (list (uiop/os::read-null-terminated-string s)
                  (file-position s) (read-byte s) (read-byte s nil :end))))))
(defmacro host-shortcut () (list 'quote (shortcut-probe)))
(defun main () (values (host-shortcut) (shortcut-probe)))
LISP
            env -i PATH=/nonexistent "$bin" --cold-file "$image" shortcut.lisp >result
            expected='("library.lisp" NIL NIL ("abc" 4 255 :END))'
            printf '%s\n' "$expected" "$expected" | diff -u - result
            exit 0
        fi
        if [[ $1 == directory ]]; then
            sed '/^;;;; Windows shortcut support/,$d' "$root/lisp/asdf.lisp" >"$work/directory.lisp"
            cat >>"$work/directory.lisp" <<'LISP'
(in-package :cl-user)
(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun directory-probe ()
    (let ((here (uiop/os:getcwd)))
      (unwind-protect
           (list (pathnamep here) (namestring here)
                 (uiop/os:chdir "dir=λ")
                 (directory-namestring (uiop/os:getcwd))
                 (handler-case (uiop/os:chdir "missing")
                   (file-error (c) (namestring (file-error-pathname c))))
                 (egcl-ext:getcwd)
                 (uiop/os:chdir "/") (egcl-ext:getcwd)
                 (multiple-value-bind (p i)
                     (parse-namestring "@λ/test.x!" nil nil :start 1 :end 9)
                   (list (namestring p) (file-namestring p) i
                         (eq p (parse-namestring p)))))
        (uiop/os:chdir here)))))
(defmacro host-directory () (list 'quote (directory-probe)))
(defun main () (values (host-directory) (directory-probe) (egcl-ext:getcwd)))
LISP
            mkdir "$work/dir=λ"
            cd "$work"
            env -i PATH=/nonexistent "$bin" --cold-file "$image" directory.lisp >result
            here=$(pwd -P)/
            expected="(T \"$here\" T \"${here}dir=λ/\" \"missing\" \"${here}dir=λ/\" T \"/\" (\"λ/test.x\" \"test.x\" 9 T))"
            printf '%s\n' "$expected" "$expected" "\"$here\"" | diff -u - result
            exit 0
        fi
        if [[ $1 == identity ]]; then
            sed '/^;;;; Other system information/,$d' "$root/lisp/asdf.lisp" >"$work/identity.lisp"
            cat >>"$work/identity.lisp" <<'LISP'
(in-package :cl-user)
(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun identity-probe ()
    (list (uiop/os:implementation-type) (uiop/os:operating-system)
          (uiop/os:architecture) (uiop/os:lisp-version-string))))
(defmacro host-identity () (list 'quote (identity-probe)))
(defun main () (values (host-identity) (identity-probe)))
LISP
            env -i PATH=/nonexistent "$bin" --cold-file "$image" "$work/identity.lisp" >"$work/result"
            first=$(head -1 "$work/result")
            grep -Exq '\(:EGCL :LINUX :X64 "[0-9]+\.[0-9]+\.[0-9]+-b[0-9a-f]{32}"\)' <<<"$first"
            printf '%s\n' "$first" "$first" | diff -u - "$work/result"
            exit 0
        fi
        if [[ $1 == environment ]]; then
            sed '/^;;;; implementation-identifier/,$d' "$root/lisp/asdf.lisp" >"$work/environment.lisp"
            cat >>"$work/environment.lisp" <<'LISP'
(in-package :cl-user)
(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun environment-probe ()
    (let ((key "EGCL_TEST"))
      (list (uiop/os:getenv "PATH") (uiop/os:getenv key)
            (setf (uiop/os:getenv key) "") (uiop/os:getenvp key)
            (setf (uiop/os:getenv key) "λ") (uiop/os:getenvp key)
            (egcl-ext:setenv key "skip" nil) (uiop/os:getenv key)
            (setf (uiop/os:getenv key) nil) (uiop/os:getenv key)))))
(defmacro host-env () (list 'quote (environment-probe)))
(defun main () (values (host-env) (environment-probe)))
LISP
            env -i PATH=/nonexistent "$bin" --cold-file "$image" "$work/environment.lisp" >"$work/result"
            expected='("/nonexistent" NIL "" NIL "λ" "λ" "skip" "λ" NIL NIL)'
            printf '%s\n' "$expected" "$expected" | diff -u - "$work/result"
            exit 0
        fi
        if [[ $1 == os ]]; then
            sed '/^;;;; Environment variables:/,$d' "$root/lisp/asdf.lisp" >"$work/os.lisp"
            cat >>"$work/os.lisp" <<'LISP'
(in-package :cl-user)
(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun os-probe ()
    (list (uiop/os:detect-os)
          (uiop/os:featurep '(:and :egcl :linux :unix :os-unix (:not :os-windows)))
          (uiop/os:os-unix-p) (uiop/os:os-windows-p)
          (uiop/os:os-cond ((uiop/os:os-windows-p) :windows)
                           ((uiop/os:os-unix-p) :unix)
                           (t :unknown)))))
(defmacro host-os () (list 'quote (os-probe)))
(defun main () (values (host-os) (os-probe)))
LISP
            env -i PATH=/nonexistent "$bin" --cold-file "$image" "$work/os.lisp" >"$work/result"
            printf '(:OS-UNIX T T NIL :UNIX)\n(:OS-UNIX T T NIL :UNIX)\n' | diff -u - "$work/result"
            exit 0
        fi
        if [[ $1 == version ]]; then
            sed '/^  (defun version= /,/^$/!b; /^$/q' "$root/lisp/asdf.lisp" >"$work/version.lisp"
            cat >>"$work/version.lisp" <<'LISP'
(in-package :cl-user)
(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun version-probe ()
    (list (uiop/version:parse-version uiop/version:*uiop-version*)
          (uiop/version:parse-version "1..0")
          (uiop/version:next-version "2.9")
          (uiop/version:version< "1.9" "1.10")
          (uiop/version:version<= "2" "1"))))
(defmacro host-version () (list 'quote (version-probe)))
(defun main () (values (host-version) (version-probe) (uiop/version:version= "1.0" "1.0")))
LISP
            env -i PATH=/nonexistent "$bin" --cold-file "$image" "$work/version.lisp" >"$work/result"
            expected='((3 3 7) NIL "2.10" T NIL)'
            printf '%s\n' "$expected" "$expected" T | diff -u - "$work/result"
            exit 0
        fi
        if [[ $1 == conditions ]]; then
            sed '/^(in-package :uiop\/version)/q' "$root/lisp/asdf.lisp" >"$work/conditions.lisp"
            cat >>"$work/conditions.lisp" <<'LISP'
(in-package :cl-user)
(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun match-probe ()
    (let ((c (make-condition 'uiop/utility::simple-style-warning :format-control "sample")))
      (list (uiop/utility:match-condition-p 'warning c)
            (uiop/utility:match-condition-p 'uiop/utility::simple-style-warning c)
            (uiop/utility:match-condition-p 'type-error c)
            (uiop/utility:match-condition-p "sample" c)
            (uiop/utility:match-condition-p "other" c)
            (uiop/utility:match-condition-p (vector "WARNING" "CL") c)
            (uiop/utility:call-with-muffled-conditions
             (lambda () (warn c) :done) '(style-warning))))))
(defmacro host-match () (list 'quote (match-probe)))
(defun main () (values (host-match) (match-probe)))
LISP
            env -i PATH=/nonexistent "$bin" --cold-file "$image" "$work/conditions.lisp" >"$work/result"
            printf '(T T NIL T NIL T :DONE)\n(T T NIL T NIL T :DONE)\n' | diff -u - "$work/result"
            exit 0
        fi
        if [[ $1 == classes ]]; then
            sed '/^;;; Hash-tables/,$d' "$root/lisp/asdf.lisp" >"$work/classes.lisp"
            cat >>"$work/classes.lisp" <<'LISP'
(in-package :cl-user)
(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun class-probe ()
    (let ((c (uiop/utility:coerce-class :integer :super 'number)))
      (list (class-name c)
            (eq c (uiop/utility:coerce-class c))
            (eq c (find-class 'integer))
            (typep c 'built-in-class)
            (typep (find-class 'standard-class) 'standard-class)
            (subtypep (find-class 'number) c)
            (uiop/utility:coerce-class :missing :error nil)))))
(defmacro host-classes () (list 'quote (class-probe)))
(defun main () (values (host-classes) (class-probe)))
LISP
            env -i PATH=/nonexistent "$bin" --cold-file "$image" "$work/classes.lisp" >"$work/result"
            printf '(INTEGER T T T T NIL NIL)\n(INTEGER T T T T NIL NIL)\n' | diff -u - "$work/result"
            exit 0
        fi
        if [[ $1 == hooks ]]; then
            sed '/^;;; CLOS/,$d' "$root/lisp/asdf.lisp" >"$work/hooks.lisp"
            cat >>"$work/hooks.lisp" <<'LISP'
(in-package :cl-user)
(eval-when (:compile-toplevel :load-toplevel :execute)
  (defvar *hooks* nil)
  (defvar *runs* 0)
  (defun named-hook (x) (+ x 1))
  (defun hook-probe ()
    (let ((*hooks* nil) (*runs* 0))
      (let ((fn (lambda () (incf *runs*))))
        (uiop/utility:register-hook-function '*hooks* fn t)
        (uiop/utility:register-hook-function '*hooks* fn)
        (uiop/utility:call-functions *hooks*)
        (list *runs* (length *hooks*)
              (uiop/utility:call-function :constant)
              (uiop/utility:call-function 'named-hook 16)
              (uiop/utility:access-at '((:a 42)) '(0 :a))
              (uiop/utility:call-function (list #'+ 10) 3))))))
(defmacro host-hooks () (list 'quote (hook-probe)))
(defun main () (values (host-hooks) (hook-probe)))
LISP
            env -i PATH=/nonexistent "$bin" --cold-file "$image" "$work/hooks.lisp" >"$work/result"
            printf '(2 1 :CONSTANT 17 42 13)\n(2 1 :CONSTANT 17 42 13)\n' | diff -u - "$work/result"
            exit 0
        fi
        if [[ $1 == timestamps ]]; then
            sed '/^;;; Function designators/,$d' "$root/lisp/asdf.lisp" >"$work/timestamps.lisp"
            cat >>"$work/timestamps.lisp" <<'LISP'
(in-package :cl-user)
(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun order-probe ()
    (list (uiop/utility:timestamp< t 0)
          (uiop/utility:timestamp< 0 nil)
          (uiop/utility:timestamp< nil t)
          (uiop/utility:timestamp< 1 2)
          (uiop/utility:earliest-timestamp 8 1 6)
          (uiop/utility:latest-timestamp 8 1 6))))
(defmacro host-order () (list 'quote (order-probe)))
(defun main () (values (host-order) (order-probe)))
LISP
            env -i PATH=/nonexistent "$bin" --cold-file "$image" "$work/timestamps.lisp" >"$work/result"
            printf '(T T NIL T 1 8)\n(T T NIL T 1 8)\n' | diff -u - "$work/result"
            exit 0
        fi
        if [[ $1 == strings ]]; then
            sed '/^  (defun string-prefix-p /,$d' "$root/lisp/asdf.lisp" >"$work/strings.lisp"
            cat >>"$work/strings.lisp" <<'LISP'
)
(in-package :cl-user)
(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun string-probe ()
    (list (uiop/utility:strcat "a" nil #\b "é")
          (uiop/utility:strcat "α" #\λ "字")
          (uiop/utility:split-string "a.b.c.d.e" :max 3 :separator "."))))
(defmacro host-strings () (list 'quote (string-probe)))
(defun main () (values (host-strings) (string-probe)))
LISP
            env -i PATH=/nonexistent "$bin" --cold-file "$image" "$work/strings.lisp" >"$work/result"
            expected='("abé" "αλ字" ("a.b.c" "d" "e"))'
            printf '%s\n%s\n' "$expected" "$expected" | diff -u - "$work/result"
            exit 0
        fi
        if [[ $1 == characters ]]; then
            sed '/^;;; Strings/,$d' "$root/lisp/asdf.lisp" >"$work/characters.lisp"
            cat "$root/tests/asdf/characters.lisp" >>"$work/characters.lisp"
            env -i PATH=/nonexistent "$bin" --cold-file "$image" "$work/characters.lisp" >"$work/result"
            prefix='(0 0 1 0 1 1 T T NIL T NIL (T T) (NIL T) 2 BASE-CHAR 1 T :READ-FEATURE :READER'
            printf '%s :COMPILE :PRESENT)\n%s :LOAD :PRESENT)\n((:KEY :PLACE :ITEM) T T)\n(1 3)\n' \
                "$prefix" "$prefix" | diff -u - "$work/result"
            exit 0
        fi
        if [[ $1 == lists ]]; then
            sed '/^;;; Sequences/,$d' "$root/lisp/asdf.lisp" >"$work/lists.lisp"
            sed 's/^(defun main ()/(defun lists ()/' "$root/tests/asdf/list-utils.lisp" >>"$work/lists.lisp"
            cat >>"$work/lists.lisp" <<'LISP'
(in-package :cl-user)
(defun flow ()
  (values (uiop/utility:nest (let ((x 41))) (1+ x))
          (uiop/utility:if-let (v 43) v 0)
          (uiop/utility:while-collecting (collect-it)
            (collect-it 1) (collect-it 2))))
(defun main () (multiple-value-call #'values (lists) (flow)))
LISP
            env -i PATH=/nonexistent "$bin" --cold-file "$image" "$work/lists.lisp" >"$work/result"
            expected='(T T NIL NIL NIL :NEGATIVE (:ITEM) (:B 2) (:B 2))'
            printf '%s\n%s\n42\n43\n(1 2)\n' "$expected" "$expected" | diff -u - "$work/result"
            exit 0
        fi
        if [[ $1 == frob ]]; then
            sed '/^;;;; General Purpose Utilities for ASDF/,$d' "$root/lisp/asdf.lisp" >"$work/frob.lisp"
            cat "$root/tests/asdf/frob.lisp" >>"$work/frob.lisp"
            env -i PATH=/nonexistent "$bin" --cold-file "$image" "$work/frob.lisp" >"$work/result"
            expected='("a*a*" "" T "!abc!abc")'
            printf '%s\n%s\n' "$expected" "$expected" | diff -u - "$work/result"
            exit 0
        fi
        if [[ $1 == reexport ]]; then
            sed '/^;;;; compatfmt:/,$d' "$root/lisp/asdf.lisp" >"$work/reexport.lisp"
            cat "$root/tests/asdf/reexport.lisp" >>"$work/reexport.lisp"
            env -i PATH=/nonexistent "$bin" --cold-file "$image" "$work/reexport.lisp" >"$work/result"
            printf 'T\nT\nT\n:EXTERNAL\n:EXTERNAL\n' | diff -u - "$work/result"
            exit 0
        fi
        if [[ $1 == definition ]]; then
            sed '/^;;; ensure-package, define-package/,$d' "$root/lisp/asdf.lisp" >"$work/definition.lisp"
            cat "$root/tests/asdf/definition.lisp" >>"$work/definition.lisp"
            env -i PATH=/nonexistent "$bin" --cold-file "$image" "$work/definition.lisp" >"$work/result"
            # Expansion and execution must see the same package contents.
            expected='(DEFPACKAGE "PD" (:NICKNAMES "PROBE") (:USE "PD-SOURCE") (:SHADOW "PRIVATE")'
            expected+=' (:SHADOWING-IMPORT-FROM "PD-ORIGIN" "SHARED") (:IMPORT-FROM "PD-ORIGIN" "BLUE" "RED")'
            expected+=' (:EXPORT "A" "PRIVATE" "Z") (:INTERN "INTERNAL"))'
            printf '%s\n%s\nNIL\n' "$expected" "$expected" | diff -u - "$work/result"
            exit 0
        fi
        if [[ $1 == lookup ]]; then
            # Keep complete top-level forms through NOTE-PACKAGE-FISHINESS.
            sed '/^  (defmacro note-package-fishiness /{n;q;}' "$root/lisp/asdf.lisp" >"$work/lookup.lisp"
            echo '(in-package :cl-user)' >>"$work/lookup.lisp"
            cat "$root/tests/asdf/lookup.lisp" >>"$work/lookup.lisp"
            env -i PATH=/nonexistent "$bin" --cold-file "$image" "$work/lookup.lisp" >"$work/result"
            diff -u - "$work/result" <<'EXPECTED'
"UIOP/PACKAGE"
NIL
:MISSING
(CAR :INHERITED)
(NIL :EXTERNAL)
(NIL NIL)
(FRESH NIL)
(FRESH :INTERNAL)
42
EXPECTED
            exit 0
        fi
        if [[ $1 == method ]]; then
            # Stop at the next DEFUN and close the surrounding EVAL-WHEN.
            sed '/^  (defun find-package\* /,$d' "$root/lisp/asdf.lisp" >"$work/method.lisp"
            cat >>"$work/method.lisp" <<'LISP'
)
(defun main ()
  (package-designator (make-condition 'no-such-package-error :datum :absent)))
LISP
            sbcl --noinform --no-sysinit --no-userinit --non-interactive \
                --load "$work/method.lisp" --eval '(format t "~S~%" (uiop/package::main))' >"$work/expected"
            env -i PATH=/nonexistent "$bin" --cold-file "$image" "$work/method.lisp" >"$work/result"
            diff -u "$work/expected" "$work/result"
            grep -Fx ':ABSENT' "$work/result"
            exit 0
        fi
        implementation="Evergreen Common Lisp"
        command=(env PATH=/nonexistent "$bin" --cold-file "$image" native.lisp) ;;
  egcl) implementation="Evergreen Common Lisp"
        cargo build --offline --locked --release --manifest-path "$root/Cargo.toml" --bin egcl-bootstrap
        command=("$root/target/release/egcl-bootstrap" --tier "${TIER:-T1}" --provider "$root/lisp/asdf.lisp" --script check.lisp) ;;
  sbcl) implementation=SBCL
        command=(sbcl --noinform --no-sysinit --no-userinit --non-interactive
                 --eval '(assert (not (find-package :asdf)))'
                 --load "$root/lisp/asdf.lisp" --load check.lisp --eval '(main)') ;;
  *) echo "Usage: $0 [source|native|method|lookup|definition|reexport|frob|lists|characters|strings|timestamps|hooks|classes|conditions|version|os|environment|identity|directory|shortcut|paths|unix|filesystem|rmdir|stdio|command|processors|process|quit|syntax|egcl|sbcl|reader]" >&2; exit 2 ;;
esac
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
cp "$root"/tests/asdf/{egcl-asdf-probe.asd,package.lisp,consumer.lisp,check.lisp} "$work/"
cd "$work"
if [[ ${1:-egcl} == source ]]; then
  cp "$root/lisp/asdf.lisp" .
  cat >load.lisp <<'LISP'
(defpackage :source-driver (:use :cl))
(in-package :source-driver)
(defun main ()
  (assert (null (find-package :asdf)))
  (assert (load "asdf.lisp"))
  (assert (load "check.lisp"))
  (funcall (find-symbol "MAIN" :cl-user)))
LISP
elif [[ ${1:-egcl} == native ]]; then
  # File mode expects MAIN in the last package. Keep the vendor file
  # intact, followed by the same driver used by the other two modes.
  cat "$root/lisp/asdf.lisp" check.lisp >native.lisp
fi
export HOME="$work" XDG_CACHE_HOME="$work/cache" XDG_CONFIG_HOME="$work/config"
export CL_SOURCE_REGISTRY="(:source-registry :ignore-inherited-configuration)"
unset ASDF_OUTPUT_TRANSLATIONS
printf 'package\nconsumer\n' >expected.log
for phase in cold warm; do
  echo "$implementation $phase"
  "${command[@]}" | tee "$phase.log"
  grep -Fxq "EGCL-ASDF-LOADED $implementation 3.3.7" "$phase.log"
  grep -Fxq "EGCL-ASDF-REGISTERED $implementation 3.3.7" "$phase.log"
  grep -Fxq "EGCL-ASDF-PASS $implementation 3.3.7" "$phase.log"
  # A fresh process must reuse both compiled files on the second run.
  diff -u expected.log compiled.log
done
