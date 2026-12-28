#!/usr/bin/env bash
# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

set -euo pipefail
cd "$(dirname "$0")"
out=$(mktemp -d)
trap 'rm -rf -- "$out"' EXIT
host=$(rustc -vV | sed -n 's/^host: //p')
linker=$(rustc --print sysroot)/lib/rustlib/$host/bin/rust-lld
sbcl --script ../../abi/generate.lisp "$out"
# Optional native Linux AArch64 execution. Only send the specific test
# binaries and raw units. Compile feedback locally from the native batch.
run_arm() {
    local binary=$1
    shift
    if [[ -n ${EGCL_ARM_SSH:-} ]]; then
        local options=(-o BatchMode=yes -o ConnectTimeout=10)
        if [[ -n ${EGCL_ARM_KNOWN_HOSTS:-} ]]; then
            options+=(-o "UserKnownHostsFile=$EGCL_ARM_KNOWN_HOSTS")
        fi
        (
            cd "$out"
            if [[ $binary == moving ]]; then
                tar -cf - moving unit*.maps unit*.text
            else
                tar -cf - "$binary"
            fi
        ) |
            ssh "${options[@]}" -- "$EGCL_ARM_SSH" 'set -eu
                test "$(uname -sm)" = "Linux aarch64"
                test "$(getconf PAGESIZE)" = 4096
                umask 077
                dir=$(mktemp -d "$HOME/.egcl-test.XXXXXXXX")
                trap '\''rm -rf -- "$dir"'\'' EXIT
                cd "$dir"
                tar -xf -
                ' "./$binary" "$@"
    elif [[ $(uname -m) == aarch64 ]]; then
        (cd "$out" && "./$binary" "$@")
    else
        (cd "$out" && qemu-aarch64 "./$binary" "$@")
    fi
}
# Optional native Linux s390x execution, as for AArch64. Each run unpacks
# into a fresh directory below EGCL_S390X_DIR on the remote host.
run_s390x() {
    local binary=$1
    shift
    if [[ -n ${EGCL_S390X_SSH:-} ]]; then
        # Relative to the remote home directory.
        local base=${EGCL_S390X_DIR:-eg2-s390x}
        if [[ ! $base =~ ^[A-Za-z0-9._/-]+$ ]]; then
            echo "EGCL_S390X_DIR must be a plain path: $base" >&2
            return 2
        fi
        local options=(-o BatchMode=yes -o ConnectTimeout=10)
        if [[ -n ${EGCL_S390X_KNOWN_HOSTS:-} ]]; then
            options+=(-o "UserKnownHostsFile=$EGCL_S390X_KNOWN_HOSTS")
        fi
        (cd "$out" && tar -cf - "$binary") |
            ssh "${options[@]}" -- "$EGCL_S390X_SSH" 'set -eu
                test "$(uname -sm)" = "Linux s390x"
                cd
                mkdir -p '"$base"'
                umask 077
                dir=$(mktemp -d "$HOME/'"$base"'/.egcl-test.XXXXXXXX")
                trap '\''rm -rf -- "$dir"'\'' EXIT
                cd "$dir"
                tar -xf -
                ' "./$binary" "$@" '; true' # never exec: keep the EXIT trap
    elif [[ $(uname -m) == s390x ]]; then
        (cd "$out" && "./$binary" "$@")
    else
        (cd "$out" && qemu-s390x "./$binary" "$@")
    fi
}
targets=(x86_64 aarch64)
direct=()
if [[ ${1:-} == --linux-x64-only ]]; then
    targets=(x86_64)
elif [[ ${1:-} == --s390x ]]; then
    targets=(s390x)
elif [[ ${1:-} == --arm-direct ]]; then
    targets=()
    direct=(--arm-direct)
