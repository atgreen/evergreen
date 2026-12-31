#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
# Build the Scheme image with the wasm64 compiler from runtime/wasm/build.sh.
set -euo pipefail
cd "$(dirname "$0")/../.."
bin=${CARGO_TARGET_DIR:-target}/wasm64-unknown-unknown/release
web=build/wasm64/scheme
EGCL_SAVE_LANGUAGE=1 EGSCM_OUTPUT="$bin/egscm" node runtime/wasm/egcl.mjs "$bin/egcl" \
    --no-init --load languages/scheme/build.lisp </dev/null
mkdir -p "$web"
cp runtime/wasm/web/* runtime/wasm/{host,javascript}.mjs "$web/"
sed -i -e 's/Evergreen Common Lisp/Evergreen Scheme/g' -e 's|<em>Common Lisp</em>|<em>Scheme</em>|' -e 's/Lisp input/Scheme input/' \
    -e 's/data-program="egcl"/data-program="egscm"/' "$web/index.html"
gzip -9c "$bin/egscm" >"$web/egscm.gz"
cp languages/scheme/srfi/SRFI-NOTICES.txt "$web/"
echo "Built $bin/egscm and $web"
