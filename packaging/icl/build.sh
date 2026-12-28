#!/usr/bin/env bash
# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

# Build ICL (https://github.com/atgreen/icl) for web browsers: a directory for
# any static web server.
#
#   ICL_SOURCE=DIR EGCL_WASM=DIR packaging/icl/build.sh [SITE]   (default: build/icl)
#
# ICL_SOURCE is an ICL checkout in which "ocicl install" has run. EGCL_WASM is
# the unpacked egcl-wasm64 archive of EGCL 0.4.0 or later. Also needs Node 24
# or later.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
icl=$(cd "${ICL_SOURCE:?set it to an ICL checkout}" && pwd)
egcl=$(cd "${EGCL_WASM:?set it to the unpacked egcl-wasm64 archive}" && pwd)
mkdir -p "${1:-$here/../../build/icl}"
site=$(cd "${1:-$here/../../build/icl}" && pwd)
temp=$(mktemp -d)
trap 'rm -rf "$temp"' EXIT

# Patched copies of libraries, which ASDF finds before the originals.
mkdir "$temp/patched"
for patch in "$here"/patches/*.patch; do
    name=$(basename "$patch" .patch)
    cp -R "$icl/ocicl/$name"-[0-9]* "$temp/patched"
    patch -s -p1 -d "$temp/patched/$name"-[0-9]* <"$patch"
done

ICL_WEB_PATCHED=$temp/patched/ ICL_WEB_LIBRARIES=$temp/libraries \
    ICL_SOURCE=$icl ICL_WEB_IMAGE=$temp/icl ICL_WEB_PAGE=$temp/page.html ICL_WEB_TEMP=$temp/ \
    node "$egcl/egcl.mjs" "$egcl/egcl" --no-init --load "$here/build.lisp" </dev/null
node "$here/check.mjs" "$egcl/egcl.mjs" "$temp/icl"
gzip -9 -n <"$temp/icl" >"$site/icl.gz"

# ICL's server has the page at /. A static host may have it in a directory.
rm -rf "$site/assets" "$site/egcl"
mkdir -p "$site/assets" "$site/egcl"
tar -C "$icl/assets" --exclude='*-demo.*' --exclude=icl-favicon.png -cf - . | tar -C "$site/assets" -xf -
sed "s|'/assets/|'assets/|g; s|<div id='layout-container'></div>|&\n  <script src='page.js'></script>|" \
    "$temp/page.html" >"$site/index.html"
# import() needs a whole address.
sed -i "s|= '/assets/perspective'|= new URL('assets/perspective', document.baseURI).href|" "$site/assets/notebook.js"
grep -aq "new URL('assets/perspective'" "$site/assets/notebook.js"
sed -i "s|\([\"'\`(]\)/assets/|\1assets/|g" "$site"/assets/*.js "$site"/assets/*.css
sed -i "s|\([\"']\)/assets/monaco/|\1|g" "$site"/assets/monaco/*.html "$site"/assets/monaco/*.js
cp -f "$here/page.js" "$here/worker.mjs" "$icl/LICENSE" "$site"
cp -f "$egcl/web/isolate.js" "$site"
for file in worker files shared host javascript; do cp -f "$egcl/web/$file.mjs" "$site/egcl"; done
cp -f "$egcl"/LICENSE* "$site/egcl"
# The licenses of the libraries in the image.
rm -rf "$site/licenses"
while read -r library; do
    find "$library" -maxdepth 1 -type f \( -iname 'LICEN[SC]E*' -o -iname 'COPYING*' \) | while read -r license; do
        name=$(basename "$library")
        mkdir -p "$site/licenses/$name"
        cp -f "$license" "$site/licenses/$name"
    done
done <"$temp/libraries"
# Each part of the page is there, and none still has its server's path.
grep -q "src='page.js'" "$site/index.html"
if grep -l "[\"'\`(]/assets/" "$site/index.html" "$site"/assets/*.{js,css} "$site"/assets/monaco/*.{html,js}; then
    echo "These files still have absolute paths." >&2
    exit 1
fi
echo "Built $site"
