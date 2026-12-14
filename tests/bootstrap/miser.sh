#!/usr/bin/env bash
# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

# Build from a clean snapshot, leaving the sibling checkout untouched.
set -euo pipefail
cd "$(dirname "$0")/../.."
revision=ea13339cc10e6fa56f0c03144ac384b957c7d679
out=$(mktemp -d)
trap 'rm -rf -- "$out"' EXIT
git -C "${MISER_SOURCE:-../miser}" archive "$revision" | tar -x -C "$out"
make -C "$out" self-host release
sha256sum "$out"/build/stage{1,2,3}.mir
miser="$out/build/miser"
for source in tests/bootstrap/world.lisp tests/abi.lisp tests/tiering.lisp tests/float.lisp; do
    "$miser" "$source"
done
"$miser" -e "(multiple-value-bind (file warnings failed)
  (compile-file \"tests/bootstrap/corpus.lisp\" :output-file \"$out/corpus.tape\")
  (declare (ignore warnings)) (assert (and file (not failed))))"
"$miser" -l "$out/corpus.tape" tests/bootstrap/check.lisp
