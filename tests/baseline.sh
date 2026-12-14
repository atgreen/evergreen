#!/usr/bin/env bash
# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

# Baseline core on Linux x86-64. Keep numerical gates off shared CI hosts.
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ $(uname -sm) != 'Linux x86_64' ]]; then
    echo "The native baseline requires Linux x86-64" >&2
    exit 1
fi
out=$(mktemp -d)
trap 'rm -rf -- "$out"' EXIT
tests/targets/run.sh --linux-x64-only
for oracle in abi tiering float; do
    sbcl --noinform --script "tests/$oracle.lisp"
done
tests/bootstrap/run.sh
cargo test --offline --locked
cargo test --offline --locked --release
cargo build --offline --locked --release --bin egcl-bootstrap
tests/bootstrap/native-structures.sh

# Run every call path including the independent counting builds. Use the
# first allowed CPU even on restricted CI workers, without perf access.
cpu=$(python3 -c 'import os; print(min(os.sched_getaffinity(0)))')
python3 bench/calls/run.py --blocks 1 --cpu "$cpu" --no-perf "$out/calls.csv"
cargo build --offline --locked --release --example templates
sbcl --script abi/generate.lisp "$out"
sbcl --script bench/templates/emit.lisp "$out/abi.lisp" compiler/template.lisp "$out/corpus"
target/release/examples/templates "$out/corpus" > "$out/results.csv"
python3 bench/calls/test_matrix.py
python3 bench/test_report.py
python3 bench/test_parity.py
echo "Current baseline paths passed. Checking recorded performance evidence."
python3 bench/calls/summarize.py bench/calls/x64.csv
python3 bench/calls/summarize.py --profiles bench/calls/profiles-x64.csv
python3 bench/templates/summarize.py bench/templates/x64.csv
