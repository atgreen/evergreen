#!/usr/bin/env bash
# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

# Cross-build a complete egcl for another Linux architecture on x86-64.
#   compiler/bootstrap/build-cross.sh s390x
# The target runtime is cross-compiled. Its cold image, core and bundled
# ASDF REPL are built by running that runtime under QEMU user emulation,
# with this host's SBCL as the compiler host. The result is
#   target/TRIPLE/release/egcl and build/TARGET/compiler.cold[.core].
#
# Requirements for s390x: SBCL, rustup target s390x-unknown-linux-gnu,
# qemu-user-static with binfmt for s390x, and a cross toolchain:
#   Fedora: gcc-s390x-linux-gnu and sysroot-s390x-fc44-glibc. libgcc_s
#     is fetched with dnf download unless EGCL_S390X_LIBGCC names it.
#   Debian/Ubuntu: gcc-s390x-linux-gnu and libgcc-s1-s390x-cross.
set -euo pipefail
cd "$(dirname "$0")/../.."
root=$PWD
target=${1:-}
case "$target" in
    s390x)
        triple=s390x-unknown-linux-gnu
        sysroot=${EGCL_S390X_SYSROOT:-/usr/s390x-redhat-linux/sys-root/fc44}
        linker=s390x-linux-gnu-gcc
        loader=ld64.so.1
        template=(template-s390x)
        resident=(select select-s390x regalloc live assign assigned-s390x osr osr-s390x)
        ;;
    *) echo "usage: $0 s390x" >&2; exit 2 ;;
esac
[[ $(uname -m) == x86_64 ]] || { echo "Cross builds run on x86-64 Linux." >&2; exit 2; }
command -v "$linker" >/dev/null || { echo "Missing $linker." >&2; exit 2; }
upper=${triple^^}
upper=${upper//-/_}
cross=$root/build/cross/$target
if [[ -z ${EGCL_S390X_SYSROOT:-} && -e /usr/s390x-linux-gnu/lib/$loader ]]; then
    # Debian and Ubuntu: gcc-s390x-linux-gnu and libgcc-s1-s390x-cross
    # install a multiarch root that QEMU can use directly.
    qroot=/usr/s390x-linux-gnu
    rustflags=
else
    # Fedora: the sysroot keeps libraries under usr/, and libgcc_s comes
    # separately. Assemble a QEMU root from both.
    [[ -e $sysroot/usr/lib/$loader ]] || { echo "Missing $target sysroot at $sysroot." >&2; exit 2; }
    libgcc=${EGCL_S390X_LIBGCC:-$cross/libgcc}
    if [[ ! -e $libgcc/libgcc_s.so.1 ]]; then
        mkdir -p "$cross/rpm" "$libgcc"
        (cd "$cross/rpm" && dnf download -q --forcearch="$target" libgcc)
        (cd "$cross/rpm" && rpm2cpio ./libgcc-*."$target".rpm | cpio -idm --quiet)
        cp -a "$cross"/rpm/usr/lib64/libgcc_s* "$libgcc/"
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
printf '(setf egcl.abi::*target-architecture* :%s)\n' "$target" >>"$out/abi.lisp"
files=()
for f in "${template[@]}"; do files+=("compiler/$f.lisp"); done
cat "$out/abi.lisp" compiler/{core,template}.lisp "${files[@]}" \
    compiler/bootstrap/{world,literals,reader,expand,environment,places,cltl2}.lisp \
    compiler/bootstrap/{structures,control,loop,generics,conditions,packages,metadata}.lisp \
    compiler/front.lisp >"$out/base.lisp"
files=()
for f in facts cfg pruned loops ranges "${resident[@]}"; do files+=("compiler/$f.lisp"); done
cat "$out/base.lisp" "${files[@]}" compiler/bootstrap/{helpers,resident,fasl}.lisp >"$out/resident.lisp"
sbcl --noinform --no-sysinit --no-userinit --script compiler/bootstrap/embed.lisp \
    "$out/resident.lisp" >"$out/libraries.lisp"
cat "$out/base.lisp" "$out/libraries.lisp" compiler/repl.lisp \
    compiler/bootstrap/{helpers,cold,resident,fasl}.lisp >"$out/unit.lisp"
"$bin" --build-cold "$out/unit.lisp" "$out/image"
env -i PATH=/nonexistent QEMU_LD_PREFIX="$qroot" "$bin" --dump-core "$out/image" "$out/core"
mv -f -- "$out/image" "$image"
mv -f -- "$out/core" "$image.core"

# Bundle ASDF exactly as build-cold.sh --bundle does.
work=$(mktemp -d "$root/target/$triple/release/.asdf-repl.XXXXXXXX")
trap 'rm -rf -- "$out" "$work"' EXIT
cat lisp/asdf.lisp compiler/bootstrap/asdf-repl.lisp >"$work/repl.lisp"
(
    cd "$work"
    env -i PATH=/nonexistent HOME="$work" QEMU_LD_PREFIX="$qroot" EGCL_T1_HEAT=0 \
        "$bin" --cold-file "$image" repl.lisp
    [[ $(tail -c 8 egcl-asdf) == EGCLAPP1 ]]
    printf EGCLREP1 | dd of=egcl-asdf bs=1 seek="$(($(stat -c %s egcl-asdf) - 8))" \
        conv=notrunc,fsync status=none
    mv -f egcl-asdf "$root/target/$triple/release/egcl"
)
echo "Built target/$triple/release/egcl"
