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
    if log=$(EGCL_CI_DIAGNOSTICS="" EGCL="$work/late-exit" EGCL_TEST_TIMEOUT=0.2 "$runner" "$work/answer.lisp"); then
        echo "Unexpected success: $log"
        exit 1
    fi
    grep -Fq 'EGCL exit 124' <<<"$log"
done

# Exercise the socket, artifact files and separate output channel using a
# real child. Hold a mutex while joining a worker that needs the mutex.
export EGCL_CI_DIAGNOSTICS="$work/reports"
echo '(write-line "42")' >"$work/answer.lisp"
tests/threads/run.sh "$work/answer.lisp"
test ! -e "$EGCL_CI_DIAGNOSTICS"
cat >>"$work/answer.lisp" <<'LISP'
(let ((gate (egcl-thread:make-mutex)))
  (egcl-thread:with-mutex (gate)
    (egcl-thread:join-thread
      (egcl-thread:make-thread
        (lambda () (egcl-thread:with-mutex (gate) 42))))))
LISP
if EGCL_TEST_TIMEOUT=6 tests/threads/run.sh "$work/answer.lisp" >"$work/output" 2>"$work/log"; then
    echo 'Expected the deadlock to time out'
    exit 1
fi
grep -Fq 'EGCL exit 124' "$work/output"
if grep -q 'Probable wait cycle' "$work/output"; then exit 1; fi
grep -Fq 'Probable wait cycle' "$work/log"
for snapshot in 1 2; do
    grep -Fq 'Probable wait cycle' "$work"/reports/*/threads-"$snapshot".log
done
grep -Fq '"rates_per_second"' "$work"/reports/*/report.json
grep -Fq 'VmRSS:' "$work"/reports/*/memory.log
if [[ ${EGCL_CI_FLIGHT:-} == 1 ]]; then
    grep -Fq '"trigger":"explicit"' "$work"/reports/*/flight.json
fi
# Even if every query fails, retain a late exit from the real child.
if EGCLCTL=/nonexistent tests/ci/run.sh 2 failed-probe sh -c 'sleep 1.1; exit 17' 3>"$work/probe"; then
    exit 1
else
    test "$?" -eq 17
fi
echo 'PASS pre-timeout diagnostics'
