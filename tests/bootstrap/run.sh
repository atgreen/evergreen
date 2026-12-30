#!/usr/bin/env bash
# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

set -euo pipefail
cd "$(dirname "$0")"
out=$(mktemp -d)
trap 'rm -rf -- "$out"' EXIT
sbcl --noinform --script world.lisp
sbcl --noinform --script host.lisp
sbcl --noinform --script reader.lisp
sbcl --noinform --script structures.lisp
sbcl --noinform --script ../../abi/generate.lisp "$out"
sbcl --noinform --script lowering.lisp "$out/abi.lisp"
cat >"$out/provider.lisp" <<'LISP'
(defstruct base "λ😀" (x 1 :type fixnum) (id (never-run) :read-only t))
(defstruct (child (:include base) (:constructor build (extra &optional x))) extra)
LISP
sbcl --noinform --script metadata.lisp "$out/abi.lisp" "$out/layouts" "$out/provider.lisp"
rm -f "$out/provider.lisp"
sbcl --noinform --script metadata.lisp "$out/abi.lisp" "$out/layouts"
sbcl --noinform --script expand.lisp
sbcl --noinform --script conditions.lisp
sbcl --noinform --script packages.lisp
sbcl --noinform --script check-control.lisp
sbcl --noinform --non-interactive --eval \
  "(multiple-value-bind (path warnings failed) (compile-file \"corpus.lisp\" :output-file \"$out/corpus.fasl\") (declare (ignore warnings)) (assert (and path (not failed))))"
sbcl --noinform --non-interactive --load "$out/corpus.fasl" --load check.lisp
