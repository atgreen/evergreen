#!/bin/sh
# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

# Run from the repository root on Linux x86-64.
set -eu
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
sh bench/calls/build.sh "$d"
(cd runtime && sbcl --script ../bench/calls/inspect.lisp "$d/abi.lisp" "$d/")
cmp "$d/base-loop" "$d/T-loop"
cargo run --quiet --offline --release --example calls -- "$d" inspect
for tier in T B O; do
    for part in loop step1; do
        (cd "$d" && objdump -D -b binary -mi386:x86-64 -Mintel "$tier-$part.bin") > "$d/dump"
        sed 's/[[:space:]]*$//' "$d/dump"
    done
done
sbcl --version
# Include the external entry checks that DISASSEMBLE omits.
printf '\n\n' | sbcl --noinform --non-interactive --load bench/calls/control.lisp \
    --eval "(dolist (f (list #'chain #'step-one))
              (format t \"~&; ~A~%\" (sb-kernel:%fun-name f))
              (sb-sys:with-pinned-objects (f)
                (sb-disassem:disassemble-memory (sb-vm:simple-fun-entry-sap f)
                                                (sb-kernel::%simple-fun-text-len f))))" > "$d/sbcl"
grep -qx VERIFIED "$d/sbcl"
sed -n '/^; CHAIN/,$p' "$d/sbcl"
