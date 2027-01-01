#!/usr/bin/env bash
# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

set -euo pipefail
cd "$(dirname "$0")/../.."
out=$(mktemp -d)
trap 'rm -rf -- "$out"' EXIT
compiler/bootstrap/build-cold.sh --bundle "$out/image"
bin=$PWD/target/release/egcl
# Bound the heap in relocation probes. At 4 GiB, 4,300,000 conses
# exhaust the 64 MiB semispace even on large hosts.
# A newly allocated literal must be rewritten in the installed body.
sbcl --noinform --no-sysinit --no-userinit --script abi/generate.lisp "$out"
# The fixture installs and executes the code it emits. Select the host
# backend just as build-cold.sh does for the bundled compiler.
templates=(compiler/{core,template}.lisp)
case $(uname -m) in
    aarch64|arm64) templates+=(compiler/template-risc.lisp compiler/template-arm64.lisp) ;;
    s390x) templates+=(compiler/template-risc.lisp compiler/template-s390x.lisp) ;;
    ppc64le) templates+=(compiler/template-risc.lisp compiler/template-ppc64le.lisp) ;;
esac
cat "$out/abi.lisp" "${templates[@]}" tests/selfhost/helper-roots.lisp >"$out/roots.lisp"
"$bin" --build-cold "$out/roots.lisp" "$out/roots"
# Do not rely on provider files, repo paths, host init files or a Lisp
# executable on PATH. The expression is supplied after the build.
tests/selfhost/readtable.sh "$out/image"
source_dir=$PWD/tests/selfhost
(cd "$out" && "$bin" --no-init --load "$source_dir/compile-load.lisp" </dev/null) |
    grep -Fx COMPILE-LOAD-OK
if [[ $(uname -sm) == "Linux aarch64" ]]; then
    (ulimit -S -s 8192
     "$bin" --no-init --load tests/selfhost/deep-reader.lisp </dev/null | grep -Fx DEEP-READER-OK)
fi
"$bin" --no-init --load tests/selfhost/base-strings.lisp </dev/null | grep -Fx BASE-STRINGS-OK
"$bin" --no-init --load tests/selfhost/base-literals.lisp </dev/null | grep -Fx BASE-LITERALS-OK
printf '%s\n' 42 T >"$out/condition-helpers.expected"
env -i PATH=/nonexistent "$bin" --cold-file "$out/image" tests/selfhost/condition-helpers.lisp |
    diff -u "$out/condition-helpers.expected" -
python3 tests/selfhost/exit.py "$out/image"
python3 tests/selfhost/argv.py "$out/image"
python3 tests/selfhost/source-paths.py "$out/image"
python3 tests/selfhost/directories.py "$out/image"
python3 tests/selfhost/file-output.py "$out/image"
python3 tests/selfhost/load.py "$out/image"
python3 tests/selfhost/publication.py "$out/image"
python3 tests/selfhost/fasl.py "$out/image"
python3 tests/selfhost/application.py "$out/image"
python3 tests/selfhost/format-errors.py "$out/image"
printf '%s\n' '(42 43 44 T)' '(42 43 44 T)' 45 T :INVALID :FRESH >"$out/functions.expected"
"$bin" --script tests/selfhost/fdefinition.lisp | diff -u "$out/functions.expected" -
env -i PATH=/nonexistent "$bin" --cold-file "$out/image" tests/selfhost/fdefinition.lisp |
    diff -u "$out/functions.expected" -
printf '%s\n' '((T NIL T) 2 NIL)' '((T NIL T) 2 NIL)' >"$out/unit.expected"
"$bin" --script tests/selfhost/unit.lisp | diff -u "$out/unit.expected" -
env -i PATH=/nonexistent "$bin" --cold-file "$out/image" tests/selfhost/unit.lisp |
    diff -u "$out/unit.expected" -
