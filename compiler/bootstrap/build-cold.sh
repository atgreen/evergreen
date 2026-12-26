#!/usr/bin/env bash
# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

# Assemble the standalone lambda compiler from complete top-level forms.
# Stage zero uses SBCL. No source or host Lisp is needed to run the image.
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
if (( release )); then image=build/release.cold; fi
mkdir -p "$(dirname "$image")"
# Same filesystem for atomic replacement of live private mappings.
out=$(mktemp -d "$(dirname "$image")/.egcl-build.XXXXXXXX")
trap 'rm -rf -- "$out"' EXIT
bins=(--bin egcl-bootstrap)
if (( !windows )) && [[ $(uname -s) == Linux ]]; then bins+=(--bin egclctl); fi
cargo build --release --locked --offline "${bins[@]}"
sbcl --noinform --no-sysinit --no-userinit --script abi/generate.lisp "$out"
if (( windows )); then
    export EGCL_COLD_OS=windows
    printf '(setf egcl.abi::*target-os* :windows)\n' >>"$out/abi.lisp"
fi
cat "$out/abi.lisp" compiler/{core,template}.lisp \
    compiler/bootstrap/{world,literals,reader,expand,environment,places,cltl2}.lisp \
    compiler/bootstrap/{structures,control,loop,generics,conditions,packages,metadata}.lisp \
    compiler/front.lisp >"$out/base.lisp"
optimizer=(compiler/{facts,cfg,pruned,loops,ranges,select,regalloc,live,assign,assigned-x64,osr,inline}.lisp)
cat "$out/base.lisp" "${optimizer[@]}" \
    compiler/bootstrap/{helpers,diagnostics,resident,fasl}.lisp >"$out/resident.lisp"
sbcl --noinform --no-sysinit --no-userinit --script compiler/bootstrap/embed.lisp \
    "$out/resident.lisp" >"$out/libraries.lisp"
# The T1 image builder only needs control-flow and liveness analysis.
if (( !release )); then optimizer=(compiler/cfg.lisp); fi
cat "$out/base.lisp" "${optimizer[@]}" "$out/libraries.lisp" compiler/repl.lisp \
    compiler/bootstrap/{helpers,diagnostics,cold,resident,fasl}.lisp >"$out/unit.lisp"
# Preserve the exact expanded input for host-free rebuilds on request.
if [[ -n ${2:-} ]]; then
    (set -C; cat "$out/unit.lisp" >"$2")
fi
target/release/egcl-bootstrap --build-cold "$out/unit.lisp" "$out/image"
# A Linux host cannot execute the Windows code objects to dump a core.
if (( !windows )); then
    env -i PATH=/nonexistent target/release/egcl-bootstrap --dump-core "$out/image" "$out/core"
    mv -f -- "$out/core" "$image.core"
fi
mv -f -- "$out/image" "$image"

# Explicit image builds are intermediate stages for bootstrap tests.
if [[ $# == 0 || $bundle == 1 ]]; then
    root=$PWD
    image=$(realpath "$image")
    work=$(mktemp -d "$root/target/release/.asdf-repl.XXXXXXXX")
    trap 'rm -rf -- "$out" "$work"' EXIT
    if (( !heat && !release )) && [[ $(uname -sm) == "Linux x86_64" ]]; then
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
        env -i PATH=/nonexistent HOME="$work" EGCL_T1_HEAT="$heat" EGCL_IMAGE_T2="$release" \
            "$root/target/release/egcl-bootstrap" --cold-file "$image" repl.lisp
        # Mark only this private output as CLI-capable. Saved applications
        # still get every argument. Never patch Cargo's hard-linked binary.
        [[ $(tail -c 8 egcl-asdf) == EGCLAPP1 ]]
        printf EGCLREP1 | dd of=egcl-asdf bs=1 seek="$(($(stat -c %s egcl-asdf) - 8))" \
            conv=notrunc,fsync status=none
        if (( release )); then
            "$root/compiler/bootstrap/check-release.sh" ./egcl-asdf
        fi
        mv -f egcl-asdf "$root/target/release/egcl"
    )
fi
