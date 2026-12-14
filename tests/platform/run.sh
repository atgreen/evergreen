#!/usr/bin/env bash
# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

set -euo pipefail
cd "$(dirname "$0")"
out=$(mktemp -d)
trap 'rm -rf -- "$out"' EXIT
for arch in x86_64 aarch64; do
    bin="$out/$arch-musl"
    rustc -O thread.rs --target "$arch-unknown-linux-musl" -C linker=rust-lld \
        -C target-feature=+crt-static -o "$bin"
    readelf -lWd "$bin" > "$out/elf"
    if grep -Eq 'INTERP|NEEDED' "$out/elf"; then
        echo "Unexpected dynamic linkage in $bin" >&2
        exit 1
    fi
    if [[ "$arch" == x86_64 ]]; then "$bin"; else qemu-aarch64 "$bin"; fi
done
rustc -O thread.rs --target x86_64-unknown-linux-gnu -o "$out/gnu"
"$out/gnu"
cat > "$out/arm-cc" <<'LINK'
#!/bin/sh
exec zig cc -target aarch64-linux-gnu "$@"
LINK
chmod +x "$out/arm-cc"
ZIG_LOCAL_CACHE_DIR="$out/local" ZIG_GLOBAL_CACHE_DIR="$out/global" \
    rustc -O thread.rs --target aarch64-unknown-linux-gnu -C linker="$out/arm-cc" -o "$out/arm"
for bin in gnu arm; do
    readelf -dW "$out/$bin" > "$out/elf"
    grep -q 'NEEDED.*libc.so.6' "$out/elf"
done
if [[ -n ${ARM_GNU_SYSROOT:-} ]]; then
    qemu-aarch64 -L "$ARM_GNU_SYSROOT" "$out/arm"
else
    echo 'AArch64 GNU linked only (set ARM_GNU_SYSROOT to run)'
fi
rustc -O thread.rs --target x86_64-pc-windows-gnu -C linker=x86_64-w64-mingw32-gcc -o "$out/probe.exe"
if [[ ${RUN_WINE:-0} == 1 ]]; then
    WINEPREFIX="$out/prefix" WINEDEBUG=-all wine64 "$out/probe.exe"
else
    echo 'Windows x64 linked only (set RUN_WINE=1 to run under Wine)'
fi
