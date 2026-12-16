#!/usr/bin/env bash
# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

# Run each thread case and compare its output with CASE.expected.
set -uo pipefail
cd "$(dirname "$0")/../.."
egcl=${EGCL:-target/release/egcl}
status=0
for file in tests/threads/*.lisp; do
    actual=$(timeout 600 "$egcl" --no-init --load "$file" --eval '(uiop:quit)' 2>&1)
    if [[ "$actual" == "$(cat "${file%.lisp}.expected")" ]]; then
        echo "PASS $file"
    else
        echo "FAIL $file"
        diff <(cat "${file%.lisp}.expected") <(echo "$actual") | head -40
        status=1
    fi
done
exit $status
