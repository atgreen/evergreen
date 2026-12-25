#!/usr/bin/env bash
# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

# Cross-build a complete egcl for another Linux architecture on x86-64.
#   compiler/bootstrap/build-cross.sh s390x|aarch64|ppc64le|android|macos
# The target runtime is cross-compiled. Its cold image, core and bundled
# ASDF REPL are built by running that runtime under QEMU user emulation,
# with this host's SBCL as the compiler host. The result is
#   target/TRIPLE/release/egcl and build/TARGET/compiler.cold[.core].
#
# Requirements: SBCL, the rustup target TARGET-unknown-linux-gnu
# (powerpc64le-unknown-linux-gnu for ppc64le),
# qemu-user-static with binfmt for TARGET, and a cross toolchain:
#   Fedora: gcc-TARGET-linux-gnu and sysroot-TARGET-fc44-glibc. libgcc_s
#     is fetched with dnf download unless EGCL_<TARGET>_LIBGCC names it.
#   Debian/Ubuntu: gcc-TARGET-linux-gnu and libgcc-s1-TARGET-cross
#     (libgcc-s1-arm64-cross for aarch64; gcc-powerpc64le-linux-gnu and
#     libgcc-s1-ppc64el-cross for ppc64le).
# EGCL_<TARGET>_SYSROOT overrides the Fedora sysroot, for example
# EGCL_S390X_SYSROOT, EGCL_AARCH64_SYSROOT or EGCL_PPC64LE_SYSROOT.
#
# android builds a static bionic AArch64 egcl for API 28 and later, as
# target/aarch64-linux-android/release/egcl. It needs the rustup target
# aarch64-linux-android and an Android NDK, named by ANDROID_NDK_HOME
# or ANDROID_NDK_LATEST_HOME. A static executable needs no sysroot
# under QEMU.
#
# macos is not a cross build: on an Apple silicon Mac it builds
# target/aarch64-apple-darwin/release/egcl natively, with Homebrew's SBCL.
set -euo pipefail
cd "$(dirname "$0")/../.."
root=$PWD
target=${1:-}
case "$target" in
    s390x)
        loader=ld64.so.1
        template=(template-s390x)
        resident=(select select-s390x regalloc live assign assigned-s390x osr osr-s390x)
        ;;
    aarch64|android|macos)
        loader=ld-linux-aarch64.so.1
        template=(template-arm64)
        # AArch64 has T1 only, so the image carries no optimizing tier.
        resident=(select regalloc live assign)
        ;;
    ppc64le)
        loader=ld64.so.2
        template=(template-ppc64le)
        # ppc64le has T1 only, so the image carries no optimizing tier.
        resident=(select regalloc live assign)
        ;;
    *) echo "usage: $0 s390x|aarch64|ppc64le|android|macos" >&2; exit 2 ;;
esac
arch=$target os=linux
# Rust and GNU spell ppc64le as powerpc64le; Fedora keeps ppc64le.
gnu=$target
[[ $target == ppc64le ]] && gnu=powerpc64le
triple=$gnu-unknown-linux-gnu
linker=$gnu-linux-gnu-gcc
if [[ $target == android ]]; then
    arch=aarch64 os=android
    triple=aarch64-linux-android
    ndk=${ANDROID_NDK_HOME:-${ANDROID_NDK_LATEST_HOME:-}}
    [[ -d $ndk ]] || { echo "Set ANDROID_NDK_HOME to an Android NDK." >&2; exit 2; }
    linker=$ndk/toolchains/llvm/prebuilt/linux-x86_64/bin/aarch64-linux-android28-clang
fi
if [[ $target == macos ]]; then
    arch=aarch64 os=darwin
    triple=aarch64-apple-darwin
    [[ $(uname -s) == Darwin && $(uname -m) == arm64 ]] || { echo "macos builds run on an Apple silicon Mac." >&2; exit 2; }