printf '%s\n' '(T T 41 3 (10) NIL T NIL)' '(T T 41 3 (10) NIL T NIL)' 42 '(:LEFT :RIGHT :ROOT)' T NIL >"$out/instances.expected"
"$bin" --script tests/selfhost/instances.lisp | diff -u "$out/instances.expected" -
env -i PATH=/nonexistent "$bin" --cold-file "$out/image" tests/selfhost/instances.lisp |
    diff -u "$out/instances.expected" -
# A fresh FASL load keeps compile-only methods out of the runtime.
for probe in early-generic shared-reader modules package-order; do
    sbcl --noinform --no-sysinit --no-userinit --non-interactive \
        --eval "(compile-file \"tests/selfhost/$probe.lisp\" :output-file \"$out/$probe.fasl\")" >/dev/null
    sbcl --noinform --no-sysinit --no-userinit --non-interactive --load "$out/$probe.fasl" \
        --eval '(dolist (x (multiple-value-list (main))) (write x :pretty nil) (terpri))' >"$out/$probe.expected"
    env -i PATH=/nonexistent "$bin" --cold-file "$out/image" "tests/selfhost/$probe.lisp" |
        diff -u "$out/$probe.expected" -
done
# CLHS 7.1.4 applies initforms to unbound shared slots too. After
# SLOT-MAKUNBOUND, MAKE-INSTANCE must run STATE's initform a second
# time. SBCL's optimized constructor leaves that slot unbound.
printf '%s\n' 1 1 4 10 20 5 NIL 7 NIL T 2 10 >"$out/shared-slots.expected"
"$bin" --script tests/selfhost/shared-slots.lisp | diff -u "$out/shared-slots.expected" -
env -i PATH=/nonexistent "$bin" --cold-file "$out/image" tests/selfhost/shared-slots.lisp |
    diff -u "$out/shared-slots.expected" -
# SBCL 2.2.9 accepts :AMOUNT from a non-applicable method and uses
# a later :ALLOW-OTHER-KEYS instead of the leftmost one. Check all
# results directly in both modes (CLHS 7.6.5 and 3.4.1.4).
cat >"$out/generic-keys.expected" <<'RESULT'
(T (:FAST (:VERBOSE T :MODE :FAST :MODE :SLOW)))
(NIL (:CHANGED (:MODE :CHANGED)))
:INVALID
(NIL (NIL (:ANYTHING T)))
(NIL (NIL (:EXTRA 2 :ALLOW-OTHER-KEYS T)))
:INVALID
(7 NIL)
(NIL T)
(1 2 3)
:OK
:INVALID
:DEFAULT
:OK
:INVALID
(:STREAM 42)
(:PATH :NAME 43)
RESULT
"$bin" --script tests/selfhost/generic-keys.lisp | diff -u "$out/generic-keys.expected" -
env -i PATH=/nonexistent "$bin" --cold-file "$out/image" tests/selfhost/generic-keys.lisp |
    diff -u "$out/generic-keys.expected" -
for probe in initialize format-case fresh-line substitute-if trim clear-cache unbind-helper unbind-runtime redefine putf instance-bindings change-class class-types compile-path stable-sort wild-paths funcall-entry expt-radix bit-flags numeric-helpers list-helpers predicate-functions format-lists; do
    source="tests/selfhost/$probe.lisp"
    sbcl --noinform --no-sysinit --no-userinit --non-interactive --load "$source" \
        --eval '(dolist (x (multiple-value-list (main))) (write x :pretty nil) (terpri))' >"$out/$probe.expected"
    "$bin" --script "$source" | diff -u "$out/$probe.expected" -
    env -i PATH=/nonexistent "$bin" --cold-file "$out/image" "$source" |
        diff -u "$out/$probe.expected" -
done
printf '%s\n' '(42 43 2 1 1 1)' '(NIL NIL 2 0 1 1)' >"$out/scans.expected"
"$bin" --script tests/selfhost/scan-helpers.lisp | diff -u "$out/scans.expected" -
env -i PATH=/nonexistent "$bin" --cold-file "$out/image" tests/selfhost/scan-helpers.lisp |
    diff -u "$out/scans.expected" -