elif (( $# )); then
    echo "usage: $0 [--linux-x64-only | --s390x | --arm-direct]" >&2
    exit 2
fi
for target in "${targets[@]}"; do
    for unit in "$target" "callee-$target" "../../runtime/src/entry-$target"; do
        clang --target="$target-linux-gnu" -I"$out" -include abi.h -gdwarf-5 -c "$unit.S" -o "$out/${unit##*/}.o"
    done
    clang --target="$target-linux-gnu" -c names.S -o "$out/names.o"
    rustc --crate-type lib --emit=obj --target "$target-unknown-linux-gnu" \
        -C panic=abort -C debuginfo=2 -C force-frame-pointers=yes -C force-unwind-tables=yes -O stack.rs -o "$out/stack.o"
    "$linker" -flavor gnu -static -e _start "$out/$target.o" "$out/callee-$target.o" "$out/entry-$target.o" "$out/stack.o" "$out/names.o" -o "$out/$target"
    llvm-dwarfdump --verify "$out/$target"
    gdb -nx -batch -ex "file $out/$target" -ex "info line callback_sp" -ex "break 'MY-PKG::FOO'" -ex "info address eg2_d42_t1_v3" > "$out/lines"
    grep -q "Line .*\.S" "$out/lines"
    grep -q "Breakpoint 1 at" "$out/lines"
    grep -q "eg2_d42_t1_v3.*function" "$out/lines"
    if [[ $target == aarch64 ]]; then
        run_arm aarch64
    elif [[ $target == s390x ]]; then
        run_s390x s390x
        sbcl --script list-s390x.lisp "$out/abi.lisp" "$out"
        clang --target=s390x-linux-gnu -I"$out" -c list-s390x.S -o "$out/list.o"
        "$linker" -flavor gnu -static -e _start "$out/list.o" -o "$out/list"
        run_s390x list
        echo "s390x assigned list reads, branches and numeric fallback passed"
    elif [[ $(uname -m) == "$target" ]]; then
        "$out/$target"
    else
        "qemu-$target" "$out/$target"
    fi
    echo "$target register and stack probe passed"
done
if [[ ${1:-} == --linux-x64-only || ${1:-} == --s390x ]]; then exit 0; fi
sbcl --script assigned.lisp "$out/abi.lisp" "$out/bodies.s" "$out" "${direct[@]}"
if (( ! ${#direct[@]} )); then
    clang --target=aarch64-linux-gnu -c "$out/bodies.s" -o "$out/bodies.o"
    clang --target=aarch64-linux-gnu -I"$out" -c assigned-aarch64.S -o "$out/assigned.o"
    "$linker" -flavor gnu -static -e _start "$out/assigned.o" "$out/bodies.o" -o "$out/assigned"
    run_arm assigned
    echo "AArch64 assigned arithmetic, managed call and recovery probes passed"
    # The moving runtime consumes Lisp-produced bytes. Clang only supplies
    # an independent reference, including offsets in the recovery records.
    check_unit() {
        local unit=$1
        clang --target=aarch64-linux-gnu -c "$unit" -o "$unit.o"
        llvm-objcopy --dump-section .text="$unit.ref-text" --dump-section .egcl="$unit.ref-maps" "$unit.o"
        cmp "${unit%.s}.text" "$unit.ref-text"
        cmp "${unit%.s}.maps" "$unit.ref-maps"
    }
    for unit in "$out"/unit*.s; do check_unit "$unit"; done
fi
# A direct run on Linux AArch64 can link against the same libc as the
# installed runtime. Keep the standalone static binary for SSH and QEMU.
target=aarch64-unknown-linux-musl
link_options=(-C linker=rust-lld)
if (( ${#direct[@]} )) && [[ $host == aarch64-unknown-linux-gnu && -z ${EGCL_ARM_SSH:-} ]]; then
    target=$host
    link_options=()
fi
cargo build --offline --locked --release --lib --target "$target" --target-dir "$out/target"
runtime_rlib="$out/target/$target/release/libegcl_runtime.rlib"
if [[ ! -f $runtime_rlib ]]; then
    runtime_rlib=$(find "$out/target/$target/release" -name 'libegcl_runtime-*.rlib' -print -quit)
fi
[[ -n $runtime_rlib && -f $runtime_rlib ]]
# Cargo 1.100 keeps each dependency in its own directory, not in deps.
while IFS= read -r directory; do
    link_options+=(-L dependency="$directory")
done < <(find "$out/target/$target/release" -name '*.rlib' -printf '%h\n' | sort -u)
rustc --edition 2024 --target "$target" -O "${link_options[@]}" \
    --extern egcl_runtime="$runtime_rlib" moving.rs -o "$out/moving"
# SSH uses stdin for the archive. Local and emulated runs can pipe a fixture.
if [[ -z ${EGCL_ARM_SSH:-} ]]; then
    printf 'λ\n' > "$out/stdio"
    for id in 812 813; do
        run_arm moving . "$id" < "$out/stdio" > "$out/stdout" 2> "$out/stderr"
        cmp "$out/stdio" "$out/stdout"
        cmp "$out/stdio" "$out/stderr"
    done
    echo "AArch64 T1 and T2 standard streams passed"
fi
run_arm moving . snapshot > "$out/installed.text"
sbcl --script ../../compiler/disassemble-a64.lisp "$out/installed.text" "$out/unit2.maps" > "$out/installed.s"
grep -q '^adrp .*link=0' "$out/installed.s"
grep -q 'poll=' "$out/installed.s"
run_arm moving . train > "$out/batches"
sbcl --script feedback.lisp "$out/abi.lisp" "$out" "${direct[@]}" < "$out/batches"
if (( ${#direct[@]} )); then
    run_arm moving .
    echo "AArch64 direct T1 and T2 execution and installed disassembly passed"
    exit 0
fi
for id in 132 351 352; do check_unit "$out/unit$id.s"; done
# Decode actual words, reassemble the complete listing and compare all
# branch displacements. The decoder rejects unrecognized words above.
cat "$out"/unit*.decoded > "$out/decoded.s"
cat "$out"/unit*.text > "$out/original"
clang --target=aarch64-linux-gnu -c "$out/decoded.s" -o "$out/decoded.o"
llvm-objcopy --dump-section .text="$out/decoded" "$out/decoded.o"
cmp "$out/original" "$out/decoded"
echo "AArch64 direct emission and disassembly matched for $(wc -l < "$out/decoded.s") instructions"
run_arm moving .
clang --target=x86_64-w64-windows-gnu -c win64.S -o "$out/win64.obj"
llvm-readobj --unwind "$out/win64.obj" > "$out/unwind"
grep -q "SET_FPREG.*RBP" "$out/unwind"
grep -q "PUSH_NONVOL.*RBP" "$out/unwind"
echo 'Windows x64 unwind records verified (object only)'
