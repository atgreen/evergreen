#!/usr/bin/env bash
# Assemble the standalone lambda compiler from complete top-level forms.
# Stage zero uses SBCL. No source or host Lisp is needed to run the image.
set -euo pipefail
cd "$(dirname "$0")/../.."
image=${1:-build/compiler.cold}
mkdir -p "$(dirname "$image")"
# Same filesystem for atomic replacement of live private mappings.
out=$(mktemp -d "$(dirname "$image")/.egcl-build.XXXXXXXX")
trap 'rm -rf -- "$out"' EXIT
cargo build --release --locked --offline --bin egcl
sbcl --noinform --no-sysinit --no-userinit --script abi/generate.lisp "$out"
cat "$out/abi.lisp" compiler/{core,template}.lisp \
    compiler/bootstrap/{world,literals,reader,expand,environment,places,cltl2}.lisp \
    compiler/bootstrap/{structures,control,loop,generics,conditions,packages,metadata}.lisp \
    compiler/front.lisp >"$out/base.lisp"
cat "$out/base.lisp" compiler/{facts,cfg,pruned,loops,ranges,select}.lisp \
    compiler/bootstrap/{helpers,resident,fasl}.lisp >"$out/resident.lisp"
sbcl --noinform --no-sysinit --no-userinit --script compiler/bootstrap/embed.lisp \
    "$out/resident.lisp" >"$out/libraries.lisp"
cat "$out/base.lisp" "$out/libraries.lisp" compiler/repl.lisp \
    compiler/bootstrap/{helpers,cold,resident,fasl}.lisp >"$out/unit.lisp"
# Preserve the exact expanded input for host-free rebuilds on request.
if [[ -n ${2:-} ]]; then
    (set -C; cat "$out/unit.lisp" >"$2")
fi
target/release/egcl --build-cold "$out/unit.lisp" "$out/image"
env -i PATH=/nonexistent target/release/egcl --dump-core "$out/image" "$out/core"
mv -f -- "$out/image" "$image"
mv -f -- "$out/core" "$image.core"
