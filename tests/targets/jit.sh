#!/usr/bin/env bash
# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

# Run from any directory. Supply target architectures to cross-test via QEMU.
set -euo pipefail
cd "$(dirname "$0")/../.."
out=$(mktemp -d)
trap 'rm -rf -- "$out"' EXIT
sbcl --script abi/generate.lisp "$out"
cat >"$out/emit.lisp" <<'LISP'
(load (second sb-ext:*posix-argv*))
(load "compiler/core.lisp")
(load "compiler/template.lisp")
(unless (equal "x86_64" (third sb-ext:*posix-argv*))
  (load (format nil "compiler/template-~A.lisp" (third sb-ext:*posix-argv*))))
(with-open-file (stream (fourth sb-ext:*posix-argv*) :direction :output :element-type '(unsigned-byte 8))
  (write-sequence (egcl.abi::emit-baseline 1 1 1 2 '((1 :copy 1 0) (2 :return 1))) stream))
LISP
if (($# == 0)); then set -- "$(uname -m)"; fi
for arch in "$@"; do
    emitter=$arch
    emulator=$arch
    case $arch in
        aarch64) emitter=arm64 ;;
        powerpc64le|ppc64le) arch=powerpc64le; emitter=ppc64le; emulator=ppc64le ;;
        x86_64|s390x) ;;
        *) echo "Unknown architecture: $arch" >&2; exit 2 ;;
    esac
    obj=$out/$arch
    sbcl --script "$out/emit.lisp" "$out/abi.lisp" "$emitter" "$obj"
    target=$arch-unknown-linux-gnu
    options=()
    if [[ $(uname -m) != "$emulator" ]]; then
        linker=$arch-linux-gnu-gcc
        sysroot=/usr/$arch-linux-gnu
        if [[ $arch == aarch64 || $arch == powerpc64le ]]; then
            target=$arch-unknown-linux-musl
            linker=rust-lld
            options+=("CC_${target//-/_}=$arch-linux-gnu-gcc")
        elif [[ $arch == s390x && -n ${S390X_GNU_SYSROOT:-} ]]; then
            sysroot=$S390X_GNU_SYSROOT
            # Zig treats the release profile's --strip-debug as --strip-all.
            options+=("CARGO_PROFILE_RELEASE_STRIP=none")
            linker=$out/s390x-cc
            printf '%s\n' '#!/bin/sh' 'exec zig cc -target s390x-linux-gnu.2.34 -g "$@"' >"$linker"
            chmod +x "$linker"
        fi
        key=${target^^}
        key=${key//-/_}
        options+=("CARGO_TARGET_${key}_LINKER=$linker")
    fi
    binary=$(env "${options[@]}" cargo test --release --offline --locked --lib --target "$target" \
        --no-run --message-format=json-render-diagnostics |
        jq -r 'select(.executable != null) | .executable')
    export EGCL_JIT_OBJECT="$obj" EGCL_GDB_JIT=1
    args=(code::jit::tests::installed_object --ignored --exact)
    connect=()
    start="run ${args[*]}"
    if [[ $(uname -m) != "$emulator" ]]; then
        # A private Unix socket keeps the debugging stub off the network.
        timeout 60 "qemu-$emulator" -L "$sysroot" -g "$obj.sock" "$binary" "${args[@]}" &
        pid=$!
        for _ in {1..100}; do
            [[ -S $obj.sock ]] && break
            sleep 0.05
        done
        connect=(-ex "target remote $obj.sock")
        start='continue'
    fi
    # Stop after the copy, while both homes are live. The second window
    # installs the same Lisp name under its own unique linkage name.
    timeout 45 gdb -nx -q -batch -iex 'set debuginfod enabled off' "$binary" "${connect[@]}" \
        -ex 'set breakpoint pending on' -ex 'break jit-probe.lisp:3' -ex "$start" \
        -ex 'info args' -ex 'info locals' -ex 'bt 6' \
        -ex 'break eg2_d2_t1_v1' -ex continue -ex 'info address eg2_d1_t1_v1' \
        -ex continue >"$obj.live" 2>&1 || { cat "$obj.live"; exit 1; }
    if [[ $(uname -m) != "$emulator" ]]; then wait "$pid"; fi
    for match in 'X = 42' 'Y = 42' 'egcl_enter' 'Breakpoint 2,.*eg2_d2_t1_v1' \
                 'eg2_d1_t1_v1.*function' 'exited normally'; do
        grep -q "$match" "$obj.live" || { cat "$obj.live"; exit 1; }
    done
    llvm-dwarfdump --verify "$obj.elf"
    llvm-dwarfdump --debug-info --debug-frame --debug-line --debug-loclists "$obj.elf" >"$obj.dump"
    for tag in formal_parameter variable lexical_block subprogram; do
        grep -q "DW_TAG_$tag" "$obj.dump"
    done
    grep -q 'DW_CFA_def_cfa_register\|DW_CFA_def_cfa: .*+16' "$obj.dump"
    grep -q 'DW_OP_fbreg -16' "$obj.dump"
    gdb -nx -q -batch "$obj.elf" -ex "break 'MY-PKG::PROBE'" -ex 'info line jit-probe.lisp:3' >"$obj.gdb"
    grep -q 'Breakpoint 1 at' "$obj.gdb"
    grep -q 'Line 3 of' "$obj.gdb"
    echo "$arch JIT passed"
done
