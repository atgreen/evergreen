#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
# Build the Clojure image with the wasm64 compiler from runtime/wasm/build.sh.
set -euo pipefail
cd "$(dirname "$0")/../.."
bin=${CARGO_TARGET_DIR:-target}/wasm64-unknown-unknown/release
web=build/wasm64/clojure
EGCL_SAVE_LANGUAGE=1 EGCLJ_OUTPUT="$bin/egclj" node runtime/wasm/egcl.mjs "$bin/egcl" \
    --no-init --load languages/clojure/build.lisp </dev/null
mkdir -p "$web"
cp runtime/wasm/web/* runtime/wasm/{host,javascript}.mjs "$web/"
sed -i -e 's/Evergreen Common Lisp/Evergreen Clojure/g' -e 's|<em>Common Lisp</em>|<em>Clojure</em>|' -e 's/Lisp input/Clojure input/' \
    -e 's/data-program="egcl"/data-program="egclj"/' "$web/index.html"
gzip -9c "$bin/egclj" >"$web/egclj.gz"
echo "Built $bin/egclj and $web"
