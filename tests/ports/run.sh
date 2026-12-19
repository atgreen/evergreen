#!/usr/bin/env bash
# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

# Interfaces ports of old Evergreen code rely on. Each case prints
# NAME-PASS as its last line.
set -uo pipefail
cd "$(dirname "$0")/../.."
egcl=${EGCL:-target/release/egcl}
status=0
for file in tests/ports/*.lisp; do
    actual=$(timeout 300 "$egcl" --no-init --load "$file" --eval '(uiop:quit)' 2>&1)
    if [[ "$(tail -1 <<<"$actual")" == *-PASS ]]; then
        echo "PASS $file"
    else
        echo "FAIL $file"
        tail -20 <<<"$actual"
        status=1
    fi
done
# Saving an image after loading code at run time (asdf:make of a program).
tests/image/run.sh || status=1
exit $status
