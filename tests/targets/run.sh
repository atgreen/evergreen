#!/usr/bin/env bash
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
if [[ ${1:-} == --linux-x64-only ]]; then
    targets=(x86_64)
elif [[ ${1:-} == --s390x ]]; then
    # Big-endian bring-up: only the register and stack probe exists yet.
    targets=(s390x)
elif (( $# )); then
    echo "usage: $0 [--linux-x64-only | --s390x]" >&2
    exit 2
fi
for target in "${targets[@]}"; do
    for unit in "$target" "callee-$target" "../../runtime/src/entry-$target"; do
        clang --target="$target-linux-gnu" -I"$out" -gdwarf-5 -c "$unit.S" -o "$out/${unit##*/}.o"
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
    elif [[ $(uname -m) == "$target" ]]; then
        "$out/$target"
    else
        "qemu-$target" "$out/$target"
    fi
    echo "$target register and stack probe passed"
done
if [[ ${1:-} == --linux-x64-only || ${1:-} == --s390x ]]; then exit 0; fi
sbcl --script assigned.lisp "$out/abi.lisp" "$out/bodies.s" "$out"
clang --target=aarch64-linux-gnu -c "$out/bodies.s" -o "$out/bodies.o"
clang --target=aarch64-linux-gnu -I"$out" -c assigned-aarch64.S -o "$out/assigned.o"
"$linker" -flavor gnu -static -e _start "$out/assigned.o" "$out/bodies.o" -o "$out/assigned"
run_arm assigned
echo "AArch64 assigned arithmetic, managed call and recovery probes passed"
assemble_unit() {
    local unit=$1
    clang --target=aarch64-linux-gnu -c "$unit" -o "$unit.o"
    llvm-objcopy --dump-section .text="${unit%.s}.text" --dump-section .egcl="${unit%.s}.maps" "$unit.o"
}
for unit in "$out"/unit*.s; do assemble_unit "$unit"; done
target=aarch64-unknown-linux-musl
cargo build --offline --locked --release --lib --target "$target" --target-dir "$out/target"
rustc --edition 2024 --target "$target" -O -C linker=rust-lld \
    --extern egcl_runtime="$out/target/$target/release/libegcl_runtime.rlib" moving.rs -o "$out/moving"
run_arm moving . train > "$out/batches"
sbcl --script feedback.lisp "$out/abi.lisp" "$out" < "$out/batches"
for id in 132 351 352; do assemble_unit "$out/unit$id.s"; done
run_arm moving .
clang --target=x86_64-w64-windows-gnu -c win64.S -o "$out/win64.obj"
llvm-readobj --unwind "$out/win64.obj" > "$out/unwind"
grep -q "SET_FPREG.*RBP" "$out/unwind"
grep -q "PUSH_NONVOL.*RBP" "$out/unwind"
echo 'Windows x64 unwind records verified (object only)'
