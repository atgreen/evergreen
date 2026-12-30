#!/usr/bin/env bash
# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

# Assemble the standalone lambda compiler from complete top-level forms.
# Stage zero uses SBCL, or EGCL_HOST_LISP where SBCL has no port.
# No source or host Lisp is needed to run the image.
set -euo pipefail
cd "$(dirname "$0")/../.."
heat=0
release=0
bundle=0
windows=0
if [[ ${1:-} == --windows ]]; then
    [[ $# == 2 && -n $2 ]] || { echo "usage: $0 --windows DIR" >&2; exit 2; }
    windows=1
    bundle=1
    set -- "$2/compiler.cold"
fi
if [[ ${1:-} == --bundle ]]; then bundle=1; shift; fi
if [[ ${1:-} == --profile ]]; then
    heat=1
    shift
fi
if [[ ${1:-} == --release ]]; then
    if (( !bundle || heat || $# != 1 )); then
        echo "usage: $0 --bundle --release" >&2
        exit 2
    fi
    release=1
    shift
fi
preload=()
if [[ ${1:-} == --preload ]]; then
    if [[ $bundle != 1 || $# != 2 || ! -f $2 || ! -r $2 ]]; then
        echo "usage: $0 --bundle [--profile] --preload FILE" >&2
        exit 2
    fi
    preload=("$2")
    shift 2
elif [[ $heat == 1 && $# != 0 ]]; then
    echo "usage: $0 [--bundle] --profile [--preload FILE]" >&2
    exit 2
fi
image=${1:-build/compiler.cold}
# Choose the native templates and resident tiers for the build host.
host=$(uname -sm)
arm64=0
s390x=0
case $host in
    "Darwin arm64") arm64=1 os=darwin ;;
    "Linux aarch64") arm64=1 os=linux ;;
    # s390x Linux builds natively with its own templates and T2.
    "Linux s390x") s390x=1 ;;
esac
if (( arm64 && windows )) || [[ $host == "Darwin arm64" && $release == 1 ]]; then
    echo "$host builds T1 images only." >&2
    exit 2
fi
if (( release )); then image=build/release.cold; fi
mkdir -p "$(dirname "$image")"
# Same filesystem for atomic replacement of live private mappings.
out=$(mktemp -d "$(dirname "$image")/.egcl-build.XXXXXXXX")
trap 'rm -rf -- "$out"' EXIT
bins=(--bin egcl-bootstrap)
if (( !windows )) && [[ $(uname -s) == Linux ]]; then bins+=(--bin egclctl); fi
cargo build --release --locked --offline "${bins[@]}"
# Run a stage-zero script in SBCL, or where SBCL has no port, such as
# s390x, in the host named by EGCL_HOST_LISP. That host takes
# FILE -- ARGS and gets the prelude that marks it :EGCL-HOST, as in
# runtime/build.rs.
host_script() {
    local file=$1
    shift
    if command -v sbcl >/dev/null; then
        sbcl --noinform --no-sysinit --no-userinit --script "$file" "$@"
    elif [[ -n ${EGCL_HOST_LISP:-} ]]; then
        local loader=$out/host-$(basename "$file")
        { cat compiler/bootstrap/legacy-host.lisp; printf '\n(load "%s")\n' "$(realpath "$file")"; } >"$loader"
        "$EGCL_HOST_LISP" "$loader" -- "$@"
    else
        echo "$0: SBCL or EGCL_HOST_LISP is required." >&2
        exit 2
    fi
}
host_script abi/generate.lisp "$out"
if (( windows )); then
    export EGCL_COLD_OS=windows
    printf '(setf egcl.abi::*target-os* :windows)\n' >>"$out/abi.lisp"
fi
templates=()
if (( arm64 )); then
    printf '(setf egcl.abi::*target-architecture* :aarch64 egcl.abi::*target-os* :%s)\n' "$os" >>"$out/abi.lisp"
    templates=(compiler/template-risc.lisp compiler/template-arm64.lisp)
fi
if (( s390x )); then
    printf '(setf egcl.abi::*target-architecture* :s390x egcl.abi::*target-os* :linux)\n' >>"$out/abi.lisp"
    templates=(compiler/template-risc.lisp compiler/template-s390x.lisp)
fi
cat "$out/abi.lisp" compiler/{core,template}.lisp "${templates[@]}" \
    compiler/bootstrap/{world,literals,reader,expand,environment,places,cltl2}.lisp \
    compiler/bootstrap/{structures,control,loop,generics,conditions,packages,metadata}.lisp \
    compiler/front.lisp >"$out/base.lisp"
optimizer=(compiler/{facts,cfg,pruned,loops,ranges,select,regalloc,live,assign,assigned,rewrites,assigned-x64,osr,inline}.lisp)
# Keep the ARM64 stack and register emitters available for retained Core.
if (( arm64 )); then optimizer=(compiler/{facts,cfg,pruned,loops,ranges,select,select-aarch64,regalloc,live,assign,assigned,rewrites,assigned-aarch64,osr,osr-aarch64}.lisp); fi
if (( s390x )); then
    optimizer=(compiler/{facts,cfg,pruned,loops,ranges,select,select-s390x,regalloc,live,assign,assigned,rewrites,assigned-s390x,osr,osr-s390x}.lisp)
fi
cat "$out/base.lisp" "${optimizer[@]}" \
    compiler/bootstrap/{helpers,diagnostics,resident,fasl}.lisp >"$out/resident.lisp"
host_script compiler/bootstrap/embed.lisp "$out/resident.lisp" >"$out/libraries.lisp"
# The T1 image builder only needs control-flow and liveness analysis.
if (( !release )); then optimizer=(compiler/cfg.lisp); fi
if (( (arm64 || s390x) && !release )); then optimizer=(); fi
cat "$out/base.lisp" ${optimizer[@]+"${optimizer[@]}"} "$out/libraries.lisp" compiler/repl.lisp \
    compiler/bootstrap/{helpers,diagnostics,cold,resident,fasl}.lisp >"$out/unit.lisp"
# Preserve the exact expanded input for host-free rebuilds on request.
if [[ -n ${2:-} ]]; then
    (set -C; cat "$out/unit.lisp" >"$2")
fi
target/release/egcl-bootstrap --build-cold "$out/unit.lisp" "$out/image"
# On a Mac, a crash reruns the step under lldb to show where it failed.
diagnose() {
    local status=$?
    if [[ $host == "Darwin arm64" ]] && ((status > 128)) && command -v lldb >/dev/null; then
        lldb --batch -o run -k 'bt 40' -k 'register read' \
            -k 'disassemble -s $pc-64 -c 32' -k 'image lookup -a $pc' -k 'memory region $pc' \
            -k quit -- "$@" || true
    fi
    exit "$status"
}
# A Linux host cannot execute the Windows code objects to dump a core.
if (( !windows )); then
    env -i PATH=/nonexistent target/release/egcl-bootstrap --dump-core "$out/image" "$out/core" ||
        diagnose target/release/egcl-bootstrap --dump-core "$out/image" "$out/core"
    mv -f -- "$out/core" "$image.core"
fi
mv -f -- "$out/image" "$image"

# Explicit image builds are intermediate stages for bootstrap tests.
if [[ $# == 0 || $bundle == 1 ]]; then
    root=$PWD
    image=$(realpath "$image")
    work=$(mktemp -d "$root/target/release/.asdf-repl.XXXXXXXX")
    trap 'rm -rf -- "$out" "$work"' EXIT
    if (( !heat && !release )) && [[ $host == "Linux x86_64" || $host == "Linux s390x" || $host == "Linux aarch64" ]]; then
        heat=sparse
    fi
    {
        cat lisp/asdf.lisp lisp/gray-streams.lisp lisp/ffi.lisp lisp/posix.lisp lisp/sockets.lisp lisp/process.lisp lisp/profile.lisp lisp/terminal.lisp lisp/width-table.lisp lisp/port-extensions.lisp lisp/concurrency.lisp lisp/mop-protocol.lisp lisp/macroexpand-all.lisp
        if (( ${#preload[@]} )); then
            printf '\n(in-package :cl-user)\n'
            cat -- "${preload[0]}"
            printf '\n'
        fi
        cat compiler/bootstrap/asdf-repl.lisp
    } >"$work/repl.lisp"
    if (( windows )); then
        # The target runtime saves the executable so its PE header and
        # mapped heap offsets come from the same file.
        mv -f "$work/repl.lisp" "$(dirname "$image")/repl.lisp"
        exit 0
    fi
    (
        cd "$work"
        # Mark only this private output as CLI-capable. Saved applications
        # still get every argument. Never patch Cargo's hard-linked binary.
        # A Mac marks it as it saves, because the signature covers the mark.
        mark=()
        if [[ $host == Darwin* ]]; then mark=(EGCL_SAVE_REPL=1); fi
        env -i PATH=/nonexistent HOME="$work" EGCL_T1_HEAT="$heat" EGCL_IMAGE_T2="$release" "${mark[@]}" \
            "$root/target/release/egcl-bootstrap" --cold-file "$image" repl.lisp
        if [[ $host == Darwin* ]]; then
            codesign --verify --strict egcl-asdf
        else
            [[ $(tail -c 8 egcl-asdf) == EGCLAPP1 ]]
            printf EGCLREP1 | dd of=egcl-asdf bs=1 seek="$(($(stat -c %s egcl-asdf) - 8))" \
                conv=notrunc,fsync status=none
        fi
        if (( release )); then
            "$root/compiler/bootstrap/check-release.sh" ./egcl-asdf
        fi
        mv -f egcl-asdf "$root/target/release/egcl"
    )
fi
