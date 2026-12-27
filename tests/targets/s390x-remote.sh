#!/usr/bin/env bash
# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

# Build this working tree natively on a remote s390x Linux machine.
#   tests/targets/s390x-remote.sh [--release]
# SBCL has no s390x port, and an old EGCL needs over 25 minutes for the
# cross-compiler step. That step is pure Lisp, so run it under SBCL here
# and let the s390x build replay its output (docs/developer/bootstrap.md).
#
# S390X_HOST    ssh destination (default cfarm191.cfarm.net)
# S390X_DIR     remote directory holding src/ (a clone with origin) and
#               replay/ (default parity, relative to the remote home)
# S390X_STAGE0  remote bootstrap Lisp for the stage-zero scripts
#               (default bin/egcl-main, EGCL 0.0.10)
#
# The remote src/ is reset to origin/main plus this tree's changes,
# including untracked files. Ignored files such as build/ stay.
set -euo pipefail
cd "$(dirname "$0")/../.."
host=${S390X_HOST:-cfarm191.cfarm.net}
dir=${S390X_DIR:-parity}
stage0=${S390X_STAGE0:-bin/egcl-main}
remote() { ssh -o BatchMode=yes "$host" "$@"; }
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT

git fetch -q origin
base=$(git merge-base HEAD origin/main)
# Stage everything in a private index, so the caller's index is untouched.
cp "$(git rev-parse --git-path index)" "$work/index"
GIT_INDEX_FILE=$work/index git add -A
GIT_INDEX_FILE=$work/index git diff --cached --binary "$base" >"$work/patch"
remote "mkdir -p $dir/replay && cat >$dir/replay/host && chmod +x $dir/replay/host" \
    <tests/targets/s390x-replay-host.sh
remote "cd $dir/src && git fetch -q origin && git reset -q --hard $base &&
    git clean -fdq && git apply --allow-empty --index" <"$work/patch"

for attempt in 1 2; do
    status=0
    remote "export PATH=\$HOME/.cargo/bin:\$PATH EGCL_REPLAY_DIR=\$HOME/$dir/replay \
        EGCL_STAGE0=\$HOME/$stage0 EGCL_HOST_LISP=\$HOME/$dir/replay/host \
        EGCL_DISABLE_T2=1 EGCL_MAX_CALL_DEPTH=1000000 CARGO_BUILD_JOBS=6
        ulimit -s unlimited; cd $dir/src
        compiler/bootstrap/build-cold.sh --bundle $*" >"$work/log" 2>&1 || status=$?
    if (( !status )); then
        echo "Built $host:$dir/src/target/release/egcl"
        exit 0
    fi
    if (( attempt == 2 )) || ! grep -q "replay host: no answer" "$work/log"; then
        tail -30 "$work/log" >&2
        exit "$status"
    fi
    key=$(remote "cat $dir/replay/request.key")
    tier=$(remote "cat $dir/replay/request.tier")
    remote "cat $dir/replay/request.lisp" >"$work/full.lisp"
    remote "cat $dir/replay/request-unit.lisp" >"$work/unit.lisp"
    # The request starts with the legacy-host prelude, which SBCL must not
    # load: it stands in for operations world.lisp defines for SBCL.
    prelude=$(( $(stat -c %s compiler/bootstrap/legacy-host.lisp) + 1 ))
    tail -c "+$((prelude + 1))" "$work/full.lisp" >"$work/program.lisp"
    sbcl --dynamic-space-size "${SBCL_HEAP:-3GB}" --script "$work/program.lisp" \
        --script "$work/unit.lisp" MAIN "$tier" </dev/null >"$work/answer"
    # Keep a partial upload from being replayed.
    remote "cat >$dir/replay/$key.part && mv $dir/replay/$key.part $dir/replay/$key.bin" <"$work/answer"
    # Each answer is about 33 MB. Keep two: one default build and one
    # release build. The saved request has served its purpose.
    remote "cd $dir/replay && rm -f request* && ls -t ./*.bin | tail -n +3 | xargs -r rm -f"
done
