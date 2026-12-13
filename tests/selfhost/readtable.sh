#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
image=$(realpath "${1:-build/compiler.cold}")
bin=$PWD/target/release/egcl
out=$(mktemp -d)
trap 'rm -rf -- "$out"' EXIT
cp -f tests/selfhost/readtable.lisp "$out/readtable.lisp"
cd "$out"
sbcl --noinform --no-sysinit --no-userinit --non-interactive --load readtable.lisp \
    --eval '(let ((*print-pretty* nil)) (format t "~{~S~%~}" (multiple-value-list (main))))' >expected
env -i PATH=/nonexistent "$bin" --cold-file "$image" readtable.lisp >actual
diff -u expected actual
"$bin" --tier T1 --script readtable.lisp >actual
diff -u expected actual
