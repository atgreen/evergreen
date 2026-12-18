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

# Fixnum division in parallel threads boxes its result in each thread's
# buffer without the heap lock (eg2-ynwn.23). EGCL_LOCK_TRACE counts the
# locked fallbacks; a buffer that is never refilled makes it one per call.
trace=$(EGCL_LOCK_TRACE=1 timeout 300 "$egcl" --no-init --eval '(progn
  (mapc (function egcl-thread:join-thread)
        (loop repeat 4 collect
          (egcl-thread:make-thread
            (lambda () (let ((s 0)) (dotimes (i 300000 s) (incf s (mod i 7))))))))
  (uiop:quit))' 2>&1)
locked=$(awk '$NF == "locked_key" {n += $2} END {print n + 0}' <<<"$trace")
if (( locked < 1000 )); then
    echo "PASS fixnum division without the heap lock ($locked locked)"
else
    echo "FAIL fixnum division took the heap lock $locked times for 1.2M divisions"
    status=1
fi
exit $status
