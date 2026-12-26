#!/usr/bin/env bash
# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

# Differential check of standard library functions against SBCL.
# Each line of a case file is one top-level form. Both Lisps print
# every value with PRIN1, one per line, and the outputs must agree.
# Usage: tests/library/run.sh [CASE.lisp ...]   (default: all cases)
set -uo pipefail
cd "$(dirname "$0")/../.." || exit 1
# Keep runner diagnostics out of the combined stdout/stderr comparison.
exec 3>&2
runner=$PWD/tests/ci/run.sh
egcl=${EGCL:-target/release/egcl}
if [[ $egcl == */* && $egcl != /* ]]; then egcl="$PWD/$egcl"; fi
work=$(mktemp -d) || exit 1
trap 'rm -rf -- "$work"' EXIT
status=0
sbcl --script compiler/bootstrap/library-helpers.lisp --check || status=1
cases=("$@")
[[ ${#cases[@]} -eq 0 ]] && cases=(tests/library/*.lisp)
for file in "${cases[@]}"; do
    source=$file
    if [[ $source != /* ]]; then source="$PWD/$source"; fi
    if [[ ! -f "$source" || ! -r "$source" ]]; then
        echo "FAIL $file (missing or unreadable test file)" >&2
        status=1
        continue
    fi
    expected=$(cd "$work" && CASE=$source sbcl --noinform --no-sysinit --no-userinit --non-interactive \
        --eval '(setf *print-pretty* nil)' \
        --eval '(with-open-file (in (sb-ext:posix-getenv "CASE"))
                  (loop for form = (read in nil in) until (eq form in) do
                    (handler-case (dolist (v (multiple-value-list (eval form)))
                                    (prin1 v) (terpri))
                      (error () (write-line "ERROR")))))' 2>/dev/null) || {
        echo "FAIL $file (SBCL exit $?)"
        status=1
        continue
    }
    # SBCL's compiler diagnostics go to the discarded standard error, so
    # drop EGCL's (lisp/packages.lisp, %PRINT-COMPILER-DIAGNOSTIC) too.
    actual=$(cd "$work" && "$runner" "${EGCL_TEST_TIMEOUT:-300}" "library-${file##*/}" "$egcl" --no-sysinit --no-userinit <"$source" 2>&1 |
        sed -E '/^; (in .*:|caught [A-Z-]+:|compilation unit finished)$/d; /^;   /d' | sed 's/^egcl: .*/ERROR/')
    result=$?
    if (( result != 0 )); then
        echo "FAIL $file (EGCL exit $result)"
        tail -20 <<<"$actual"
        status=1
    elif [[ "$expected" == "$actual" ]]; then
        echo "PASS $file"
    else
        echo "FAIL $file"
        diff <(echo "$expected") <(echo "$actual") | head -n "${DIFF_LINES:-40}"
        status=1
    fi
done
exit $status
