#!/usr/bin/env bash
# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

# Run the native validation routine for a Linux port on its own hardware,
# from a tree with target/release/egcl and egclctl built (S390XGOAL.md).
#   tests/targets/native-gates.sh [--no-ansi]
# Prints one line per suite and exits nonzero when any fails. Record the
# output in the pull request. ANSI_TEST names the ansi-test checkout.
# Took about 6 minutes on an eight-CPU z17, of which ANSI is two.
set -uo pipefail
cd "$(dirname "$0")/../.."
ansi=1
[[ ${1:-} == --no-ansi ]] && ansi=0
logs=build/native-gates
rm -rf "$logs"
mkdir -p "$logs/tmp"
# Several suites leave files in the temporary directory. Give them one
# that goes away, with the copied executable, on a shared machine.
export TMPDIR=$PWD/$logs/tmp
trap 'rm -rf -- "$logs/tmp" "$logs/egcl"' EXIT
failed=0
check() {
    local name=$1 log=$logs/${1//\//-}.log
    shift
    if timeout "${GATE_TIMEOUT:-3000}" "$@" >"$log" 2>&1; then
        echo "PASS $name"
    else
        echo "FAIL $name ($log)"
        tail -4 "$log" | sed 's/^/    /'
        failed=$((failed + 1))
    fi
}
echo "$(uname -m), $(target/release/egcl --version), $(git rev-parse --short HEAD) $(git diff --quiet HEAD || echo +changes)"
check threads tests/threads/run.sh
check ports tests/ports/run.sh
for t in scalars aggregates embedded callbacks; do check "ffi/$t" python3 "tests/ffi/$t.py"; done
for t in sockets fibers fiber-races; do check "sockets/$t" python3 "tests/sockets/$t.py"; done
# Suites that need an SBCL cross-compiler (script-osr) are left out.
for t in repl double-chunks code-window arrays compile-file native-fasl embed definitions close-abort \
         heap-limit stdin-debugger terminal color speculation; do
    check "asdf/$t" python3 "tests/asdf/$t.py"
done
if (( ansi )); then
    # Each run keeps its logs. Only the latest are of interest.
    rm -rf build/ansi-*
    # The suite may be rebuilt over during a long run. Test a copy.
    cp -f target/release/egcl "$logs/egcl"
    jobs=$(( $(nproc) > 2 ? $(nproc) - 2 : 1 ))
    # Defaults miss 12 documented tests on every port (docs/user/ansi.md).
    timeout 3000 python3 tests/ansi.py --egcl "$logs/egcl" -j "$jobs" >"$logs/ansi.log" 2>&1
    counts=$(tail -1 "$logs/ansi.log")
    if [[ $counts == *" 21942 passed, 12 failed."* ]]; then echo "PASS ansi defaults: $counts"
    else echo "FAIL ansi defaults: $counts"; failed=$((failed + 1)); fi
    check ansi-strict python3 tests/ansi.py --egcl "$logs/egcl" -j "$jobs" \
        --loop-final-index last --trap-underflow
    tail -1 "$logs/ansi-strict.log" | sed 's/^/    /'
fi
echo "$failed suite(s) failed"
exit $(( failed != 0 ))
