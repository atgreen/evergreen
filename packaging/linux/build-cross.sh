#!/usr/bin/env bash
# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

# Package a cross-built egcl as a .deb and a binary .rpm for the target,
# and as egcl-target-TARGET-linux for x86-64 hosts, which runs it under
# QEMU through the egcl-TARGET-linux command.
#   compiler/bootstrap/build-cross.sh s390x|aarch64|ppc64le|android
#   packaging/linux/build-cross.sh s390x|aarch64|ppc64le|android
# Android devices get a tarball per language. The x86-64 host package
# includes all three Android executables and their QEMU launchers.
# The packages land in target/packages. The executable is installed as
# built: its appended image must not be stripped.
set -euo pipefail
cd "$(dirname "$0")/../.."
target=${1:-}
case "$target" in
    s390x) deb_arch=s390x loader=ld64.so.1 ;;
    aarch64) deb_arch=arm64 loader=ld-linux-aarch64.so.1 ;;
    ppc64le) deb_arch=ppc64el loader=ld64.so.2 ;;
    android) ;;
    *) echo "usage: $0 s390x|aarch64|ppc64le|android" >&2; exit 2 ;;
esac
# Rust and GNU spell ppc64le as powerpc64le; RPM and QEMU keep ppc64le.
gnu=$target
[[ $target == ppc64le ]] && gnu=powerpc64le
triple=$gnu-unknown-linux-gnu
rpm_arch=$target
name=$target-linux
if [[ $target == android ]]; then
    triple=aarch64-linux-android
    name=aarch64-android
fi
bin=target/$triple/release/egcl
[[ -f $bin ]] || { echo "Build $bin with compiler/bootstrap/build-cross.sh $target first." >&2; exit 2; }
[[ $(tail -c 8 "$bin") == EGCLREP1 ]] || { echo "$bin has no bundled REPL image." >&2; exit 2; }
source packaging/linux/version.sh
out=$PWD/target/packages
mkdir -p "$out"
tmp=$(mktemp -d "$out/.stage.XXXXXXXX")
trap 'rm -rf -- "$tmp"' EXIT

