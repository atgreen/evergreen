#!/usr/bin/env bash
# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

# Run each thread case and compare its output with CASE.expected.
set -uo pipefail
cd "$(dirname "$0")/../.." || exit 1
# Keep runner diagnostics out of the combined stdout/stderr comparison.
exec 3>&2
runner=$PWD/tests/ci/run.sh
egcl=${EGCL:-target/release/egcl}
status=0
cases=("$@")
if (( ! $# )); then cases=(tests/threads/*.lisp); fi
for file in "${cases[@]}"; do
    actual=$("$runner" "${EGCL_TEST_TIMEOUT:-600}" "threads-${file##*/}" "$egcl" --no-init --load "$file" --eval '(uiop:quit)' 2>&1)
    result=$?
    if (( result != 0 )); then
        echo "FAIL $file (EGCL exit $result)"
        tail -20 <<<"$actual"
        status=1
    elif [[ "$actual" == "$(cat "${file%.lisp}.expected")" ]]; then
        echo "PASS $file"
    else
        echo "FAIL $file"
        diff <(cat "${file%.lisp}.expected") <(echo "$actual") | head -40
        status=1
    fi
done
if (( $# )); then exit "$status"; fi

# While threads run, these need no heap lock (eg2-ynwn.21, .23): fixnum
# division, whose result goes in the thread's buffer; single-float
# arithmetic; exact fixnum operations that cannot allocate; stores into
# nursery conses; a compare-and-swap of a fixnum into an old vector
# (access-43/0x4); a memory barrier (access-43/0x6); APPLY spreading a list (EXTEND-VALUES, which no longer
# locks at all), FBOUNDP and SYMBOL-FUNCTION of image functions
# (symbol-9, READ-FUNCTION), bignum kernels and printed digits (locked_key),
# character hashing, comparison and copying (locked_install), and x86-64
# short PROGV lists (locked_control). EGCL_LOCK_TRACE counts fallbacks.
trace=$(EGCL_LOCK_TRACE=1 "$runner" 300 lock-probe "$egcl" --no-init --eval '(let ((v (vector 0)))
  (egcl-ext:gc :full t)
  (mapc (function egcl-thread:join-thread)
        (loop repeat 4 collect
          (egcl-thread:make-thread
            (lambda ()
              (let ((s 0) (f 0.0) (h (make-hash-table :test (quote equal)))
                    (name (copy-seq "thread-name")) (copy (make-string 11)))
                (setf (gethash name h) 1)
                (dotimes (i 300000 s)
                  (incf s (gethash name h))
                  (incf s (logcount (logxor (expt 2 70) i)))
                  (incf s (length (format nil "~D" (+ (expt 2 70) i))))
                  (when (string= (replace copy name) name)
                    (incf s))
                  (incf s (mod i 7))
                  (setq f (* 1.5 (mod i 3)))
                  (let ((c (list 0 0)))
                    (setf (car c) i)
                    (rplacd c i))
                  (incf s (numerator i))
                  (incf s (/ (* 2 i) 2))
                  (egcl-ext:atomic-incf (svref v 0))
                  (egcl-thread:barrier (:write))
                  (egcl-thread:barrier (:memory))
                  (incf s (apply (function max) (list 1 2 i)))
                  (progv (list (quote *print-base*)) (list 10)
                    (incf s *print-base*))
                  (when (and (fboundp (quote print-object)) (symbol-function (quote car)))
                    (incf s))))))))
  (unless (= (svref v 0) 1200000) (error "Incomplete lock probe"))
  (write-line "LOCK-PROBE-DONE")
  (uiop:quit))' 2>&1)
trace_status=$?
if (( trace_status != 0 )) || ! grep -qx LOCK-PROBE-DONE <<<"$trace"; then
    echo "FAIL lock probe did not finish"
    tail -20 <<<"$trace"
    status=1
fi
for site in locked_key locked_format locked_arithmetic locked_store_slot symbol-6 symbol-7 symbol-9 access-43/0x4 access-43/0x6 locked_extend_values locked_install locked_control; do
    if [[ $site == locked_control && $(uname -m) != x86_64 ]]; then continue; fi
    locked=$(awk -v site=$site '$NF == site {n += $2} END {print n + 0}' <<<"$trace")
    if (( locked < 1000 )); then
        echo "PASS $site without the heap lock ($locked locked)"
    else
        echo "FAIL $site took the heap lock $locked times for 1.2M operations"
        status=1
    fi
done

# Worker threads keeping many conses live, in several processes at once,
# so collections land at varied moments. A poll that returned to compiled
# code with no cons buffer made the worker fail with a storage error
# ("Native thread failed") about one run in three (eg2-85x4).
alloc_program='(progn
  (defun build (n tag) (let ((l nil)) (dotimes (i n) (push (cons tag i) l)) (reduce (function +) l :key (function cdr))))
  (print (mapcar (function egcl-thread:join-thread)
                 (loop for k below 4 collect (let ((k k)) (egcl-thread:make-thread (lambda () (build 200000 k)))))))
  (uiop:quit))'
alloc_dir=$(mktemp -d "${TMPDIR:-target}/egcl-alloc.XXXXXX")
for round in 1 2 3; do
    workers=()
    for j in 1 2 3 4 5 6; do
        "$runner" 300 "alloc-$round-$j" "$egcl" --no-init --eval "$alloc_program" >"$alloc_dir/$round-$j" 2>&1 &
        workers+=("$!")
    done
    for pid in "${workers[@]}"; do
        wait "$pid" || { echo "FAIL allocation worker (exit $?)"; status=1; }
    done
done
alloc_good=$(grep -l "^(19999900000 19999900000 19999900000 19999900000)" "$alloc_dir"/* | wc -l)
rm -rf "$alloc_dir"
if (( alloc_good == 18 )); then
    echo "PASS concurrent allocation in 18 processes"
else
    echo "FAIL concurrent allocation: $alloc_good of 18 processes succeeded"
    status=1
fi
EGCL="$egcl" python3 tests/threads/dumps.py || status=1
EGCL="$egcl" python3 tests/threads/flight.py || status=1
EGCL="$egcl" python3 tests/threads/reports.py || status=1
EGCL="$egcl" python3 tests/threads/retention.py || status=1
exit $status
