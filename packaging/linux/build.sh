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
    # Stage each frontend separately. The saved image is part of its ELF.
    make egscm egclj egpy
    for name in egcl egscm egclj egpy; do
        tree="$tmp/$name-linux-x86_64"
        doc="$tree/usr/share/doc/$name"
        mkdir -p "$tree/DEBIAN"
        install -Dm755 "target/release/$name" "$tree/usr/bin/$name"
        install -Dm644 LICENSE "$doc/copyright"
        install -Dm644 -t "$doc" LICENSE.classpath-exception lisp/UNICODE-LICENSE.txt
        section=lisp
        case $name in
            egcl)
                title="Common Lisp"
                detail="Native Common Lisp compiler and REPL with ASDF, UIOP and the egclctl diagnostic client."
                install -Dm755 target/release/egclctl "$tree/usr/bin/egclctl"
                install -Dm644 packaging/linux/egclctl.1 "$tree/usr/share/man/man1/egclctl.1"
                gzip -9n "$tree/usr/share/man/man1/egclctl.1"
                install -Dm644 -t "$tree/usr/share/common-lisp/source/egcl-embed" \
                    lib/egcl-embed/{egcl-embed-asdf.asd,asdf-integration.lisp}
                ;;
            egscm)
                title=Scheme
                detail="Native Scheme compiler and REPL targeting R7RS-small."
                install -m644 docs/user/scheme.md examples/scheme/{escape,srfi}.scm languages/scheme/srfi/SRFI-NOTICES.txt "$doc/"
                ;;
            egclj)
                title=Clojure
                detail="Native Clojure dialect with a compiler and REPL."
                install -m644 examples/clojure/vector.clj "$doc/"
                ;;
            egpy)
                section=python
                title="Python preview"
                detail="Native compiler for a subset of Python."
                install -m644 examples/python/adder.py "$doc/"
                ;;
        esac
        glibc=$(readelf --version-info "$tree"/usr/bin/* | grep -oE 'GLIBC_[0-9.]+' | sort -Vu | tail -1)
        [[ $glibc ]]
        cat >"$tree/DEBIAN/control" <<CONTROL
Package: $name
Version: $version-1
Architecture: amd64
Section: $section
Priority: optional
Maintainer: Anthony Green <green@moxielogic.com>
Homepage: https://github.com/atgreen/evergreen
Depends: libc6 (>= ${glibc#GLIBC_}), libgcc-s1
Description: Evergreen $title
 $detail
 This build is intended for use with trusted code.
CONTROL
        dpkg-deb --root-owner-group --build "$tree" "$tmp/${name}_${version}-1_amd64.deb"
        tar --owner=0 --group=0 -C "$tmp" -czf "$tree-$version.tar.gz" "$name-linux-x86_64/usr"
    done
    mv -f "$tmp"/*.deb "$tmp"/*.tar.gz "$out/"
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

