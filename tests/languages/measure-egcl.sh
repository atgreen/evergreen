#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

# Pin to one CPU on Linux. The existing workloads check their own answers.
set -euo pipefail
cd "$(dirname "$0")/../.."
cpu=${1:?usage: measure-egcl.sh CPU EGCL}
binary=$(realpath "${2:?usage: measure-egcl.sh CPU EGCL}")
stat --printf='executable bytes %s\n' "$binary"
python3 bench/startup/lisp.py "$cpu" "$binary" "$(command -v sbcl)"
for workload in tak sort; do
    taskset -c "$cpu" "$binary" --no-init \
        --eval '(defpackage :bench-app (:use :cl))' \
        --load "bench/apps/workloads/$workload/run.lisp" \
        --eval '(in-package :bench-app)' \
        --eval '(progn
          (dotimes (i 3) (run))
          (dotimes (i 5)
            (let ((bytes (getf (egcl-ext:memory-snapshot) :allocated-bytes))
                  (start (get-internal-real-time)))
              (run)
              (let ((ticks (- (get-internal-real-time) start))
                    (used (- (getf (egcl-ext:memory-snapshot) :allocated-bytes) bytes)))
                (format t "~D us, ~D bytes~%"
                        (round (* ticks 1000000) internal-time-units-per-second) used)))))' \
        | sed "s/^/$workload /"
done
