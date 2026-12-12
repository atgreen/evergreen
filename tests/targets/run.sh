#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
out=$(mktemp -d)
trap 'rm -rf -- "$out"' EXIT
host=$(rustc -vV | sed -n 's/^host: //p')
linker=$(rustc --print sysroot)/lib/rustlib/$host/bin/rust-lld
sbcl --script ../../abi/generate.lisp "$out"
for target in x86_64 aarch64; do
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
    if [[ $(uname -m) == "$target" ]]; then
        "$out/$target"
    else
        "qemu-$target" "$out/$target"
    fi
    echo "$target register and stack probe passed"
done
clang --target=x86_64-w64-windows-gnu -c win64.S -o "$out/win64.obj"
llvm-readobj --unwind "$out/win64.obj" > "$out/unwind"
grep -q "SET_FPREG.*RBP" "$out/unwind"
grep -q "PUSH_NONVOL.*RBP" "$out/unwind"
echo 'Windows x64 unwind records verified (object only)'
