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
sbcl --noinform --no-sysinit --no-userinit --script compiler/bootstrap/embed.lisp >"$out/libraries.lisp"
cat "$out/abi.lisp" compiler/{core,template}.lisp \
    compiler/bootstrap/{world,literals,reader,expand,environment,places,cltl2}.lisp \
    compiler/bootstrap/{structures,control,loop,generics,conditions,packages,metadata}.lisp \
    compiler/front.lisp "$out/libraries.lisp" compiler/bootstrap/cold.lisp >"$out/unit.lisp"
target/release/egcl --build-cold "$out/unit.lisp" "$out/image"
mv -f -- "$out/image" "$image"
