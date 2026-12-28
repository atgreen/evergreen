#!/usr/bin/env bash
# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

# Compare T1 with T2 for WebAssembly in Node. Prints CSV: kernel, T1 ms, T2 ms.
#   bench/wasm/tiers.sh [EGCL]
# Each time is the median of the last five of nine calls. V8 compiles a
# module quickly first and well later, so its first compiler is off here.
set -euo pipefail
cd "$(dirname "$0")/../.."
egcl=${1:-target/wasm64-unknown-unknown/release/egcl}
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
for tier in 1 2; do
    mode=$([[ $tier == 1 ]] && echo off || echo on)
    EGCL_AUTO_T2=$mode node --no-liftoff runtime/wasm/egcl.mjs "$egcl" --no-init \
        --load bench/tiers/kernels.lisp --load bench/wasm/tiers.lisp >"$work/$tier"
    # A kernel that did not reach its tier measures something else.
    awk -F, -v tier="$tier" '$2 != tier { print "wrong tier: " $0; bad = 1 } END { exit bad || NR != 6 }' "$work/$tier" >&2
done
echo kernel,t1_ms,t2_ms
paste -d, "$work/1" "$work/2" | cut -d, -f1,3,6
