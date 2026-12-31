#!/usr/bin/env bash
# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

# Cross-build egcl for WebAssembly (wasm64) on a host that SBCL supports.
#   runtime/wasm/build.sh
# The result is target/wasm64-unknown-unknown/release/egcl, which holds the
# runtime's module and the bundled REPL's image, and
# build/wasm64/compiler.cold[.core]. Run it with
#   node runtime/wasm/egcl.mjs target/wasm64-unknown-unknown/release/egcl
# build/wasm64/web is a page that runs it in a browser. Any static server
# will do, over HTTPS or on localhost.
#
# Requirements: SBCL, Node 24 or later, and a nightly Rust toolchain with
# rust-src, because Rust has no prebuilt wasm64 library.
# See compiler/bootstrap/build-cross.sh for the other cross builds.
set -euo pipefail
cd "$(dirname "$0")/../.."
root=$PWD
triple=wasm64-unknown-unknown
image=$root/build/wasm64/compiler.cold
mkdir -p "$(dirname "$image")"
cargo build --release --locked -p egcl-runtime --bin egcl-bootstrap \
    --target "$triple" -Zbuild-std=std,panic_abort
# The nightly host tool starts SBCL. Give it its own output directory
# so it cannot replace the runtime used to build native language images.
host_dir=${CARGO_TARGET_DIR:-$root/target}/wasm64-host
cargo build --release --locked -p egcl-runtime --bin egcl-bootstrap --target-dir "$host_dir"
host=$host_dir/release/egcl-bootstrap
bin=${CARGO_TARGET_DIR:-$root/target}/$triple/release/egcl-bootstrap.wasm
egcl=(node "$root/runtime/wasm/egcl.mjs")

out=$(mktemp -d "$(dirname "$image")/.egcl-build.XXXXXXXX")
trap 'rm -rf -- "$out"' EXIT
sbcl --noinform --no-sysinit --no-userinit --script abi/generate.lisp "$out"
printf '(setf egcl.abi::*target-architecture* :wasm64 egcl.abi::*target-os* :wasm)\n' \
    >>"$out/abi.lisp"
cat "$out/abi.lisp" compiler/{core,template,wasm,template-wasm64}.lisp \
    compiler/bootstrap/{world,literals,reader,expand,environment,places,cltl2}.lisp \
    compiler/bootstrap/{structures,control,loop,generics,conditions,packages,metadata}.lisp \
    compiler/front.lisp >"$out/base.lisp"
cat "$out/base.lisp" compiler/{facts,cfg,pruned,loops,ranges,select,regalloc,live,assign,assigned-wasm64}.lisp \
    compiler/bootstrap/{helpers,diagnostics,resident,fasl}.lisp >"$out/resident.lisp"
sbcl --noinform --no-sysinit --no-userinit --script compiler/bootstrap/embed.lisp \
    "$out/resident.lisp" >"$out/libraries.lisp"
cat "$out/base.lisp" "$out/libraries.lisp" compiler/repl.lisp \
    compiler/bootstrap/{helpers,diagnostics,cold,resident,fasl}.lisp >"$out/unit.lisp"
EGCL_COLD_TARGET=wasm64 "$host" --build-cold "$out/unit.lisp" "$out/image"
"${egcl[@]}" "$bin" --dump-core "$out/image" "$out/core"
mv -f -- "$out/image" "$image"
mv -f -- "$out/core" "$image.core"
echo "Built $image"

# The runtime compiles the bundled REPL itself, and saves it with its own
# module in one file. compiler/bootstrap/build-asdf-repl.sh does this natively.
cat lisp/{asdf,gray-streams,ffi,posix,sockets,process,profile,terminal,width-table}.lisp \
    lisp/{port-extensions,concurrency,mop-protocol,macroexpand-all,javascript}.lisp \
    compiler/bootstrap/asdf-repl.lisp >"$out/repl.lisp"
(cd "$out" && EGCL_T1_HEAT=0 "${egcl[@]}" "$bin" --cold-file "$image" repl.lisp)
bundle=${CARGO_TARGET_DIR:-$root/target}/$triple/release/egcl
# This mark lets the REPL take the runtime's flags.
printf EGCLREP1 | dd of="$out/egcl-asdf" bs=1 seek=$(($(wc -c <"$out/egcl-asdf") - 8)) conv=notrunc status=none
mv -f -- "$out/egcl-asdf" "$bundle"
echo "Built $bundle"

# The page and its files, for any static web server.
web=$root/build/wasm64/web
rm -rf -- "$web"
mkdir -p "$web"
cp -f runtime/wasm/web/* runtime/wasm/{host,javascript}.mjs "$web"
gzip -9c "$bundle" >"$web/egcl.gz"
echo "Built $web"
