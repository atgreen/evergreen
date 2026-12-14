#!/usr/bin/env bash
# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

# Differential check of standard library functions against SBCL.
# Each line of a case file is one top-level form. Both Lisps print
# every value with PRIN1, one per line, and the outputs must agree.
# Usage: tests/library/run.sh [CASE.lisp ...]   (default: all cases)
set -uo pipefail
cd "$(dirname "$0")/../.."
egcl=${EGCL:-target/release/egcl}
status=0
sbcl --script compiler/bootstrap/library-helpers.lisp --check || status=1
cases=("$@")
[[ ${#cases[@]} -eq 0 ]] && cases=(tests/library/*.lisp)
for file in "${cases[@]}"; do
    expected=$(CASE=$file sbcl --noinform --no-sysinit --no-userinit --non-interactive \
        --eval '(setf *print-pretty* nil)' \
        --eval '(with-open-file (in (sb-ext:posix-getenv "CASE"))
                  (loop for form = (read in nil in) until (eq form in) do
                    (handler-case (dolist (v (multiple-value-list (eval form)))
                                    (prin1 v) (terpri))
                      (error () (write-line "ERROR")))))' 2>/dev/null)
    actual=$(timeout 300 "$egcl" --no-sysinit --no-userinit <"$file" 2>&1 | sed 's/^egcl: .*/ERROR/')
    if [[ "$expected" == "$actual" ]]; then
        echo "PASS $file"
    else
        echo "FAIL $file"
        diff <(echo "$expected") <(echo "$actual") | head -${DIFF_LINES:-40}
        status=1
    fi
done
exit $status