fi
env_name=${target^^}
sysroot_var=EGCL_${env_name}_SYSROOT
libgcc_var=EGCL_${env_name}_LIBGCC
sysroot=${!sysroot_var:-/usr/$target-redhat-linux/sys-root/fc44}
upper=${triple^^}
upper=${upper//-/_}
cross=$root/build/cross/$target
if [[ $target == macos ]]; then
    # Native: no QEMU, and the system linker.
    qroot=
    rustflags=
    linker=cc
elif [[ $(uname -m) != x86_64 ]]; then
    echo "Cross builds run on x86-64 Linux." >&2; exit 2
elif ! command -v "$linker" >/dev/null; then
    echo "Missing $linker." >&2; exit 2
elif [[ $target == android ]]; then
    # Static bionic: QEMU needs no library root.
    qroot=
    rustflags="-C target-feature=+crt-static"
elif [[ -z ${!sysroot_var:-} && -e /usr/$gnu-linux-gnu/lib/$loader ]]; then
    # Debian and Ubuntu: the cross gcc and libgcc packages install a
    # multiarch root that QEMU can use directly.
    qroot=/usr/$gnu-linux-gnu
    rustflags=
else
    # Fedora: the sysroot keeps libraries under usr/, and libgcc_s comes
    # separately. Assemble a QEMU root from both.
    # ppc64le keeps its loader in usr/lib64.
    [[ -e $sysroot/usr/lib/$loader || -e $sysroot/usr/lib64/$loader ]] || { echo "Missing $target sysroot at $sysroot." >&2; exit 2; }
    libgcc=${!libgcc_var:-$cross/libgcc}
    if [[ ! -e $libgcc/libgcc_s.so.1 ]]; then
        mkdir -p "$cross/rpm" "$libgcc"
        (cd "$cross/rpm" && dnf download -q --forcearch="$target" libgcc)
        (cd "$cross/rpm" && rpm2cpio ./libgcc-*."$target".rpm | cpio -idm --quiet)
        # s390x and ppc64le ship it in usr/lib64, aarch64 in lib64.
        find "$cross/rpm" -name 'libgcc_s*' -exec cp -a -t "$libgcc" {} +
        ln -sf libgcc_s.so.1 "$libgcc/libgcc_s.so"
    fi
    qroot=$cross/root
    rm -rf "$qroot"
    mkdir -p "$qroot/lib" "$qroot/lib64"
    ln -s "$sysroot/usr" "$qroot/usr"
    for dir in lib lib64; do
        for file in "$sysroot/usr/$dir"/*; do ln -sf "$file" "$qroot/$dir/"; done
    done
    cp -a "$libgcc"/libgcc_s* "$qroot/lib64/"
    rustflags="-C link-arg=--sysroot=$sysroot -L $libgcc"
fi
export QEMU_LD_PREFIX=$qroot

env "CARGO_TARGET_${upper}_LINKER=$linker" RUSTFLAGS="$rustflags" \
    cargo build --release --locked --offline --target "$triple" --bin egcl-bootstrap
bin=$root/target/$triple/release/egcl-bootstrap
"$bin" --version >/dev/null

# The same unit as build-cold.sh, with the target's T1 templates and
# resident tiers, and the target named before the compiler loads.
image=$root/build/$target/compiler.cold
mkdir -p "$(dirname "$image")"
out=$(mktemp -d "$(dirname "$image")/.egcl-build.XXXXXXXX")
trap 'rm -rf -- "$out"' EXIT
sbcl --noinform --no-sysinit --no-userinit --script abi/generate.lisp "$out"
printf '(setf egcl.abi::*target-architecture* :%s egcl.abi::*target-os* :%s)\n' \
    "$arch" "$os" >>"$out/abi.lisp"
files=()
for f in "${template[@]}"; do files+=("compiler/$f.lisp"); done
cat "$out/abi.lisp" compiler/{core,template}.lisp "${files[@]}" \
    compiler/bootstrap/{world,literals,reader,expand,environment,places,cltl2}.lisp \
    compiler/bootstrap/{structures,control,loop,generics,conditions,packages,metadata}.lisp \
    compiler/front.lisp >"$out/base.lisp"
files=()
for f in facts cfg pruned loops ranges "${resident[@]}"; do files+=("compiler/$f.lisp"); done
cat "$out/base.lisp" "${files[@]}" compiler/bootstrap/{helpers,diagnostics,resident,fasl}.lisp >"$out/resident.lisp"
sbcl --noinform --no-sysinit --no-userinit --script compiler/bootstrap/embed.lisp \
    "$out/resident.lisp" >"$out/libraries.lisp"
cat "$out/base.lisp" "$out/libraries.lisp" compiler/repl.lisp \
    compiler/bootstrap/{helpers,diagnostics,cold,resident,fasl}.lisp >"$out/unit.lisp"
"$bin" --build-cold "$out/unit.lisp" "$out/image"
# On a Mac, a crash reruns the step under lldb to show where it failed.
diagnose() {
    local status=$?
    if [[ $target == macos ]] && ((status > 128)) && command -v lldb >/dev/null; then
        lldb --batch -o run -k 'bt 40' -k 'register read' \
            -k 'disassemble -s $pc-64 -c 32' -k 'image lookup -a $pc' -k 'memory region $pc' \
            -k quit -- "$@" || true
    fi
    exit "$status"
}
env -i PATH=/nonexistent QEMU_LD_PREFIX="$qroot" "$bin" --dump-core "$out/image" "$out/core" ||
    diagnose "$bin" --dump-core "$out/image" "$out/core"
mv -f -- "$out/image" "$image"
mv -f -- "$out/core" "$image.core"

# Bundle ASDF exactly as build-cold.sh --bundle does.
work=$(mktemp -d "$root/target/$triple/release/.asdf-repl.XXXXXXXX")
trap 'rm -rf -- "$out" "$work"' EXIT
cat lisp/asdf.lisp lisp/gray-streams.lisp lisp/ffi.lisp lisp/posix.lisp lisp/sockets.lisp lisp/process.lisp lisp/profile.lisp lisp/terminal.lisp lisp/width-table.lisp lisp/port-extensions.lisp lisp/concurrency.lisp lisp/mop-protocol.lisp lisp/macroexpand-all.lisp compiler/bootstrap/asdf-repl.lisp >"$work/repl.lisp"
(
    cd "$work"
    env -i PATH=/nonexistent HOME="$work" QEMU_LD_PREFIX="$qroot" EGCL_T1_HEAT=0 \
        "$bin" --cold-file "$image" repl.lisp
    [[ $(tail -c 8 egcl-asdf) == EGCLAPP1 ]]
    printf EGCLREP1 | dd of=egcl-asdf bs=1 seek="$(($(wc -c <egcl-asdf) - 8))" \
        conv=notrunc status=none
    mv -f egcl-asdf "$root/target/$triple/release/egcl"
)
echo "Built target/$triple/release/egcl"
