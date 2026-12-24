#!/usr/bin/env bash
# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
# Cross-build on Linux x86-64. The second stage runs on Windows or Wine.
set -euo pipefail
cd "$(dirname "$0")/../.."
target=x86_64-pc-windows-gnu
mkdir -p build/windows
cargo build --release --locked --offline --target "$target" --bin egcl-bootstrap
x86_64-w64-mingw32-strip -o build/windows/egcl-bootstrap.exe \
    "target/$target/release/egcl-bootstrap.exe"
compiler/bootstrap/build-cold.sh --windows build/windows
