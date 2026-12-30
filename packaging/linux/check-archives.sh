#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
set -euo pipefail
cd "$(dirname "$0")/../.."
source packaging/linux/version.sh
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
for name in egcl egscm egclj egpy; do
    tree="$name-linux-x86_64"
    tar -C "$tmp" -xzf "target/packages/$tree-$version.tar.gz"
    dpkg-deb -x "target/packages/${name}_${version}-1_amd64.deb" "$tmp/deb-$name"
    cmp "target/release/$name" "$tmp/$tree/usr/bin/$name"
    diff -r "$tmp/$tree/usr" "$tmp/deb-$name/usr"
    cp -R "$tmp/$tree/usr" "$tmp/"
    test -s "$tmp/$tree/usr/share/doc/$name/UNICODE-LICENSE.txt"
done
compiler/bootstrap/check-release.sh "$tmp/egcl-linux-x86_64/usr/bin/egcl"
sh packaging/linux/check-languages.sh "$tmp/usr"
