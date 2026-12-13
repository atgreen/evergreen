#!/usr/bin/env bash
# Only stage zero has a host Lisp. Each build and each boot is a new process.
set -euo pipefail
cd "$(dirname "$0")/../.."
out=$(mktemp -d)
trap 'rm -rf -- "$out"' EXIT
compiler/bootstrap/build-cold.sh "$out/cross" "$out/compiler.lisp"
bin=$PWD/target/release/egcl
cp -f tests/selfhost/cold-links.lisp "$out/links.lisp"
cd "$out"
offline() {
    env -i PATH=/nonexistent "$bin" "$@"
}
offline --rebuild-cold cross compiler.lisp first
cmp cross first
offline --cold first '(lambda (n) (+ n 1))' 41 >actual
diff -u <(echo 42) actual
offline --rebuild-cold first compiler.lisp second
cmp first second
offline --cold second '(lambda (n) (loop repeat 3 do (incf n) finally (return n)))' 39 >actual
diff -u <(echo 42) actual
offline --cold-file second links.lisp >actual
diff -u <(printf '42\n3\n(2 1)\n97\n97\n') actual
echo "SBCL and two EGCL builds produced identical images and compiled fresh source."
