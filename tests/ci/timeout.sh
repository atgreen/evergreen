#!/usr/bin/env bash
# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

# Matching golden output must not hide a hang during shutdown.
set -euo pipefail
cd "$(dirname "$0")/../.."
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
echo 42 >"$work/answer.lisp"
echo 42 >"$work/answer.expected"
cat >"$work/late-exit" <<'SH'
#!/bin/sh
echo 42
exec sleep 10
SH
chmod +x "$work/late-exit"
for suite in threads library; do
    runner=tests/$suite/run.sh
    if log=$(EGCL="$work/late-exit" EGCL_TEST_TIMEOUT=0.2 "$runner" "$work/answer.lisp"); then
        echo "Unexpected success: $log"
        exit 1
    fi
    grep -F 'EGCL exit 124' <<<"$log"
done
