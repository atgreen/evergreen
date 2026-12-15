#!/usr/bin/env bash
# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

# Package a cross-built egcl as a .deb and a binary .rpm.
#   compiler/bootstrap/build-cross.sh s390x
#   packaging/linux/build-cross.sh s390x
# The packages land in target/packages. The executable is installed as
# built: its appended image must not be stripped.
set -euo pipefail
cd "$(dirname "$0")/../.."
target=${1:-}
case "$target" in
    s390x) triple=s390x-unknown-linux-gnu deb_arch=s390x rpm_arch=s390x ;;
    *) echo "usage: $0 s390x" >&2; exit 2 ;;
esac
bin=target/$triple/release/egcl
[[ -f $bin ]] || { echo "Build $bin with compiler/bootstrap/build-cross.sh $target first." >&2; exit 2; }
[[ $(tail -c 8 "$bin") == EGCLREP1 ]] || { echo "$bin has no bundled REPL image." >&2; exit 2; }
base=$(awk -F'"' '/^version = / {print $2; exit}' Cargo.toml)
version="$base~test.$(git log -1 --format=%ct).g$(git rev-parse --short=12 HEAD)"
out=$PWD/target/packages
mkdir -p "$out"
tmp=$(mktemp -d "$out/.stage.XXXXXXXX")
trap 'rm -rf -- "$tmp"' EXIT

# Require the newest glibc symbol the executable imports.
glibc=$(readelf --version-info "$bin" | grep -oE 'GLIBC_[0-9.]+' | sort -Vu | tail -1)
[[ $glibc ]]

# Debian package. Without dpkg-deb, assemble the same ar archive.
deb=$tmp/deb
install -Dm755 "$bin" "$deb/usr/bin/egcl"
install -Dm644 LICENSE "$deb/usr/share/doc/egcl/copyright"
install -Dm644 LICENSE.classpath-exception "$deb/usr/share/doc/egcl/LICENSE.classpath-exception"
mkdir -p "$deb/DEBIAN"
cat >"$deb/DEBIAN/control" <<EOF
Package: egcl
Version: $version-1
Architecture: $deb_arch
Section: lisp
Priority: optional
Maintainer: Anthony Green <green@moxielogic.com>
Homepage: https://github.com/atgreen/evergreen
Depends: libc6 (>= ${glibc#GLIBC_}), libgcc-s1
Description: Evergreen Common Lisp development preview
 Native Common Lisp compiler and REPL with ASDF and UIOP bundled.
 This test build is intended for use with trusted code.
EOF
debfile=$out/egcl_${version}-1_${deb_arch}.deb
if command -v dpkg-deb >/dev/null; then
    dpkg-deb --root-owner-group --build "$deb" "$debfile"
else
    (cd "$deb/DEBIAN" && tar --owner=0 --group=0 -czf "$tmp/control.tar.gz" ./control)
    (cd "$deb" && tar --owner=0 --group=0 --exclude=./DEBIAN -czf "$tmp/data.tar.gz" ./usr)
    printf '2.0\n' >"$tmp/debian-binary"
    rm -f "$debfile"
    (cd "$tmp" && ar rc "$debfile" debian-binary control.tar.gz data.tar.gz)
fi

# Binary RPM from the prebuilt executable.
mkdir -p "$tmp/rpm/SOURCES"
cp "$bin" LICENSE LICENSE.classpath-exception "$tmp/rpm/SOURCES/"
sed -e "s/@VERSION@/$version/" -e "s/@ARCH@/$rpm_arch/" \
    packaging/linux/egcl-prebuilt.spec >"$tmp/rpm/egcl.spec"
rpmbuild -bb --quiet --target "$rpm_arch" --define "_topdir $tmp/rpm" "$tmp/rpm/egcl.spec"
mv -f "$tmp"/rpm/RPMS/"$rpm_arch"/*.rpm "$out/"
ls -1 "$debfile" "$out"/egcl-"${version}"*."$rpm_arch".rpm
