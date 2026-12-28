#!/usr/bin/env bash
# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

# Package what runtime/wasm/build.sh built as
# target/packages/egcl-wasm64-VERSION.tar.gz, and run the packaged egcl.
set -euo pipefail
cd "$(dirname "$0")/../.."
source packaging/linux/version.sh
out=$PWD/target/packages
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
dir=$tmp/egcl-wasm64
mkdir -p "$out" "$dir"
cp "${CARGO_TARGET_DIR:-target}/wasm64-unknown-unknown/release/egcl" "$dir/"
cp runtime/wasm/{egcl,host,javascript,node}.mjs packaging/wasm/README.md \
    LICENSE LICENSE.classpath-exception "$dir/"
cp -R build/wasm64/web "$dir/web"
tarball=$out/egcl-wasm64-$version.tar.gz
tar --owner=0 --group=0 --mode=u+rw,go+rX -czf "$tarball" -C "$tmp" egcl-wasm64

mkdir "$tmp/check"
tar -xzf "$tarball" -C "$tmp/check"
[[ $(node "$tmp/check/egcl-wasm64/egcl.mjs" "$tmp/check/egcl-wasm64/egcl" --version) == "Evergreen Common Lisp $base" ]]
(cd "$out" && sha256sum "${tarball##*/}" >SHA256SUMS)
echo "Built $tarball"
