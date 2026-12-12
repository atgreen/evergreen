#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
out=$(mktemp -d)
trap 'rm -rf -- "$out"' EXIT
sbcl --noinform --script world.lisp
sbcl --noinform --script reader.lisp
sbcl --noinform --script structures.lisp
sbcl --noinform --script expand.lisp
sbcl --noinform --script check-control.lisp
sbcl --noinform --non-interactive --eval \
  "(multiple-value-bind (path warnings failed) (compile-file \"corpus.lisp\" :output-file \"$out/corpus.fasl\") (declare (ignore warnings)) (assert (and path (not failed))))"
sbcl --noinform --non-interactive --load "$out/corpus.fasl" --load check.lisp
