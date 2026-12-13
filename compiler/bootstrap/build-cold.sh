#!/usr/bin/env bash
# Assemble the standalone lambda compiler from complete top-level forms.
# Stage zero uses SBCL. No source or host Lisp is needed to run the image.
set -euo pipefail
cd "$(dirname "$0")/../.."
out=$(mktemp -d)
trap 'rm -rf -- "$out"' EXIT
image=${1:-build/compiler.cold}
mkdir -p "$(dirname "$image")"
cargo build --release --locked --offline --bin egcl
sbcl --noinform --no-sysinit --no-userinit --script abi/generate.lisp "$out"
{
    cat "$out/abi.lisp" compiler/{core,template}.lisp compiler/bootstrap/{world,literals,reader}.lisp
    # Include the session, expansion engine and lexical environments.
    # The file processor and structure linker have additional dependencies.
    sed '/^(defun record-action /,$d' compiler/bootstrap/expand.lisp
    cat compiler/bootstrap/{environment,cltl2}.lisp
    sed '/^(defun install-place-definition /,$d' compiler/bootstrap/places.lisp
    sed '/^(defun expand-handler-case /,$d' compiler/bootstrap/conditions.lisp
    sed '/^(defun link-structures /,/^(defun trip-profile-sites /{ /^(defun trip-profile-sites /!d; }
         /^(defun compile-seed /,$d' compiler/front.lisp
    cat compiler/bootstrap/cold.lisp
} >"$out/unit.lisp"
target/release/egcl --build-cold "$out/unit.lisp" "$out/image"
mv -f -- "$out/image" "$image"
