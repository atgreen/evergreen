#!/usr/bin/env bash
# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

# Run from the repository with a matching build/compiler.cold.
set -euo pipefail
cd "$(dirname "$0")/../.."
lab=$(mktemp -d "$PWD/build/startup.XXXXXXXX")
trap 'rm -rf -- "$lab"' EXIT
image=$PWD/build/compiler.cold
for name in before after before-probe after-probe; do
    dir=$lab/$name
    mkdir "$dir"
    git archive HEAD | tar -x -C "$dir"
    if [[ $name == before* ]]; then
        git show 4103cf8:runtime/src/verify.rs >"$dir/runtime/src/verify.rs"
    else
        cp -f runtime/src/verify.rs "$dir/runtime/src/verify.rs"
    fi
    if [[ $name == *-probe ]]; then
        python3 bench/startup/instrument.py "$dir"
    fi
    (cd "$dir" && cargo build --release --locked --offline --bin egcl-bootstrap >&2)
    env -i PATH=/nonexistent "$dir/target/release/egcl-bootstrap" --dump-core "$image" "$lab/$name.core" >&2
done
python3 bench/startup/measure.py "$lab" "$image" "${1:-16}"
