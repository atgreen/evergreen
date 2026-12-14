#!/usr/bin/env bash
# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

# Only stage zero has a host Lisp. Each build and each boot is a new process.
set -euo pipefail
cd "$(dirname "$0")/../.."
out=$(mktemp -d)
trap 'rm -rf -- "$out"' EXIT
compiler/bootstrap/build-cold.sh "$out/cross" "$out/compiler.lisp"
bin=$PWD/target/release/egcl-bootstrap
cp -f tests/selfhost/cold-links.lisp "$out/links.lisp"
# A real extra function changes the compiler image without changing
# the implementation version or the executable.
cat "$out/compiler.lisp" >"$out/variant.lisp"
echo '(defun variant-marker () 42)' >>"$out/variant.lisp"
"$bin" --build-cold "$out/variant.lisp" "$out/variant"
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
cat >identity.lisp <<'LISP'
(defmacro host-id () (list 'quote (list (lisp-implementation-version) (egcl-ext::%build-fingerprint))))
(defun main () (values (host-id) (list (lisp-implementation-version) (egcl-ext::%build-fingerprint))))
LISP
offline --cold-file cross identity.lisp >original
offline --cold-file second identity.lisp >rebuilt
offline --cold-file variant identity.lisp >changed
cmp original rebuilt
grep -Exq '\("[0-9]+\.[0-9]+\.[0-9]+" "[0-9a-f]{32}"\)' original
diff -u <(head -1 original) <(tail -1 original)
if cmp -s original changed; then
    echo 'Different compiler images reused a build fingerprint' >&2
    exit 1
fi
echo "SBCL and two EGCL builds produced identical images and compiled fresh source."