cat >"$out/process.expected" <<'RESULT'
(4 "compile" "warning")
(7 "hé" "err")
(0 "[a b][$HOME][]" "")
:MISSING
:INVALID
:EMPTY
RESULT
"$bin" --script tests/selfhost/process.lisp | diff -u "$out/process.expected" -
env -i PATH=/nonexistent "$bin" --cold-file "$out/image" tests/selfhost/process.lisp |
    diff -u "$out/process.expected" -
cp -f tests/selfhost/stdio.lisp "$out/stdio.lisp"
cp -f tests/selfhost/eval.lisp "$out/eval.lisp"
"$bin" --tier T1 --script "$out/eval.lisp" >"$out/eval.host"
diff -u <(echo '(42 43 40)') "$out/eval.host"
cp -f tests/selfhost/classes.lisp "$out/classes.lisp"
cp -f tests/selfhost/wildcards.lisp "$out/wildcards.lisp"
cp -f tests/selfhost/pathnames.lisp "$out/pathnames.lisp"
cp -f tests/selfhost/cold-unit.lisp "$out/unit.lisp"
cp -f tests/selfhost/cold-load.lisp "$out/load.lisp"
sbcl --noinform --no-sysinit --no-userinit --non-interactive \
    --eval "(load (compile-file \"$out/load.lisp\" :verbose nil :print nil))" \
    --eval '(format t "~{~S~%~}" (multiple-value-list (main 31)))' >"$out/load.expected"
cat "$out/abi.lisp" >"$out/constants.lisp"
echo '(defun main () (values +object-magic+ +primitive-version+))' >>"$out/constants.lisp"
sbcl --noinform --no-sysinit --no-userinit --non-interactive --load "$out/constants.lisp" \
    --eval '(format t "~{~D~%~}" (multiple-value-list (egcl.abi::main)))' >"$out/constants.expected"
