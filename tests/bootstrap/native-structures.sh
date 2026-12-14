#!/usr/bin/env bash
# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

set -euo pipefail
cd "$(dirname "$0")/../.."
out=$(mktemp -d)
trap 'rm -rf -- "$out"' EXIT
host=(sbcl --noinform --no-sysinit --no-userinit)
"${host[@]}" --script tests/bootstrap/native-structures.lisp >"$out/records.lisp"
"${host[@]}" --non-interactive --load "$out/records.lisp" \
  --eval '(format t "~{~S~%~}" (multiple-value-list (main)))' >"$out/sbcl"
"${host[@]}" --non-interactive --load "$out/records.lisp" \
  --eval '(format t "~{~S~%~}" (multiple-value-list (pressure)))' >"$out/pressure"
for tier in T1 T2; do
    target/release/egcl-bootstrap --tier "$tier" --trace --script "$out/records.lisp" \
        >"$out/$tier" 2>"$out/$tier.trace" || { cat "$out/$tier.trace" >&2; exit 1; }
    diff -u "$out/sbcl" "$out/$tier"
    grep -q '^deoptimizations=0 ' "$out/$tier.trace"
    target/release/egcl-bootstrap --tier "$tier" --trace --entry pressure --script "$out/records.lisp" \
        >"$out/$tier.gc" 2>"$out/$tier.gc.trace" || { cat "$out/$tier.gc.trace" >&2; exit 1; }
    diff -u "$out/pressure" "$out/$tier.gc"
    if [[ $tier == T2 ]]; then
        grep -Eq '^deoptimizations=[1-9][0-9]* ' "$out/$tier.gc.trace"
    fi
done
echo "Native compiler structure declarations matched SBCL in both tiers."

# Immutable compiler frame states must expose no writer.
echo '(defun mutate (state) (setf (frame-state-key state) 0))' >>"$out/records.lisp"
if target/release/egcl-bootstrap --script "$out/records.lisp" >"$out/stdout" 2>"$out/error"; then
    echo "Compiled a write to read-only frame-state-key" >&2
    exit 1
fi
grep -q 'No writer for .*FRAME-STATE-KEY' "$out/error"

cat >"$out/widen.lisp" <<'LISP'
(defstruct parent (x 0 :type (integer 0 5)))
(defstruct (child (:include parent (x 1 :type fixnum))))
(defun main () (parent-x (make-child :x 999)))
LISP
if target/release/egcl-bootstrap --script "$out/widen.lisp" >"$out/stdout" 2>"$out/error"; then
    echo "Accepted a widened inherited slot" >&2
    exit 1
fi
grep -q 'Widened inherited slot' "$out/error"
