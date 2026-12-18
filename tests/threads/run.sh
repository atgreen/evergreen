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

# While threads run, these need no heap lock (eg2-ynwn.21, .23): fixnum
# division, whose result goes in the thread's buffer; single-float
# arithmetic; exact fixnum operations that cannot allocate; stores into
# nursery conses; a compare-and-swap of a fixnum into an old vector
# (access-43/0x4); APPLY spreading a list (EXTEND-VALUES, which no longer
# locks at all); and FBOUNDP and SYMBOL-FUNCTION of image functions
# (symbol-9, READ-FUNCTION). EGCL_LOCK_TRACE counts the locked fallbacks.
trace=$(EGCL_LOCK_TRACE=1 timeout 300 "$egcl" --no-init --eval '(let ((v (vector 0)))
  (egcl-ext:gc :full t)
  (mapc (function egcl-thread:join-thread)
        (loop repeat 4 collect
          (egcl-thread:make-thread
            (lambda ()
              (let ((s 0) (f 0.0))
                (dotimes (i 300000 s)
                  (incf s (mod i 7))
                  (setq f (* 1.5 (mod i 3)))
                  (let ((c (list 0 0)))
                    (setf (car c) i)
                    (rplacd c i))
                  (incf s (numerator i))
                  (incf s (/ (* 2 i) 2))
                  (egcl-ext:atomic-incf (svref v 0))
                  (incf s (apply (function max) (list 1 2 i)))
                  (when (and (fboundp (quote print-object)) (symbol-function (quote car)))
                    (incf s)))))))))
  (uiop:quit))' 2>&1)
for site in locked_key locked_arithmetic locked_store_slot symbol-6 symbol-7 symbol-9 access-43/0x4 locked_extend_values; do
    locked=$(awk -v site=$site '$NF == site {n += $2} END {print n + 0}' <<<"$trace")
    if (( locked < 1000 )); then
        echo "PASS $site without the heap lock ($locked locked)"
    else
        echo "FAIL $site took the heap lock $locked times for 1.2M operations"
        status=1
    fi
done
exit $status