if [[ $target == android ]]; then
    ndk=${ANDROID_NDK_HOME:-${ANDROID_NDK_LATEST_HOME:-}}
    [[ -f $ndk/NOTICE ]] || { echo "Set ANDROID_NDK_HOME to the NDK that built $bin." >&2; exit 2; }
    native=()
    for language in egcl egscm egclj; do
        exe=${bin%/*}/$language
        if [[ $language != egcl && $(tail -c 8 "$exe") != EGCLLNG1 ]]; then
            echo "Missing Android language image in $exe. Run make android." >&2
            exit 2
        fi
        archive=$language-$name
        dest=$tmp/$archive
        install -Dm755 "$exe" "$dest/$language"
        install -m644 LICENSE LICENSE.classpath-exception lisp/UNICODE-LICENSE.txt "$ndk/NOTICE" "$dest/"
        case $language in
            egscm) install -m644 languages/scheme/srfi/SRFI-NOTICES.txt examples/scheme/{escape,srfi}.scm "$dest/" ;;
            egclj) install -m644 examples/clojure/{vector,histogram}.clj "$dest/" ;;
        esac
        tarball=$out/$archive-$version.tar.gz
        tar --owner=0 --group=0 -czf "$tarball" -C "$tmp" "$archive"
        native+=("$tarball")
    done
else
    # Require the newest glibc symbol imported by either executable.
    ctl=$(dirname "$bin")/egclctl
    glibc=$(readelf --version-info "$bin" "$ctl" | grep -oE 'GLIBC_[0-9.]+' | sort -Vu | tail -1)
    [[ $glibc ]]

    # Debian package. Without dpkg-deb, assemble the same ar archive.
    deb=$tmp/deb
    install -Dm755 "$bin" "$deb/usr/bin/egcl"
    install -Dm755 "$ctl" "$deb/usr/bin/egclctl"
    install -Dm644 packaging/linux/egclctl.1 "$deb/usr/share/man/man1/egclctl.1"
    gzip -9n "$deb/usr/share/man/man1/egclctl.1"
    install -Dm644 -t "$deb/usr/share/common-lisp/source/egcl-embed" \
        lib/egcl-embed/{egcl-embed-asdf.asd,asdf-integration.lisp}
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
Description: Evergreen Common Lisp
 Native Common Lisp compiler and REPL with ASDF, UIOP and the egclctl diagnostic client.
 This build is intended for use with trusted code.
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
    cp -f "$bin" "$ctl" LICENSE LICENSE.classpath-exception "$tmp/rpm/SOURCES/"
    cp -f "$deb/usr/share/man/man1/egclctl.1.gz" "$tmp/rpm/SOURCES/"
    cp lib/egcl-embed/{egcl-embed-asdf.asd,asdf-integration.lisp} "$tmp/rpm/SOURCES/"
    sed -e "s/@VERSION@/$version/" -e "s/@ARCH@/$rpm_arch/" \
        packaging/linux/egcl-prebuilt.spec >"$tmp/rpm/egcl.spec"
    rpmbuild -bb --quiet --target "$rpm_arch" --define "_topdir $tmp/rpm" "$tmp/rpm/egcl.spec"
    mv -f "$tmp"/rpm/RPMS/"$rpm_arch"/*.rpm "$out/"

    native=("$debfile" "$out"/egcl-"${version}"*."$rpm_arch".rpm)
fi

# The x86-64 target package: the executable, the libraries its loader
# needs from the cross root, and the launcher. lib64 points at lib so
# both Fedora's and Debian's loader search paths find them.
if [[ $target == android ]]; then
    libs=
elif [[ -e /usr/$gnu-linux-gnu/lib/$loader ]]; then
    libs=/usr/$gnu-linux-gnu/lib
else
    libs=build/cross/$target/root/lib64
fi
libs=${EGCL_CROSS_LIBS:-$libs}
stage=$tmp/stage
dir=$stage/usr/libexec/egcl/$name
install -Dm755 "$bin" "$dir/egcl"
interp=$(readelf -l "$bin" | sed -n 's/.*interpreter: \(.*\)]/\1/p')
# A static executable has neither an interpreter nor a sysroot.
if [[ $interp ]]; then
    mkdir -p "$dir/sysroot/lib"
    ln -s lib "$dir/sysroot/lib64"
fi
for lib in ${interp:+"${interp##*/}"} $(readelf -d "$bin" | sed -n 's/.*NEEDED.*\[\(.*\)\]/\1/p'); do
    found=
    for d in "$libs" "${libs%/lib64}/lib" "${libs%/lib}/lib64"; do
        if [[ -e $d/$lib ]]; then found=$d/$lib; break; fi
    done
    [[ $found ]] || { echo "Missing $lib for the $name sysroot in $libs." >&2; exit 2; }
    cp -L "$found" "$dir/sysroot/lib/$lib"
