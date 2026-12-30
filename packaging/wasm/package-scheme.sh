#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
set -euo pipefail
cd "$(dirname "$0")/../.."
source packaging/linux/version.sh
out=$PWD/target/packages
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
dir=$tmp/egscm-wasm64
mkdir -p "$out" "$dir"
cp "${CARGO_TARGET_DIR:-target}/wasm64-unknown-unknown/release/egscm" "$dir/"
cp runtime/wasm/{egcl,host,javascript,node}.mjs LICENSE LICENSE.classpath-exception \
    languages/scheme/srfi/SRFI-NOTICES.txt lisp/UNICODE-LICENSE.txt "$dir/"
cp docs/user/scheme.md "$dir/README.md"
cp -R build/wasm64/scheme "$dir/web"
cp -R examples/scheme "$dir/examples"
tarball=$out/egscm-wasm64-$version.tar.gz
tar --owner=0 --group=0 --mode=u+rw,go+rX -czf "$tarball" -C "$tmp" egscm-wasm64
mkdir "$tmp/check"
tar -xzf "$tarball" -C "$tmp/check"
(
    cd "$tmp/check/egscm-wasm64"
    node egcl.mjs egscm --build demo examples/library.scm
    [[ $(node egcl.mjs demo) == '(42 42 1)' ]]
)
(cd "$out" && sha256sum "${tarball##*/}" >"${tarball##*/}.sha256")
echo "Built $tarball"
