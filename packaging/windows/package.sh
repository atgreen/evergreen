#!/usr/bin/env bash
# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
# Run with Git Bash on Windows, or with Wine for a local smoke build.
set -euo pipefail
cd "$(dirname "$0")/../.."
version=$(awk -F '"' '/^version = / {print $2; exit}' Cargo.toml)
[[ $version =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]
cp -f LICENSE LICENSE.classpath-exception packaging/windows/egcl.nsi build/windows/
cd build/windows
runner=()
if [[ $(uname -s) == Linux ]]; then runner=(wine); fi
export EGCL_T1_HEAT=sparse EGCL_IMAGE_T2=0
"${runner[@]}" ./egcl-bootstrap.exe --cold-file compiler.cold repl.lisp
# The executable writer creates a saved application. As in build-cold.sh,
# only the CLI image gets the REPL trailer.
[[ $(tail -c 8 egcl-asdf) == EGCLAPP1 ]]
printf EGCLREP1 | dd of=egcl-asdf bs=1 seek="$(($(stat -c %s egcl-asdf) - 8))" \
    conv=notrunc status=none
mv -f egcl-asdf egcl.exe
makensis -V2 "-DVERSION=$version" egcl.nsi
sha256sum "egcl-$version-windows-x64-setup.exe" >SHA256SUMS
