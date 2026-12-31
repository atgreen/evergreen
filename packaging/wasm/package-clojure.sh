#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
set -euo pipefail
cd "$(dirname "$0")/../.."
source packaging/linux/version.sh
out=$PWD/target/packages
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
dir=$tmp/egclj-wasm64
mkdir -p "$out" "$dir"
cp "${CARGO_TARGET_DIR:-target}/wasm64-unknown-unknown/release/egclj" "$dir/"
cp runtime/wasm/{egcl,host,javascript,node}.mjs LICENSE LICENSE.classpath-exception \
    lisp/UNICODE-LICENSE.txt "$dir/"
cp docs/user/lisps.md "$dir/README.md"
cp -R build/wasm64/clojure "$dir/web"
cp -R examples/clojure "$dir/examples"
tarball=$out/egclj-wasm64-$version.tar.gz
tar --owner=0 --group=0 --mode=u+rw,go+rX -czf "$tarball" -C "$tmp" egclj-wasm64
mkdir "$tmp/check"
tar -xzf "$tarball" -C "$tmp/check"
(
    cd "$tmp/check/egclj-wasm64"
    [[ $(node egcl.mjs egclj examples/vector.clj) == '[40 42 :ok]' ]]
)
(cd "$out" && sha256sum "${tarball##*/}" >"${tarball##*/}.sha256")
echo "Built $tarball"
