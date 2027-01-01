#!/usr/bin/env bash
# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

# Cross-build a complete egcl for another Linux architecture on x86-64.
#   compiler/bootstrap/build-cross.sh s390x|aarch64|ppc64le|android
# The target runtime is cross-compiled. This host's runtime compiles the
# cold image for the target (EGCL_COLD_TARGET), with SBCL as the compiler
# host, which takes seconds where the target runtime under QEMU takes
# minutes. Only the core dump and the bundled ASDF REPL, which run the
# target's own code, use QEMU user emulation. The result is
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
# Without binfmt, set EGCL_CROSS_RUNNER to the absolute path of the QEMU
# user emulator, such as /usr/bin/qemu-ppc64le-static.
#
# android builds a static bionic AArch64 egcl for API 28 and later, as
# target/aarch64-linux-android/release/egcl. It needs the rustup target
# aarch64-linux-android and an Android NDK, named by ANDROID_NDK_HOME
# or ANDROID_NDK_LATEST_HOME. A static executable needs no sysroot
# under QEMU.
set -euo pipefail
cd "$(dirname "$0")/../.."
root=$PWD
target=${1:-}
case "$target" in
    s390x)
        loader=ld64.so.1
        template=(template-risc template-s390x)
        resident=(select regalloc live assign assigned rewrites assigned-s390x osr)
        ;;
    aarch64|android)
        loader=ld-linux-aarch64.so.1
        template=(template-risc template-arm64)
        resident=(select regalloc live assign assigned rewrites assigned-risc assigned-aarch64 osr)
        ;;
    ppc64le)
        loader=ld64.so.2
        template=(template-risc template-ppc64le)
        # ppc64le has T1 only, so the image carries no optimizing tier.
        resident=(select regalloc live assign)
        ;;
    *) echo "usage: $0 s390x|aarch64|ppc64le|android" >&2; exit 2 ;;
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
env_name=${target^^}
sysroot_var=EGCL_${env_name}_SYSROOT
libgcc_var=EGCL_${env_name}_LIBGCC
sysroot=${!sysroot_var:-/usr/$target-redhat-linux/sys-root/fc44}
[[ $(uname -m) == x86_64 ]] || { echo "Cross builds run on x86-64 Linux." >&2; exit 2; }
command -v "$linker" >/dev/null || { echo "Missing $linker." >&2; exit 2; }
upper=${triple^^}
upper=${upper//-/_}
cross=$root/build/cross/$target
if [[ $target == android ]]; then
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
run=(${EGCL_CROSS_RUNNER:+"$EGCL_CROSS_RUNNER"})

bins=(--bin egcl-bootstrap)
if [[ $os == linux ]]; then bins+=(--bin egclctl); fi
env "CARGO_TARGET_${upper}_LINKER=$linker" RUSTFLAGS="$rustflags" \
    cargo build --release --locked --offline --target "$triple" "${bins[@]}"
bin=$root/target/$triple/release/egcl-bootstrap
"${run[@]}" "$bin" --version >/dev/null
# The host's compiler, from the same sources.
cargo build --release --locked --offline --bin egcl-bootstrap
host=$root/target/release/egcl-bootstrap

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
EGCL_COLD_TARGET=$arch "$host" --build-cold "$out/unit.lisp" "$out/image"
env -i PATH=/nonexistent QEMU_LD_PREFIX="$qroot" "${run[@]}" "$bin" --dump-core "$out/image" "$out/core"
mv -f -- "$out/image" "$image"
mv -f -- "$out/core" "$image.core"

# Bundle ASDF exactly as build-cold.sh --bundle does.
work=$(mktemp -d "$root/target/$triple/release/.asdf-repl.XXXXXXXX")
trap 'rm -rf -- "$out" "$work"' EXIT
cat lisp/asdf.lisp lisp/gray-streams.lisp lisp/ffi.lisp lisp/posix.lisp lisp/sockets.lisp lisp/process.lisp lisp/profile.lisp lisp/terminal.lisp lisp/width-table.lisp lisp/port-extensions.lisp lisp/concurrency.lisp lisp/mop-protocol.lisp lisp/macroexpand-all.lisp compiler/bootstrap/asdf-repl.lisp >"$work/repl.lisp"
(
    cd "$work"
    env -i PATH=/nonexistent HOME="$work" QEMU_LD_PREFIX="$qroot" EGCL_T1_HEAT=0 \
        "${run[@]}" "$bin" --cold-file "$image" repl.lisp
    [[ $(tail -c 8 egcl-asdf) == EGCLAPP1 ]]
    printf EGCLREP1 | dd of=egcl-asdf bs=1 seek="$(($(stat -c %s egcl-asdf) - 8))" \
        conv=notrunc,fsync status=none
    mv -f egcl-asdf "$root/target/$triple/release/egcl"
)
echo "Built target/$triple/release/egcl"
