#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
out=$(mktemp -d)
trap 'rm -rf -- "$out"' EXIT
host=(sbcl --noinform --no-sysinit --no-userinit)
"${host[@]}" --script abi/generate.lisp "$out"
cat "$out/abi.lisp" compiler/core.lisp >"$out/module.lisp"
"${host[@]}" --non-interactive --load "$out/module.lisp" --load tests/selfhost/cases.lisp \
    --eval '(egcl.abi::contract-inputs)' >"$out/input.lisp"
cat "$out/module.lisp" "$out/input.lisp" tests/selfhost/core.lisp >"$out/core.lisp"
"${host[@]}" --non-interactive --load "$out/core.lisp" \
    --eval '(let ((*print-pretty* nil)) (format t "~{~S~%~}" (multiple-value-list (egcl.abi::main))))' >"$out/reference"
cargo build --release --locked --offline --bin egcl
for tier in T1 allocated; do
    target/release/egcl --tier "$tier" --script "$out/core.lisp" >"$out/actual"
    diff -u "$out/reference" "$out/actual"
done
echo "Core contracts matched SBCL in T1 and allocated T2 ($(head -1 "$out/reference") operations)."
