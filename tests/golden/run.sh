#!/usr/bin/env bash
# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

# Golden objects. Compile the Lisp library and tests/golden/corpus.lisp
# for every port with each hosted tier (T1, T2-assigned, T2-osr,
# T2-stack) and each T1 profile mode (T1-profile samples every site as
# --profile does, T1-heat counts entries and backedges, T1-arithmetic
# adds operand tags and T1-sites samples a list of sites), and compare
# a hash of each output stream (EGCL_DUMP_UNIT)
# with tests/golden/objects.sha256. Only the compiler runs, and
# EGCL_COLD_TARGET picks the port, so this needs no QEMU and no cross
# toolchain. The corpus leaves out the compiler's own sources: a
# refactor of the compiler must not change what it emits. Every object
# in the streams must also pass its port's verifier
# (runtime/tests/golden_verify.rs).
#
# A refactor must leave every hash unchanged. A change that is meant
# to change code regenerates the file with --update and says why.
#
# Usage: tests/golden/run.sh [--update] [PORT...]
#   PORT is x64, aarch64, s390x, ppc64le or wasm64 (default: all).
#   EGCL_GOLDEN_JOBS bounds the parallel compilers (default 6).
set -euo pipefail
cd "$(dirname "$0")/../.."
root=$PWD
update=0
if [[ ${1:-} == --update ]]; then update=1; shift; fi
ports=("$@")
(( ${#ports[@]} )) || ports=(x64 aarch64 s390x ppc64le wasm64)
golden=tests/golden/objects.sha256
work=$root/build/golden
mkdir -p "$work" "$root/build/tmp"
export TMPDIR=${TMPDIR:-$root/build/tmp}
cargo build --release --locked --offline --bin egcl-bootstrap
host=$root/target/release/egcl-bootstrap

# The hosted tiers each port has. T2-stack is a diagnostic tier that
# s390x cannot compile the whole library with. WebAssembly's T2 runs only
# in its resident compiler, and its T1 has no profile modes.
profiled="T1-profile T1-heat T1-arithmetic T1-sites"
tiers_of() {
    case $1 in
        x64|aarch64|ppc64le) echo T1 T2-assigned T2-osr T2-stack $profiled ;;
        s390x) echo T1 T2-assigned T2-osr $profiled ;;
        wasm64) echo T1 ;;
    esac
}

build_tier() {
    local port=$1 tier=$2 flag profile=()
    case $tier in
        T1) flag=t1 ;; T2-assigned) flag=allocated ;; T2-osr) flag=osr ;; T2-stack) flag=ssa ;;
        T1-*) flag=t1 profile=(--profile) ;;
    esac
    local out=$work/$port.$tier
    rm -f -- "$out"
    # EGCL_DUMP_PROFILE picks the mode of a T1-* stream (native.rs).
    EGCL_DUMP_UNIT=$out EGCL_DUMP_PROFILE=${tier#T1-} EGCL_COLD_TARGET=$port \
        "$host" "${profile[@]}" --tier "$flag" --script tests/golden/corpus.lisp >"$out.log" 2>&1 ||
        { echo "FAIL $port.$tier (see $out.log)"; return 1; }
    printf '%s  %s.%s\n' "$(sha256sum <"$out" | cut -d' ' -f1)" "$port" "$tier" >"$out.sum"
}


jobs=()
for port in "${ports[@]}"; do
    case $port in x64|aarch64|s390x|ppc64le|wasm64) ;; *) echo "unknown port $port" >&2; exit 2 ;; esac
    for tier in $(tiers_of "$port"); do jobs+=("$port $tier"); done
done
export -f build_tier
export work host
printf '%s\n' "${jobs[@]}" |
    xargs -P "${EGCL_GOLDEN_JOBS:-6}" -L 1 bash -c 'build_tier "$0" "$1"' || exit 1

status=0
names=()
for entry in "${jobs[@]}"; do names+=("${entry/ /.}"); done
if (( update )); then
    touch "$golden"
    cp "$golden" "$work/golden.new"
    for name in "${names[@]}"; do
        grep -v "  $name\$" "$work/golden.new" >"$work/golden.tmp" || true
        cat "$work/$name.sum" >>"$work/golden.tmp"
        mv "$work/golden.tmp" "$work/golden.new"
    done
    sort -k2 "$work/golden.new" >"$golden"
    echo "Updated $golden"
    exit 0
fi
for name in "${names[@]}"; do
    read -r actual _ <"$work/$name.sum"
    expected=$(awk -v n="$name" '$2 == n {print $1}' "$golden")
    if [[ -z $expected ]]; then
        echo "MISSING $name (run with --update)"; status=1
    elif [[ $actual == "$expected" ]]; then
        echo "SAME $name"
    else
        echo "CHANGED $name"; status=1
    fi
done
# Every port's object verifier must accept every object it would install.
EGCL_GOLDEN_DIR=$work cargo test --release --locked --offline --test golden_verify -- --ignored \
    >"$work/verify.log" 2>&1 || { echo "FAIL object verification (see $work/verify.log)"; status=1; }
exit "$status"
