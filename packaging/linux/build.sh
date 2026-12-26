#!/usr/bin/env bash
# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

# With no argument build both. "deb" needs target/release/egcl; "srpm"
# needs only the sources, so CI builds the two in parallel jobs.
set -euo pipefail
cd "$(dirname "$0")/../.."
part=${1:-all}
[[ $part == @(all|deb|srpm) ]] || { echo "usage: $0 [deb|srpm]" >&2; exit 2; }
[[ $(uname -sm) == 'Linux x86_64' ]]
bin=target/release/egcl
source packaging/linux/version.sh
[[ $part == srpm || $("$bin" --version) == "Evergreen Common Lisp $base" ]]
out="$PWD/target/packages"
mkdir -p "$out"
tmp=$(mktemp -d "$out/.stage.XXXXXXXX")
trap 'rm -rf -- "$tmp"' EXIT

if [[ $part != srpm ]]; then
    compiler/bootstrap/check-release.sh "$bin"
    # Require the newest glibc symbol imported by either executable.
    ctl=$(dirname "$bin")/egclctl
    glibc=$(readelf --version-info "$bin" "$ctl" | grep -oE 'GLIBC_[0-9.]+' | sort -Vu | tail -1)
    [[ $glibc ]]
    mkdir -p "$tmp/deb/DEBIAN"
    install -Dm755 "$bin" "$tmp/deb/usr/bin/egcl"
    install -Dm755 "$ctl" "$tmp/deb/usr/bin/egclctl"
    install -Dm644 packaging/linux/egclctl.1 "$tmp/deb/usr/share/man/man1/egclctl.1"
    gzip -9n "$tmp/deb/usr/share/man/man1/egclctl.1"
    install -Dm644 -t "$tmp/deb/usr/share/common-lisp/source/egcl-embed" \
        lib/egcl-embed/{egcl-embed-asdf.asd,asdf-integration.lisp}
    install -Dm644 LICENSE "$tmp/deb/usr/share/doc/egcl/copyright"
    install -Dm644 LICENSE.classpath-exception "$tmp/deb/usr/share/doc/egcl/LICENSE.classpath-exception"
    cat >"$tmp/deb/DEBIAN/control" <<EOF
Package: egcl
Version: $version-1
Architecture: amd64
Section: lisp
Priority: optional
Maintainer: Anthony Green <green@moxielogic.com>
Homepage: https://github.com/atgreen/evergreen
Depends: libc6 (>= ${glibc#GLIBC_}), libgcc-s1
Description: Evergreen Common Lisp
 Native Common Lisp compiler and REPL with ASDF, UIOP and the egclctl diagnostic client.
 This build is intended for use with trusted code.
EOF
    dpkg-deb --root-owner-group --build "$tmp/deb" "$tmp/egcl_${version}-1_amd64.deb"

    mv -f "$tmp"/*.deb "$out/"
fi

if [[ $part != deb ]]; then
    # No prebuilt EGCL in the SRPM. Include all locked crates for offline builds.
    src="egcl-$version"
    mkdir -p "$tmp/SOURCES" "$tmp/$src"
    git archive HEAD | tar -xf - -C "$tmp/$src"
    (cd "$tmp/$src" && cargo vendor --offline --locked vendor >cargo-config.toml)
    # Cargo indexes even upstream editor settings. Keep checksums for every
    # distributed file and restore Cargo's hidden filenames in RPM %prep.
    python3 - "$tmp/$src/vendor" <<'PYTHON'
import json, pathlib, sys
for path in pathlib.Path(sys.argv[1]).glob('*/.cargo-checksum.json'):
    manifest = json.loads(path.read_text())
    manifest['files'] = {name: digest for name, digest in manifest['files'].items()
                         if not any(part.startswith('.') for part in name.split('/'))}
    path.with_name('cargo-checksum.json').write_text(json.dumps(manifest))
PYTHON
    tar -C "$tmp" --exclude='.*' -czf "$tmp/SOURCES/$src.tar.gz" "$src"
    sed "s/@VERSION@/$version/" packaging/linux/egcl.spec >"$tmp/egcl.spec"
    rpmbuild -bs --define "_topdir $tmp" "$tmp/egcl.spec"
    mv -f "$tmp"/SRPMS/*.src.rpm "$out/"
fi

