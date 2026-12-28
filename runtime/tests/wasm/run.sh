#!/usr/bin/env bash
# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

# Test the assembler in compiler/wasm.lisp, compare T1 with T2, then run the
# runtime's unit, heap and ABI tests as WebAssembly. Needs SBCL and Node 24 or
# later. Rust has no prebuilt wasm64 library, so this needs a nightly toolchain
# with rust-src.
set -euo pipefail
cd "$(dirname "$0")/../../.."
log=$(mktemp)
work=$(mktemp -d)
trap 'rm -rf -- "$log" "$work"' EXIT
# Random control graphs, nested by the compiler's assembler.
sbcl --script abi/generate.lisp "$work"
(cd tests/targets && sbcl --script wasm-nesting.lisp "$work/abi.lisp" 1000 1 "$work/graphs")
node runtime/tests/wasm/nesting.mjs "$work/graphs"
# Random functions must return the same in T1 and in T2.
printf '(setf egcl.abi::*target-architecture* :wasm64 egcl.abi::*target-os* :wasm)\n' >>"$work/abi.lisp"
cat "$work/abi.lisp" compiler/{core,template,wasm,template-wasm64}.lisp \
    compiler/bootstrap/{world,literals,reader,expand,environment,places,cltl2}.lisp \
    compiler/bootstrap/{structures,control,loop,generics,conditions,packages,metadata}.lisp \
    compiler/front.lisp >"$work/base.lisp"
(cd tests/targets && sbcl --script wasm-t2.lisp "$work/base.lisp" 1000 1 "$work/cases")
cargo build --release --locked -p egcl-runtime --example core_ops \
    --target wasm64-unknown-unknown -Zbuild-std=std,panic_abort
node runtime/tests/wasm/core-ops.mjs \
    "${CARGO_TARGET_DIR:-target}/wasm64-unknown-unknown/release/examples/core_ops.wasm" "$work/cases" >"$work/results"
awk '{ $1 = ""; if (NR % 2) t1 = $0; else if (t1 != $0) { print "Function " NR / 2 ": T1" t1 ", T2" $0; bad = 1 } }
     END { if (NR != 2000) { print NR " results"; bad = 1 } exit bad }' "$work/results"
echo "T1 and T2 agree on 1000 random functions"
# Unoptimized bodies use several times the engine stack of compiled Lisp.
export CARGO_PROFILE_TEST_OPT_LEVEL=1
cargo test --locked -p egcl-runtime --lib --test heap --test abi --no-run \
    --target wasm64-unknown-unknown -Zbuild-std=std,panic_abort,test 2>&1 | tee "$log" >&2
mapfile -t tests < <(sed -n 's/^ *Executable .*(\(.*\.wasm\))$/\1/p' "$log")
[[ ${#tests[@]} == 3 ]]
node runtime/tests/wasm/run.mjs "${tests[@]}"
