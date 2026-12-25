#!/usr/bin/env bash
# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

# Package an Android runtime directory from build-runtime.py as
# egcl-target-android, a .deb and an .rpm that install it as
# /usr/libexec/egcl/android/, where egcl-apk-asdf and egcl-android-new
# look. The libraries run on Android, so the packages are architecture
# independent and must not be stripped: each carries its image.
#   packaging/android/package-runtime.sh RUNTIME-DIRECTORY
set -euo pipefail
cd "$(dirname "$0")/../.."
runtime=${1:?usage: $0 RUNTIME-DIRECTORY}
[[ -f $runtime/runtime.json ]] || { echo "$runtime has no runtime.json; run build-runtime.py." >&2; exit 2; }
source packaging/linux/version.sh
hosts=$(python3 -c 'import json, sys; print(" ".join(sorted(json.load(open(sys.argv[1]))["hosts"])))' "$runtime/runtime.json")
out=$PWD/target/packages
mkdir -p "$out"
tmp=$(mktemp -d "$out/.stage.XXXXXXXX")
trap 'rm -rf -- "$tmp"' EXIT

stage=$tmp/stage
mkdir -p "$stage/usr/libexec/egcl"
cp -a "$runtime" "$stage/usr/libexec/egcl/android"
licenses=$stage/usr/share/licenses/egcl-target-android
install -Dm644 -t "$licenses" LICENSE LICENSE.classpath-exception
ndk=${ANDROID_NDK_HOME:-${ANDROID_NDK_LATEST_HOME:-}}
[[ -f $ndk/NOTICE ]] || { echo "Set ANDROID_NDK_HOME to the NDK that built the runtime." >&2; exit 2; }
install -Dm644 "$ndk/NOTICE" "$licenses/NOTICE"
summary="Evergreen Common Lisp runtime for Android apps"
description="The Android NativeActivity runtime, API 4, for applications written in
Evergreen Common Lisp. It holds libegcl_android.so with its bundled Lisp image
for $hosts. egcl-apk-asdf and egcl-android-new build APKs from it."

deb=$tmp/deb
mkdir -p "$deb/DEBIAN" "$deb/usr/share/doc/egcl-target-android"
cp -a "$stage/usr/libexec" "$deb/usr/"
cp "$licenses"/* "$deb/usr/share/doc/egcl-target-android/"
cat >"$deb/DEBIAN/control" <<CONTROL
Package: egcl-target-android
Version: $version-1
Architecture: all
Section: lisp
Priority: optional
Maintainer: Anthony Green <green@moxielogic.com>
Homepage: https://github.com/atgreen/evergreen
Recommends: egcl-target-aarch64-android
Description: $summary
$(sed 's/^/ /' <<<"$description")
CONTROL
debfile=$out/egcl-target-android_${version}-1_all.deb
if command -v dpkg-deb >/dev/null; then
    dpkg-deb --root-owner-group --build "$deb" "$debfile"
else
    mkdir -p "$tmp/tar"
    (cd "$deb/DEBIAN" && tar --owner=0 --group=0 -czf "$tmp/tar/control.tar.gz" ./control)
    (cd "$deb" && tar --owner=0 --group=0 --exclude=./DEBIAN -czf "$tmp/tar/data.tar.gz" ./usr)
    printf '2.0\n' >"$tmp/tar/debian-binary"
    rm -f "$debfile"
    (cd "$tmp/tar" && ar rc "$debfile" debian-binary control.tar.gz data.tar.gz)
fi

mkdir -p "$tmp/rpm/SOURCES"
tar --owner=0 --group=0 -cf "$tmp/rpm/SOURCES/stage.tar" -C "$stage" usr
cat >"$tmp/rpm/egcl-target-android.spec" <<SPEC
Name: egcl-target-android
Version: $version
Release: 1
Summary: $summary
License: GPL-3.0-or-later WITH Classpath-exception-2.0 AND BSD-2-Clause AND BSD-3-Clause AND MIT
URL: https://github.com/atgreen/evergreen
Source0: stage.tar
BuildArch: noarch
Recommends: egcl-target-aarch64-android
# Android libraries: no host debuginfo, stripping or dependency scanning,
# and they never run on the host, so noarch is right.
%global debug_package %{nil}
%global _binaries_in_noarch_packages_terminate_build 0
%global source_date_epoch_from_changelog 0
%global __os_install_post %{nil}
AutoReqProv: no

%description
$description

%prep

%build

%install
mkdir -p %{buildroot}
tar -xf %{SOURCE0} -C %{buildroot}

%files
/usr/libexec/egcl/android
%license /usr/share/licenses/egcl-target-android
SPEC
rpmbuild -bb --quiet --define "_topdir $tmp/rpm" "$tmp/rpm/egcl-target-android.spec"
mv -f "$tmp"/rpm/RPMS/noarch/*.rpm "$out/"
ls -1 "$debfile" "$out"/egcl-target-android-"$version"-1.noarch.rpm