done
install -Dm755 packaging/linux/egcl-cross "$stage/usr/bin/egcl-$name"
if [[ $target == android ]]; then
    for language in egscm egclj; do
        install -Dm755 "${bin%/*}/$language" "$dir/$language"
        install -Dm755 packaging/linux/egcl-cross "$stage/usr/bin/$language-$name"
    done
    # The APK builders run on the host. Keep the example and documentation
    # in their source layout so the instructions work in a writable copy.
    install -Dm755 -t "$dir/packaging/android" packaging/android/{egcl-android-new,build-apk.py}
    install -Dm644 packaging/android/README.md "$dir/packaging/android/README.md"
    install -Dm644 -t "$dir/packaging/android/templates" packaging/android/templates/{Makefile,README.md,*.lisp,gitignore.in}
    install -Dm644 -t "$dir/lib/egcl-apk" lib/egcl-apk/{*.asd,*.lisp,README.md,ocicl.csv}
    install -Dm644 -t "$dir/examples/android-egl" examples/android-egl/*.asd
    install -Dm644 -t "$dir/examples/android-egl/assets" examples/android-egl/assets/*.lisp
    ln -s "../libexec/egcl/$name/packaging/android/egcl-android-new" "$stage/usr/bin/egcl-android-new"

    # Static bionic from the NDK, which names its licences in NOTICE.
    install -Dm644 -t "$stage/usr/share/licenses/egcl-target-$name" "$ndk/NOTICE" \
        lisp/UNICODE-LICENSE.txt languages/scheme/srfi/SRFI-NOTICES.txt
    license='GPL-3.0-or-later WITH Classpath-exception-2.0 AND BSD-2-Clause AND BSD-3-Clause AND MIT AND LicenseRef-Fedora-Public-Domain'
    libraries='statically linked with bionic'
    python_dep=", python3"
    languages=" Includes the egscm-$name and egclj-$name commands."
    qemu_arch=aarch64
else
    license='GPL-3.0-or-later WITH Classpath-exception-2.0 AND LGPL-2.1-or-later AND GPL-3.0-or-later WITH GCC-exception-3.1'
    libraries='with the glibc and libgcc libraries it needs'
    python_dep=
    languages=
    qemu_arch=$target
fi
install -Dm644 LICENSE "$stage/usr/share/licenses/egcl-target-$name/LICENSE"
install -Dm644 LICENSE.classpath-exception \
    "$stage/usr/share/licenses/egcl-target-$name/LICENSE.classpath-exception"

tdeb=$tmp/tdeb
mkdir -p "$tdeb/DEBIAN" "$tdeb/usr/share/doc/egcl-target-$name"
cp -a "$stage/usr/bin" "$stage/usr/libexec" "$tdeb/usr/"
cp "$stage/usr/share/licenses/egcl-target-$name"/* "$tdeb/usr/share/doc/egcl-target-$name/"
cat >"$tdeb/DEBIAN/control" <<CONTROL
Package: egcl-target-$name
Version: $version-1
Architecture: amd64
Section: lisp
Priority: optional
Maintainer: Anthony Green <green@moxielogic.com>
Homepage: https://github.com/atgreen/evergreen
Depends: qemu-user | qemu-user-static$python_dep
Description: Evergreen Common Lisp for $name, run under QEMU
 The $name build of the Evergreen Common Lisp,
 with ASDF and UIOP bundled. The egcl-$name command runs it under QEMU
 user-mode emulation.$languages This build is intended for trusted code.
CONTROL
tdebfile=$out/egcl-target-${name}_${version}-1_amd64.deb
if command -v dpkg-deb >/dev/null; then
    dpkg-deb --root-owner-group --build "$tdeb" "$tdebfile"
else
    mkdir -p "$tmp/tar"
    (cd "$tdeb/DEBIAN" && tar --owner=0 --group=0 -czf "$tmp/tar/control.tar.gz" ./control)
    (cd "$tdeb" && tar --owner=0 --group=0 --exclude=./DEBIAN -czf "$tmp/tar/data.tar.gz" ./usr)
    printf '2.0\n' >"$tmp/tar/debian-binary"
    rm -f "$tdebfile"
    (cd "$tmp/tar" && ar rc "$tdebfile" debian-binary control.tar.gz data.tar.gz)
fi

mkdir -p "$tmp/trpm/SOURCES"
tar --owner=0 --group=0 -cf "$tmp/trpm/SOURCES/stage.tar" -C "$stage" usr
sed -e "s/@VERSION@/$version/" -e "s/@TARGET@/$name/g" -e "s/@ARCH@/$qemu_arch/g" \
    -e "s/@LICENSE@/$license/" -e "s/@LIBRARIES@/$libraries/" \
    packaging/linux/egcl-target.spec >"$tmp/trpm/egcl-target.spec"
rpmbuild -bb --quiet --target x86_64 --define "_topdir $tmp/trpm" "$tmp/trpm/egcl-target.spec"
mv -f "$tmp"/trpm/RPMS/x86_64/*.rpm "$out/"
ls -1 "${native[@]}" "$tdebfile" \
    "$out"/egcl-target-"$name"-"${version}"*.x86_64.rpm
