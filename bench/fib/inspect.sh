#!/bin/sh
# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

# From the repository root, on Linux x86-64.
set -eu
out=build/fib
mkdir -p "$out"
cargo build --release --offline --bin egcl-bootstrap
src=bench/fib/fib.lisp
sbcl --version
sbcl --noinform --no-sysinit --no-userinit --non-interactive --load "$src" \
    --eval '(assert (= 6765 (fib 20)))' \
    --eval "(let ((f #'fib))
              (sb-sys:with-pinned-objects (f)
                (sb-disassem:disassemble-memory (sb-vm:simple-fun-entry-sap f)
                  (sb-kernel::%simple-fun-text-len f))))" >"$out/sbcl.asm"
head -1 "$out/sbcl.asm"
for tier in T1 T2 allocated; do
    target/release/egcl-bootstrap --tier "$tier" --disassemble --entry fib --script "$src" >"$out/$tier.asm"
    target/release/egcl-bootstrap --tier "$tier" --trace --entry fib --script "$src" 20 \
        >"$out/$tier.out" 2>"$out/$tier.trace"
    grep -qx 6765 "$out/$tier.out"
    head -1 "$out/$tier.asm"
done
target/release/egcl-bootstrap --profile --entry fib --script "$src" 20 >"$out/profile.out" 2>"$out/profile.log"
grep -qx 6765 "$out/profile.out"
