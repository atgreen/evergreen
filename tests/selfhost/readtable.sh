#!/usr/bin/env bash
# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

set -euo pipefail
cd "$(dirname "$0")/../.."
image=$(realpath "${1:-build/compiler.cold}")
bin=$PWD/target/release/egcl
out=$(mktemp -d)
trap 'rm -rf -- "$out"' EXIT
cp -f tests/selfhost/{readtable,terminal,path-literal,composite,array-type,sequence-output}.lisp "$out/"
cd "$out"
for source in readtable.lisp terminal.lisp path-literal.lisp composite.lisp array-type.lisp sequence-output.lisp; do
    sbcl --noinform --no-sysinit --no-userinit --non-interactive --load "$source" \
        --eval '(let ((*print-pretty* nil)) (format t "~{~S~%~}" (multiple-value-list (main))))' >expected
    # Make the relocation loop in path-literal.lisp exhaust the nursery.
    env -i PATH=/nonexistent EGCL_HEAP_MAX=4G "$bin" --cold-file "$image" "$source" >actual
    diff -u expected actual
    "$bin" --tier T1 --script "$source" >actual
    diff -u expected actual
done
