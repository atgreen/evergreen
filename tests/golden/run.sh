#!/usr/bin/env bash
# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

# Golden objects. Compile a fixed corpus for every port and tier with the
# hosted compiler, and compare a hash of each output stream with
# tests/golden/objects.sha256:
#   T1           the cold unit: the resident compiler and the whole Lisp
#                library, as build-cold.sh, build-cross.sh and
#                runtime/wasm/build.sh assemble it;
#   T2-assigned, T2-osr, T2-stack
#                the library and tests/golden/corpus.lisp, through each
#                hosted optimizing tier (EGCL_DUMP_UNIT).
# Both only run the compiler (EGCL_COLD_TARGET picks the port), so this
# needs no QEMU and no cross toolchain.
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
lisp() { sbcl --noinform --no-sysinit --no-userinit --script "$@"; }

build_port() {
    local port=$1 dir=$work/$1 setting=
    local templates=() optimizer=() resident=()
    rm -rf -- "$dir"
    mkdir -p "$dir"
    lisp abi/generate.lisp "$dir"
    case $port in
        x64)
            resident=(facts cfg pruned loops ranges select regalloc live assign assigned-x64 osr inline)
            optimizer=(cfg) ;;
        aarch64)
            setting=':aarch64 egcl.abi::*target-os* :linux'
            templates=(template-arm64)
            resident=(facts cfg pruned loops ranges select select-aarch64 regalloc live assign assigned-aarch64 osr osr-aarch64) ;;
        s390x)
            setting=':s390x egcl.abi::*target-os* :linux'
            templates=(template-s390x)
            resident=(facts cfg pruned loops ranges select select-s390x regalloc live assign assigned-s390x osr osr-s390x) ;;
        ppc64le)
            setting=':ppc64le egcl.abi::*target-os* :linux'
            templates=(template-ppc64le)
            resident=(facts cfg pruned loops ranges select regalloc live assign) ;;
        wasm64)
            setting=':wasm64 egcl.abi::*target-os* :wasm'
            templates=(wasm template-wasm64)
            resident=(facts cfg pruned loops ranges select regalloc live assign assigned-wasm64) ;;
        *) echo "unknown port $port" >&2; return 2 ;;
    esac
    if [[ -n $setting ]]; then
        printf '(setf egcl.abi::*target-architecture* %s)\n' "$setting" >>"$dir/abi.lisp"
    fi
    local files=()
    for f in core template "${templates[@]}"; do files+=("compiler/$f.lisp"); done
    cat "$dir/abi.lisp" "${files[@]}" \
        compiler/bootstrap/{world,literals,reader,expand,environment,places,cltl2}.lisp \
        compiler/bootstrap/{structures,control,loop,generics,conditions,packages,metadata}.lisp \
        compiler/front.lisp >"$dir/base.lisp"
    files=()
    for f in "${resident[@]}"; do files+=("compiler/$f.lisp"); done
    cat "$dir/base.lisp" "${files[@]}" \
        compiler/bootstrap/{helpers,diagnostics,resident,fasl}.lisp >"$dir/resident.lisp"
    lisp compiler/bootstrap/embed.lisp "$dir/resident.lisp" >"$dir/libraries.lisp"
    files=()
    for f in ${optimizer[@]+"${optimizer[@]}"}; do files+=("compiler/$f.lisp"); done
    cat "$dir/base.lisp" ${files[@]+"${files[@]}"} "$dir/libraries.lisp" compiler/repl.lisp \
        compiler/bootstrap/{helpers,diagnostics,cold,resident,fasl}.lisp >"$dir/unit.lisp"
    EGCL_COLD_TARGET=$port "$host" --build-cold "$dir/unit.lisp" "$dir/image" >"$dir/log" 2>&1 ||
        { echo "FAIL $port: build (see $dir/log)"; return 1; }
    printf '%s  %s.T1\n' "$(sha256sum <"$dir/image" | cut -d' ' -f1)" "$port" >"$work/$port.T1.sum"
}

# The hosted T2 tiers each port has. T2-stack is a diagnostic tier that
# s390x cannot compile the whole library with.
tiers_of() {
    case $1 in
        x64|aarch64|ppc64le) echo T2-assigned T2-osr T2-stack ;;
        s390x) echo T2-assigned T2-osr ;;
        wasm64) ;;
    esac
}

build_tier() {
    local port=$1 tier=$2 flag
    case $tier in
        T2-assigned) flag=allocated ;; T2-osr) flag=osr ;; T2-stack) flag=ssa ;;
    esac
    local out=$work/$port.$tier
    rm -f -- "$out"
    EGCL_DUMP_UNIT=$out EGCL_COLD_TARGET=$port "$host" --tier "$flag" \
        --script tests/golden/corpus.lisp >"$out.log" 2>&1 ||
        { echo "FAIL $port.$tier (see $out.log)"; return 1; }
    printf '%s  %s.%s\n' "$(sha256sum <"$out" | cut -d' ' -f1)" "$port" "$tier" >"$out.sum"
}

job() { if [[ $2 == T1 ]]; then build_port "$1"; else build_tier "$1" "$2"; fi; }

jobs=()
for port in "${ports[@]}"; do
    case $port in x64|aarch64|s390x|ppc64le|wasm64) ;; *) echo "unknown port $port" >&2; exit 2 ;; esac
    jobs+=("$port T1")
    for tier in $(tiers_of "$port"); do jobs+=("$port $tier"); done
done
export -f job build_port build_tier lisp
export work host root
printf '%s\n' "${jobs[@]}" |
    xargs -P "${EGCL_GOLDEN_JOBS:-6}" -L 1 bash -c 'job "$0" "$1"' || exit 1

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
exit "$status"
