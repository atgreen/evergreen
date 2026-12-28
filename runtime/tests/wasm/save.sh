#!/usr/bin/env bash
# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

# Save an image after functions of the session and of the library became hot,
# and run it. Usage: save.sh [EGCL.WASM]
set -euo pipefail
cd "$(dirname "$0")/../../.."
egcl=(node runtime/wasm/egcl.mjs)
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
cat >"$work/save.lisp" <<'LISP'
(defun total (v) (let ((s 0)) (dotimes (i (length v) s) (incf s (svref v i)))))
(defvar *v* (coerce (loop for i below 1000 collect i) 'simple-vector))
(dotimes (i 3000) (total *v*))
(defvar *sorted* (dotimes (i 300 (sort (copy-seq *v*) #'>)) (sort (copy-seq *v*) #'>)))
(defun report () (format t "~d ~d~%" (total *v*) (svref *sorted* 0)))
(egcl-ext:save-lisp-and-die (concatenate 'string (egcl-ext:getenv "WORK") "/saved")
                            :executable t :application t :toplevel 'report)
LISP
WORK=$work "${egcl[@]}" "${1:-target/wasm64-unknown-unknown/release/egcl}" --no-init --load "$work/save.lisp" </dev/null
[[ $("${egcl[@]}" "$work/saved") == "499500 999" ]]
echo "Saved image: passed"