cat "$out/abi.lisp" compiler/core.lisp >"$out/core.lisp"
cat >>"$out/core.lisp" <<'LISP'
(defun main ()
  (let ((contract (core-contract :cons)))
    (multiple-value-bind (reads dst) (decode-operands contract '(2 0 1) 3)
      (values (core-contract-result contract) (core-contract-effect contract)
              (first reads) (second reads) dst))))
LISP
sbcl --noinform --no-sysinit --no-userinit --non-interactive --load "$out/core.lisp" \
    --eval '(format t "~{~S~%~}" (multiple-value-list (egcl.abi::main)))' >"$out/core.expected"
cat "$out/abi.lisp" compiler/{core,template}.lisp tests/selfhost/native.lisp >"$out/emitter.lisp"
sbcl --noinform --no-sysinit --no-userinit --non-interactive --load "$out/emitter.lisp" \
    --eval '(let ((*print-pretty* nil)) (prin1 (egcl.abi::main)) (terpri))' >"$out/emitter.expected"
cat >"$out/package.lisp" <<'LISP'
(defpackage #:cold-test (:use #:cl) (:nicknames #:ct))
(in-package #:ct)
(defparameter *first* (symbol-name (gensym)))
(defun main ()
  (values (eq *package* (find-package "CT")) (package-name *package*)
          *first* (symbol-name (gensym))))
LISP
cp -f tests/selfhost/cold-links.lisp "$out/links.lisp"
cd "$out"
file() {
    env -i PATH=/nonexistent EGCL_HEAP_MAX=4G "$bin" --cold-file image "$@"
}
cat >dynamic.lisp <<'LISP'
(eval-when (:compile-toplevel)
  (defvar *counter* 40)
  (defun advance () (incf *counter*)))
(defmacro sample ()
  (let ((*counter* 100))
    (dotimes (i 4300000) (locally (declare (special *sink*)) (setq *sink* (cons i nil))))
    (unless (= (advance) 101) (error "Lost inner binding")))
  (advance))
(defun main () (values (sample) (sample)))
LISP
check_stdio() {
    printf 'αβ\nend' | "$@" >actual 2>errors
    diff -u <(echo 'out("aabc42" "aabc42" #\α "αβ" ("end" T) :EOF)') actual
    diff -u <(printf err) errors
}
check_stdio file stdio.lisp
check_stdio "$bin" --tier T1 --script stdio.lisp
file eval.lisp >actual
diff -u eval.host actual
file dynamic.lisp >actual
diff -u <(printf '41\n42\n') actual
cat >nested.lisp <<'LISP'
(eval-when (:compile-toplevel) (defvar *offset* 40))
;; Keep each cons live, or the optimizer removes the allocation.
(defvar *sink*)
(defmacro make-answer ()
  (let ((n 0) (*offset* 39))
    (labels ((step-it () (incf n) (+ n *offset*))
             (again () (step-it)))
      (again)
      (dotimes (i 4300000) (setq *sink* (cons i nil)))
      (again)
      (funcall (lambda () (again))))))
(defun main () (make-answer))
LISP
env -i PATH=/nonexistent EGCL_HEAP_MAX=4G "$bin" --trace --cold-file image nested.lisp >actual 2>nested.trace
diff -u <(echo 42) actual
grep -Eq 'helper-collections=[1-9]' nested.trace || { cat nested.trace >&2; exit 1; }
cat >conditions.lisp <<'LISP'
(defmacro answer ()
  (let ((value :bad))
    (handler-bind ((type-error (lambda (c) (store-value 42 c))))
      (check-type value integer))
    value))
(defmacro recover ()
  (let ((n (restart-case (invoke-restart 'supply 43)
             (supply (x) x))))
    (if (find-restart 'supply) 0 n)))
(defun main () (values (answer) (recover)))
LISP
file conditions.lisp >actual
diff -u <(printf '42\n43\n') actual
cat >forward.lisp <<'LISP'
(eval-when (:compile-toplevel)
  (defun a (n) (if (eq n 0) 1 (b (1- n))))
  (defun b (n) (if (eq n 0) 2 (a (1- n))))
  (defun call-missing () (unavailable)))
(defmacro first-pair () (list 'values (a 4) (a 5)))
(defun old () (first-pair))
(eval-when (:compile-toplevel)
  (defun b (n) (declare (ignore n)) 3))
(defun main () (multiple-value-bind (x y) (old) (values x y (first-pair))))
LISP
file forward.lisp >actual
diff -u <(printf '1\n2\n3\n') actual
echo '(eval-when (:compile-toplevel) (call-missing))' >>forward.lisp
if file forward.lisp >actual 2>trace; then exit 1; fi
# The name prints relative to *PACKAGE*, so it may carry a package prefix.
grep -Eq 'Undefined compile-time function ([^ ]*::?)?UNAVAILABLE' trace || { cat trace >&2; exit 1; }
cat >readtime.lisp <<'LISP'
(eval-when (:compile-toplevel)
  (defun answer () 42))
(defun main () (values #.(answer) #-egcl #.(error "suppressed") #.(+ 21 22)))
LISP
file readtime.lisp >actual
diff -u <(printf '42\n43\n') actual
cat >disabled.lisp <<'LISP'
(eval-when (:compile-toplevel) (setf *read-eval* nil))
(defun main () #.42)
LISP
if file disabled.lisp >actual 2>trace; then exit 1; fi
# With *READ-EVAL* false, #. is a READER-ERROR (CLHS 2.4.8.6).
grep -Fq 'READER-ERROR' trace || { cat trace >&2; exit 1; }
# :START2 and :END2 first occur in the linked sequence library.
cat >bounds.lisp <<'LISP'
(defmacro bounded () (search "bc" "abcabc" :start2 2 :end2 6))
(defun main () (bounded))
LISP
file bounds.lisp >actual
diff -u <(echo 4) actual
cat >element.lisp <<'LISP'
(defun main ()
  (let* ((log nil)
         (s (make-string (progn (push 1 log) 2)
                         :element-type (progn (push 2 log) 'base-char)
                         :initial-element (progn (push 3 log) #\x))))
    (setf (char s 1) #\ÿ)
    (values log s (array-element-type s) (array-element-type "α")
            (array-element-type (make-array 1 :element-type 'bit))
            (array-element-type (make-array 1 :element-type '(unsigned-byte 8) :fill-pointer 0))
            (array-element-type (vector 1 2)))))
LISP
file element.lisp >actual
diff -u <(printf '(3 2 1)\n"xÿ"\nBASE-CHAR\nCHARACTER\nBIT\n(UNSIGNED-BYTE 8)\nT\n') actual
cat >numeric-types.lisp <<'LISP'
(defun main ()
  (let ((n 0))
    (values (typep (progn (incf n) (/ 3 2)) 'real) n
            (typep (complex 1 2) 'real) (typep (complex 1 2) 'number)
            (typep :a 'number) (typep nil 'boolean)
            (typep t 'boolean) (typep 1 'boolean))))
LISP
file numeric-types.lisp >actual
diff -u <(printf 'T\n1\nNIL\nT\nNIL\nT\nT\nNIL\n') actual
file classes.lisp >actual
expected='(INTEGER T T T T T T NIL T NIL NIL)'
diff -u <(printf '%s\n%s\nT\nT\n' "$expected" "$expected") actual
file wildcards.lisp >actual
wild='(T T T NIL NIL NIL T T NIL NIL NIL "a*" T T "lib/**/x?.txt")'
diff -u <(printf '%s\n' "$wild" "$wild") actual
file pathnames.lisp >actual
expected='(T T NIL T "lib/λ.lisp" "lib/" "λ.lisp" "" "")'
parts='("/λ/src/multi.dot.lisp" (:ABSOLUTE "λ" "src") 7 "/λ/src/multi.dot" (:RELATIVE :UP :WILD-INFERIORS) :WILD ".hidden" NIL "" "a.b" (:ABSOLUTE) NIL NIL NIL "a/../b")'
diff -u <(printf '%s\n' "$expected" "$expected" PATHNAME "$parts" "$parts") actual
file unit.lisp 39 >actual
diff -u <(printf '42\n40\n') actual
file load.lisp 31 >actual
diff -u load.expected actual
file constants.lisp >actual
diff -u constants.expected actual
file core.lisp >actual
diff -u core.expected actual
file package.lisp >actual
diff -u <(printf 'T\n"COLD-TEST"\n"G0"\n"G1"\n') actual
file links.lisp >actual
diff -u <(printf '42\n3\n(2 1)\n97\n97\n') actual
file emitter.lisp >actual
diff -u emitter.expected actual
bad_file() {
    echo "$1" >bad.lisp
    if file bad.lisp >actual 2>error; then
        echo "Accepted invalid source unit: $1" >&2
        exit 1
    fi
    grep -Fq "$2" error || { cat error >&2; exit 1; }
}
bad_file '(defun f () 2)' 'Missing MAIN definition'
bad_file '(defun f () (main))' 'Missing MAIN definition'
cat >undefined.lisp <<'LISP'
(defun unused () (later))
(defun main ()
  (handler-case (missing 1 2)
    (undefined-function (c) (cell-error-name c))))
LISP
cat >environment.lisp <<'LISP'
(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun try-env ()
    (let ((key "EGCL_TEST"))
      (list (egcl-ext:getenv "PATH") (egcl-ext:getenv key)
            (egcl-ext:setenv key "λ") (egcl-ext:getenv key)
            (egcl-ext:setenv key "skip" nil) (egcl-ext:getenv key)
            (egcl-ext:unsetenv key) (egcl-ext:getenv key)))))
(defmacro from-host () (list 'quote (try-env)))
(defun main () (values (from-host) (try-env)))
LISP
file environment.lisp >actual
expected='("/nonexistent" NIL "λ" "λ" "skip" "λ" NIL NIL)'
printf '%s\n' "$expected" "$expected" | diff -u - actual
cat >printer-method.lisp <<'LISP'
(define-condition printable (condition) ())
(defmethod print-object ((object printable) stream)
  (print-unreadable-object (object stream) (format stream "method")))
(defun main () (with-output-to-string (s) (print-object (make-condition 'printable) s)))
LISP
file printer-method.lisp >actual
diff -u <(echo '"#<method>"') actual
cat >printer.lisp <<'LISP'
(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun print-probe ()
    (let ((obj (list 1)))
      (list *print-readably* *print-escape*
            (with-output-to-string (s)
              (print-unreadable-object (obj s :type t) (format s "ok")))
            (let ((*print-readably* t))
              (handler-case (with-output-to-string (s) (print-unreadable-object (obj s)))
                (print-not-readable (c) (eq obj (print-not-readable-object c)))))
            (equal (with-output-to-string (s) (print-unreadable-object (obj s :identity t)))
                   (with-output-to-string (s) (print-unreadable-object (obj s :identity t))))
            (with-output-to-string (s) (print-unreadable-object (obj s)))))))
(defmacro host-probe () (list 'quote (print-probe)))
(defun main () (values (host-probe) (print-probe)))
LISP
file printer.lisp >actual
expected='(NIL T "#<CONS ok>" T T "#<>")'
printf '%s\n' "$expected" "$expected" | diff -u - actual
cat >iteration.lisp <<'LISP'
(defun main ()
  (let ((control "~{~{~D~^,~}~^/~}~A"))
    (values (format nil control '((1 2) (3) (4 5)) "!")
            (format nil "~{~D~^.~}" nil)
            (apply #'format nil "<~{~A~^ ~}>" '((a b)))
            (format nil "~D~^/~D" 42))))
LISP
file iteration.lisp >actual
printf '"1,2/3/4,5!"\n""\n"<A B>"\n"42"\n' | diff -u - actual
cat >custom.lisp <<'LISP'
(eval-when (:compile-toplevel :load-toplevel :execute)
  (define-condition sample (simple-condition style-warning)
    ((a :reader sample-a :initarg :a) (b))
    (:default-initargs :a (+ 40 2))
    (:report (lambda (c stream) (format stream "id=~D" (sample-a c)))))
  (defun inspect-sample ()
    (let ((c (make-condition 'sample :format-control "sample")))
      (list (sample-a c) (slot-boundp c 'b)
            (simple-condition-format-control c)
            (typep c 'style-warning)
            (handler-case (signal c) (sample () :caught))
            (handler-case (signal 'sample :a 43) (sample (obj) (sample-a obj)))))))
(defmacro host-condition () (list 'quote (inspect-sample)))
(defun main () (values (host-condition) (inspect-sample)))
LISP
file custom.lisp >actual
expected='(42 NIL "sample" T :CAUGHT 43)'
printf '%s\n' "$expected" "$expected" | diff -u - actual
file undefined.lisp >actual
diff -u <(echo MISSING) actual
bad_file '(defun main () (missing))' 'Undefined function MISSING'
bad_file "(defun main () (symbol-value 'missing-binding))" "Unbound variable MISSING-BINDING"
echo '(defun main () 1) (defun main () 2)' >redefined-entry.lisp
file redefined-entry.lisp | diff -u <(echo 2) -
env -i PATH=/nonexistent EGCL_HEAP_MAX=4G "$bin" --trace --cold roots fixture >actual 2>trace ||
    { cat trace >&2; exit 1; }
diff -u <(echo 42) actual
grep -Eq 'helpers=1 .*helper-root-moves=[1-9]' trace || { cat trace >&2; exit 1; }
cold() {
    env -i PATH=/nonexistent "$bin" --cold image "$@"
}
check() {
    local expected=$1
    shift
    env -i PATH=/nonexistent EGCL_HEAP_MAX=4G "$bin" --trace --cold image "$@" >actual 2>trace ||
        { cat trace >&2; exit 1; }
    diff -u <(printf '%s\n' "$expected") actual
}
reject() {
    local expected=$1
    shift
    if cold "$@" >actual 2>error; then
        echo "Unexpected successful compilation of $1" >&2
        exit 1
    fi
    grep -Fq "$expected" error || { cat error >&2; exit 1; }
}
# A literal BYTE used by LDB needs no per-iteration cons.
check $'124716\n0' '(lambda (n)
  (let ((start (egcl-prim:clock 5)) (sum 0))
    (dotimes (i n) (incf sum (ldb (byte 8 0) i)))
    (values sum (- (egcl-prim:clock 5) start))))' 1000
check 42 '(lambda (x) (+ x 1))' 41
check 42 '(lambda (x) (when x (incf x)))' 41
check 5 '(lambda (x) (do ((i 0 (+ i 1))) ((eq i x) i)))' 5
check $'2\n3' '(lambda (x) (let ((b 2)) (rotatef x b) (values x b)))' 3
check 6 '(lambda (x) (loop repeat 3 do (incf x) finally (return x)))' 3
check 5 "(lambda (x) (macrolet ((add2 (n) (list '+ n 2))) (add2 x)))" 3
check 7 "(lambda () (macrolet ((outer (x) (list '+ x 2)))
                     (macrolet ((inner () (outer 5))) (inner))))"
check 0 '(lambda () (macrolet ((counter () *gensym-counter*)) (counter)))'
check '"value=7"' '(lambda () (macrolet ((m () (format nil "value=~D" 7))) (m)))'
check '"n=3"' '(lambda (x) (format nil "n=~D" x))' 3
check '"42"' '(lambda (x) (format nil (if x "~D" "~A") x))' 42
# Exhaust the nursery from a helper. Read a quoted form after moving
# collection, then call a second helper with its own relocation table.
# COPY-LIST keeps B a helper: a lone quoted body needs none (#1113).
check $'4\n5' "(lambda (x) (macrolet ((a () (dotimes (i 4300000) (locally (declare (special *sink*)) (setq *sink* (cons i nil)))) '(+ x 1))
                                   (b () (copy-list '(+ x 2)))) (values (a) (b))))" 3
grep -Eq 'helpers=2 helper-collections=[1-9]' trace || { cat trace >&2; exit 1; }
check $'-4611686018427387904\n4611686018427387903' \
    '(lambda () (values -4611686018427387904 4611686018427387903))'
check $'NIL\nT' "(lambda () (values (typep -4611686018427387904 '(integer -4611686018427387903 4611686018427387903))
                               (typep 4611686018427387903 '(integer -4611686018427387903 4611686018427387903))))"
check $'T\nNIL\nT' "(lambda () (values (typep 4611686018427387903 '(unsigned-byte 62))
                                 (typep -1 '(unsigned-byte 62))
                                 (typep -4611686018427387904 '(signed-byte 63))))"
check 17 '(lambda (u v) (- (+ u 7) v))' 15 5
check $'8\n5' '(lambda (n) (let ((v (+ n 2))) (values v (- n 1))))' 6
check 5/2 '(lambda (x) (+ x 1))' 3/2
check '(9)' '(lambda (n) (cons n nil))' 9
check '(1 :OK 3)' "(lambda () '(1 :ok 3))"
check '"λ"' '(lambda (n) (if (eq n 0) "λ" "bad"))' 0
reject 'Target read-time evaluation disabled' '(lambda () #.42)'
reject 'PROGRAM-ERROR' '(lambda () (macrolet ((m (x) x)) (m)))'
reject 'Unknown seed callee' '(lambda (x) (missing x))' 2
grep -Eq 'Unknown seed callee ([^ ]*::?)?MISSING' error || { cat error >&2; exit 1; }
reject 'wrong entry argument count' '(lambda (x) x)'
reject 'Expected one lambda expression' '(lambda (x) x) 0' 2
reject 'Unknown seed expression' '(lambda (x) y)' 17
printf 'bad' >image
reject 'invalid cold image' '(lambda () 1)'
echo 'Cold T1 compiled, installed and invoked fresh lambdas and source units without a host on PATH.'
